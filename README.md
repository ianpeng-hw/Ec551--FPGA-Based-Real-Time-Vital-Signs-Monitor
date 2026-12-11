# FPGA-Based Real-Time PPG Vital Signs Monitor

![Verilog](https://img.shields.io/badge/HDL-Verilog-blue?style=flat-square)
![FPGA](https://img.shields.io/badge/FPGA-Nexys%20A7--100T-orange?style=flat-square)
![Python](https://img.shields.io/badge/host-Python%203-blue?style=flat-square)
![Course](https://img.shields.io/badge/course-EC551%20Fall%202026-lightgrey?style=flat-square)
[![standard-readme compliant](https://img.shields.io/badge/readme%20style-standard-brightgreen.svg?style=flat-square)](https://github.com/RichardLitt/standard-readme)

A real-time photoplethysmography (PPG) monitor on a Nexys A7-100T FPGA: live sensor acquisition over I²C, a fixed-point band-pass filter, and an INT8 CNN accelerator for heart-rhythm classification.

This is the final project for EC551, Advanced Digital Design with Verilog and
FPGAs (Boston University, Fall 2026, Prof. Douglas Densmore). A MAX30102 optical
sensor measures the blood-volume pulse at a fingertip, and the FPGA:

- reads red and infrared samples from the sensor over I²C at 100 samples/s, with a self-checking start-up sequence;
- removes the large DC level and breathing drift with a fixed-point 0.5–4 Hz Butterworth band-pass filter;
- streams raw and filtered samples to the PC over USB-UART in sequence-numbered frames;
- classifies 10-second windows as Normal or AFIB/AFL with an INT8 CNN accelerator (NPU);
- shows the heart rate, computed on the PC, on its seven-segment display.

The PC shows the waveforms, heart rate and CNN result on a live dashboard.

- **Demo video:** [Watch / download](https://drive.google.com/file/d/13VeENdSgLrkgK0B0kyNtjaLj9AFEW5ME/view?usp=sharing)
- **Final presentation:** [FPGA-Based Real-Time PPG Vital Signs Monitor_EC551_Final Project.pptx](FPGA-Based%20Real-Time%20PPG%20Vital%20Signs%20Monitor_EC551_Final%20Project.pptx)

## Table of Contents

- [Security](#security)
- [Background](#background)
- [Install](#install)
- [FPGA Deployment](#fpga-deployment)
- [Usage](#usage)
  - [Live dashboard](#live-dashboard)
  - [Hardware reference check](#hardware-reference-check)
  - [Check the filter on the board](#check-the-filter-on-the-board)
- [Demo Results](#demo-results)
- [Repository Structure](#repository-structure)
- [Known Limitations](#known-limitations)
- [API](#api)
- [Maintainers](#maintainers)
- [Thanks](#thanks)
- [Contributing](#contributing)
- [License](#license)

## Security

The host software runs on your own computer and talks to the board only through
the USB-UART cable (one COM port); it never uses the network. The dashboard does
not write files. The tools in `verification/` write a CSV and a PNG into the
folder they are run from. The heart rate and rhythm class are not medical
measurements (see [Known Limitations](#known-limitations)).

## Background

Our goal was to build a complete real-time signal chain in hardware, from light
reflected by a fingertip to a heart rate and a rhythm classification, with every
block between the sensor and the USB cable written in Verilog by the team (no
soft processor, no vendor IP).

```mermaid
flowchart LR
    S["MAX30102 sensor<br/>red + IR light"]

    subgraph FPGA["Nexys A7-100T · our Verilog @ 100 MHz"]
        SEN["Sensor interface<br/>I²C master + control FSM<br/>max30102_stream_sensor"]
        FIL["Band-pass filter<br/>Butterworth 0.5–4 Hz, fixed-point<br/>ppg_butterworth_bp"]
        TX["UART transmitter<br/>ppg_monitor_uart"]
        RX["UART receiver + BPM display<br/>bpm_uart_display"]
        LD["NPU loader<br/>npu_uart_loader"]
        NPU["CNN accelerator<br/>npu + mac"]
        SEG["Seven-segment<br/>BPM"]
    end

    PC["PC · Python host<br/>heart rate, CNN input, dashboard"]

    S <-->|"I²C"| SEN
    SEN -->|"IR, 18-bit, 100 / s"| FIL
    SEN -->|"raw RED + IR"| TX
    FIL -->|"filtered IR, 24-bit"| TX
    TX -->|"56-byte frame, 100 / s"| PC
    PC -->|"BPM commands,<br/>648-byte CNN window"| RX
    RX --> SEG
    RX --> LD --> NPU
    NPU -->|"scores + class"| TX
```

### Key design decisions

- **Self-checking sensor start-up.** The I²C master is written from scratch:
  open-drain outputs, about 80 kHz, clock-stretch timeout and stuck-bus recovery.
  The controller checks the chip ID (`0x15`), soft-resets the sensor and writes
  eleven configuration registers, reading each one back. A failed check, a FIFO
  overflow or one second without data stops the pipeline and lights LD14 instead
  of sending bad data.
- **Polling at 1 ms; 100 samples/s at 18 bits.** The sensor FIFO is polled every
  millisecond, ten times faster than the sample rate, instead of using the
  interrupt pin. 100 samples/s covers heart rates up to 240 BPM, and 18-bit
  resolution is needed because the pulse is less than 1 % of the raw signal.
- **Fixed-point biquad cascade.** The 0.5–4 Hz Butterworth filter is four
  second-order sections in series rather than one high-order filter, which would
  be too sensitive to coefficient rounding with poles this close to the unit
  circle. Coefficients are signed Q28, data is Q16 in 40-bit registers, and the
  76-bit accumulator cannot overflow.
- **One multiplier, pipelined.** A new sample arrives only every 10 ms, so one
  multiplier is reused for all 20 multiply-adds of a sample (65 cycles,
  0.65 µs). The single-cycle multiply-accumulate was the critical timing path,
  so its operands and product are registered.
- **Raw and filtered data in the same frame.** Every UART frame carries the
  sample's sequence number, raw RED and IR, and the filtered IR. The PC can detect
  lost frames and recompute the filter to check the FPGA bit for bit.
- **Shared-MAC INT8 NPU.** One signed 8-bit multiply-accumulate unit runs both
  dilated convolution layers and the linear layer. For timing closure in the
  integrated design, memory reads and the global-average-pooling division were
  split across clock cycles (712,340 cycles, about 7.1 ms per inference).
- **Checked PC-to-FPGA link.** CNN input windows are sent as 648-byte binary
  frames with a length and CRC16 check, kept apart from the ASCII BPM commands.
  An invalid or truncated frame never starts inference.
- **Heart rate on the PC, shown on the board.** The PC estimates BPM by
  autocorrelation and sends it back to the FPGA for the seven-segment display,
  which shows `---` when the finger is removed.

## Install

Requirements:

- Digilent Nexys A7-100T (`xc7a100tcsg324-1`) and a MAX30102 sensor module (3.3 V, I²C).
- AMD Vivado 2024.1 with Artix-7 support. The build scripts are Windows batch files.
- Python 3 with the packages in `Final version/host/requirements.txt`
  (numpy, scipy, matplotlib, pandas, pyserial).

```bash
git clone https://github.com/ianpeng-hw/Ec551--FPGA-Based-Real-Time-Vital-Signs-Monitor.git
```

Copy `Final version` to a short local path without spaces, for example
`C:\FPGA\EC551_Final`, before running the Vivado scripts. Then install the host
packages:

```bat
cd C:\FPGA\EC551_Final\host
py -m pip install -r requirements.txt
```

Wire the sensor to Pmod header JA with the board powered off:

| Sensor | Pmod JA | FPGA pin |
|---|---|---|
| VIN (3.3 V) | pin 6 (VCC) | — |
| GND | pin 5 (GND) | — |
| SCL | JA1 | C17 |
| SDA | JA2 | D18 |

## FPGA Deployment

Full instructions are in
[`Final version/docs/build_notes.md`](Final%20version/docs/build_notes.md).

### 1. Simulate

Run `tools\run_simulation.bat`. It runs all six self-checking testbenches and
must end with `ALL ... SELF-CHECKING TESTBENCHES PASSED`.

### 2. Build

Run `tools\build_bitstream.bat`. It creates the Vivado project, runs synthesis and
implementation, checks timing and DRC, and must end with `BUILD PASSED`. The
bitstream is
`vivado\ppg_integrated\ppg_integrated.runs\impl_1\max30102_filtered_top.bit`.

### 3. Program

Program the board with Vivado Hardware Manager. The scripts never program the
board themselves. The FPGA loses its design at power-off, so program it again
after every power cycle.

### 4. Board mapping

| Board | Function |
|---|---|
| BTNC (N17) | Reset: restarts the sensor, filter, UART sequence and NPU |
| JA1 / JA2 (C17 / D18) | I²C SCL / SDA to the sensor |
| USB-UART (D4 TX, C4 RX) | Frames to the PC, BPM and CNN data from the PC |
| LD15 | Sensor configured, no overrun |
| LD14 | Error: I²C failure, wrong chip ID, no data for 1 s, or overrun |
| LD13 | Sign of the filtered IR; blinks with the heartbeat when a finger is on the sensor |
| LD12 | Filter activity: toggles every 64 samples |
| LD6–LD11 / LD0–LD5 | IR / red light-level bars (2,048 to 65,536 counts) |
| Seven-segment display | Heart rate from the PC; `---` without a finger |

## Usage

### Live dashboard

```bat
cd C:\FPGA\EC551_Final\host
py ppg_live_minimal.py --port COM4
```

Replace `COM4` with the board's port (Windows Device Manager → Ports). Place a
fingertip gently on the sensor and keep still. The dashboard plots raw RED, raw
IR and the FPGA-filtered IR, shows the heart rate after about 7 seconds of good
signal and the CNN result after each 10-second window, and clears both when the
finger is removed.

### Hardware reference check

```bat
py ppg_live_minimal.py --port COM4 --check-npu
```

Sends the ten reference windows to the board and checks that the NPU returns
exactly the expected scores and class for each. Let it finish before starting
the live dashboard.

### Check the filter on the board

[`verification/`](verification/) records the board's frames and checks the FPGA
filter against the Python model sample by sample:

```bat
cd verification
py record_board.py --port COM4 --seconds 60
py verify_board.py board_<time>.csv
```

Press BTNC when `record_board.py` asks, so that the recording starts from a reset.

## Demo Results

Demo video: [Watch / download](https://drive.google.com/file/d/13VeENdSgLrkgK0B0kyNtjaLj9AFEW5ME/view?usp=sharing)

| Check | Result | Evidence |
|---|---|---|
| Filter: Verilog vs. Python fixed-point model | 10,486 / 10,486 samples identical (recorded IR, simulation) | [`verification/`](verification/) |
| Integrated testbenches | 6 / 6 pass in Vivado 2024.1 XSim | [`docs/verification.md`](Final%20version/docs/verification.md) |
| NPU reference windows on the board | 10 / 10 exact scores and class | [`docs/verification.md`](Final%20version/docs/verification.md) |
| Timing at 100 MHz | WNS +1.385 ns, no failing setup or hold paths | [`docs/reports/`](Final%20version/docs/reports/) |
| Resources (XC7A100T) | 2,636 LUTs (4.2 %), 2,034 flip-flops (1.6 %), 4 DSPs, 0.5 BRAM | [`docs/reports/utilization.rpt`](Final%20version/docs/reports/utilization.rpt) |
| Heart rate vs. commercial wearables | Usually up to 7 BPM lower than WHOOP and Apple Watch readings (informal comparison, not a clinical study) | Team measurements |
| Live board | Raw and filtered waveforms and BPM on the dashboard; seven-segment display follows the BPM; finger removal clears the display to `---` and the readings recover when the finger is replaced | [`docs/verification.md`](Final%20version/docs/verification.md) |

## Repository Structure

```
Ec551--FPGA-Based-Real-Time-Vital-Signs-Monitor/
├── README.md
├── FPGA-Based Real-Time PPG Vital Signs Monitor_EC551_Final Project.pptx
├── Final version/                # the final integrated system
│   ├── rtl/                      # Verilog, constraints, NPU weights (data/)
│   │   ├── max30102_filtered_top.v   # top level, NPU loader, BPM display
│   │   ├── max30102_stream_top.v     # I²C master and sensor controller
│   │   ├── ppg_butterworth_bp.v      # fixed-point band-pass filter
│   │   ├── ppg_monitor_uart.v        # UART frame transmitter
│   │   ├── npu.v, mac.v              # INT8 CNN accelerator
│   │   └── nexys_a7_base.xdc, uart_tx.xdc
│   ├── tests/                    # six self-checking testbenches, Python host tests
│   ├── tools/                    # simulation, project and bitstream scripts
│   ├── host/                     # Python dashboard (ppg_live_minimal.py)
│   └── docs/                     # build notes, UART protocol, verification record, Vivado reports
├── npu/                          # NPU on its own: RTL, testbench, prepare_model.py
├── cnn_training/                 # CNN training notebook and model handoff
├── verification/                 # record the board's output and check it against the Python model
└── history/                      # earlier development stages (see history/README.md)
    ├── 01_hardware_bringup/      # MAX30102 bring-up, first Verilog filter and UART
    ├── 02_filter_and_simulation/ # filter design, recordings, board-free simulation demo
    └── 03_live_sensor_demo/      # live demo used in the Dec 1 presentation
```

`npu/npu.v` is the accelerator as first written; `Final version/rtl/npu.v` is the
same design after the timing revision for integration.

## Known Limitations

- Heart rate is estimated on the PC (autocorrelation) and sent back to the board
  for display. The BPM field in the FPGA's UART frame is a placeholder.
- The CNN reached 72.4 % test accuracy on VitalDB (72.3 % with INT8 weights). No
  participants with AFIB/AFL were available, so its accuracy on our sensor data
  was not measured. On our healthy volunteers it often reported AFIB/AFL, most
  likely because our recordings differ from the clinical training data. Treat the
  classification as experimental.
- The heart rate needs a still finger with gentle contact; motion and pressure
  changes disturb the signal.
- LD13 shows only the sign of the filtered signal, so it also flickers on noise
  when no finger is on the sensor.
- The build scripts are written for Windows and Vivado 2024.1.
- This is a course project, not a medical device.

## API

The board and the PC communicate over USB-UART at 115200 baud, 8N1. The full
specification is in [`Final version/docs/protocol.md`](Final%20version/docs/protocol.md).

FPGA to PC, one 56-byte ASCII frame per sample (100 per second), hexadecimal fields:

```text
M,ssss,rrrrr,iiiii,ffffff,bb,v,N,jjjj,s,c,nnnnnn,aaaaaa
```

| Field | Meaning |
|---|---|
| `ssss` | 16-bit sequence number |
| `rrrrr`, `iiiii` | Raw RED and IR, 18-bit |
| `ffffff` | Filtered IR, signed 24-bit |
| `bb`, `v` | BPM field and valid flag (placeholders) |
| `N` | Integration version marker |
| `jjjj` | Current NPU request ID |
| `s` | NPU status: bit 0 result valid, bit 1 busy, bit 2 loading, bit 3 protocol error |
| `c` | Class: 0 Normal, 1 AFIB/AFL |
| `nnnnnn`, `aaaaaa` | Normal and AFIB/AFL scores, signed 21-bit |

PC to FPGA:

| Message | Meaning |
|---|---|
| `BdddV\n`, `BdddH\n`, `B000I\n` | Heart rate for the seven-segment display: valid, held, or invalid (shows `---`) |
| 648-byte binary frame | CNN input: `A5 5A`, request ID, sample count 640, 640 signed INT8 samples, CRC16 |

## Maintainers

- Ian Peng ([@ianpeng-hw](https://github.com/ianpeng-hw)): I²C master
  (open-drain, clock-stretch timeout, bus recovery), board-vs-model verification
  tools that check the FPGA filter sample by sample
- Sirena Sun ([@Sirena1022](https://github.com/Sirena1022)): MAX30102 control FSM
  (chip-ID check, register configuration with read-back, FIFO polling), MAX30102
  bring-up tests on the Nexys A7, PPG recordings, live sensor pipeline (filter pipelined
  for timing, UART frames, live dashboard), final integration (NPU on the FPGA,
  seven-segment BPM display, host software, testbenches and build scripts)
- Aoke Huang ([@ahc9701-wq](https://github.com/ahc9701-wq)): Butterworth filter
  design and fixed-point Python model, first Verilog filter and UART, board-free
  simulation demo
- Riasat Audhy ([@RiasatA8](https://github.com/RiasatA8)): INT8 CNN accelerator
  (NPU) and its testbench
- Benine Tayeb ([@otayebBU](https://github.com/otayebBU)): CNN training on
  VitalDB, INT8 weight quantization and FPGA handoff

## Thanks

Thanks to Prof. Douglas Densmore for the course and guidance.

## Contributing

This is a course project, so we are not accepting outside contributions. Within
the team we each own separate folders, pull before starting work, and push to
`main`.

## License

Coursework for EC551 at Boston University, Fall 2026. No open-source license is
granted; all rights reserved by the authors.
