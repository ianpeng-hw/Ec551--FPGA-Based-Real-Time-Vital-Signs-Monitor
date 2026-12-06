"""Host regression tests. Run: python -m unittest discover -s tests -p test_host.py -v.

Fake serial devices below test transport behavior only; they do not claim FPGA
arithmetic validation. --check-npu performs the actual hardware comparison.
"""
import contextlib
import io
from pathlib import Path
import queue
import sys
import threading
import unittest
from unittest.mock import patch

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "host"))
import ppg_live_minimal as live


def wire(seq=0, ir=60000, red=60000, request_id=42, status=0, model_class=0,
         normal=17, afib=-23, extended=True, filtered=-5):
    base = f"M,{seq & 65535:04X},{red:05X},{ir:05X},{filtered & 0xFFFFFF:06X},00,0"
    if extended:
        base += f",N,{request_id:04X},{status:X},{model_class},{normal & 0x1FFFFF:06X},{afib & 0x1FFFFF:06X}"
    return (base + "\n").encode("ascii")


def frame(seq=0, **kw):
    kw.setdefault("ir", int(60000 + 600 * np.sin(seq * 2 * np.pi * 1.2 / 100)))
    return live.parse_monitor_frame(wire(seq, **kw))


def collect(session, start=0, count=1000, **kw):
    for i in range(start, start + count):
        session.accept_frame(frame(i, **kw), i / 100)


class ProtocolTests(unittest.TestCase):
    def test_extended_signed_fields_and_legacy(self):
        raw = wire(normal=-1048576, afib=1048575, filtered=-8388608)
        self.assertEqual(len(raw), 56)
        parsed = live.parse_monitor_frame(raw)
        self.assertEqual(parsed.npu.normal_score, -1048576)
        self.assertEqual(parsed.npu.afib_score, 1048575)
        self.assertEqual(parsed.sensor[3], -8388608)
        legacy = live.parse_monitor_frame(wire(extended=False))
        self.assertIsNone(legacy.npu)
        self.assertEqual(legacy.sensor, (0, 60000, 60000, -5, 0, False))

    def test_malformed_extensions_never_fall_back_to_legacy(self):
        good = wire()
        invalid = [
            good.replace(b",000011,", b",200011,"),  # score bits above bit 20
            good.replace(b",N,002A,0,0,", b",N,002A,G,0,"),
            good.replace(b",N,002A,0,0,", b",N,002A,0,2,"),
            good.replace(b",N,002A,", b",N,002,"),
            good.replace(b",N,", b",X,"),
            good.replace(b"0EA60", b"40000", 1),  # RED outside 18-bit ADC
            good[:-3] + b"ZZ\n", good + b"junk", b"", b"M,0,1,2,3,4,1\n",
        ]
        for raw in invalid:
            with self.subTest(raw=raw):
                self.assertIsNone(live.parse_monitor_frame(raw))

    def test_crc_and_binary_layout_independent_bitwise_reference(self):
        samples = np.tile(np.array([-128, -1, 0, 127], dtype=np.int8), 160)
        packet = live.make_npu_packet(0xFEDC, samples)
        self.assertEqual(len(packet), 648)
        self.assertEqual(packet[:10], b"\xA5\x5A\xFE\xDC\x02\x80\x80\xFF\x00\x7F")
        crc = 0xFFFF
        for byte in packet[2:-2]:
            crc ^= byte << 8
            for _ in range(8):
                crc = ((crc << 1) ^ (0x1021 if crc & 0x8000 else 0)) & 0xFFFF
        self.assertEqual(int.from_bytes(packet[-2:], "big"), crc)
        self.assertEqual(live.binascii.crc_hqx(b"123456789", 0xFFFF), 0x29B1)
        corrupt = bytearray(packet)
        corrupt[80] ^= 1
        self.assertNotEqual(live.binascii.crc_hqx(corrupt[2:-2], 0xFFFF), crc)

    def test_packet_rejects_invalid_samples_and_ids(self):
        for bad in [np.zeros(639, dtype=np.int8), np.full(640, 128),
                    np.full(640, -129), np.zeros(640), np.full(640, np.nan)]:
            with self.subTest(shape=bad.shape):
                with self.assertRaises(ValueError):
                    live.make_npu_packet(1, bad)
        for bad_id in [-1, 65536, 1.5]:
            with self.assertRaises(ValueError):
                live.make_npu_packet(bad_id, np.zeros(640, dtype=np.int8))


