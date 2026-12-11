# Hardware test results

Session documented on 2026-11-12 (Asia/Shanghai). The Windows clock used a
different displayed date/time; screenshot labels and CSV names are preserved.

## Observed hardware results

| Test | Observation | Conclusion |
| --- | --- | --- |
| MAX30102 identification | LED15, LED4, LED2, LED0 on; other LEDs off | The ID test passed with the expected 0x15 result |
| Continuous raw sampling | LED15 on, LED14 off, LED13 blinking; intensity bars responded to finger placement | Initialization and ongoing optical readout were observed |
| Near-full-scale indication | LED12 was reported off during the initial raw test | The indicator did not report values at or above its 258048 threshold in that observation |
| USB-UART acquisition | Windows COM4; Python GUI displayed live RED and IR samples | FPGA-to-PC acquisition and display operated on the user's hardware |
| Later trace, 49.6-57.6 s | 5765 samples; sequence gaps 0; invalid lines 1; RED 106940; IR 120832 | Valid paired frames were received; one malformed line was counted |
| Later trace, 96.0-104.0 s | 10399 samples; sequence gaps 0; invalid lines 1; RED 118202; IR 138064 | Sample count increased; displayed sequence-gap and malformed-line counters did not increase between these screenshots |
| Finger kept in contact | Repeated larger variations became visible, especially in IR, with faster ripple superimposed | Preliminary pulse-like optical variation; physiological accuracy has not been established |

The bars also responded to other objects, which is consistent with changes in
reflected light. This is not a finger identification test. Large changes at
contact/removal are not counted as heartbeats. The displayed charts are raw and
auto-scaled, with separate vertical axes for the channels.

## Evidence

Original user-provided waveform screenshots are included without modifying the
plotted data. Their captions identify the displayed sample-time window, not a
wall-clock recording duration.

![Raw RED and IR, 49.6-57.6 seconds](raw_red_ir_57s.png)

![Raw RED and IR, 96.0-104.0 seconds](raw_red_ir_104s.png)

## Scope and limitations

- The supplied screenshots and user observations support basic communication,
  optical response, and live display functionality.
- The original sensor CSV recordings were not supplied for this repository
  package. No raw dataset or statistical signal-quality analysis is claimed.
- The GUI labels a nominal 100 samples/s configuration. An independent timing
  measurement of the physical sample clock was not performed.
- Zero sequence gaps describes the received UART sequence, not a guarantee
  against every possible sensor or transmission fault. There is no UART payload
  checksum in this test format. The cause of the single invalid line is unknown.
- No algorithm-generated BPM, SpO2 value, accuracy claim, or diagnosis is made.
  Noise reduction and comparison with an independent reference remain future work.

## Local simulation coverage

The included ID testbench covers successful ID reads, write/address NACKs,
unexpected IDs, clock stretching, stuck lines, and reset/retry (9 cases).
The raw testbench covers initialization/readback, 70 paired samples, reserved-bit
masking, FIFO pointer wrap, LED bars and near-saturation, clock stretching,
configuration failures, overflow, no-data timeout, and bus recovery (9 cases).
The UART testbench covers 18-bit limits, the serial framing, explicit overrun
reporting and sequence gaps, and reset/restart (3 scenarios). The streaming
integration test drives synthetic values over I2C pins and checks their decoded
UART bytes at a 100 MHz FPGA clock.

These are behavioral digital tests. They do not model tissue optics or validate
heart-rate/SpO2 estimation. The raw testbench accelerates software delay counters;
the streaming integration test uses the normal clock parameters.
