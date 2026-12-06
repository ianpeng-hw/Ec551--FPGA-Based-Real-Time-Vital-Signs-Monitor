# Verification record — 2026-12-06

Status: **end-to-end integration and the observed board functional checks have
passed** for this PC + FPGA system. All six integrated testbenches passed in
Vivado 2024.1 XSim; the Windows build completed its timing/DRC gates and generated
a bitstream. Hardware Manager then programmed the Nexys A7-100T, all ten hardware
reference vectors matched exactly, and the live PPG/BPM/CNN display operated.
Seven-segment tracking and finger-removal/reacquisition behavior were confirmed
by the operator. Evidence types and limits are recorded below.

This source-only bundle does not include a generated bitstream or the operator's
screenshots. Sanitized final Vivado reports are retained under `docs/reports/`.
Rebuild with the supplied scripts to reproduce the design. Real-sensor
AFIB/AFL classification accuracy was **not evaluated** and is outside this
integration acceptance scope; it is not an outstanding prerequisite for declaring
the functional integration complete.

## Recheck of the upload package — completed 2026-12-06

The operator rebuilt the cleaned source package in a separate directory. Supplied
screenshots show all six XSim tests passed, `BUILD PASSED`, programming from the
new directory with startup status HIGH, and ten exact hardware reference matches.
The operator then confirmed that live operation was the same as the earlier demo.
The source files in `rtl`, `host`, `tests`, and `tools` in the final uploaded archive
match the previously validated revision byte-for-byte. The reports and bitstream
hash below refer to this latest rebuild. Publication copies redact the host header
and local project paths and normalize line endings; hashes are in
[release_manifest.json](release_manifest.json). README files are deferred until
final submission and are not included in this package.

## Physical board acceptance — completed 2026-12-06

The following records distinguish results visible in supplied screenshots from
checks reported by the operator. They do not imply an automated hardware test
was run in the local development environment.

| Check | Observed result | Evidence |
|---|---|---|
| Programming | Hardware Manager shows `xc7a100t_0` as `Programmed`; Tcl reports `End of startup status: HIGH` | Supplied Hardware Manager screenshot |
| Selected bitstream | The successfully rebuilt `max30102_filtered_top.bit` was copied from `vivado/ppg_integrated/ppg_integrated.runs/impl_1/` to the bundle root, then selected for programming | Supplied CMD and Program Device screenshots |
| USB-UART | The operator's machine enumerates `COM4`; the dashboard reports 115200 baud | Supplied CMD and live dashboard screenshots |
| Hardware reference inference | `py ppg_live_minimal.py --port COM4 --check-npu` reports `PASS` for all ten vectors, including both exact signed 21-bit scores and the expected class | Supplied hardware-check console screenshot |
| Live sensor path | Raw RED, raw IR and filtered IR waveforms are displayed; the captured dashboard reports 86 BPM | Supplied live dashboard screenshot |
| Live FPGA inference | The same dashboard shows `Normal -25206`, `AFIB/AFL 10641`, and model class `AFIB/AFL` | Supplied live dashboard screenshot; an experimental output, not a verified diagnosis |
| BPM feedback and seven-segment display | The board display follows the computer's BPM value | Operator confirmation after the live check |
| Finger removal | PC BPM and model class clear to `--`, and the board display clears to `---` | Operator confirmation of the requested removal check |
| Finger replacement | Fresh data collection resumes; BPM and classification recover after a new window | Operator confirmation of the requested reacquisition check |

The ten hardware score pairs were:

| Vector | Normal score | AFIB/AFL score | Class |
|---|---:|---:|---|
| 0 | 15638 | -18601 | Normal |
| 1 | 14053 | -17302 | Normal |
| 2 | 12531 | -15977 | Normal |
| 3 | 10757 | -14339 | Normal |
| 4 | 4258 | -9482 | Normal |
| 5 | -7787 | 190 | AFIB/AFL |
| 6 | -9812 | 2376 | AFIB/AFL |
| 7 | -10711 | 4309 | AFIB/AFL |
| 8 | -4875 | -2421 | AFIB/AFL |
| 9 | -11311 | 3959 | AFIB/AFL |

The hardware check sends the reference input windows to the board and compares
the board's returned results; it does not substitute a PC CNN result. These ten
comparisons establish fixed-point reference agreement on those inputs, not
population-level classification accuracy or equivalence to every FP32 output.

## Completed locally

