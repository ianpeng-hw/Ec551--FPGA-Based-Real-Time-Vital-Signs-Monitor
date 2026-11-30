# verification — check the board against the Python model

The Python filter `FixedPointButterworth` (`live_sensor_demo/virtual_ppg_sensor.py`) gives exactly the
same numbers as the FPGA filter `ppg_butterworth_bp.v`: on `ppg_20261119_Ianrightthumb.csv`, all
10,486 samples matched in an Icarus Verilog simulation of the Verilog file. So if the board's filtered
output equals the Python model on the same raw data, the board is computing the right thing.

| File | What it does |
|---|---|
| `record_board.py` | Saves every frame the board sends (raw RED, raw IR, FPGA-filtered IR) to a CSV, starting from a reset |
| `verify_board.py` | Checks the CSV: no lost frames, FPGA filter output identical to the Python model, BPM from the dashboard's estimator; saves a picture |

## How to use (Windows, board programmed with `live_sensor_demo`)

```powershell
cd verification
py record_board.py --port COM4 --seconds 60
#   -> when it says "press BTNC", press the centre button on the board, then put a finger on the sensor
py verify_board.py board_20261130_153000.csv
```

Close the dashboard first (only one program can use the COM port). Needs the same Python packages as
the dashboard: `numpy pandas matplotlib scipy pyserial`.

## Reading the result

| Message | Meaning |
|---|---|
| `frames: no gaps` | Every sample reached the PC |
| `filter: all N samples identical ... verified` | The FPGA filter output is exactly what the model predicts |
| `! first sequence is ..., not 0000` | Recording did not start at a reset, so the filter's starting point is unknown: record again and press BTNC |
| `! N gaps` | Frames were lost (UART overrun or USB); only the part before the first gap can be checked |
| `! filter: N samples differ` | The board computes something different from the model: look at the picture and the first differing frame |
