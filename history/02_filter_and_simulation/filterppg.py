"""EC551: Filter any of four MAX30102 raw PPG recordings with Butterworth band-pass filters.

Put filter_ppg.py beside the PPG_Sampling folder from your team's GitHub repo:

    my_project/
        filter_ppg.py
        PPG_Sampling/
            ppg_20261119_Ianleftthumb.csv
            ppg_20261119_Ianrightthumb.csv
            ppg_20261119_sirenaleftthumb.csv
            ppg_20261119_sirenarightthumb.csv

Install: py -m pip install numpy pandas scipy matplotlib
Run:     py filter_ppg.py

Output files go into a NEW filtered_output/ folder. Raw CSVs are never modified.
"""
from pathlib import Path

import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from scipy.signal import butter, sosfilt

# MAX30102 sampling frequency used in the team's recordings.
FS = 100
DATA_DIR = Path(__file__).resolve().parent / "PPG_Sampling"
OUTPUT_DIR = Path(__file__).resolve().parent / "filtered_output"

# Four possible source recordings.
FILES = {
    "1": "ppg_20261119_Ianleftthumb.csv",
    "2": "ppg_20261119_Ianrightthumb.csv",
    "3": "ppg_20261119_sirenaleftthumb.csv",
    "4": "ppg_20261119_sirenarightthumb.csv",
}

# Four Butterworth filters to compare. Each is order 4 (four biquad stages).
FILTERS = {
    "0p5_4Hz": (0.5, 4.0),
    "0p5_5Hz": (0.5, 5.0),
    "0p7_4Hz": (0.7, 4.0),
    "0p7_5Hz": (0.7, 5.0),
}


def filter_recording(filename):
    input_path = DATA_DIR / filename
    if not input_path.is_file():
        raise FileNotFoundError(
            f"Can't find {input_path}\n"
            "Put this script beside the PPG_Sampling folder from GitHub."
        )

    data = pd.read_csv(input_path)
    needed = {"sample_time_s", "red", "ir", "missing_before"}
    if not needed.issubset(data.columns):
        raise ValueError(f"Missing CSV columns: {sorted(needed - set(data.columns))}")
    if data.empty:
        raise ValueError(f"The recording {filename} is empty")
    if data["missing_before"].sum() != 0:
        raise ValueError("This recording has missing samples; split it at gaps before filtering.")

    # Don't modify the original raw readings. Save filtered results as extra columns.
    for name, (low, high) in FILTERS.items():
        sos = butter(4, [low, high], btype="bandpass", fs=FS, output="sos")
        for channel in ("ir", "red"):
            raw = data[channel].to_numpy(dtype=np.float64)
            # Subtract initial DC level for numerical convenience; the band-pass
            # filter also removes DC, but this reduces the startup transient.
            centered = raw - raw[0]
            data[f"{channel}_bp_{name}"] = sosfilt(sos, centered)

    OUTPUT_DIR.mkdir(exist_ok=True)
    output_csv = OUTPUT_DIR / f"filtered_{filename}"
    data.to_csv(output_csv, index=False)

    # Plot a stable 20-second portion (50-70 seconds), when available.
    t = data["sample_time_s"].to_numpy(dtype=float)
    mask = (t >= 50) & (t < 70)
    if not np.any(mask):
        mask = (t >= t[0]) & (t < t[0] + 20)

    fig, axes = plt.subplots(3, 1, figsize=(12, 9), sharex=True)
    axes[0].plot(t[mask], data.loc[mask, "ir"], linewidth=1)
    axes[0].set_title("Raw infrared PPG (unfiltered)")
    axes[0].set_ylabel("ADC counts")

    for name, (low, high) in FILTERS.items():
        axes[1].plot(t[mask], data.loc[mask, f"ir_bp_{name}"],
                     linewidth=1, label=f"{low}-{high} Hz")
    axes[1].set_title("Filtered infrared PPG: four Butterworth bands")
    axes[1].set_ylabel("Filtered ADC counts")
    axes[1].legend()

    axes[2].plot(t[mask], data.loc[mask, "ir_bp_0p5_4Hz"], label="IR", linewidth=1)
    axes[2].plot(t[mask], data.loc[mask, "red_bp_0p5_4Hz"], label="Red", linewidth=1)
    axes[2].set_title("0.5-4 Hz filter: IR vs. red")
    axes[2].set_ylabel("Filtered ADC counts")
    axes[2].set_xlabel("Time (seconds)")
    axes[2].legend()

    for ax in axes:
        ax.grid(alpha=0.25)
    fig.suptitle(f"MAX30102 recording: {filename} ({FS} Hz)")
    fig.tight_layout()
    output_plot = OUTPUT_DIR / f"plot_{Path(filename).stem}.png"
    fig.savefig(output_plot, dpi=150)
    plt.close(fig)

    print(f"Processed {len(data):,} samples from {filename}")
    print(f"  CSV:  {output_csv}")
    print(f"  Plot: {output_plot}\n")


def main():
    print("Choose a raw PPG recording to filter:")
    for number, filename in FILES.items():
        print(f"  {number}. {filename}")
    print("  5. All four recordings")
    choice = input("Enter 1, 2, 3, 4, or 5: ").strip()
    if choice == "5":
        for filename in FILES.values():
            filter_recording(filename)
    elif choice in FILES:
        filter_recording(FILES[choice])
    else:
        print("Invalid choice. Run the program again and select 1-5.")

if __name__ == "__main__":
    main()