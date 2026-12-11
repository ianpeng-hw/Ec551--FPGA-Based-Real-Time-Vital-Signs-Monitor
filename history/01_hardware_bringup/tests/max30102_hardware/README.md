# MAX30102 hardware bring-up tests

Standalone hardware tests for the EC551 FPGA-Based Real-Time Vital Signs Monitor.
This folder contains the ID check, raw RED/IR acquisition, and USB-UART waveform
viewer developed during the 2026-11-12 test session. It is a test contribution;
it does not implement the team's final filtering, heart-rate, or SpO2 algorithms.

The files here are the source versions supplied during the bring-up session,
organized for version control. The Windows Vivado project and original CSV
recordings remain on the operator's computer. Generated build files are excluded.

For a plain-text copy of this guide, open [README.txt](README.txt). For observed
hardware results and their limits, see [results/TEST_RESULTS.md](results/TEST_RESULTS.md).

## Hardware and software

- Digilent Nexys A7-100T, part `xc7a100tcsg324-1`, 100 MHz clock.
- MIKROE Oximeter 5 Click (MIKROE-6366), MAX30102, VCC SEL set to 3V3.
- Four jumper wires and the board's existing PROG/UART Micro-USB connection.
- Vivado 2024.1; Python 3 with Tkinter; pyserial 3.5.

## Wiring

Turn board power off before changing jumper connections.

| Function | Nexys A7 connection | FPGA package pin | Click board connection |
| --- | --- | --- | --- |
| I2C clock | JA pin 1 | C17 | SCL |
| I2C data | JA pin 2 | D18 | SDA |
| Power | Pmod 3V3, pin 6 or 12 | Power rail | 3V3 |
| Ground | Pmod GND, pin 5 or 11 | Ground | GND |
| System clock | On-board 100 MHz oscillator | E3 | Internal |
| Test reset | BTNC, center directional button | N17 | Internal |
| FPGA UART TX | On-board USB-UART bridge | D4 | Internal; no jumper |

JA1 and JA2 are adjacent along the same row of six Pmod contacts. Identify pin 1
from the board marking. JA and JC power rails can supply this setup; signal wires
must match the JA1/JA2 constraints. The Click board's 5V pin is unused in this setup.
The same PROG/UART USB cable supports programming and serial output.

## Files and test stages

| Stage | Top-level source | Constraints | Result |
| --- | --- | --- | --- |
| ID | `rtl/max30102_id_top.v` | `constraints/nexys_a7_base.xdc` | Read register 0xFF at I2C address 0x57; expected ID 0x15 |
| Raw LED test | `rtl/max30102_raw_top.v` | `constraints/nexys_a7_base.xdc` | Initialize sensor and display RED/IR intensity on LEDs |
| USB streaming | `rtl/max30102_stream_top.v` | Base XDC plus `constraints/uart_tx.xdc` | Send paired samples to `host/ppg_viewer.py` |

Each top-level source contains its required submodules. For a new project, add
the source for the selected stage and set that module as top. Historical source
files may coexist, but only one top-level test is active at a time.

## Reproduce the USB streaming test

1. Create a Vivado RTL project for `xc7a100tcsg324-1`.
2. Add `rtl/max30102_stream_top.v` as a design source, and set
   `max30102_stream_top` as top.
3. Add `constraints/nexys_a7_base.xdc` and `constraints/uart_tx.xdc`.
   These two files provide the complete constraints for this test. If adapting
   an existing project, use either its equivalent constraints or these files;
   avoid applying duplicate clock and pin constraints.
4. Generate the bitstream, open Hardware Manager, and program
   `<project>.runs/impl_1/max30102_stream_top.bit`.
5. In Windows Device Manager, identify the board's USB Serial Port. COM4 was
   observed in this session; another computer may use a different port.
6. From this test folder, run:

   ```powershell
   python -m pip install -r host/requirements.txt
   python host/ppg_viewer.py --port COM4
   ```

7. Click **Connect**. Leave the sensor uncovered briefly, then lightly cover
   the optical window with a fingertip and keep the hand supported and still
   for 20-30 seconds. Click **Disconnect** to finish the recording.

