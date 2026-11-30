# EC551 INT8 PPG CNN reference implementation

The accelerator accepts one preprocessed, quantized PPG window and returns two
signed scores and a predicted class. One signed INT8 MAC is shared by both
convolutions and the final linear layer. The design is for recorded-window
inference. Live PPG conversion and the Nexys A7 board wrapper are separate tasks.

## Run the RTL testbench

From this directory, with Icarus Verilog installed:

```bash
iverilog -g2012 -I. -s tb_npu -o npu_sim mac.v npu.v tb_npu.sv
vvp npu_sim
```

The testbench loads ten 640-sample windows and compares both signed scores and
the predicted class with the integer reference. Simulation needs this directory
as its working directory so the relative memory file paths resolve.

## Use the interface

Write 640 signed bytes while `busy` is low. Assert `sample_we` with each address
from 0 through 639 and its corresponding sample. After loading the window,
pulse `start` for one clock. The scores and class are valid on the `done` pulse.
Class 0 represents normal rhythm and class 1 represents AFib/flutter. Ties go
to class 0. At a 100 MHz clock the FSM schedule predicts 481,348 compute cycles,
about 4.81 ms, excluding sample loading. Implementation timing is unverified.

## Regenerate the model data

```bash
python prepare_model.py /path/to/PPG_CNN_FPGA_Handoff.zip
```

This requires NumPy. The script uses an input step of 1/16 of a normalized PPG
unit and chooses power-of-two activation rescaling factors using the ten
exported windows. That is a bring-up calibration. It does not establish the
model's quantized accuracy on the full held-out dataset. Converted biases are
checked against a conservative 21-bit accumulator bound. The final two scores
share the same scale.

## Follow one calculation

For every dot product the FSM loads its bias, alternates reading an operand
pair and accumulating its product, then captures the final sum. Conv1 combines
ReLU, pairwise max pooling, and requantization. Conv2 combines ReLU and a running
sum for global average pooling. Its quantized average is stored for Linear.
The final layer saves the normal score first and compares it with the AFib
score on completion.
