> **Archived.** This was the repository's top-level README before the final version. It describes the board-free simulation demo in this folder. The final system is in [`Final version/`](../../Final%20version/); see the [top-level README](../../README.md).

# EC551 — FPGA-Based Real-Time Vital Signs Monitor

A PPG (photoplethysmography) monitoring project using the **MAX30102**, **Nexys A7-100T**, Verilog, and Python. The hardware design acquires RED/IR samples, filters IR with a fixed-point Butterworth band-pass filter, and sends data over UART. Python estimates heart rate (BPM) and displays the signals.

**Two operating modes:**
- **Without the FPGA:** `ppg_auto_demo.py` selects a recorded CSV, launches a Vivado/XSim Verilog simulation, reads the simulated UART packets, and replays them on the dashboard at 100 samples/s.
- **With the FPGA:** the MAX30102 supplies live samples to the Nexys A7; the FPGA filters IR and transmits real UART packets to the Python dashboard. This hardware path still needs an end-to-end test on the board.
-------------------------------------------------------------------------------------------------------------------------------------------------------------

## Final Project Demo Video

**Video:** [Watch / Download Final Demo](https://drive.google.com/file/d/13VeENdSgLrkgK0B0kyNtjaLj9AFEW5ME/view?usp=sharing)

**YouTube Title:**
FPGA-Based Real-Time PPG Vital Signs Monitor | EC551 Final Project

**Group Members:**
[Ian Peng, Aoke Huang, Sirena Sun, Riasat Audhy, Benine Tayeb]

**Project Description:**

We developed a real-time photoplethysmography (PPG)
monitoring system using the MAX30102 sensor and a
Nexys A7 FPGA.

Our Verilog design acquires sensor data through I2C,
applies a Butterworth bandpass filter, and transmits
measurements over UART to a Python dashboard for
heart-rate estimation and visualization.

We also implemented a CNN-based heart-rhythm
classification prototype using an FPGA neural
processing unit (NPU).
------------------------------------------------------------------------------------------------------------------------------------------------------------------

## Minimal project structure

```text
EC551-Clean/
├── README.md
├── ppg_auto_demo.py              # One-command board-free demo
├── ppg_monitor_dashboard.py      # BPM estimation, UART parsing, graphs
├── virtual_ppg_sensor.py        # Fixed-point Python filter and recording helpers
├── PPG_Sampling/
│   ├── ppg_20261119_Ianleftthumb.csv
│   ├── ppg_20261119_Ianrightthumb.csv
│   ├── ppg_20261119_sirenaleftthumb.csv
│   └── ppg_20261119_sirenarightthumb.csv
├── rtl/
│   ├── max30102_stream_top.v
│   ├── max30102_filtered_top.v
│   ├── ppg_butterworth_bp.v
│   └── ppg_monitor_uart.v
├── sim/
│   └── tb_ppg_filter_uart.v
└── constraints/
    ├── nexys_a7_base.xdc
    └── uart_tx.xdc
```

Use the **latest working copies** of the newly developed files from your existing Vivado project and VS Code folder. A fresh GitHub clone may contain only the original sensor RTL, constraints, and recordings; the newer top/filter/UART/testbench and Python scripts must be copied over before the clean project will work.

## Files and responsibilities

### Verilog design sources (`rtl/`)

| File | Purpose | Required? |
| --- | --- | --- |
| `max30102_stream_top.v` | Existing MAX30102 I²C sensor controller; defines `max30102_stream_sensor` and related modules. | **Yes** |
| `max30102_filtered_top.v` | **FPGA design top.** Wires sensor RED/IR and `sample_valid` to the Butterworth filter; latches raw samples and connects the filtered output to UART and LED indicators. | **Yes** |
| `ppg_butterworth_bp.v` | Synthesizable, fixed-point **0.5–4 Hz Butterworth band-pass** filter for 100 Hz IR samples; emits signed 24-bit `filtered_sample` with `filtered_valid`. | **Yes** |
| `ppg_monitor_uart.v` | Verilog UART transmitter; sends sequence, raw RED/IR, filtered IR, and placeholder BPM fields in an ASCII packet at **115200 baud** on hardware. | **Yes** |

The current FPGA top uses **`max30102_filtered_top`**. Make sure it instantiates `ppg_monitor_uart` rather than the older `max30102_csv_uart`, and that UART input `.sample_valid` is connected to **`filtered_valid`** from the filter.

### Verilog simulation source (`sim/`)

| File | Purpose | Required? |
| --- | --- | --- |
| `tb_ppg_filter_uart.v` | **Simulation top.** Reads a chosen RED/IR recording from generated `.mem` files, feeds the Verilog filter, exercises UART, decodes transmitted bytes, and writes `uart_monitor_frames.txt`. | **Yes for board-free demo**, not for the FPGA bitstream |

The testbench uses an **accelerated UART baud rate** so full recordings simulate quickly; the physical top uses **115200 baud**. The testbench does **not** emulate the actual MAX30102 I²C electrical interface.

### Constraints (`constraints/`)

| File | Purpose | Required? |
| --- | --- | --- |
| `nexys_a7_base.xdc` | Nexys A7 clock (100 MHz), reset, MAX30102 SCL/SDA, and 16 LED pin constraints. | **Yes for bitstream** |
| `uart_tx.xdc` | Maps `uart_tx` to the Nexys A7 onboard USB-UART connection. | **Yes for bitstream** |

These constraints target the **Nexys A7-100T**, part **`xc7a100tcsg324-1`**. Confirm the board variant and physical wiring before programming. Keep only the pin constraints needed for this top to avoid conflicting assignments.

### Python 

| File | Purpose | Required? |
| --- | --- | --- |
| `ppg_auto_demo.py` | **Main board-free launcher:** choose a recording, generate `.mem` files, start Vivado in batch mode, consume decoded UART packets, calculate BPM, and update the dashboard. | **Yes for automated simulation** |
| `ppg_monitor_dashboard.py` | Parses UART packet data, estimates BPM using the current **Python autocorrelation approach**, applies signal-valid/hold behavior, and plots raw RED, raw IR, filtered IR, and BPM. Also supports a serial COM port for future live hardware. | **Yes** |
| `virtual_ppg_sensor.py` | Contains `FixedPointButterworth`, `FS`, and helpers for loading/selecting recordings; imported by the Python dashboard's recorded-playback mode. Can also run a standalone Python-only virtual sensor. | **Yes for current dashboard playback** |

**Important:** During the automated Vivado demo, the **0.5–4 Hz filter is Verilog**, not the Python filter. **BPM is still calculated in Python**; the UART's BPM and BPM-valid fields are placeholders (`00,0`) in the current RTL top. The dashboard may use an *additional* Python filter internally for autocorrelation-based BPM estimation.

### Original PPG recordings (`PPG_Sampling/`)

| File | Recorded source | Samples | Duration at 100 Hz |
| --- | --- | ---: | ---: |
| `ppg_20261119_Ianleftthumb.csv` | Ian, left thumb | 11,094 | 110.94 s |
| `ppg_20261119_Ianrightthumb.csv` | Ian, right thumb | 10,486 | 104.86 s |
| `ppg_20261119_sirenaleftthumb.csv` | Sirena, left thumb | 11,293 | 112.93 s |
| `ppg_20261119_sirenarightthumb.csv` | Sirena, right thumb | 12,337 | 123.37 s |

The launcher reads `red` and `ir` columns directly; it ignores backup copies such as filenames containing `copy`. Keep the original CSVs unchanged.

## Setup in a fresh Vivado project

1. Install Vivado (tested in **2026.1**) and select the **Nexys A7-100T / `xc7a100tcsg324-1`** target part.
2. Create a new Vivado RTL project. Add **all four `rtl/*.v` files as Design Sources**. Right-click **`max30102_filtered_top` → Set as Top** for the FPGA design.
3. Add **`sim/tb_ppg_filter_uart.v` as a Simulation Source**. Set **`tb_ppg_filter_uart` as the Simulation Top**. Design Top and Simulation Top are different on purpose.
4. Add both **`constraints/*.xdc` files as Constraints**.
5. Run synthesis, implementation, and bitstream generation. Fix any pin-constraint or timing errors rather than suppressing them.
6. Keep the Verilog source and constraints under version control; generated Vivado project folders, waveform databases, bitstreams, and logs need not be committed unless your team specifically wants them.

## Python dependencies

Install Python 3 and the required packages:

```powershell
py -m pip install numpy pandas matplotlib scipy pyserial
```

## Update paths after moving to a new Vivado project

In **`ppg_auto_demo.py`**, change the paths to the new project and your Vivado installation:

```python
VIVADO = Path(r"C:\AMDDesignTools\2026.1\Vivado\bin\vivado.bat")
PROJECT = Path(r"C:\path\to\NEW_PROJECT\NEW_PROJECT.xpr")
INPUT_DIR = PROJECT.parent / "ppg_demo_input"
UART_FILE = (
    PROJECT.parent / f"{PROJECT.stem}.sim"
    / "sim_1" / "behav" / "xsim" / "uart_monitor_frames.txt"
)
```

The existing **`tb_ppg_filter_uart.v`** also contains absolute paths to `ppg_demo_input/selected_red.mem`, `selected_ir.mem`, and `selected_count.txt`. **Update all three** to the new Vivado project location before running the simulation. Alternatively, modify the testbench and launcher together to use a shared project-relative path.

Avoid running two simulations against the same Vivado project at the same time: XSim may lock `simulate.log`. Close Vivado/XSim before running the automatic launcher if necessary.

## Run the board-free integrated demo

From the directory containing `ppg_auto_demo.py`:

```powershell
py ppg_auto_demo.py
```

1. Select recording **1–4**.
2. Python creates `ppg_demo_input/selected_red.mem`, `selected_ir.mem`, and `selected_count.txt`.
3. The launcher opens the Vivado `.xpr` in **batch mode** and runs the Verilog testbench.
4. The testbench writes decoded simulated UART packets to `uart_monitor_frames.txt`.
5. Python reads those packets, estimates BPM, and displays the four live-looking plots at **100 samples/s**.
6. Check `vivado_auto_demo.log` for `PASS: ALL UART FRAMES RECEIVED` and matching sent/received counts.

**Note:** This is a Verilog **simulation** with paced Python playback. The real FPGA is not involved, and the recorded RED/IR data are not reacquired from a sensor.

### UART packet format

```text
M,ssss,rrrrr,iiiii,ffffff,bb,v
```

- `ssss`: 16-bit sequence number (4 hex characters)
- `rrrrr`: raw RED, 18-bit measurement (5 hex characters)
- `iiiii`: raw IR, 18-bit measurement (5 hex characters)
- `ffffff`: signed 24-bit filtered IR, two's-complement hex (6 characters)
- `bb`: BPM field (currently `00` placeholder from FPGA top)
- `v`: BPM-valid flag (currently `0` placeholder)

For example, `FFFFFF` in the filtered field means **−1**, not an error. A packet is **31 bytes including newline**.

## Run with the physical Nexys A7 (after hardware verification)

1. Connect the MAX30102 to the appropriate I²C pins and power according to the module's voltage requirements and the `.xdc` mapping.
2. Generate a bitstream with **`max30102_filtered_top`** as the FPGA Design Top, then program the Nexys A7.
3. Identify the USB-UART COM port in Windows Device Manager.
4. Run the Python dashboard, for example:

   ```powershell
   py ppg_monitor_dashboard.py --port COM5
   ```

5. Confirm the dashboard's **serial mode uses `PeakBpmModel.push(filtered_ir)`** instead of displaying the UART's placeholder BPM value. Compare the received waveform against known-good recordings and check error/overrun LEDs.

**Hardware status:** The filter/UART path has passed the recorded-data simulation, and a bitstream was generated; end-to-end live MAX30102-to-dashboard operation has **not** yet been verified on the physical board.

## Generated files — do not confuse with source files

These are created by scripts or tools and do **not** have to be stored as hand-maintained project sources:

```text
ppg_demo_input/selected_red.mem
ppg_demo_input/selected_ir.mem
ppg_demo_input/selected_count.txt
run_ppg_automatic.tcl
vivado_auto_demo.log
<vivado_project>.sim/sim_1/behav/xsim/uart_monitor_frames.txt
```

## Older / optional files not needed for the minimal demo

| File or folder | Why it is optional |
| --- | --- |
| `filterppg.py` | Older Python filtering/reference export script. Useful for regression checks, not the automated demo. |
| `prepare_ppg_input.py` | Its recording-to-memory conversion is now integrated into `ppg_auto_demo.py`. |
| `ppg_uart_playback.py` | Manual replay of an existing UART output file; replaced by automatic launch. |
| `ppg_viewer.py` | Earlier raw-sensor serial viewer. |
| `ppg_bpm.v` | Experimental standalone Verilog BPM module, **not connected** in the current FPGA top. |
| `tb_ppg_butterworth_bp.v` / `samples_ir.mem` | Original standalone 3,000-sample filter verification test. |
| `max30102_id_top.v` / `max30102_raw_top.v` | Earlier hardware bring-up and sensor-ID tests. |
| `filtered_output/` / `replay_output/` | Older generated Python analysis and playback artifacts. |
| CNN notebook and handoff files | Separate experimental work; CNN inference is **not** part of the current running FPGA pipeline. |

Archive these rather than deleting them if they may be useful for your report or later development.

## Current system responsibilities

| Function | Board-free demo | Planned hardware demo |
| --- | --- | --- |
| Sensor data source | Recorded CSVs selected by Python | Live MAX30102 over I²C |
| Fixed-point 0.5–4 Hz Butterworth | **Verilog in XSim** | **Verilog on FPGA** |
| UART transmitter | Verilog simulated in XSim | Verilog UART pins/USB-UART |
| BPM estimation and signal-quality gating | **Python** | **Python** |
| Live visualization | **Python (Matplotlib)** | **Python (Matplotlib)** |

**Disclaimer:** BPM is an experimental signal-processing estimate, not a clinically validated measurement.
