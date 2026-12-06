# Windows / Vivado 2024.1 build notes

This revision passed all six Vivado 2024.1 XSim benches, generated a bitstream
after the supplied timing/DRC gates, and was manually programmed onto a Nexys
A7-100T. Final uploaded reports show setup WNS **1.385 ns**, hold WHS **0.057 ns**,
zero setup/hold/pulse-width failing endpoints, 4686/4686 fully routed nets and
zero blocking DRC violations. Ten board reference vectors matched exactly;
live PPG/BPM/CNN operation and operator-confirmed seven-segment and
contact-recovery checks followed. Sanitized reports are in `docs/reports/`. See
[verification.md](verification.md) for the evidence and its limits.

Extract the entire bundle to `C:\FPGA\EC551_Integrated_Demo`. Keep the path short, ASCII, and free of spaces, parentheses, and special characters. Do not run inside the ZIP. Install Vivado 2024.1 with Artix-7 device support. The target is **Nexys A7-100T / xc7a100tcsg324-1**, with a 100 MHz clock; the A7-50T is a different part.

1. Double-click `tools\run_simulation.bat`. Require `ALL ... SELF-CHECKING TESTBENCHES PASSED`. It runs every `tests\tb_*.sv` testbench independently, including NPU reference vectors, UART, transport, and wire-level tests present in the bundle. Logs are in `vivado\simulation_logs`.
2. Double-click `tools\create_project.bat`. Open `vivado\ppg_integrated\ppg_integrated.xpr` in Vivado 2024.1 to inspect the project. You can also source `tools/create_project.tcl` in a fresh Vivado Tcl Console.
3. Close the project GUI before using the batch build. Double-click `tools\build_bitstream.bat`. It creates the project if needed, runs synthesis and routing, writes reports, and checks setup, hold, pulse-width timing and blocking DRC violations before generating a bitstream.
4. Require `BUILD PASSED` and inspect `vivado\reports\timing_summary.rpt`, `drc.rpt`, `drc_bitstream.rpt`, `drc_blocking.rpt`, `utilization.rpt`, and `route_status.rpt`. The bitstream is `vivado\ppg_integrated\ppg_integrated.runs\impl_1\max30102_filtered_top.bit`. Program it manually with Vivado Hardware Manager only after review. None of these scripts programs the board.

After a successful build, you can preserve a convenient programming copy outside
the generated run directory. From a Command Prompt at the bundle root:

```bat
copy "vivado\ppg_integrated\ppg_integrated.runs\impl_1\max30102_filtered_top.bit" "max30102_filtered_top.bit"
```

Check that the copy succeeds, then select that root-level file in Hardware
Manager. Replace it after each successful new build so that it matches the source
revision being tested. Keep generated bitstreams and the `vivado` build directory
out of source commits; the project and bitstream can be regenerated from `tools`.
The root-level copy is a local convenience and is not included in this source-only
bundle.

The launchers use tools already on PATH, or call `C:\Xilinx\Vivado\2024.1\settings64.bat`. For a custom install, run `set "VIVADO_SETTINGS=D:\Xilinx\Vivado\2024.1\settings64.bat"` in Command Prompt, then run a launcher from that prompt. A different active Vivado version is rejected. Set `EC551_NO_PAUSE=1` for unattended command-line use.

The project is standalone and references only this bundle. It adds RTL, the quantization header, model memories, and both supplied XDC files; testbenches are simulation sources only. The `rtl` include directory resolves `data/quant_params.vh`, whose localparams are intentionally not global includes. `nexys_a7_base.xdc` supplies the 10.000 ns clock constraint. Do not add old project sources or a duplicate clock constraint.

The NPU timing revision registers source/weight addresses and padding before each memory read. Its Conv2 global-average-pooling operation now has separate sum, rounding, initialization, 32 restoring-division steps, and feature-write states. This replaces the reported 15.432 ns sum/divide/write path and separates the reported tap-to-memory-read path without changing the 100 MHz clock constraint. Reference-score equivalence passed in simulation and on the board, and the revised design passed the build script's routed timing gates. The uploaded final routed reports record WNS 1.385 ns and zero failing setup, hold and pulse-width endpoints; see `verification.md` and `docs/reports/`. When upgrading an existing generated project from older RTL, rerun `tools/run_simulation.bat`, then reset stale `synth_1` (and dependent implementation) in Design Runs before rebuilding. A fresh source checkout needs no manual reset. Do not reset completed runs merely to program an already verified bitstream: resetting can remove their generated files.

