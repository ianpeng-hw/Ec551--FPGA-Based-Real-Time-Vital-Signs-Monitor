"""Live BPM display plus FPGA CNN classification on fresh 10-second IR windows.

Keep this launcher beside the original dashboard and virtual sensor modules.
  py ppg_live_minimal.py --port COM4
  py ppg_live_minimal.py --port COM4 --check-npu
CNN output is an experimental model class, not BPM or a medical diagnosis.
"""

import argparse
import binascii
from dataclasses import dataclass
from pathlib import Path
import queue
import re
import threading
import time

import matplotlib.pyplot as plt
from matplotlib.animation import FuncAnimation
import numpy as np
from scipy.signal import butter, resample_poly, sosfilt, sosfilt_zi

from ppg_monitor_dashboard import (
    Dashboard,
    PeakBpmModel,
    FS,
    parse_monitor_frame as parse_legacy_monitor_frame,
)

DATA_TIMEOUT = 2.0
RESULT_TIMEOUT = 2.0
RAW_WINDOW = 1000
MODEL_WINDOW = 640
CLASS_NAMES = ("Normal", "AFIB/AFL")
EXTENSION = re.compile(
    rb"(.+),N,([0-9A-Fa-f]{4}),([0-9A-Fa-f]),([01]),"
    rb"([0-9A-Fa-f]{6}),([0-9A-Fa-f]{6})"
)
MODEL_SOS = butter(4, [0.5, 4.0], btype="bandpass", fs=64, output="sos")


def signed21(value):
    """Validate the wire representation before sign-extending bit 20."""
    if not isinstance(value, (int, np.integer)) or not 0 <= value <= 0x1FFFFF:
        raise ValueError("Score must be a 21-bit code with zero upper bits")
    return int(value) - 0x200000 if value & 0x100000 else int(value)


@dataclass(frozen=True)
class NpuResult:
    request_id: int
    status: int
    model_class: int
    normal_score: int
    afib_score: int

    @property
    def idle(self):
        return not self.status & 6  # compute-busy or loading


@dataclass(frozen=True)
class MonitorFrame:
    sensor: tuple
    npu: object = None


def parse_monitor_frame(raw_line):
    """Accept either exact protocol version; never partially parse bad extensions."""
    if not isinstance(raw_line, bytes):
        return None
    line = raw_line.rstrip(b"\r\n")
    match = EXTENSION.fullmatch(line)
    if match is None:
        legacy = parse_legacy_monitor_frame(line)
        return None if legacy is None else MonitorFrame(legacy)
    base, request_id, status, model_class, normal, afib = match.groups()
    sensor = parse_legacy_monitor_frame(base)
    if sensor is None:
        return None
    try:
        result = NpuResult(
            int(request_id, 16), int(status, 16), int(model_class),
            signed21(int(normal, 16)), signed21(int(afib, 16)),
        )
    except ValueError:
        return None
    return MonitorFrame(sensor, result)


def preprocess_window(raw_ir):
    """The protocol's raw 100 Hz -> 64 Hz -> causal filter -> INT8 contract."""
    raw = np.asarray(raw_ir, dtype=np.float64)
    if raw.shape != (RAW_WINDOW,) or not np.all(np.isfinite(raw)):
        raise ValueError("Need exactly 1000 finite raw IR samples")
    if np.ptp(raw) <= 1e-8:
        raise ValueError("Flat raw IR window")
    # Remove the optical DC level before polyphase resampling: small phase-
    # gain ripple on a large ADC baseline otherwise leaks into the 4 Hz band.
    # This is centering only; normalization remains after the model filter.
    raw = raw - np.mean(raw)
    reduced = resample_poly(raw, 16, 25, padtype="line")
    filtered, _ = sosfilt(
        MODEL_SOS, reduced, zi=sosfilt_zi(MODEL_SOS) * reduced[0]
    )
    std = float(np.std(filtered))
    if not np.all(np.isfinite(filtered)) or not np.isfinite(std) or std <= 1e-6:
        raise ValueError("Flat or non-finite filtered IR window")
    normalized = ((filtered - np.mean(filtered)) / std).astype(np.float32)
    return quantize_model_input(normalized)