| Check | Observed result |
|---|---|
| Full `max30102_filtered_top` elaboration | Icarus Verilog 11.0, SystemVerilog mode: passed; existing filter array-sensitivity notices and inherited MAC timescale warning only |
| `tb_npu`, NPU timing revision | All 10 reference windows match both exact signed 21-bit scores and class; 712340 compute cycles each |
| `tb_npu_transport` | All 10 reference windows pass through the framed loader into the real NPU; CRC/length/framing errors and timeouts never start inference; busy writes rejected, including busy-to-idle mid-payload |
| `tb_npu_uart_wire` | Actual 8N1 receive waveform, valid/held/invalid BPM commands, payload isolation, recovery and exact reference inference passed |
| `tb_uart_tx` | 22 decoded 56-byte frames passed: atomic latching, signed score codes, sequence/overrun/reset, 20 consecutive 100 Hz samples at configured 115200 baud |
| `tb_host_packet` | Python/binascii-generated 648-byte packet accepted by RTL and produced exact vector-0 scores: 15638 and -18601, class 0 |
| `tb_npu_timing` | 1420 exact GAP rounding/saturation/ReLU/wrap cases; reset at all 36 capture/GAP-cycle positions and both address/read stages; exact fresh inference after reset; one-cycle done pulse |
| Python regression suite | 29 tests passed, including original nine BPM packet cases, CRC/sign parsing, data/session loss, sequence wrap/reset, stale result IDs, prior sticky error recovery, single-owner mocked serial, and hardware-check comparison logic |
| Large DC baseline regression | Same weak pulse at different large DC offsets produces identical INT8 input after mean-centering before resampling |
| GUI smoke check | Rendered using synthetic test events; four axes, existing BPM/status, and extra CNN label were visually checked |
| Preserved source checks | 12 files byte-identical to actual user uploads or team repository sources; SHA-256 values in `preserved_files.json` |
| Tcl script checks | Stubbed Tcl flow checks passed: creation/opening, model staging, timing failure, DRC failure, missing timing data and unsafe-path rejection |

The GUI smoke check and mocked serial tests are **not** physical measurements.
The revised 712340 cycles correspond to approximately 7.1234 ms at 100 MHz;
this is a calculated compute latency, not a measured board latency. The
previous NPU took 481348 cycles; the extra 230992 cycles add registered memory
addressing and sequential exact GAP division. The host result timeout remains
2 seconds. RTL testbench waits are bounded at 1000000 cycles; the ten-vector
transport watchdog is 100 ms of simulated time.

## Windows development history before the final acceptance

Earlier console screenshots supplied on 2026-12-06 show Vivado 2024.1 compiling the
integrated RTL before the NPU timing revision and completing all five testbenches:

| Testbench | Observed result |
|---|---|
| `tb_host_packet` | PASS: Python-generated binary frame accepted; exact NPU reference scores |
| `tb_npu` | PASS: all ten reference windows, exact scores/classes, 481348 compute cycles per window |
| `tb_npu_transport` | PASS: all ten reference windows and malformed/busy/timeout/framing guards |
| `tb_npu_uart_wire` | PASS: simulated 8N1 RX waveform, BPM V/H/I coexistence, binary isolation and reference scores |
| `tb_uart_tx` | PASS: 22 decoded 56-byte frames, atomic fields, sequence/overrun/reset and 100 Hz throughput |

The final console line is `ALL 5 SELF-CHECKING TESTBENCHES PASSED.` All five
testbenches reached normal `$finish` completion. This evidence is from the user's
console screenshots; it is simulation, not a physical FPGA measurement.

XSim reported `43-4328` at `tb_uart_tx.sv:98` about task input `target` in
`wait_for_frames`. That argument is intentionally constant during a call;
the independent decoder changes `received_count` to satisfy the wait. The test's
waits completed, and its watchdog and packet checks passed. No source change or
repeat simulation is required for this warning.

The corrected environment launcher also ran successfully on Windows. The local
`vivado -version` wrapper returned 1 while printing the valid lowercase
`vivado v2024.1 (64-bit)` banner; the launcher now recognizes that banner and
continues. Actual compile, elaborate and simulation results remain checked.

The standalone project was then successfully created on the user's machine,
with `Project ready` pointing to `vivado/ppg_integrated/ppg_integrated.xpr`.
The first build stopped in the pre-synthesis hook before model initialization:
an unqualified `current_run` selected implementation, producing the wrong
expected directory ending in `synth_1/.runs/impl_1`.