class PreprocessTests(unittest.TestCase):
    def test_round_even_clip_and_finite(self):
        x = np.zeros(640, dtype=np.float64)
        x[:8] = [-8.0, -7.96875, -0.09375, -0.03125, 0.03125, 0.09375, 7.96875, 8.0]
        actual = live.quantize_model_input(x)
        self.assertEqual(actual[:8].tolist(), [-128, -128, -2, 0, 0, 2, 127, 127])
        self.assertEqual(actual.dtype, np.int8)
        for invalid in [np.ones(639), np.full(640, np.inf), np.full(640, np.nan)]:
            with self.assertRaises(ValueError):
                live.quantize_model_input(invalid)

    def test_reject_flat_nonfinite_and_wrong_length(self):
        for invalid in [np.full(1000, 60000), np.ones(999), np.full(1000, np.inf),
                        np.full(1000, np.nan), np.zeros((1000, 1))]:
            with self.subTest(shape=invalid.shape):
                with self.assertRaises(ValueError):
                    live.preprocess_window(invalid)

    def test_realistic_raw_signal_output_and_window_state_reset(self):
        t = np.arange(1000) / 100
        raw = 60000 + 700 * np.sin(2 * np.pi * 1.2 * t) + 140 * np.sin(2 * np.pi * 2.4 * t)
        result = live.preprocess_window(raw)
        self.assertEqual(result.shape, (640,))
        self.assertEqual(result.dtype, np.int8)
        self.assertLess(abs(float(result.mean())), 0.1)
        self.assertGreater(float(result.std()), 15.8)
        self.assertLess(float(result.std()), 16.2)
        # Repeat after an unrelated window: filter state must reset each time.
        live.preprocess_window(raw[::-1])
        np.testing.assert_array_equal(result, live.preprocess_window(raw))
        # Optical DC must be removed before resampling, or polyphase gain
        # ripple leaks a large baseline into the model band.
        pulse = 25 * np.sin(2 * np.pi * 1.2 * t)
        low_dc = live.preprocess_window(pulse + 1000)
        high_dc = live.preprocess_window(pulse + 100000)
        np.testing.assert_array_equal(low_dc, high_dc)