def quantize_model_input(normalized):
    values = np.asarray(normalized, dtype=np.float32)
    if values.shape != (MODEL_WINDOW,) or not np.all(np.isfinite(values)):
        raise ValueError("Need exactly 640 finite normalized samples")
    # np.rint uses round-to-even, including negative halfway values.
    return np.clip(np.rint(values * np.float32(16)), -128, 127).astype(np.int8)


def make_npu_packet(request_id, samples):
    if not isinstance(request_id, (int, np.integer)) or not 0 <= request_id <= 0xFFFF:
        raise ValueError("Request ID must be unsigned 16-bit")
    codes = np.asarray(samples)
    if (codes.shape != (MODEL_WINDOW,) or codes.dtype.kind not in "iu"
            or np.any(codes < -128) or np.any(codes > 127)):
        raise ValueError("Need exactly 640 signed INT8 sample codes")
    body = int(request_id).to_bytes(2, "big") + b"\x02\x80" + codes.astype(np.int8).tobytes()
    crc = binascii.crc_hqx(body, 0xFFFF)
    return b"\xa5\x5a" + body + crc.to_bytes(2, "big")


def make_display_packet(bpm, valid, held=False, last_good_bpm=None, blocked=False):
    """Original dashboard-to-display behavior, including V/H/I states."""
    if blocked:
        return b"B000I\n"
    if valid:
        value, state = int(bpm), "V"
    elif held and last_good_bpm is not None:
        value, state = int(last_good_bpm), "H"
    else:
        return b"B000I\n"
    if not 1 <= value <= 255:
        return b"B000I\n"
    return f"B{value:03d}{state}\n".encode("ascii")


def put_latest(commands, command):
    try:
        commands.get_nowait()
    except queue.Empty:
        pass
    commands.put_nowait(command)


class DisplayPublisher:
    """Keep only the latest display command; repeat it every 0.5 seconds."""

    def __init__(self, commands):
        self.commands = commands
        self.previous = None
        self.last_send = float("-inf")

    def publish(self, command, now):
        if command == self.previous and now - self.last_send < 0.5:
            return
        put_latest(self.commands, command)
        self.previous = command
        self.last_send = now


@dataclass(frozen=True)
class NpuRequest:
    request_id: int
    generation: int
    packet: bytes
    queued_at: float


