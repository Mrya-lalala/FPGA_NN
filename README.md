# Basys 3 FPGA Neural Network Inference Accelerator

End-to-end hardware–software co-design for handwritten digit classification (MNIST) on a **Xilinx Artix-7 Basys 3 FPGA (`xc7a35tcpg236-1`)**: PyTorch training, bit-exact 16-bit fixed-point quantization with formal overflow/saturation checks, a serial single-MAC **Verilog** inference core, a framed **UART** host interface, **4 SystemVerilog self-checking testbenches**, and a **Vivado 2026.1** routed 100 MHz bitstream.

---

## Key Verified Results

| Metric | Result | Source |
|---|---|---|
| **Network Topology** | `784 → 32 (ReLU) → 10 → argmax` (`25,450` params) | `model.py`, `fpga/export/manifest.json` |
| **Test Accuracy (10,000 MNIST images)** | **96.02%** float32 · **96.03%** fixed-point (`1` disagreement / 10,000) | `fpga/export/validation.json` |
| **Fixed-Point Arithmetic** | `16-bit` Q2.14 inputs/weights, `16-bit` Q8.8 hidden, `48-bit` accumulators (proven 0 overflow & 0 saturation) | `fixed_point.py`, `fpga/export/validation.json` |
| **Inference Core Latency** | **25,619 cycles** (**256.19 µs @ 100 MHz**, excluding UART I/O) | `fpga/tb/tb_mnist_core.sv` |
| **RTL Verification Parity** | **23 / 23** vectors (20 MNIST + 3 synthetic) bit-exact at every stage (`Icarus Verilog` & `Vivado XSim`) | `fpga/scripts/simulate.py` |
| **Routed Timing (`100 MHz`, Vivado 2026.1)** | **WNS `+2.303 ns`** · **WHS `+0.104 ns`** · **0 / 1,551** failing endpoints | `prebuilt/board_timing.rpt` |
| **Routed Utilization (`basys3_top`)** | **386 Slice LUTs (1.86%)** · **363 FFs (0.87%)** · **1 DSP48E1 (1.11%)** · **18.5 BRAM tiles (37.0%)** | `prebuilt/board_utilization.rpt` |

> **Hardware Status:** RTL simulation, Vivado 2026.1 synthesis, place-and-route, 100 MHz timing closure, and bitstream generation (`prebuilt/basys3_top.bit`) all pass (`prebuilt/build_results.json`). Physical on-board bench testing is the next step.

---

## System Architecture

```text
  Host PC (Python)                     Xilinx Artix-7 Basys 3 (100 MHz)
┌──────────────────────┐   115200 8N1  ┌─────────────────────────────────────────────┐
│ fpga/host/           │ ── UART TX ─▶ │ uart_rx ──▶ mnist_uart (packet framing &    │
│ uart_client.py       │               │             checksum) ──▶ mnist_core        │
│                      │ ◀─ UART RX ── │ uart_tx ◀──  ┌────────────────────────────┐ │
│ Sends 784-byte frame │               │              │ Single DSP48E1 MAC Engine  │ │
│ + checksum; receives │               │              │ + Sync Weight/Bias ROMs    │ │
│ predicted digit      │               │              │ + Q8.8 ReLU + Argmax       │ │
└──────────────────────┘               │              └────────────────────────────┘ │
                                       └─────────────────────────────────────────────┘
```

* **Quantization & Reference (`fixed_point.py`):** Converts trained PyTorch weights/biases into two's-complement `.mem` ROM tables (`Q2.14` inputs/weights, `Q8.8` hidden activations, `48-bit` accumulators with round-to-nearest-up right shift by 20). Analytically bounds partial sums to confirm zero accumulator overflow and zero hidden-layer saturation across the entire 10,000-image test set.
* **Serial Inference Core (`fpga/rtl/mnist_core.v`):** Time-multiplexes a single `DSP48E1` multiply-accumulate unit across FC1 (`784×32`) and FC2 (`32×10`), backed by synchronous BRAM ROMs (`mnist_sync_rom.v`), ReLU/shift quantization (`mnist_activation.v`), and signed tie-breaking argmax (`mnist_argmax.v`).
* **UART Board Wrapper (`fpga/rtl/basys3_top.v`, `mnist_uart.v`, `uart_rx.v`, `uart_tx.v`):** Implements framed host-to-FPGA pixel streaming with wrapping checksum verification, status/error responses, and board pin constraints (`fpga/constraints/basys3_uart.xdc`).

---

## Repository Structure

```text
.
├── model.py                       # PyTorch 784→32→10 MLP training, evaluation & prediction
├── fixed_point.py                 # Bit-exact integer reference, overflow proofs & .mem exporter
├── mnist_784_32_10.pt             # Trained float32 checkpoint (96.02% test accuracy)
├── test_fixed_point.py            # Fixed-point & export unit tests
├── test_uart_client.py            # Host UART framing, checksum & timeout unit tests
├── fpga/
│   ├── rtl/                       # Synthesizable Verilog RTL (core, ROM, ReLU, argmax, UART, top)
│   ├── tb/                        # 4 SystemVerilog self-checking testbenches
│   ├── constraints/               # Basys 3 XDC pin & 100 MHz clock constraints
│   ├── host/uart_client.py        # Python UART packet sender & receiver
│   ├── export/                    # Quantized .mem ROMs, manifest.json, validation.json, 23 vectors
│   ├── scripts/                   # Simulation (Icarus / XSim) & Vivado TCL/Python build scripts
│   ├── README.md                  # Detailed hardware arithmetic & verification specification
│   └── BOARD_QUICKSTART.md        # Step-by-step Basys 3 Vivado build & programming guide
├── prebuilt/                      # Routed basys3_top.bit + Vivado timing/utilization/DRC/CDC reports
└── output/pdf/                    # Basys 3 architecture study guide & project brief PDFs
```

---

## Quickstart & Verification

### 1. Python Environment & Unit Tests
```bash
python3 -m venv .venv
source .venv/bin/activate          # Windows PowerShell: .\.venv\Scripts\Activate.ps1
pip install -r requirements.txt -r requirements_uart.txt

# Run fixed-point reference & UART host client tests
python3 -m unittest test_fixed_point test_uart_client -v
```

### 2. Train / Evaluate & Regenerate Fixed-Point Exports
```bash
python3 model.py evaluate
python3 fixed_point.py
```

### 3. RTL Simulation (Icarus Verilog or Vivado XSim)
```bash
# Core + arithmetic self-checking benches (includes deliberate negative failure-detection tests)
python3 fpga/scripts/simulate.py --negative-tests

# UART protocol & top-level Basys 3 simulation
python3 fpga/scripts/simulate_uart.py

# Vivado XSim project creation & simulation
python3 fpga/scripts/vivado_simulate.py
```

### 4. Vivado Synthesis, Bitstream & Basys 3 Board Workflow
See [fpga/BOARD_QUICKSTART.md](fpga/BOARD_QUICKSTART.md) for programming `prebuilt/basys3_top.bit`, rebuilding from scratch in Vivado 2026.1, and running live UART inference via `fpga/host/uart_client.py`. For the complete arithmetic, ROM layout, and timing specification, see [fpga/README.md](fpga/README.md).
