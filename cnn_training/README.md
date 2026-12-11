# CNN training

| File | Contents |
|---|---|
| `VitalDB_PPG_CNN_Training.ipynb` | Training notebook: PPG windows from the VitalDB dataset, preprocessing, model training and evaluation |
| `PPG_CNN_FPGA_Handoff.zip` | Exported model for the hardware: FP32 weights, experimental INT8 weights and scales, reference test vectors, `model_config.json` |

Model ("Dilated PPG CNN", from `model_config.json` in the handoff):

- Input: one 10-second PPG window at 64 Hz (640 samples), Butterworth 0.5–4 Hz band-pass, per-window z-score
- Layers: dilated Conv1D (8 channels) → ReLU → max pool → dilated Conv1D (16 channels) → ReLU → global average pooling → linear (2 classes)
- 738 parameters; classes **Normal** and **AFIB/AFL**
- Test accuracy 72.4 % (FP32), 72.3 % with INT8 weights; 99.9 % prediction agreement between the two

The handoff is converted into memory files for the hardware by [`../npu/prepare_model.py`](../npu/prepare_model.py):

```text
python prepare_model.py ../cnn_training/PPG_CNN_FPGA_Handoff.zip
```