class SessionTests(unittest.TestCase):
    def setUp(self):
        self.requests = queue.Queue()
        self.session = live.NpuSession(self.requests)

    def test_first_window_and_ten_second_nonoverlapping_cadence(self):
        collect(self.session, count=999)
        self.assertTrue(self.requests.empty())
        collect(self.session, start=999, count=1)
        first = self.requests.get_nowait()
        self.assertEqual(first.request_id, 43)
        self.assertEqual(len(self.session.window), 0)
        self.session.mark_sent(first, 9.99)
        self.session.accept_frame(frame(1000, request_id=43, status=1), 10.00)
        self.assertIsNotNone(self.session.result)
        collect(self.session, start=1001, count=998, request_id=43, status=1)
        self.assertTrue(self.requests.empty())
        collect(self.session, start=1999, count=1, request_id=43, status=1)
        self.assertEqual(self.requests.get_nowait().request_id, 44)
        self.assertIsNone(self.session.result)

    def test_legacy_firmware_never_gets_cnn_payload(self):
        collect(self.session, count=1100, extended=False)
        self.assertTrue(self.requests.empty())
        self.assertIn("not integrated", self.session.status_text())

    def test_restart_avoids_retained_result_id_including_id_wrap(self):
        collect(self.session, request_id=65535, status=1)
        pending = self.requests.get_nowait()
        self.assertEqual(pending.request_id, 0)
        self.session.mark_sent(pending, 10)
        self.session.accept_frame(frame(1000, request_id=65535, status=1), 10)
        self.assertIsNone(self.session.result)
        self.assertIsNotNone(self.session.pending)
        self.session.accept_frame(frame(1001, request_id=0, status=1), 10.01)
        self.assertEqual(self.session.result.request_id, 0)

    def test_matching_id_requires_send_and_current_session(self):
        collect(self.session)
        pending = self.requests.get_nowait()
        self.session.accept_frame(frame(1000, request_id=pending.request_id, status=1), 10)
        self.assertIsNone(self.session.result)
        self.session.mark_sent(pending, 10)
        self.session.accept_frame(frame(1001, ir=9999, request_id=pending.request_id, status=1), 10.01)
        self.assertIsNone(self.session.result)
        self.assertIsNone(self.session.pending)
        self.session.accept_frame(frame(1002, request_id=pending.request_id, status=1), 10.02)
        self.assertIsNone(self.session.result)
        self.assertEqual(len(self.session.window), 1)
        self.assertFalse(self.session.can_send(pending))
        with self.assertRaises(RuntimeError):
            self.session.mark_sent(pending, 10.03)

    def test_sequence_wrap_is_normal_startup_and_discontinuity_clears(self):
        for index, seq in enumerate([65534, 65535, 0, 1]):
            self.assertIsNone(self.session.accept_frame(frame(seq), index / 100))
        self.assertEqual(self.session.generation, 0)
        self.assertEqual(len(self.session.window), 4)
        reset = self.session.accept_frame(frame(17), 0.04)
        self.assertIn("sequence", reset)
        self.assertEqual(len(self.session.window), 1)
        self.assertEqual(self.session.generation, 1)

    def test_deadline_requires_new_window_and_rejects_late_result(self):
        collect(self.session)
        pending = self.requests.get_nowait()
        self.session.mark_sent(pending, 9.99)
        collect(self.session, start=1000, count=199)
        self.session.advance(12.01)
        self.assertIsNone(self.session.pending)
        self.assertEqual(len(self.session.window), 0)
        self.assertIn("timeout", self.session.reason)
        self.session.accept_frame(frame(1199, request_id=pending.request_id, status=1), 12.02)
        self.assertIsNone(self.session.result)
        self.assertEqual(len(self.session.window), 1)
        self.assertTrue(self.requests.empty())

    def test_late_result_cannot_win_before_watchdog_tick(self):
        collect(self.session)
        request = self.requests.get_nowait()
        self.session.mark_sent(request, 9.99)
        collect(self.session, start=1000, count=199)
        self.session.accept_frame(frame(1199, request_id=request.request_id, status=1), 12.01)
        self.assertIsNone(self.session.result)
        self.assertIsNone(self.session.pending)
        self.assertEqual(len(self.session.window), 1)

    def test_data_gap_and_no_data_watchdog_cancel_queued_request(self):
        collect(self.session)
        old_request = self.session.pending
        self.assertTrue(self.session.advance(12))
        self.assertFalse(self.session.advance(12.1))
        self.assertTrue(self.requests.empty())
        self.assertFalse(self.session.can_send(old_request))
        self.assertIsNone(self.session.result)
        self.session.accept_frame(frame(1000), 12.2)
        self.assertEqual(len(self.session.window), 1)

    def test_busy_defers_send_and_only_matching_id_error_cancels(self):
        collect(self.session, status=2)
        request = self.requests.get_nowait()
        self.assertFalse(self.session.can_send(request))
        self.session.accept_frame(frame(1000, status=0), 10)
        self.assertTrue(self.session.can_send(request))
        self.session.mark_sent(request, 10)
        self.session.accept_frame(frame(1001, request_id=42, status=8), 10.01)
        self.assertIsNotNone(self.session.pending)
        self.session.accept_frame(frame(1002, request_id=request.request_id, status=8), 10.02)
        self.assertIsNone(self.session.pending)
        self.assertIsNone(self.session.result)
        self.assertEqual(len(self.session.window), 0)

    def test_sticky_old_error_during_upload_allows_new_matching_result(self):
        collect(self.session, request_id=5, status=8)
        request = self.requests.get_nowait()
        self.assertEqual(request.request_id, 6)
        self.assertTrue(self.session.can_send(request))
        self.session.mark_sent(request, 9.99)
        self.session.accept_frame(frame(1000, request_id=5, status=8), 10)
        self.assertEqual(self.session.pending, request)
        self.session.accept_frame(frame(1001, request_id=6, status=1), 10.01)
        self.assertEqual(self.session.result.request_id, 6)

    def test_low_red_and_extension_loss_clear_completed_result(self):
        collect(self.session)
        request = self.requests.get_nowait()
        self.session.mark_sent(request, 9.99)
        self.session.accept_frame(frame(1000, request_id=request.request_id, status=1), 10)
        self.assertIsNotNone(self.session.result)
        self.session.accept_frame(frame(1001, red=9999), 10.01)
        self.assertIsNone(self.session.result)
        self.assertIn("Low optical signal", self.session.status_text())
        self.session.accept_frame(frame(1002, extended=False), 10.02)
        self.assertIn("not integrated", self.session.status_text())

    def test_flat_window_does_not_send(self):
        collect(self.session, ir=60000)
        self.assertTrue(self.requests.empty())
        self.assertIn("Flat", self.session.reason)


