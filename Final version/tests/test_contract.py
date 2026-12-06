"""Cross-language fixture and unchanged user-code checks."""
import pathlib
import sys
import unittest
import numpy as np

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "host"))
import ppg_live_minimal as live


class CrossLanguageContract(unittest.TestCase):
    def test_python_packet_matches_rtl_golden_fixture(self):
        samples, _ = live.load_reference_vectors()
        expected = bytes(int(v, 16) for v in (ROOT / "tests/data/host_packet.mem").read_text().split())
        self.assertEqual(live.make_npu_packet(0x1234, samples[0]), expected)

    def test_large_optical_dc_does_not_change_model_input(self):
        t = np.arange(1000) / 100.0
        pulse = 10 * np.sin(2 * np.pi * 1.2 * t)
        np.testing.assert_array_equal(live.preprocess_window(pulse),
                                      live.preprocess_window(pulse + 100000))


if __name__ == "__main__":
    unittest.main()
