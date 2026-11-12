"""Live RED/IR viewer for max30102_stream_top.v (100 Hz, UART 115200 8N1).
Run on the Windows PC physically connected to the FPGA:
    python -m pip install pyserial
    python ppg_viewer.py
Only pyserial is external; the GUI uses Python's tkinter.
"""
import argparse
import csv
import queue
import re
import threading
import time
from collections import deque
from datetime import datetime
from pathlib import Path

SAMPLE_RATE = 100.0
FRAME = re.compile(rb"P,([0-9A-Fa-f]{4}),([0-9A-Fa-f]{5}),([0-9A-Fa-f]{5})")


def parse_frame(line):
    match = FRAME.fullmatch(line.rstrip(b"\r\n"))
    if not match:
        return None
    seq, red, ir = (int(field, 16) for field in match.groups())
    return (seq, red, ir) if red <= 262143 and ir <= 262143 else None


class Decoder:
    def __init__(self):
        self.buffer = bytearray()
        self.invalid = 0

    def feed(self, chunk):
        self.buffer.extend(chunk)
        records = []
        while b"\n" in self.buffer:
            line, _, remaining = self.buffer.partition(b"\n")
            self.buffer = bytearray(remaining)
            record = parse_frame(line)
            if record is None:
                self.invalid += 1
            else:
                records.append(record)
        if len(self.buffer) > 512:
            self.invalid += 1
            self.buffer.clear()
        return records


class Timeline:
    def __init__(self):
        self.last = None
        self.index = 0
        self.segment = 0

    def add(self, seq):
        if self.last is None:
            delta, missing, restart = 0, 0, False
        else:
            delta = (seq - self.last) & 0xFFFF
            if delta == 0:
                return None
            # A backward reset or a long gap begins a new chart segment.
            restart = delta > 1000
            missing = -1 if restart else delta - 1
        if restart:
            self.segment += 1
            self.index = 0
        else:
            self.index += delta
        self.last = seq
        return self.index / SAMPLE_RATE, missing, restart


def serial_worker(port, events, stop):
    import serial
    decoder = Decoder()
    try:
        with serial.Serial(port, 115200, timeout=0.1,
                           xonxoff=False, rtscts=False, dsrdtr=False) as connection:
            connection.reset_input_buffer()
            events.put(("opened", None))
            while not stop.is_set():
                for record in decoder.feed(connection.read(256)):
                    events.put(("sample", (time.monotonic(), record)))
                events.put(("invalid", decoder.invalid))
    except Exception as exc:
        events.put(("error", str(exc)))
    finally:
        events.put(("closed", None))