Model initialization uses a registered **pre-synthesis hook**, including when GUI synthesis is launched. The hook validates its actual working directory against the bundle's fixed `vivado/ppg_integrated/ppg_integrated.runs/synth_1` location. It does not query `current_run`, whose default selects implementation and produced an incorrect path in the synthesis subprocess. The hook resolves absolute bundle paths, copies `weights.mem`, `biases.mem`, and the header into the synthesis run's `data` directory, and verifies byte-for-byte equality before synthesis. Thus `$readmemh("data/weights.mem", ...)` and the bias equivalent resolve in the actual run directory. This avoids unsupported synthesis string-generic overrides. The numeric clock generic remains 100000000. Check `synth_1/runme.log` for `EC551 model file verified` messages. Simulation runs from `rtl` and uses the original bundle data files directly.

The simulation launcher passes `-timescale 1ns/1ps -override_timeunit -override_timeprecision` to `xelab` to give all modules consistent timing units. It requires a PASS message and normal `$finish`, and rejects reported fatal/errors. This addresses missing/inconsistent timescale elaboration errors such as `[XSIM 43-4099]`; it does not hide other elaboration failures.

An existing generated project is opened without overwriting its settings. If you move the bundle after project creation, rename its generated `vivado` folder and recreate the project; do not reuse old absolute paths. On retry, a terminal `ERROR`/`FAILED` synthesis or implementation run is reset only after its available logs, journals and status are saved under `vivado/reports/failed_runs/`. Overlapping file matches are deduplicated before copying, including Windows dotfiles matched by both `*.rst` and `.*.rst`. An archive failure stops the retry. Completed or active runs are not automatically reset; a failed synthesis with a completed or active dependent implementation requires manual review. If source changes make a successful run stale, reset that run in Vivado's Design Runs tab before rebuilding. No `create_project -force` is used. A failed build may leave an older bitstream; never treat its presence as proof of a passing new build.

The blocking DRC check uses the union of Vivado's `default` and `bitstream_checks` rule decks, rather than every available rule definition. Platform-export rules such as the observed DSA metadata check do not belong to this standalone bitstream flow. Both decks must exist and contain checks. Error and Critical Warning violations in scope still stop the build, waivers are ignored, and native `write_bitstream` checks remain enabled. No rule severity or enabled state is changed. A script-only correction reuses a completed routed implementation.

These checks verify timing only for constrained paths. External asynchronous reset/UART/I2C inputs and status/display outputs lack complete board-level input/output delay budgets; inspect the unconstrained-path and check-timing sections. A passing internal 100 MHz WNS/TNS check is not complete external-interface timing signoff. Local Tcl smoke checks validate script flow only. The Vivado and physical-board results recorded in `verification.md` come from the operator's Windows build, supplied screenshots and explicit confirmations. Exact utilization and timing measurements for any rebuilt revision must come from that revision's Vivado reports.

AMD 2024.1 references used for the scripts:

- [UG901: Running Synthesis with Tcl](https://docs.amd.com/r/2024.1-English/ug901-vivado-synthesis/Running-Synthesis-with-Tcl) — synthesis does not support overriding string generics/parameters.
- [UG894: Defining Tcl Hook Scripts](https://docs.amd.com/r/2024.1-English/ug894-vivado-tcl-scripting/Defining-Tcl-Hook-Scripts) — `STEPS.SYNTH_DESIGN.TCL.PRE` and run-relative hook paths.
- [UG900: Simulator command options](https://docs.amd.com/r/2024.1-English/ug900-vivado-logic-simulation/xelab-xvhdl-and-xvlog-xsim-Command-Options) — timescale and override options.
- [UG895: Creating a Project Using a Tcl Script](https://docs.amd.com/r/2024.1-English/ug895-vivado-system-level-design-entry/Creating-a-Project-Using-a-Tcl-Script) — project/run commands and reports.
- [UG835: report_timing_summary](https://docs.amd.com/r/2024.1-English/ug835-vivado-tcl-commands/report_timing_summary), [report_drc](https://docs.amd.com/r/2024.1-English/ug835-vivado-tcl-commands/report_drc), and [get_drc_violations](https://docs.amd.com/r/2024.1-English/ug835-vivado-tcl-commands/get_drc_violations) — quality checks.
- [UG835: current_run](https://docs.amd.com/r/2024.1-English/ug835-vivado-tcl-commands/current_run) — the unqualified command selects implementation, not necessarily the running synthesis task.
- [UG835: reset_runs](https://docs.amd.com/r/2024.1-English/ug835-vivado-tcl-commands/reset_runs) — reset a failed generated run before relaunching it.

- [UG895: Selecting DRC Rules](https://docs.amd.com/r/2024.1-English/ug895-vivado-system-level-design-entry/Selecting-DRC-Rules) and [UG835: get_drc_checks](https://docs.amd.com/r/2024.1-English/ug835-vivado-tcl-commands/get_drc_checks) — phase-specific factory rule decks and their check membership.
