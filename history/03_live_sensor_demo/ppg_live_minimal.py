"""Live FPGA dashboard with data timeout and low-signal protection.

Keep this file beside:
    ppg_monitor_dashboard.py
    virtual_ppg_sensor.py

Run:
    py ppg_live_minimal.py --port COM4
"""

import argparse
import queue
import threading
import time

import matplotlib.pyplot as plt
from matplotlib.animation import FuncAnimation

from ppg_monitor_dashboard import (
    Dashboard,
    PeakBpmModel,
    FS,
    parse_monitor_frame,
)


def serial_mode(port):
    events = queue.Queue()
    stop = threading.Event()

    bpm_detector = PeakBpmModel()

    data_timeout = 2.0
    started_at = time.monotonic()

    last_rx = None
    serial_error = None
    timed_out = False

    dash = Dashboard(
        f"LIVE FPGA UART: {port} at 115200 baud"
    )

    def reader():
        try:
            import serial

            with serial.Serial(
                port,
                115200,
                timeout=0.2,
            ) as stream:
                while not stop.is_set():
                    frame = parse_monitor_frame(
                        stream.readline()
                    )

                    if frame is not None:
                        events.put(
                            (time.monotonic(), frame)
                        )

        except Exception as error:
            events.put(
                (
                    time.monotonic(),
                    ("ERROR", str(error)),
                )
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
        target=reader,
        daemon=True,
    )
    thread.start()

    def update(_):
        nonlocal last_rx, serial_error, timed_out

        for _ in range(1000):
            try:
                received_at, frame = events.get_nowait()

            except queue.Empty:
                break

            if frame[0] == "ERROR":
                serial_error = frame[1]
                break

            # Start a fresh estimation window after a data gap.
            if timed_out or (
                last_rx is not None
                and received_at - last_rx >= data_timeout
            ):
                reset_bpm()

                dash.points.clear()
                dash.count = 0

                timed_out = False

            last_rx = received_at

            (
                seq,
                red,
                ir,
                filtered,
                fpga_bpm,
                fpga_valid,
            ) = frame

            # Threshold selected for this particular sensor setup:
            # no-finger readings were below 1500,
            # while finger-contact readings exceeded 100000.
            if red < 10000 or ir < 10000:
                if bpm_detector.count > 0:
                    reset_bpm()

                bpm, valid = 0, False

            else:
                bpm, valid = bpm_detector.push(filtered)

            dash.add(
                red,
                ir,
                filtered,
                bpm,
                valid,
            )

        reference_time = (
            started_at if last_rx is None else last_rx
        )

        no_data = (
            time.monotonic() - reference_time
            >= data_timeout
        )

        if serial_error is not None or no_data:
            if not timed_out:
                reset_bpm()

            timed_out = True

        artists = dash.refresh_plot()

        if serial_error is not None:
            dash.bpm_label.set_text("BPM: --")

            dash.subtitle.set_text(
                "Serial error: " + serial_error
            )

            dash.status.set_text(
                "Check USB/COM port, then restart this program"
            )

        elif no_data:
            dash.bpm_label.set_text("BPM: --")

            dash.status.set_text(
                "No valid UART data for 2 s; check FPGA/USB"
            )

        elif last_rx is None:
            dash.bpm_label.set_text("BPM: --")

            dash.status.set_text(
                "Waiting for FPGA data"
            )

        elif bpm_detector.count == 0:
            dash.bpm_label.set_text("BPM: --")

            dash.status.set_text(
                "Low optical signal; place finger gently on sensor"
            )

        elif bpm_detector.count < 7 * FS:
            dash.status.set_text(
                "Acquiring rhythm: "
                f"{bpm_detector.count / FS:.1f}/7.0 s of data"
            )

        elif dash.held:
            dash.status.set_text(
                "Signal unreliable; showing previous BPM briefly"
            )

        elif not dash.valid:
            dash.status.set_text(
                "Signal unreliable; keep finger gently in place"
            )

        return artists

    animation = FuncAnimation(
        dash.fig,
        update,
        interval=50,
        cache_frame_data=False,
    )

    try:
        plt.show()

    finally:
        stop.set()
        thread.join(timeout=0.5)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(
        description="Live PPG with data timeout"
    )

    parser.add_argument(
        "--port",
        required=True,
        help="FPGA UART port, e.g. COM4",
    )

    args = parser.parse_args()

    serial_mode(args.port)