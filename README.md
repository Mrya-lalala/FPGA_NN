# MNIST digit classifier

Fully connected network: **784 inputs → 32 neurons with ReLU → 10 output logits → argmax digit**.
There are 25,450 trainable parameters, including biases. Flatten each 28 × 28
grayscale image in row order and scale pixel values from 0–255 to 0–1.
Training uses cross-entropy on raw logits; prediction uses `argmax(dim=1)`.

The trained checkpoint and FPGA memory exports are included in this repository.
MNIST downloads, the local Python environment, and generated FPGA build files
are excluded from version control.

For a fresh checkout, install Python 3.10 or newer and create the environment:

```powershell
python -m venv nn
.\nn\Scripts\python.exe -m pip install -r requirements.txt
```

HDL simulation also requires Icarus Verilog; see [fpga/README.md](fpga/README.md)
for installation and simulator options.

Run from this directory in PowerShell using the existing environment:

```powershell
.\nn\Scripts\python.exe model.py train --epochs 10
.\nn\Scripts\python.exe model.py evaluate
.\nn\Scripts\python.exe model.py predict --index 0
```

Missing MNIST files download automatically into `data/`. Training uses 55,000
training images and 5,000 validation images. The checkpoint with the best
validation accuracy is saved to `mnist_784_32_10.pt`, then evaluated on the
separate 10,000-image test set. `evaluate` and `predict` require that checkpoint.
Use `--checkpoint`, `--data-dir`, `--batch-size`, `--lr`, and `--seed` to customize.

Use the model from Python:

```python
import torch
from model import restore

model = restore("mnist_784_32_10.pt", torch.device("cpu"))
# images: normalized float tensor of shape [N, 784] or [N, 1, 28, 28]
digits = model.predict(images)
```

For the Basys 3 fixed-point reference, weight export, and hardware arithmetic
specification, see [fpga/README.md](fpga/README.md). Run:

```powershell
.\nn\Scripts\python.exe fixed_point.py
.\nn\Scripts\python.exe -m unittest test_fixed_point -v
```

The Verilog inference core and self-checking testbenches are implemented.
Run the RTL simulation, including deliberate failure-detection tests:

```powershell
.\nn\Scripts\python.exe fpga\scripts\simulate.py --negative-tests
```

All 23 exported vectors match the integer reference at every checked stage.
Simulation latency is 25,619 cycles (256.19 microseconds at 100 MHz), excluding
image loading. UART, Vivado timing closure, and board integration remain pending.