class DisplayTests(unittest.TestCase):
    def test_nine_original_bpm_cases(self):
        cases = [
            ((72, True), b"B072V\n"),
            ((0, False, True, 73), b"B073H\n"),
            ((0, False), b"B000I\n"),
            ((0, False, True, None), b"B000I\n"),
            ((0, True), b"B000I\n"),
            ((256, True), b"B000I\n"),
            ((-1, True), b"B000I\n"),
            ((72, True, False, None, True), b"B000I\n"),
            ((72, True, True, 88), b"B072V\n"),
        ]
        for args, expected in cases:
            with self.subTest(args=args):
                self.assertEqual(live.make_display_packet(*args), expected)

    def test_latest_bpm_queue_and_half_second_repeat(self):
        commands = queue.Queue(maxsize=1)
        publish = live.DisplayPublisher(commands)
        publish.publish(b"B072V\n", 0)
        publish.publish(b"B073V\n", .01)
        self.assertEqual(commands.get_nowait(), b"B073V\n")
        publish.publish(b"B073V\n", .50)
        self.assertTrue(commands.empty())
        publish.publish(b"B073V\n", .51)
        self.assertEqual(commands.get_nowait(), b"B073V\n")


class ByteStream:
    def __init__(self, raw=b""):
        self.raw = bytearray(raw)
        self.reset = False

    @property
    def in_waiting(self):
        return len(self.raw)

    def read(self, size):
        result = bytes(self.raw[:size])
        del self.raw[:size]
        return result

    def reset_input_buffer(self):
        self.raw.clear()
        self.reset = True


class FakeBoard:
    """A scripted UART peer, not a software model of the FPGA arithmetic."""
    def __init__(self, legacy=False, mismatch=False, stop=None, sticky_error=False):
        self.legacy = legacy
        self.mismatch = mismatch
        self.seq = 0
        self.writes = []
        self.current_id = 0xFFFF
        self.current_status = 8 if sticky_error else 1
        self.scores = (10, -10)
        self.expected = live.load_reference_vectors()[1]
        self.class_id = 0
        self.stop = stop
        self.raw = bytearray()
        self.npu_count = 0
        self.closed = False

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.closed = True

    @property
    def in_waiting(self):
        if not self.raw:
            ir = int(60000 + 600 * np.sin(self.seq * 2 * np.pi * 1.2 / 100))
            self.raw.extend(wire(
                self.seq, ir=ir, extended=not self.legacy,
                request_id=self.current_id, status=self.current_status,
                normal=self.scores[0], afib=self.scores[1], model_class=self.class_id,
            ))
        return len(self.raw)

    def read(self, size):
        result = bytes(self.raw[:size])
        del self.raw[:size]
        if result.endswith(b"\n"):
            self.seq += 1
            if self.stop is not None and self.seq >= 1003:
                self.stop.set()
        return result

    def write(self, payload):
        self.writes.append(payload)
        if payload.startswith(b"\xA5\x5A"):
            self.current_id = int.from_bytes(payload[2:4], "big")
            self.current_status = 1
            self.scores = self.expected[self.npu_count]
            self.class_id = int(self.scores[1] > self.scores[0])
            if self.mismatch:
                self.scores = (self.scores[0] + 1, self.scores[1])
            self.npu_count += 1
        return len(payload)