The GUI plots the last approximately 8 seconds, using independent vertical
auto-scaling for RED and IR. Each connection creates a CSV in `ppg_recordings/`
under the directory from which Python was launched. Tkinter is required; if it
is missing, install/enable the Python Tcl/Tk component. Only pyserial is external.
One program at a time can open the COM port; Vivado JTAG may remain connected.

For the ID/raw tests, leave `uart_tx.xdc` disabled because those tops do not have
a `uart_tx` port. BTNC restarts a test. JTAG programming is volatile; program
the test again after a power cycle unless a suitable boot image is installed.

## LED meanings

For the ID test, LED15 indicates pass, LED14 indicates error, and LED7:0 show
the returned ID. A successful 0x15 read lights LED15, LED4, LED2, and LED0.

For raw acquisition and streaming:

| LEDs | Meaning |
| --- | --- |
| LED15 | Sensor initialized and no latched error |
| LED14 | Sensor/bus/configuration/no-data error; streaming also includes UART overrun |
| LED13 | Sample activity, toggling every 32 sample pairs; not a heartbeat indicator |
| LED12 | Either channel is at or above 258048, near the 18-bit ADC maximum |
| LED0-5 | RED intensity bar |
| LED6-11 | IR intensity bar |

Each six-LED bar uses thresholds 2048, 4096, 8192, 16384, 32768, and 65536.
All intensity bars on does not by itself indicate ADC saturation. Objects other
than a finger can change reflected light and therefore also change the bars.

## Sensor and interface settings

- I2C: 7-bit address `0x57`, open-drain SCL/SDA, approximately 80 kHz.
- Sampling: nominal 100 RED/IR pairs per second, 18 bits per channel,
  4096 nA ADC range, no FIFO averaging; configuration register `0x0A = 0x27`.
- LED current settings: `0x0C = 0x1F`, `0x0D = 0x1F`, nominal 6.2 mA each.
- Paired RED and IR values are read from the sensor FIFO. Startup configuration
  is read back; FIFO overflow and missing samples are checked.
- UART: 115200 baud, 8N1, no flow control, 19 bytes per sample pair.

Each UART line has the form `P,ssss,rrrrr,iiiii` followed by one LF byte.
`ssss` is a 16-bit sequence number; the next fields are five-digit hexadecimal
RED and IR values. Example: `P,0000,12345,23456`.

CSV columns are `host_elapsed_s`, `segment`, `sample_time_s`, `sequence`, `red`,
`ir`, and `missing_before`. Sample time uses sequence numbers and the configured
nominal 100 Hz rate; host receive time is logged separately. Sequence checks
detect gaps in transmitted sample frames, not every possible sensor fault.
Malformed lines are counted; there is no frame checksum in this test protocol.

## Validation and remaining work

Hardware screenshots show live paired samples on COM4, zero sequence gaps in
the displayed records, and one accumulated invalid line in the later session.
The IR trace shows pulse-like periodic variation with faster ripple still
present. This is preliminary optical evidence, not validated heart-rate or
SpO2 accuracy. The original measured CSV files were not available for this
submission, so no raw measurement dataset or filtered measurement result is
included. Simulation values are synthetic test vectors.

Four existing simulation testbenches are provided in `sim/`; see
[sim/README.md](sim/README.md) for commands and coverage. Next integration work
includes stabilizing contact, evaluating noise/filtering, extracting heart rate,
and comparing results with an independent reference. No work assignments are
made by this test folder.

## References

- [Digilent Nexys A7 Reference Manual](https://digilent.com/reference/_media/reference/programmable-logic/nexys-a7/nexys-a7_rm.pdf)
- [Digilent Nexys A7-100T Master XDC](https://github.com/Digilent/digilent-xdc/blob/master/Nexys-A7-100T-Master.xdc)
- [MIKROE Oximeter 5 Click](https://www.mikroe.com/oximeter-5-click)
- [MAX30102 datasheet](https://www.analog.com/media/en/technical-documentation/data-sheets/max30102.pdf)
- [pyserial documentation](https://pyserial.readthedocs.io/en/latest/)
