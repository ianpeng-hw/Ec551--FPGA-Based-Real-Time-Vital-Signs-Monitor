# Development history

Earlier stages of the project, kept so the development path can be followed. The final system is in [`../Final version/`](../Final%20version/). Files were moved here with `git mv`, so each file's commit history is preserved (`git log --follow <file>`).

| Date (2026) | Stage | Folder | Who |
|---|---|---|---|
| Nov 12 | MAX30102 bring-up on the Nexys A7: chip-ID read, raw RED/IR streaming over UART, simulation checks and test results | [`01_hardware_bringup/`](01_hardware_bringup/) | Sirena Sun; I²C master: Ian Peng |
| Nov 19 | Four fingertip PPG recordings at 100 Hz (`PPG_Sampling/`) | [`02_filter_and_simulation/`](02_filter_and_simulation/) | Sirena Sun |
| Nov 23 | Butterworth 0.5–4 Hz filter design and Python reference (`filterppg.py`) | [`02_filter_and_simulation/`](02_filter_and_simulation/) | Aoke Huang |
| Nov 28 | First Verilog filter, UART transmitter and testbench (`01_hardware_bringup/tests/max30102_hardware/`); board-free demo that runs the Verilog in XSim on the recordings (`ppg_auto_demo.py`) | [`01_hardware_bringup/`](01_hardware_bringup/), [`02_filter_and_simulation/`](02_filter_and_simulation/) | Aoke Huang |
| Nov 29 | Live sensor → FPGA filter (pipelined for timing) → UART → Python dashboard. Used for the live demo in the Dec 1 presentation | [`03_live_sensor_demo/`](03_live_sensor_demo/) | Sirena Sun |
| Nov 26–30 | CNN training and NPU | [`../cnn_training/`](../cnn_training/), [`../npu/`](../npu/) | Benine Tayeb, Riasat Audhy |
| Nov 30 | Board-vs-model verification tools | [`../verification/`](../verification/) | Ian Peng |
| Dec 5 | Final integration | [`../Final version/`](../Final%20version/) | Sirena Sun |

Notes:

- `02_filter_and_simulation/README.md` was the repository's top-level README before the final version. It describes the board-free simulation demo and is kept as written at that time.
- The scripts in `02_filter_and_simulation/` look for `PPG_Sampling/` next to themselves, so they still run from this folder. `ppg_auto_demo.py` and its testbench contain absolute Vivado project paths that must be edited before use, as its README explains.
