"""Export ROMs and a bit-exact reference from Benine's handoff (requires NumPy)."""
import io
import json
import sys
from pathlib import Path
from zipfile import ZipFile

import numpy as np


def save_hex(path, values, bits):
    mask = (1 << bits) - 1
    width = (bits + 3) // 4
    path.write_text("".join(f"{int(value) & mask:0{width}x}\n"
                            for value in np.asarray(values).flat))


def convolve(inputs, weights, biases, dilation):
    padded = np.pad(inputs, ((0, 0), (0, 0), (2 * dilation, 2 * dilation)))
    windows = np.lib.stride_tricks.sliding_window_view(
        padded, 4 * dilation + 1, axis=-1
    )[..., ::dilation]
    return np.einsum("nctk,ock->not", windows, weights) + biases[None, :, None]


def quantize_bias(values, scale, terms):
    bias = np.rint(values / scale).astype(np.int64)
    low = bias - terms * 16256
    high = bias + terms * 16384
    if np.any(low < -(1 << 20)) or np.any(high >= (1 << 20)):
        raise ValueError("Bias and product bound exceed the signed 21-bit MAC")
    return bias


def shift_to_fit(maximum_sum, divisor):
    shift = 0
    while (maximum_sum + divisor // 2) // divisor > 127:
        divisor *= 2
        shift += 1
    return shift


def main(handoff):
    data = Path(__file__).resolve().parent / "data"
    data.mkdir(exist_ok=True)
    with ZipFile(handoff) as archive:
        def load(name):
            return np.load(io.BytesIO(archive.read(name)), allow_pickle=False)

        vectors = load("reference_test_vectors.npz")
        scales = json.loads(archive.read("int8_experimental/quantization_scales.json"))
        weights = [load(f"int8_experimental/network_{layer}_weight.npy").astype(np.int64)
                   for layer in (0, 3, 7)]
        real_biases = [load(f"network_{layer}_bias.npy").astype(np.float64)
                       for layer in (0, 3, 7)]

    # One integer step represents 1/16 of a normalized input unit.
    input_scale = 1 / 16
    input_codes = np.clip(np.rint(vectors["inputs"] / input_scale), -128, 127).astype(np.int64)
    scale1 = input_scale * scales["network.0.weight"]
    bias1 = quantize_bias(real_biases[0], scale1, 5)
    conv1 = np.maximum(convolve(input_codes[:, None, :], weights[0], bias1, 8), 0)
    maxpool = np.maximum(conv1[..., ::2], conv1[..., 1::2])
    shift1 = shift_to_fit(int(maxpool.max()), 1)
    divisor1 = 1 << shift1
    pooled = np.minimum((maxpool + divisor1 // 2) // divisor1, 127)

    scale2 = scale1 * divisor1 * scales["network.3.weight"]
    bias2 = quantize_bias(real_biases[1], scale2, 40)
    conv2 = np.maximum(convolve(pooled, weights[1], bias2, 16), 0)
    channel_sums = conv2.sum(axis=-1)
    shift2 = shift_to_fit(int(channel_sums.max()), 320)
    divisor2 = 320 << shift2
    averages = np.minimum((channel_sums + divisor2 // 2) // divisor2, 127)

    score_scale = scale2 * (1 << shift2) * scales["network.7.weight"]
    bias3 = quantize_bias(real_biases[2], score_scale, 16)
    scores = averages @ weights[2].T + bias3
    predicted = scores.argmax(axis=1)

    for name, values, bits in (
        ("weights", np.concatenate([array.ravel() for array in weights]), 8),
        ("biases", np.concatenate([bias1, bias2, bias3]), 21),
        ("samples", input_codes, 8),
        ("scores", scores, 21),
    ):
        save_hex(data / f"{name}.mem", values, bits)
    (data / "quant_params.vh").write_text(
        f"localparam integer CONV1_SHIFT = {shift1};\n"
        f"localparam integer GAP_DIVISOR = {divisor2};\n"
    )
    print(f"Conv1 requantization / {divisor1}, global average and requantization / {divisor2}")
    print(f"Final score scale: {score_scale:.12g}")
    for i, (pair, prediction, baseline) in enumerate(
        zip(scores, predicted, vectors["expected_predictions"])
    ):
        print(f"Window {i}: {pair.tolist()}, class {prediction}, float model {baseline}")


if __name__ == "__main__":
    main(sys.argv[1])