class TransportTests(unittest.TestCase):
    def test_reader_retains_partial_lines_and_rejects_backlog(self):
        reader = live.UartReader()
        stream = ByteStream(wire()[:14])
        self.assertEqual(reader.read(stream), [])
        stream.raw.extend(wire()[14:])
        observed = reader.read(stream)
        self.assertEqual(len(observed), 1)
        self.assertEqual(observed[0][1].sensor[0], 0)
        stream.raw.extend(b"x" * 11200)
        with self.assertRaises(BufferError):
            reader.read(stream)
        self.assertTrue(stream.reset)

    def test_short_write_is_an_error(self):
        class Partial:
            def write(self, payload):
                return len(payload) - 1
        with self.assertRaises(IOError):
            live.write_complete(Partial(), b"B000I\n")

    def test_worker_serializes_bpm_npu_and_clears_display_on_exit(self):
        stop = threading.Event()
        board = FakeBoard(stop=stop)
        commands, requests, statuses, events = queue.Queue(1), queue.Queue(), queue.Queue(1), queue.Queue()
        commands.put(b"B072V\n")
        with patch.object(live.time, "monotonic", side_effect=lambda: board.seq / 100):
            live.serial_worker("FAKE", events, stop, commands, requests, statuses,
                               serial_factory=lambda *args, **kw: board)
        self.assertTrue(board.closed)
        self.assertEqual(board.writes[0], b"B072V\n")
        self.assertEqual(board.writes[-1], b"B000I\n")
        binary = [p for p in board.writes if p.startswith(b"\xA5\x5A")]
        self.assertEqual(len(binary), 1)
        self.assertEqual(len(binary[0]), 648)
        self.assertIn("CNN FPGA scores", statuses.get_nowait())

    def test_reference_check_uses_board_results_for_all_ten_and_clears(self):
        board = FakeBoard()
        with patch.object(live, "preprocess_window", side_effect=AssertionError("No Python inference")):
            with contextlib.redirect_stdout(io.StringIO()) as output:
                self.assertEqual(live.check_npu("FAKE", serial_factory=lambda *a, **kw: board), 0)
        self.assertEqual(board.npu_count, 10)
        self.assertEqual(board.writes[-1], b"B000I\n")
        self.assertIn("all 10 hardware reference vectors match", output.getvalue())
        ids = [int.from_bytes(p[2:4], "big") for p in board.writes if len(p) == 648]
        self.assertEqual(ids, list(range(10)))

    def test_reference_check_recovers_from_preexisting_sticky_error(self):
        board = FakeBoard(sticky_error=True)
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(live.check_npu("FAKE", serial_factory=lambda *a, **kw: board), 0)
        self.assertEqual(board.npu_count, 10)
        self.assertEqual(board.writes[-1], b"B000I\n")

    def test_reference_check_rejects_legacy_and_score_mismatch(self):
        for board in [FakeBoard(legacy=True), FakeBoard(mismatch=True)]:
            with self.subTest(legacy=board.legacy):
                with self.assertRaises(RuntimeError):
                    live.check_npu("FAKE", serial_factory=lambda *a, **kw: board)
                self.assertEqual(board.writes[-1], b"B000I\n")
                self.assertTrue(board.closed)
                if board.legacy:
                    self.assertEqual(board.npu_count, 0)


if __name__ == "__main__":
    unittest.main()
