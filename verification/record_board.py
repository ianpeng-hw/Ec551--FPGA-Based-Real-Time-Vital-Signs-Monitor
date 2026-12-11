"""Record what the FPGA board sends, so it can be checked afterwards with verify_board.py.

Works with both board designs in this repository:

* Final version (max30102_filtered_top with the NPU), 56-byte frames:
      M,ssss,rrrrr,iiiii,ffffff,bb,v,N,jjjj,s,c,nnnnnn,aaaaaa
* history/03_live_sensor_demo (the 12/1 live demo), 31-byte frames:
      M,ssss,rrrrr,iiiii,ffffff,bb,v

Only the first seven fields are recorded: sequence, raw RED, raw IR, FPGA-filtered IR, BPM field,
BPM-valid field. Any fields after them (the NPU results in the final design) are ignored.

Usage (Windows):
    py record_board.py --port COM4 --seconds 60

1. Start this script first. It waits for a frame with sequence 0000.
2. Press BTNC (the centre button) on the board. That resets the sensor, the filter and the
   sequence counter, so the recording starts from the same state the Python check starts from.
3. Put a finger on the sensor and keep still. The CSV is written to board_<time>.csv.

Close the live dashboard first: only one program can open the COM port. This script only listens;
it sends nothing to the board, so the seven-segment display shows --- while it runs.
"""
import argparse
import csv
import re
import time

# The first seven fields of every sensor frame; anything after them is accepted and ignored.
FRAME = re.compile(
    rb"M,([0-9A-Fa-f]{4}),([0-9A-Fa-f]{5}),([0-9A-Fa-f]{5}),([0-9A-Fa-f]{6}),([0-9A-Fa-f]{2}),([01])(?:,[^\r\n]*)?"
)


def parse(line):
    m = FRAME.fullmatch(line.strip())
    if m is None:
        return None
    seq, red, ir, filt, bpm, valid = (int(g, 16) for g in m.groups())
    if filt & 0x800000:
        filt -= 0x1000000
    return seq, red, ir, filt, bpm, valid


def main():
    ap = argparse.ArgumentParser(description="Record FPGA UART frames for verification")
    ap.add_argument("--port", required=True, help="board COM port, e.g. COM4")
    ap.add_argument("--seconds", type=float, default=60, help="how long to record after the reset")
    ap.add_argument("--out", help="output CSV (default board_<time>.csv)")
    args = ap.parse_args()
    out = args.out or time.strftime("board_%Y%m%d_%H%M%S.csv")

    import serial
    with serial.Serial(args.port, 115200, timeout=0.5) as port:
        print("Waiting for the board... press BTNC (centre button) now.")
        frame, bad, t_wait = None, 0, time.monotonic()
        while True:                                   # skip frames until the counter restarts at 0
            line = port.readline()
            frame = parse(line) if line else None
            if frame is not None and frame[0] == 0:
                break
            if line and frame is None:
                bad += 1
            if time.monotonic() - t_wait > 60:
                raise SystemExit("No frame with sequence 0000 within 60 s: is the board programmed, "
                                 "the port right, and did you press BTNC?")

        t0, n = time.monotonic(), 0
        with open(out, "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["host_time_s", "sequence", "red", "ir", "fpga_filtered_ir", "fpga_bpm", "fpga_bpm_valid"])
            print(f"Reset seen. Recording {args.seconds:.0f} s to {out} ...")
            while frame is not None or time.monotonic() - t0 < args.seconds:
                if frame is not None:
                    w.writerow([f"{time.monotonic() - t0:.4f}", *frame])
                    n += 1
                    if n % 500 == 0:
                        print(f"  {n} frames, {bad} malformed lines")
                if time.monotonic() - t0 >= args.seconds:
                    break
                line = port.readline()
                frame = parse(line) if line else None
                if line and frame is None:
                    bad += 1
    print(f"Saved {n} frames to {out} ({bad} malformed lines). Next: py verify_board.py {out}")


if __name__ == "__main__":
    main()