class NpuSession:
    """Owned only by the serial worker; no GUI timing enters model windows.

    Windows are nonoverlapping: 1000 new samples for each request. A result stays
    visible until the next request, lost contact, a gap, or a sequence change.
    Failed requests discard all accumulated data and require a fresh window.
    """

    def __init__(self, requests, first_id=None):
        self.requests = requests
        self.next_id = first_id
        self.generation = 0
        self.integrated = False
        self.last_seq = None
        self.last_rx = None
        self.last_npu = None
        self.contact = False
        self.window = []
        self.pending = None
        self.sent_at = None
        self.result = None
        self.reason = "Waiting for FPGA data"
        self.gap_reported = False

    def invalidate(self, reason):
        self.generation += 1
        self.window.clear()
        self.pending = None
        self.sent_at = None
        self.result = None
        self.reason = reason
        # Requests already queued cannot regain validity after a new session.
        while True:
            try:
                self.requests.get_nowait()
            except queue.Empty:
                break

    def accept_frame(self, frame, received_at):
        """Return a reset reason for the BPM/plot consumer when continuity breaks."""
        seq, red, ir, *_ = frame.sensor
        reset_reason = None
        if self.last_seq is not None and seq != ((self.last_seq + 1) & 0xFFFF):
            reset_reason = "UART sequence changed; collecting fresh data"
        if self.last_rx is not None and received_at - self.last_rx >= DATA_TIMEOUT:
            reset_reason = "UART data gap; collecting fresh data"
        if reset_reason:
            self.invalidate(reset_reason)
        self.last_seq, self.last_rx = seq, received_at
        self.gap_reported = False

        if frame.npu is None:
            if self.integrated:
                self.invalidate("FPGA integration extension disappeared")
            self.integrated = False
            self.last_npu = None
        else:
            self.integrated = True
            self.last_npu = frame.npu
            if self.next_id is None:
                # Avoid a held result left by a previous instance of this app.
                self.next_id = (frame.npu.request_id + 1) & 0xFFFF

        if red < 10000 or ir < 10000:
            if self.contact or self.pending or self.result or self.window:
                self.invalidate("Low optical signal")
            self.contact = False
            self.reason = "Low optical signal"
            return reset_reason
        self.contact = True
        if not self.integrated:
            return reset_reason

        result = frame.npu
        if self.reason in ("Waiting for FPGA data", "Low optical signal"):
            self.reason = ""
        if self.pending is not None:
            since = self.pending.queued_at if self.sent_at is None else self.sent_at
            if received_at - since >= RESULT_TIMEOUT:
                self.invalidate("CNN timeout; fresh window required")
        if self.pending is not None and self.sent_at is not None:
            # An old-ID sticky error may predate our 56 ms upload. A rejected
            # CRC also retains the old ID, so only matching-ID errors can be
            # attributed immediately; otherwise the result watchdog decides.
            if result.status & 8 and result.request_id == self.pending.request_id:
                self.invalidate("FPGA protocol error; fresh window required")
                return reset_reason
            if (result.request_id == self.pending.request_id
                    and result.status & 1 and result.idle
                    and self.pending.generation == self.generation):
                self.result = result
                self.pending = None
                self.sent_at = None
                self.reason = ""

        self.window.append(ir)
        if len(self.window) == RAW_WINDOW:
            # A pending request normally lasts far less than ten seconds. Never
            # overwrite it; the watchdog will discard this data if it stalls.
            if self.pending is not None:
                self.invalidate("CNN request stalled; fresh window required")
                return reset_reason
            raw = self.window
            self.window = []
            try:
                codes = preprocess_window(raw)
            except ValueError as error:
                self.invalidate(str(error))
                return reset_reason
            request_id = self.next_id & 0xFFFF
            if request_id == result.request_id:
                request_id = (request_id + 1) & 0xFFFF
            self.next_id = (request_id + 1) & 0xFFFF
            request = NpuRequest(
                request_id, self.generation, make_npu_packet(request_id, codes), received_at
            )
            self.pending = request
            self.result = None
            self.reason = "Waiting for FPGA"
            self.requests.put_nowait(request)
        return reset_reason

    def advance(self, now):
        """Enforce deadlines even when no valid UART frames arrive."""
        if (self.last_rx is not None and now - self.last_rx >= DATA_TIMEOUT
                and not self.gap_reported):
            self.invalidate("No valid UART data for 2 s")
            self.contact = False
            self.gap_reported = True
            return True
        if self.pending is not None:
            since = self.pending.queued_at if self.sent_at is None else self.sent_at
            if now - since >= RESULT_TIMEOUT:
                self.invalidate("CNN timeout; fresh window required")
        return False

    def is_current(self, request):
        return (self.pending == request and request.generation == self.generation
                and self.integrated and self.contact)

    def can_send(self, request):
        return (self.is_current(request) and self.sent_at is None
                and self.last_npu is not None and self.last_npu.idle)

    def mark_sent(self, request, now):
        if not self.is_current(request):
            raise RuntimeError("NPU request belongs to an expired contact session")
        self.sent_at = now

    def status_text(self):
        prefix = "Model class: -- | CNN FPGA: "
        if self.last_rx is None:
            return prefix + "waiting for UART data"
        if not self.integrated:
            return prefix + "not integrated (legacy M frame)"
        if not self.contact:
            return prefix + self.reason
        if self.pending is not None:
            return prefix + "classifying fresh 10 s window"
        if self.result is not None:
            r = self.result
            return (f"Model class: {CLASS_NAMES[r.model_class]} | CNN FPGA scores: "
                    f"Normal {r.normal_score}, AFIB/AFL {r.afib_score} (experimental)")
        progress = f"collecting {len(self.window) / FS:.1f}/10.0 s"
        return prefix + progress + (f"; {self.reason}" if self.reason else "")