class Viewer:
    def __init__(self, root, requested_port=None):
        import tkinter as tk
        from tkinter import ttk
        self.root = root
        self.tk = tk
        self.events = queue.Queue()
        self.stop = threading.Event()
        self.thread = None
        self.active = False
        self.log = None
        self.problem = ""
        self.reset_data()
        root.title("MAX30102 - Live RED / IR")
        root.geometry("1080x740")
        root.minsize(760, 580)
        controls = ttk.Frame(root, padding=10)
        controls.pack(fill="x")
        ttk.Label(controls, text="Windows serial port:").pack(side="left")
        self.port = tk.StringVar(value=requested_port or "")
        self.ports = ttk.Combobox(controls, textvariable=self.port, width=22)
        self.ports.pack(side="left", padx=8)
        ttk.Button(controls, text="Refresh", command=self.refresh).pack(side="left")
        self.button = ttk.Button(controls, text="Connect", command=self.toggle)
        self.button.pack(side="left", padx=8)
        ttk.Label(controls, text="115200 baud | 100 samples/s").pack(side="right")
        self.status = tk.StringVar(value="Select the FPGA USB serial port, then Connect.")
        ttk.Label(root, textvariable=self.status, padding=(12, 4)).pack(anchor="w")
        self.stats = tk.StringVar(value="Waiting for real sensor data.")
        ttk.Label(root, textvariable=self.stats, padding=(12, 4)).pack(anchor="w")
        self.canvas = tk.Canvas(root, background="#111827", highlightthickness=0)
        self.canvas.pack(fill="both", expand=True, padx=10, pady=8)
        self.file_text = tk.StringVar(value="CSV recording starts when you connect.")
        ttk.Label(root, textvariable=self.file_text, padding=(12, 4)).pack(anchor="w")
        ttk.Label(root, text="Lightly cover the sensor with your fingertip. Keep still for 20-30 seconds.\n"
                  "Raw signals are auto-scaled. Motion can also create peaks; no heart rate or SpO2 is calculated.",
                  padding=(12, 6)).pack(anchor="w")
        self.refresh()
        root.protocol("WM_DELETE_WINDOW", self.close)
        root.after(50, self.update)

    def reset_data(self):
        self.data = deque(maxlen=1000)
        self.timeline = Timeline()
        self.received = self.missing = self.invalid = 0
        self.latest = None
        self.last_sample = None
        self.started = time.monotonic()
        self.last_flush = self.started

    def refresh(self):
        from serial.tools import list_ports
        devices = sorted(port.device for port in list_ports.comports())
        self.ports["values"] = devices
        if not self.port.get() and len(devices) == 1:
            self.port.set(devices[0])
        if not devices and not self.active:
            self.status.set("No serial port found. Check Windows Device Manager and the USB cable.")

    def toggle(self):
        from tkinter import messagebox
        if self.active:
            self.stop.set()
            self.button.configure(state="disabled", text="Disconnecting...")
            return
        port = self.port.get().strip()
        if not port:
            messagebox.showinfo("Select port", "Select the FPGA COM port first.")
            return
        self.reset_data()
        self.problem = ""
        folder = Path.cwd() / "ppg_recordings"
        try:
            folder.mkdir(exist_ok=True)
            path = folder / ("ppg_" + datetime.now().strftime("%Y%m%d_%H%M%S_%f") + ".csv")
            self.log = path.open("x", newline="", encoding="utf-8")
        except OSError as exc:
            messagebox.showerror("Cannot save recording", str(exc))
            return
        self.writer = csv.writer(self.log)
        self.writer.writerow(["host_elapsed_s", "segment", "sample_time_s", "sequence",
                              "red", "ir", "missing_before"])
        self.file_text.set("CSV: " + str(path.resolve()))
        self.events = queue.Queue()
        self.stop = threading.Event()
        self.active = True
        self.button.configure(text="Disconnect", state="normal")
        self.ports.configure(state="disabled")
        self.status.set("Opening " + port + "...")
        self.thread = threading.Thread(target=serial_worker,
                                       args=(port, self.events, self.stop), daemon=True)
        self.thread.start()

    def handle_sample(self, payload):
        arrival, (seq, red, ir) = payload
        result = self.timeline.add(seq)
        if result is None:
            return
        sample_time, missing, restart = result
        if restart:
            self.data.clear()
        self.missing += max(missing, 0)
        self.received += 1
        self.latest = (red, ir)
        self.last_sample = arrival
        self.data.append((sample_time, red, ir, missing))
        self.writer.writerow([f"{arrival-self.started:.6f}", self.timeline.segment,
                              f"{sample_time:.2f}", seq, red, ir, missing])

    def update(self):
        try:
            for _ in range(1000):
                kind, payload = self.events.get_nowait()
                if kind == "sample" and self.log:
                    self.handle_sample(payload)
                elif kind == "invalid":
                    self.invalid = payload
                elif kind == "opened":
                    self.status.set("Connected. Waiting for the streaming FPGA program...")
                elif kind == "error":
                    self.problem = payload
                elif kind == "closed":
                    self.active = False
                    if self.log:
                        self.log.close()
                        self.log = None
                    self.button.configure(text="Connect", state="normal")
                    self.ports.configure(state="normal")
                    self.status.set("Connection error: " + self.problem if self.problem else "Disconnected. CSV saved.")
        except queue.Empty:
            pass
        except OSError as exc:
            self.problem = "Recording failed: " + str(exc)
            self.stop.set()
        now = time.monotonic()
        if self.active:
            age = now - (self.last_sample if self.last_sample is not None else self.started)
            if age > 2:
                self.status.set("No new samples for >2 s. Check FPGA LED14, the streaming bitstream, and COM port.")
            elif self.last_sample is not None:
                saturated = max(self.latest) >= 258048
                self.status.set("Receiving data - signal near full scale (LED12)." if saturated
                                else "Receiving live RED and IR data.")
            if self.log and now-self.last_flush >= 1:
                try:
                    self.log.flush()
                except OSError as exc:
                    self.problem = "Recording failed: " + str(exc)
                    self.stop.set()
                self.last_flush = now
        if self.latest:
            self.stats.set(f"RED: {self.latest[0]}    IR: {self.latest[1]}    Samples: {self.received}    "
                           f"Sequence gaps: {self.missing}    Invalid lines: {self.invalid}")
        self.draw()
        self.root.after(50, self.update)

    def draw(self):
        canvas = self.canvas
        canvas.delete("all")
        width, height = canvas.winfo_width(), canvas.winfo_height()
        if width < 200 or height < 100:
            return
        if not self.data:
            canvas.create_text(width/2, height/2, text="Waiting for sensor samples...",
                               fill="#CBD5E1", font=("Arial", 16))
            return
        end = self.data[-1][0]
        begin = max(0.0, end-8.0)
        span = max(1.0, end-begin)
        visible = [row for row in self.data if row[0] >= begin]
        for channel, title, color in ((1, "RED - raw ADC counts", "#FB7185"),
                                      (2, "IR - raw ADC counts", "#38BDF8")):
            top = (channel-1)*height/2+34
            bottom = channel*height/2-34
            left, right = 85, width-20
            values = [row[channel] for row in visible]
            lo, hi = min(values), max(values)
            padding = max(10.0, (hi-lo)*0.12)
            lo, hi = lo-padding, hi+padding
            canvas.create_text(left, top-18, text=title, anchor="w", fill=color,
                               font=("Arial", 12, "bold"))
            for j in range(3):
                y = top+(bottom-top)*j/2
                value = hi-(hi-lo)*j/2
                canvas.create_line(left, y, right, y, fill="#334155")
                canvas.create_text(left-8, y, text=f"{value:.0f}", anchor="e", fill="#CBD5E1")
            coordinates = []
            for row in visible:
                if row[3] != 0:
                    if len(coordinates) >= 4:
                        canvas.create_line(*coordinates, fill=color, width=2)
                    coordinates = []
                coordinates.extend((left+(row[0]-begin)/span*(right-left),
                                    bottom-(row[channel]-lo)/(hi-lo)*(bottom-top)))
            if len(coordinates) >= 4:
                canvas.create_line(*coordinates, fill=color, width=2)
            canvas.create_text(left, bottom+17, text=f"{begin:.1f} s", anchor="w", fill="#CBD5E1")
            canvas.create_text(right, bottom+17, text=f"{end:.1f} s", anchor="e", fill="#CBD5E1")

    def close(self):
        self.stop.set()
        if self.log:
            self.log.close()
            self.log = None
        self.root.destroy()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", help="Optional COM port, for example COM5")
    args = parser.parse_args()
    try:
        import serial
        import serial.tools.list_ports
    except ImportError:
        raise SystemExit("Install pyserial using: python -m pip install pyserial")
    if not hasattr(serial, "Serial"):
        raise SystemExit("This is not pyserial. Check that your file is not named serial.py.")
    try:
        import tkinter as tk
    except ImportError:
        raise SystemExit("Tkinter is missing. Use the Windows Python installation with Tcl/Tk enabled.")
    root = tk.Tk()
    Viewer(root, args.port)
    root.mainloop()


if __name__ == "__main__":
    main()
