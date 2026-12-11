"""Check a board recording made with record_board.py.

    py verify_board.py board_20261210_153000.csv

1. Frames: is the sequence 0, 1, 2, ... with no gaps (no samples lost on the way to the PC)?
2. Filter: run the recorded raw IR through FixedPointButterworth (the Python model in
   Final version/host/virtual_ppg_sensor.py, which matches ppg_butterworth_bp.v bit for bit) and
   compare with the filtered IR the FPGA sent. Every sample should be identical.
3. Heart rate: run the same BPM estimator as the dashboard on the FPGA-filtered signal.
A picture of the comparison is saved next to the CSV.

This script only reads files: it does not change anything in Final version/.
"""
import argparse
import sys
from pathlib import Path

import numpy as np
import pandas as pd

HERE = Path(__file__).resolve().parent
# The Python model is imported from the final host code. The filter RTL (ppg_butterworth_bp.v) is
# identical in Final version/ and in the 12/1 live demo, so either copy of the model gives the same
# numbers; the live-demo copy is only used if the final one is missing.
for candidate in (HERE.parent / "Final version" / "host",
                  HERE.parent / "history" / "03_live_sensor_demo"):
    if (candidate / "virtual_ppg_sensor.py").is_file():
        sys.path.insert(0, str(candidate))
        break
else:
    raise SystemExit("Cannot find virtual_ppg_sensor.py in 'Final version/host' or "
                     "'history/03_live_sensor_demo'. Run this script from the repository's verification folder.")

from virtual_ppg_sensor import FS, FixedPointButterworth   # noqa: E402
from ppg_monitor_dashboard import PeakBpmModel             # noqa: E402


def main():
    ap = argparse.ArgumentParser(description="Verify FPGA output against the Python model")
    ap.add_argument("csv", help="CSV written by record_board.py")
    ap.add_argument("--no-plot", action="store_true")
    args = ap.parse_args()
    path = Path(args.csv)
    df = pd.read_csv(path)
    n = len(df)
    if n == 0:
        raise SystemExit("The CSV has no frames.")
    seq = df["sequence"].to_numpy(int)
    ok = True

    # ---------------- 1. frames ----------------
    print(f"{path.name}: {n} frames, {n / FS:.1f} s at {FS} Hz")
    if seq[0] != 0:
        print(f"  ! first sequence is {seq[0]:04X}, not 0000: record from a reset (BTNC) to check the filter")
        ok = False
    steps = (np.diff(seq) % 65536)
    gaps = np.flatnonzero(steps != 1)
    if len(gaps):
        lost = int((steps[gaps] - 1).sum())
        print(f"  ! {len(gaps)} gaps, about {lost} frames lost; first gap after frame {gaps[0]}")
        ok = False
    else:
        print("  frames: no gaps")
    usable = n if not len(gaps) else gaps[0] + 1        # the model needs every raw sample

    # ---------------- 2. filter ----------------
    ir = df["ir"].to_numpy(int)[:usable]
    fpga = df["fpga_filtered_ir"].to_numpy(int)[:usable]
    model = FixedPointButterworth()
    py = np.array([model.push(v) for v in ir])
    diff = fpga - py
    bad = np.flatnonzero(diff != 0)
    if seq[0] == 0 and len(bad) == 0:
        part = "all" if usable == n else f"the first {usable} (up to the first gap)"
        print(f"  filter: {part} samples identical to the Python model"
              + ("  -> FPGA filter verified" if usable == n else ""))
    elif len(bad):
        i = bad[0]
        print(f"  ! filter: {len(bad)} of {usable} samples differ; first at frame {i} "
              f"(FPGA {fpga[i]}, model {py[i]}); largest difference {np.abs(diff).max()}")
        ok = False

    # ---------------- 3. heart rate ----------------
    bpm_model, last = PeakBpmModel(), []
    red = df["red"].to_numpy(int)[:usable]
    for r, i, f in zip(red, ir, fpga):
        if r < 10000 or i < 10000:                    # same low-signal rule as ppg_live_minimal.py
            if bpm_model.count:
                bpm_model = PeakBpmModel()
            continue
        b, v = bpm_model.push(f)
        if v and bpm_model.count % FS == 0:
            last.append(b)
    if last:
        print(f"  heart rate: {len(last)} valid estimates, median {np.median(last):.0f} BPM, "
              f"range {min(last)}-{max(last)}")
    else:
        print("  heart rate: no valid estimate (finger not on the sensor, or signal too noisy)")

    if not args.no_plot:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        t = np.arange(usable) / FS
        fig, ax = plt.subplots(3, 1, figsize=(11, 7), sharex=True)
        ax[0].plot(t, ir, lw=0.8); ax[0].set_ylabel("raw IR")
        ax[1].plot(t, fpga, lw=1.4, label="FPGA"); ax[1].plot(t, py, "--", lw=1, label="Python model")
        ax[1].set_ylabel("filtered IR"); ax[1].legend(loc="upper right")
        ax[2].plot(t, diff, lw=1, color="tab:red"); ax[2].set_ylabel("FPGA - model"); ax[2].set_xlabel("seconds")
        fig.suptitle(f"{path.name}: " + ("PASS" if ok else "check the messages above"))
        fig.tight_layout()
        png = path.with_suffix(".png")
        fig.savefig(png, dpi=100)
        print(f"  picture: {png}")

    print("RESULT:", "PASS" if ok else "NOT VERIFIED (see the messages above)")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