class UartReader:
    """Keep partial ASCII lines and estimate acquisition time for small backlogs.

    At 100 Hz, extended frames carry 5600 bytes/s. A two-second serial backlog
    is discarded, since it is no longer live. GUI backlog cannot contaminate
    CNN timing: the serial worker owns all window and result state.
    """

    def __init__(self):
        self.buffer = bytearray()
        self.bytes_per_frame = 56

    def read(self, stream):
        available = stream.in_waiting
        if available >= self.bytes_per_frame * FS * DATA_TIMEOUT:
            stream.reset_input_buffer()
            self.buffer.clear()
            raise BufferError("UART backlog exceeds 2 s; collecting fresh data")
        self.buffer.extend(stream.read(min(max(available, 1), 4096)))
        now = time.monotonic()
        lines = []
        while b"\n" in self.buffer:
            line, _, remainder = self.buffer.partition(b"\n")
            self.buffer[:] = remainder
            frame = parse_monitor_frame(bytes(line) + b"\n")
            if frame is not None:
                lines.append(frame)
                self.bytes_per_frame = 56 if frame.npu is not None else 31
        if len(self.buffer) > 1024:
            self.buffer.clear()
        remaining_samples = (stream.in_waiting + len(self.buffer)) / self.bytes_per_frame
        return [
            (now - (len(lines) - 1 - i + remaining_samples) / FS, frame)
            for i, frame in enumerate(lines)
        ]


def write_complete(stream, payload):
    if stream.write(payload) != len(payload):
        raise IOError("Incomplete UART write")


def serial_worker(port, events, stop, commands, npu_commands, cnn_status, serial_factory=None):
    """The only UART owner; latest-value BPM and reliable NPU queues are separate."""
    session = NpuSession(npu_commands)
    reader = UartReader()
    waiting_request = None
    try:
        if serial_factory is None:
            import serial
            serial_factory = serial.Serial
        with serial_factory(port, 115200, timeout=0.05, write_timeout=0.2) as stream:
            try:
                while not stop.is_set():
                    try:
                        incoming = reader.read(stream)
                    except BufferError as error:
                        session.invalidate(str(error))
                        session.contact = False
                        session.last_seq = None
                        events.put((time.monotonic(), ("RESET", str(error))))
                        incoming = []
                    for received_at, frame in incoming:
                        reset = session.accept_frame(frame, received_at)
                        if reset:
                            events.put((received_at, ("RESET", reset)))
                        events.put((received_at, frame))
                    now = time.monotonic()
                    if session.advance(now):
                        events.put((now, ("RESET", session.reason)))
                    try:
                        command = commands.get_nowait()
                    except queue.Empty:
                        command = None
                    if command is not None:
                        # A GUI stall must not keep its old BPM alive on hardware.
                        if (session.last_rx is None or now - session.last_rx >= DATA_TIMEOUT
                                or not session.contact):
                            command = b"B000I\n"
                        write_complete(stream, command)
                    if waiting_request is not None and not session.is_current(waiting_request):
                        waiting_request = None
                    if waiting_request is None:
                        try:
                            waiting_request = npu_commands.get_nowait()
                        except queue.Empty:
                            pass
                    if waiting_request is not None and session.can_send(waiting_request):
                        write_complete(stream, waiting_request.packet)
                        session.mark_sent(waiting_request, time.monotonic())
                        waiting_request = None
                    put_latest(cnn_status, session.status_text())
            finally:
                # Clear the original seven-segment BPM display on every exit.
                try:
                    write_complete(stream, b"B000I\n")
                except Exception:
                    pass
    except Exception as error:
        session.invalidate("Serial error")
        put_latest(cnn_status, "Model class: -- | CNN FPGA: serial error")
        events.put((time.monotonic(), ("ERROR", str(error))))


