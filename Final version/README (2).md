# Final Version

This folder contains the final integrated version of our FPGA-based PPG monitoring project. It connects the trained CNN model and FPGA NPU to the existing MAX30102 sensor, heart-rate display, and live dashboard.

## Seven-segment BPM display

This version also includes heart-rate feedback to the board's seven-segment display. The computer estimates BPM and sends it to the FPGA over USB-UART, so the heart rate appears on both the dashboard and the board. Removing the finger clears the board reading to `---`; the reading returns after fresh valid data is collected. CNN scores and the predicted class are displayed on the computer.

## What the CNN and NPU do

- **CNN (Convolutional Neural Network):** The model analyzes a 10-second PPG signal window and produces scores for two classes: **Normal** and **AFIB/AFL** (atrial fibrillation/flutter).
- **NPU (Neural Processing Unit):** The NPU is the hardware implemented on the FPGA that performs the CNN calculations. It runs the complete fixed-point CNN and sends its scores and predicted class back to the computer over USB-UART.

The computer prepares the CNN input, estimates heart rate (BPM), and displays the waveforms and FPGA results. The system uses both the computer and the FPGA during live operation. This final design does not include a separate RISC-V CPU core or SoC.

## Integration changes

- **CNN:** The trained model's architecture and exported INT8 weights were retained, with no retraining for this integration.
- **NPU:** The MAC module, converted biases, quantization settings, and reference data were preserved. In `rtl/npu.v`, memory reads and global-average-pooling division were split across clock cycles to meet the FPGA timing requirements. This changes execution timing and increases the cycle count; all ten hardware reference cases still match the expected scores and classes exactly.
- **Integration:** Live PPG preprocessing, UART input loading and result reporting, dashboard integration, and additional tests were added. The seven-segment BPM feedback is included alongside CNN inference in the final system.

## Completed testing

The following checks passed:

- All **6 RTL simulation testbenches** in Vivado 2024.1.
- FPGA synthesis, implementation, bitstream generation, and programming on the **Nexys A7-100T**.
- All **10 hardware reference tests**, with exact agreement in both output scores and predicted classes, covering both Normal and AFIB/AFL reference inputs.
- Live PPG waveforms, BPM, and FPGA classification output on the dashboard, with BPM feedback to the board's seven-segment display.
- Clearing the displayed results when the finger is removed and restoring operation after fresh data is collected when the finger is replaced.

The cleaned upload package was also rebuilt and checked on the board again. Detailed results are recorded in [docs/verification.md](docs/verification.md).

## Current limitation

No participants with confirmed AFIB/AFL were available for live testing, so classification accuracy on real sensor data has **not been established**. The 10 reference tests confirm that the hardware produces the expected results for those inputs; they do not measure live detection accuracy. The displayed classification is experimental and should not be treated as a medical diagnosis.

## Running the demo

For a new build, follow [docs/build_notes.md](docs/build_notes.md). Copy this folder to a short local path without spaces, such as `C:\FPGA\EC551_Final`, before running the Vivado scripts. The GitHub folder can remain named `Final version`.

After programming the board with the generated bitstream, open Windows Command Prompt in the local project folder and run:

```bat
cd host
py -m pip install -r requirements.txt
py ppg_live_minimal.py --port COM4 --check-npu
py ppg_live_minimal.py --port COM4
```

Replace `COM4` with your board's actual port. Let the reference check finish before starting the live dashboard.
