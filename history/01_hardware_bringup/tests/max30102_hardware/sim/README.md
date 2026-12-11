# Behavioral simulations

Use Icarus Verilog with SystemVerilog support (`iverilog` and `vvp` on PATH).
Run the following commands from `tests/max30102_hardware`. Create a `build`
folder first (`mkdir build` on Windows, or `mkdir -p build` in a shell).

```text
iverilog -g2012 -Wall -s tb_max30102_id -o build/id.vvp rtl/max30102_id_top.v sim/tb_max30102_id.sv
vvp build/id.vvp

iverilog -g2012 -Wall -s tb_max30102_raw -o build/raw.vvp rtl/max30102_raw_top.v sim/tb_max30102_raw.sv
vvp build/raw.vvp

iverilog -g2012 -Wall -s tb_uart -o build/uart.vvp rtl/max30102_stream_top.v sim/tb_uart.sv
vvp build/uart.vvp

iverilog -g2012 -Wall -s tb_stream -o build/stream.vvp rtl/max30102_stream_top.v sim/tb_stream.sv
vvp build/stream.vvp
```

Successful runs print `PASS` messages and terminate without `$fatal`.
The UART test also writes synthetic decoded frames to `uart_frames.txt` in
the current directory. This generated output is ignored by Git.

No synthesis of these testbenches is intended. To simulate in Vivado, add a
testbench as a simulation source and select it as the simulation top; the
commands above were verified with Icarus Verilog rather than Vivado xsim.