def serial_mode(port):
    events = queue.Queue()
    stop = threading.Event()
    commands = queue.Queue(maxsize=1)
    npu_commands = queue.Queue()  # Reliable queue, never replaced by BPM traffic.
    cnn_status = queue.Queue(maxsize=1)
    display_publisher = DisplayPublisher(commands)
    bpm_detector = PeakBpmModel()
    started_at = time.monotonic()
    last_rx = None
    serial_error = None
    timed_out = False
    dash = Dashboard(f"LIVE FPGA UART: {port} at 115200 baud")
    cnn_label = dash.fig.text(
        0.05, 0.87, "Model class: -- | CNN FPGA: waiting for UART data", fontsize=10
    )

    def reset_bpm():
        nonlocal bpm_detector
        bpm_detector = PeakBpmModel()
        dash.bpm = 0
        dash.valid = False
        dash.held = False
        dash.last_good_bpm = None
        dash.last_good_sample = None

    thread = threading.Thread(
        target=serial_worker,
        args=(port, events, stop, commands, npu_commands, cnn_status),
        daemon=True,
    )
    thread.start()

    def update(_):
        nonlocal last_rx, serial_error, timed_out
        now = time.monotonic()
        for _ in range(1000):
            try:
                received_at, frame = events.get_nowait()
            except queue.Empty:
                break
            if isinstance(frame, tuple):
                if frame[0] == "ERROR":
                    serial_error = frame[1]
                    break
                if frame[0] == "RESET":
                    reset_bpm()
                    dash.points.clear()
                    dash.count = 0
                    timed_out = True
                    continue
            # Do not replay old GUI events as fresh measurements after a stall.
            if now - received_at >= DATA_TIMEOUT:
                if not timed_out:
                    reset_bpm()
                timed_out = True
                continue
            if timed_out or (last_rx is not None and received_at - last_rx >= DATA_TIMEOUT):
                reset_bpm()
                dash.points.clear()
                dash.count = 0
                timed_out = False
            last_rx = received_at
            seq, red, ir, filtered, fpga_bpm, fpga_valid = frame.sensor
            # Original weak-contact behavior and BPM estimator are preserved.
            if red < 10000 or ir < 10000:
                if bpm_detector.count > 0:
                    reset_bpm()
                bpm, valid = 0, False
            else:
                bpm, valid = bpm_detector.push(filtered)
            dash.add(red, ir, filtered, bpm, valid)
        reference_time = started_at if last_rx is None else last_rx
        no_data = time.monotonic() - reference_time >= DATA_TIMEOUT
        if serial_error is not None or no_data:
            if not timed_out:
                reset_bpm()
            timed_out = True
        artists = dash.refresh_plot()
        try:
            cnn_label.set_text(cnn_status.get_nowait())
        except queue.Empty:
            pass
        if serial_error is not None:
            dash.bpm_label.set_text("BPM: --")
            dash.subtitle.set_text("Serial error: " + serial_error)
            dash.status.set_text("Check USB/COM port, then restart this program")
            cnn_label.set_text("Model class: -- | CNN FPGA: serial error")
        elif no_data:
            dash.bpm_label.set_text("BPM: --")
            dash.status.set_text("No valid UART data for 2 s; check FPGA/USB")
            cnn_label.set_text("Model class: -- | CNN FPGA: no live UART data")
        elif last_rx is None:
            dash.bpm_label.set_text("BPM: --")
            dash.status.set_text("Waiting for FPGA data")
        elif bpm_detector.count == 0:
            dash.bpm_label.set_text("BPM: --")
            dash.status.set_text("Low optical signal; place finger gently on sensor")
        elif bpm_detector.count < 7 * FS:
            dash.status.set_text(f"Acquiring rhythm: {bpm_detector.count / FS:.1f}/7.0 s of data")
        elif dash.held:
            dash.status.set_text("Signal unreliable; showing previous BPM briefly")
        elif not dash.valid:
            dash.status.set_text("Signal unreliable; keep finger gently in place")
        display_publisher.publish(
            make_display_packet(
                dash.bpm, dash.valid, dash.held, dash.last_good_bpm,
                blocked=(serial_error is not None or no_data or last_rx is None
                         or bpm_detector.count < 7 * FS),
            ), time.monotonic(),
        )
        return artists + [cnn_label]

    animation = FuncAnimation(dash.fig, update, interval=50, cache_frame_data=False)
    try:
        plt.show()
    finally:
        stop.set()
        thread.join(timeout=1.0)


