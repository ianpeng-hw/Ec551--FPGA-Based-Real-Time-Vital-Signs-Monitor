# INT8 PPG CNN Accelerator

This EC551 accelerator runs a trained 1D CNN on a preprocessed PPG window.
It accepts 640 signed INT8 samples representing 10 seconds of PPG at 64 Hz
and returns two class scores and a predicted class. Class `0` is normal
rhythm and class `1` is AFib/atrial flutter.

## Design

One shared MAC runs both dilated convolution layers and the final linear
layer. It multiplies signed 8-bit activations and weights and accumulates
the products and bias in a signed 21-bit register.

| Stage | Output |
|---|---|
| Conv1, ReLU, and max pooling | 8 channels × 320 values |
| Conv2, ReLU, and global average pooling | 16 feature values |
| Linear classifier | 2 signed class scores |

The controller sequences operand reads, accumulation, and result storage.
The two scores share a scale, so the classifier selects the larger score
directly. Ties select class `0`.

## Files

| File | Purpose |
|---|---|
| `npu.v` | Accelerator top level, controller, and intermediate storage |
| `mac.v` | Shared signed multiplier and accumulator |
| `tb_npu.sv` | Self-checking testbench for 10 exported PPG windows |
| `prepare_model.py` | Converts the model handoff into memory files and generates fixed-point reference scores |
| `data/` | Weights, converted biases, scaling constants, test windows, and expected scores |

## Run the simulation

Open a terminal in `ec551_npu` so the relative paths to `data/` resolve.
With Vivado's simulator tools on your `PATH`, run:

```text
xvlog -sv -i . mac.v npu.v tb_npu.sv
xelab tb_npu -s npu_sim
xsim npu_sim -R
```

**Verified in Vivado Simulator 2026.1.** All 10 windows passed. Both RTL
scores and the predicted class matched the fixed-point software reference
for every window. Each inference took **481,348 compute cycles**, equivalent
to **4.81 ms at 100 MHz**, excluding input loading. Physical FPGA timing
and live sensor integration have yet to be verified for the accelerator.

## Use the accelerator

1. While `busy` is low, write the 640 signed INT8 samples through
   `sample_in`, using `sample_addr` from `0` through `639` and asserting
   `sample_we` for each write.
2. Deassert `sample_we` and pulse `start` for one clock.
3. When `done` goes high, read `normal_score`, `afib_score`, and
   `predicted_class`.

The input window must already be filtered, normalized, and quantized.
The current testbench uses prerecorded windows from the model handoff.

## Regenerate the data

The generated files are included, so this step is only needed when changing
the model, quantization settings, or test vectors. The script requires NumPy.

```bash
python prepare_model.py /path/to/PPG_CNN_FPGA_Handoff.zip
```

The exported test windows were also used to select activation scales for
this implementation. The simulation results verify agreement with the
fixed-point reference on those windows. Full held-out quantized-model
accuracy has yet to be measured.

The trained model and reference windows come from Oumelbenine Tayeb's CNN
handoff. The initial RTL and model preparation script were developed with
AI assistance.