The hook now validates its working directory against the script-relative
bundle's known `synth_1` directory, without querying subprocess project/run
objects. Nine local Tcl regressions reproduced the old failure and checked
successful staging, misleading/absent run context, incorrect working directories,
missing/empty model files, deliberately corrupted copies, and stale destination
replacement. Model sources remained unchanged. Failed-run retry now preserves
diagnostics before resetting a terminal failure. Ten local Tcl-stub retry cases
passed, covering failure with NEEDS_REFRESH, independent implementation failure,
completed/active/stale runs, dependent failures, failed log archival, lowercase
failure status, and incorrect run paths. These checks preceded the NPU timing
revision; subsequent build progress is recorded below.

The first Windows retry stopped during diagnostic archival: overlapping glob
patterns returned `.vivado.begin.rst` twice, causing a duplicate-copy error before
reset. The archive file list is now deduplicated. Three additional local Tcl
regressions with explicitly duplicated Windows-style matches reproduced that
failure, verified each diagnostic is copied once before reset, and verified a
real copy failure still prevents reset and preserves the original files.
The subsequent Windows build reached the post-route timing and DRC report stage,
which the script enters only after synthesis and implementation completion checks.
Its blocking report listed one error: `DSA-1`, requiring `dsa.name` and
`dsa.board_id` before generating a DSA. This is a standalone `.bit` build;
the script had selected all available Error/Critical Warning rules instead of
rules for this flow.

The corrected DRC selection uses the union of the `default` and
`bitstream_checks` factory decks and adds `drc_bitstream.rpt`. Thirteen local
Tcl-stub regressions reproduce the old DSA failure and verify completed-route
reuse, in-scope errors and critical warnings, missing/empty decks, timing failure,
and native bitstream failure. DSA still blocks if deliberately included in a
selected deck: no named rule is suppressed. Independent review found no issues.
The subsequent retry stopped because Vivado marked synthesis out of date, before
reaching the revised DRC stage. The uploaded routed timing report was then
reviewed, as described below. A later successful build of the revised NPU is
recorded below; the later manual programming and board checks are summarized
in the acceptance section above.

## NPU timing revision based on the uploaded routed report

The user's `timing_summary.rpt` (Vivado 2024.1; report timestamp
2026-12-05 20:40:17 on the Windows machine) records a 10.000 ns `sys_clk`:

| Metric | Previous routed implementation |
|---|---|
| Setup WNS / TNS | -5.776 ns / -46.457 ns |
| Setup failing endpoints | 19 |
| Hold WHS / failing endpoints | 0.023 ns / 0 |
| Pulse-width WPWS / failing endpoints | 3.750 ns / 0 |
| Worst reported data path | `channel_sum_reg[0]` to `features` RAM; 15.432 ns, 24 logic levels |
| Other reported failing path | `tap_reg[1]` to `activation_reg[1]`; -0.415 ns slack |

The first path combines the last Conv2 sum, half-divisor rounding, unsigned
division by 20480, and INT8 saturation before a feature-memory write. `npu.v`
now registers the final sum and rounded numerator, performs unsigned restoring
division one bit per cycle for 32 cycles, and writes the saturated feature on
a subsequent clock. The second path now has registered source/weight addresses
and padding checks before the memory read. No clock constraint, timing exception,
DRC rule severity, or enabled state was changed.

All six RTL benches passed locally with Icarus after the revision, including
all ten exact score/class pairs through both the NPU and framed transport, the
wire-level BPM coexistence test, and 1420 independent GAP arithmetic cases.
Reset tests interrupt every new GAP phase and both read stages, then complete
a fresh exact reference inference. The original four affected testbench waits
were increased only to accommodate the measured 712340 cycles; their expected
scores, classes, and protocol checks remain intact. Full-top elaboration and
independent arithmetic/control review passed. The 12 preserved-file hashes,
including model memories and quantization parameters, remain unchanged.

### Latest Windows verification of the revised NPU

The user's subsequent Vivado 2024.1 screenshots show
`ALL 6 SELF-CHECKING TESTBENCHES PASSED`, covering the revised RTL and the new
GAP arithmetic/reset test. The full build then reported `Bitgen Completed
Successfully`, completed `write_bitstream`, and ended with **0 Errors,
0 Critical Warnings, 7 Warnings** and `BUILD PASSED` for:

```text
vivado/ppg_integrated/ppg_integrated.runs/impl_1/max30102_filtered_top.bit
```

In the supplied script, that success message is reached only after the 10.000 ns
`sys_clk` check, setup/hold/pulse-width timing metrics checks, applicable
`default` and `bitstream_checks` Error/Critical Warning checks, native bitstream
generation, and verification that the resulting `.bit` file exists and is
nonempty. These gates therefore passed in the observed Windows build.

The final Windows bundle was subsequently uploaded and supplied the actual
post-fix timing, route and DRC reports, in addition to the earlier screenshots.
Its runtime, RTL, tests and build tools were byte-identical to the prepared source
revision. The final `timing_summary.rpt` is dated **2026-12-05 22:39:55 on the
Windows machine** and records a routed design with a 10.000 ns `sys_clk`
(100 MHz). Sanitized copies are retained in `docs/reports/`.

| Metric | Final routed implementation | Report |
|---|---:|---|
| Setup WNS / TNS | 1.385 ns / 0.000 ns | [Timing summary](reports/timing_summary.rpt), [parsed metrics](reports/timing_metrics.txt) |
| Setup failing / total endpoints | 0 / 10267 | [Parsed metrics](reports/timing_metrics.txt) |
| Hold WHS / THS | 0.057 ns / 0.000 ns | [Parsed metrics](reports/timing_metrics.txt) |
| Hold failing endpoints | 0 | [Parsed metrics](reports/timing_metrics.txt) |
| Pulse-width WPWS / TPWS | 3.750 ns / 0.000 ns | [Parsed metrics](reports/timing_metrics.txt) |
| Pulse-width failing endpoints | 0 | [Parsed metrics](reports/timing_metrics.txt) |
| Routable / fully routed nets | 4686 / 4686 | [Route status](reports/route_status.rpt) |
| Nets with routing errors | 0 | [Route status](reports/route_status.rpt) |
| Blocking DRC violations | 0 | [Blocking DRC](reports/drc_blocking.rpt) |

Both the bundle-root programming copy and the generated `impl_1` bitstream in
the upload were **3,825,906 bytes**, with the same SHA-256:

```text
e1e6069c010130f497fda473a555bc29d134d760a211b2d0b229b48d342a310c
```

External I/O timing budgets remain incompletely specified: passing these
constrained timing checks does not establish complete board-level I/O timing
closure. The build scripts themselves do not program a board. Manual programming
and the subsequent physical checks were completed later and are recorded in the
acceptance section above.

## Reproduce on Windows

`tools/run_simulation.bat` discovers and runs all six RTL testbenches using Vivado
2024.1 XSim. It requires PASS and normal completion and stops on errors. In the
`host` directory, the Python tests can be run with:

```bat
py -m unittest discover -s ..\tests -p "test_*.py" -v
```

The command-line simulation script establishes the correct working directory for
relative `data/` paths. Vivado GUI Run Simulation is not separately validated.

To repeat the board acceptance after a new build, program the resulting bitstream,
press BTNC to reset, and use the actual enumerated COM port in:

```bat
py ppg_live_minimal.py --port COM4 --check-npu
py ppg_live_minimal.py --port COM4
```

The first command should finish before the second is launched. `COM4` is the port
observed in this session, not a fixed requirement for other computers. Confirm
live waveforms, BPM feedback, fresh-window classification, finger-removal clearing
and reacquisition as described in the acceptance table.

## Scope and remaining measurement limits

- Physical USB-disconnection recovery, stopping the Python app to exercise the
  board watchdog, and application/session restart were not separately confirmed
  in this board session. Related loss/reset behavior has local automated coverage
  as described above; do not report that coverage as a physical measurement.
- Measured hardware inference and round-trip latency were not supplied. The
  simulation cycle count and its 100 MHz time conversion are not substitutes
  for a physical latency measurement. Final post-fix timing, route and DRC
  report values are recorded above.
- Real-sensor AFIB/AFL classification accuracy was deliberately excluded from
  this integration acceptance. Reference-vector agreement does not establish
  clinical/model accuracy on MAX30102 data. The exported model's dataset metrics
  do not automatically transfer to this sensor or to the NPU's complete fixed-point
  arithmetic.
- Preprocessing and the BPM estimator run on the PC; complete fixed-point CNN
  inference runs on the FPGA. This is the verified PC + FPGA architecture.