def load_reference_vectors(data_dir=None):
    data_dir = Path(data_dir) if data_dir else Path(__file__).resolve().parents[1] / "rtl" / "data"
    sample_codes = [int(x, 16) for x in (data_dir / "samples.mem").read_text().split()]
    score_codes = [int(x, 16) for x in (data_dir / "scores.mem").read_text().split()]
    if len(sample_codes) != 10 * MODEL_WINDOW or any(not 0 <= x <= 255 for x in sample_codes):
        raise ValueError("samples.mem must contain ten 640-byte reference vectors")
    if len(score_codes) != 20:
        raise ValueError("scores.mem must contain twenty 21-bit score codes")
    samples = np.asarray(sample_codes, dtype=np.uint8).view(np.int8).reshape(10, MODEL_WINDOW)
    scores = [(signed21(score_codes[2 * i]), signed21(score_codes[2 * i + 1])) for i in range(10)]
    return samples, scores


def check_npu(port, serial_factory=None, data_dir=None):
    """Hardware-only exact reference check: all observed scores come from M frames."""
    samples, scores = load_reference_vectors(data_dir)
    if serial_factory is None:
        import serial
        serial_factory = serial.Serial
    reader = UartReader()
    last_seq = None
    last_result = None

    def await_result(stream, request_id=None, timeout=RESULT_TIMEOUT):
        nonlocal last_seq, last_result
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            found = None
            for received_at, frame in reader.read(stream):
                if last_seq is not None and frame.sensor[0] != ((last_seq + 1) & 0xFFFF):
                    raise RuntimeError("UART sequence discontinuity during hardware check")
                last_seq = frame.sensor[0]
                result = frame.npu
                if result is None:
                    raise RuntimeError("FPGA not integrated: legacy M frame; no NPU payload sent")
                last_result = result
                if request_id is None and result.idle:
                    found = result
                elif request_id is not None:
                    if result.status & 8 and result.request_id == request_id:
                        raise RuntimeError("FPGA rejected NPU frame (protocol error)")
                    if result.request_id == request_id and result.status & 1 and result.idle:
                        found = result
            if found is not None:
                return found
        raise TimeoutError("No matching FPGA NPU result within timeout")

    with serial_factory(port, 115200, timeout=0.05, write_timeout=0.2) as stream:
        try:
            write_complete(stream, b"B000I\n")
            initial = await_result(stream, timeout=5.0)
            request_id = (initial.request_id + 1) & 0xFFFF
            for index, (sample, expected) in enumerate(zip(samples, scores), 1):
                write_complete(stream, make_npu_packet(request_id, sample))
                observed = await_result(stream, request_id)
                expected_class = int(expected[1] > expected[0])
                actual = (observed.normal_score, observed.afib_score)
                if actual != expected or observed.model_class != expected_class:
                    raise RuntimeError(
                        f"Vector {index}: FPGA scores/class {actual}/{observed.model_class}; "
                        f"expected {expected}/{expected_class}"
                    )
                print(f"PASS {index}/10: exact 21-bit scores {actual}; class {CLASS_NAMES[expected_class]}")
                request_id = (request_id + 1) & 0xFFFF
            print("PASS: all 10 hardware reference vectors match. Live-sensor accuracy is not established.")
        finally:
            try:
                write_complete(stream, b"B000I\n")
            except Exception:
                pass
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description="Live PPG BPM display and FPGA CNN model class")
    parser.add_argument("--port", required=True, help="FPGA UART port, e.g. COM4")
    parser.add_argument("--check-npu", action="store_true", help="Check 10 reference vectors on the FPGA, then exit")
    args = parser.parse_args(argv)
    try:
        return check_npu(args.port) if args.check_npu else serial_mode(args.port)
    except (OSError, ValueError, RuntimeError, ImportError) as error:
        print("Error:", error)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
