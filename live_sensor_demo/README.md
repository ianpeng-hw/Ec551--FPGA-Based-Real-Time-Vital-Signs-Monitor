# Live Sensor Demo

Live MAX30102 acquisition, FPGA filtering, UART streaming, and Python visualization on the Nexys A7-100T.

The FPGA acquires RED/IR samples and filters the IR signal. Python displays the waveforms and estimates BPM. CNN/NPU inference is not integrated into this demo.

## Files

| File | Purpose |
| --- | --- |
| `max30102_filtered_top.v` | FPGA top module |
| `max30102_stream_top.v` | MAX30102 acquisition and I2C logic |
| `ppg_butterworth_bp.v` | Pipelined fixed-point Butterworth filter |
| `ppg_monitor_uart.v` | UART output |
| `nexys_a7_base.xdc` | Board pin and clock constraints |
| `uart_tx.xdc` | UART TX constraint |
| `ppg_live_minimal.py` | Live dashboard launcher with signal and timeout protection |
| `ppg_monitor_dashboard.py` | Dashboard, frame parser, and BPM estimator |
| `virtual_ppg_sensor.py` | Required support module imported by the dashboard |

Keep the three Python files together.

## Hardware and Settings

- FPGA board: Nexys A7-100T
- FPGA part: `xc7a100tcsg324-1`
- Sensor: MAX30102
- FPGA clock: 100 MHz
- Sampling rate: 100 Hz
- IR bandpass: 0.5–4 Hz
- UART: 115200 baud
- Tested with Vivado 2024.1 on Windows

Sensor connections for this design:
- SCL: JA1
- SDA: JA2
- Power: 3.3 V and GND

## Build and Program the FPGA

1. Create an RTL project in Vivado for `xc7a100tcsg324-1`.
2. Add the four `.v` files from this folder as design sources.
3. Add both `.xdc` files as constraints.
4. Set `max30102_filtered_top` as the top module.
5. Run synthesis, implementation, and Generate Bitstream.
6. Open Hardware Manager and program the connected board.

The files in this folder are the source files. The Vivado project and generated bitstream are not included.

## Run the Dashboard

Open a terminal in this `live_sensor_demo` folder.

Install Python dependencies:

```powershell
py -m pip install numpy pandas matplotlib scipy pyserial
```

With the FPGA programmed and connected, start:

```powershell
py ppg_live_minimal.py --port COM4
```

Replace `COM4` with the board's actual COM port.

Only one program should use that COM port at a time.

The dashboard displays raw RED, raw IR, filtered IR, and estimated BPM.

## Signal Protection

- If either raw RED or raw IR is below 10000 ADC counts, BPM is cleared and a low-signal message is displayed.
- After startup or a reset of the estimator, at least 7 seconds of fresh samples are needed before a BPM estimate can be accepted.
- If no valid UART frame arrives for 2 seconds, BPM is cleared.
- A serial error is displayed explicitly; check the connection and restart the program.
- During temporary signal-quality failures, a previous BPM may be held briefly and marked as held. Low optical signal or a data timeout clears the held estimate.

The optical threshold is specific to the current sensor setup and may need adjustment for other configurations.

## Changes in This Version

### FPGA filter timing

The filter computation is split into registered stages:

`IDLE -> LOAD_TERMS -> MULTIPLY -> MAC -> COMMIT`

This separates operand selection, multiplication, and accumulation while preserving the fixed-point filter arithmetic.

The tested implementation achieved:
- Setup WNS: +2.460 ns
- Setup TNS: 0 ns
- Hold WHS: +0.055 ns
- Hold THS: 0 ns

### Python dashboard

- Added the live launcher with low-optical-signal and UART-timeout protection.
- Reset the BPM estimation history after signal loss.
- Adjusted the filtered-signal amplitude rejection limit from 2500 to 6000 ADC counts for the tested setup.

The amplitude check uses the difference between the 95th and 5th percentiles of the estimation window. Other signal-quality checks remain enabled.

## Verification and Limits

Hardware testing demonstrated live waveforms and BPM estimates, BPM clearing after finger removal, and recovery after finger replacement.

UART timeout behavior was checked with simulated input interruptions.

BPM is experimental and has not been validated against a reference heart-rate instrument. Motion or poor contact can still cause rejected or inaccurate estimates.
