# Integrated protocol, version 1

All UART traffic: 115200 baud, 8N1. One Python serial worker owns the port.

## PC to FPGA

Existing BPM commands remain exactly `BdddV\n`, `BdddH\n`, `B000I\n` (ASCII, LF only).
V/H numbers 001–255; I requires 000. Unchanged commands repeat every 0.5 s.

An NPU input frame is binary, exactly 648 bytes:

| Bytes | Meaning |
|---|---|
| 0–1 | Magic A5 5A (hex) |
| 2–3 | Request ID, unsigned 16-bit, big endian |
| 4–5 | Sample count, unsigned big endian, must be 640 (02 80) |
| 6–645 | 640 signed INT8 sample codes, two's complement |
| 646–647 | CRC16-CCITT-FALSE, big endian; polynomial 1021, initial FFFF, no reflection or final XOR; covers bytes 2–645 |

Only one NPU request may be in flight. NPU input is already preprocessed by Python.
The FPGA must isolate NPU payload bytes from its existing BPM parser, check length/CRC,
abort a partial frame after 100 ms without a byte, and never start inference on an
invalid/truncated frame. Writes while NPU is busy are forbidden. Rejected frames
are drained to the end of the fixed envelope or to a 100 ms byte gap before normal
command parsing resumes. A framing error rejects inference immediately, then uses
the same drain/recovery behavior so remaining payload cannot become BPM commands.
A CRC-valid accepted new window clears the previous result's validity.

## FPGA to PC

Every sensor frame is extended from the existing format, retaining the first seven
comma-separated fields unchanged:

`M,ssss,rrrrr,iiiii,ffffff,bb,v,N,jjjj,s,c,nnnnnn,aaaaaa\n`

56 ASCII bytes per sensor frame (100 frames/s = 5600 bytes/s, below 11520 UART bytes/s).
Every field is latched atomically with the corresponding sensor sample.

* `ssss,rrrrr,iiiii,ffffff,bb,v`: existing sequence/raw RED/raw IR/filtered IR/placeholder BPM/valid.
* `N`: integration version marker.
* `jjjj`: current NPU request ID, four hex digits.
* `s`: status bitmask, one hex digit: bit0 result-valid, bit1 compute-busy, bit2 loading,
  bit3 protocol error. Higher bits are unused.
* `c`: class 0 (Normal) or 1 (AFIB/AFL); meaningful only with result-valid.
* `nnnnnn`, `aaaaaa`: signed 21-bit fixed-point scores encoded as six hex digits
  (upper three bits zero), sign-extend bit20 on the host; meaningful only with result-valid.

Results and their ID are held until a CRC-valid accepted new request or reset. Rejected
frames retain the prior accepted ID and set sticky protocol-error; the error clears
on a subsequent accepted request or reset. Old-ID error telemetry can still be buffered
while a new request is sent, so it must not be mistaken for a rejection of that new ID.
The host accepts a result
only for its pending request ID and current uninterrupted optical-signal session.
After a gap, bad contact or serial error, it discards pending/stale results and collects
a fresh 1000-sample input window. Hardware reset is detected by sequence discontinuity.

## NPU interface and memory paths

`npu`: clk/rst (synchronous active high); sample_we; sample_addr[9:0] 0–639;
sample_in signed[7:0]; one-cycle start; busy; one-cycle done; class; signed21 scores.
All last-sample writes must finish before start. The wrapper latches one-cycle done.

Top-level parameters to add: `NPU_WEIGHTS_FILE="data/weights.mem"`,
`NPU_BIASES_FILE="data/biases.mem"`. Pass to NPU parameters `WEIGHTS_FILE`, `BIASES_FILE`.
The synthesis pre-hook stages the memory files in the run's `data/` directory.
Vivado 2024.1 does not support overriding string parameters through synthesis
generics, so the project keeps these defaults. The quantization include remains
`data/quant_params.vh` with rtl in include_dirs.

## Model preprocessing and result interpretation

Raw IR at 100 Hz, 1000 consecutive samples -> subtract the raw-window mean ->
anti-aliased resample_poly(up=16, down=25,
padtype="line") -> 640 samples at 64 Hz -> fourth-order-argument Butterworth bandpass
0.5–4 Hz, SOS, causal sosfilt, initial state sosfilt_zi(sos)*first sample, reset per window
-> per-window z-score -> float32 -> round-to-even *16, clip [-128,127], signed INT8.
Use raw IR; do not feed the continuously FPGA-filtered signal through a second model filter.
The initial mean subtraction prevents the large optical DC level from creating
polyphase gain ripple during resampling. It is not amplitude normalization;
normalization still happens after the model's 64 Hz filter.
This model predicts a class, not BPM. Class outputs are experimental on the live sensor;
reference-vector agreement does not establish accuracy on MAX30102 data.
