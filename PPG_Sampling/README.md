# PPG Sampling Records

This folder contains raw PPG recordings collected with the MAX30102
sensor and the Nexys A7 FPGA for filtering development and testing.

- Signals: raw RED and IR ADC samples.
- Configured sampling rate: 100 Hz.
- These recordings are unfiltered and do not contain calculated heart rate or SpO2.
- Additional recordings will be added as testing continues.

## CSV columns

host_elapsed_s, segment, sample_time_s, sequence, red, ir, missing_before

Please preserve the original CSV files and save filtered outputs separately.
