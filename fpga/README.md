# Basys 3 MNIST inference core

For the complete UART board interface and instructions for another laptop, see
[BOARD_QUICKSTART.md](BOARD_QUICKSTART.md). `basys3_top` instantiates the core,
UART RX/TX, framed transaction controller and prediction display. The core-only
simulation and synthesis results below remain useful as the baseline.

Synthesizable Verilog implements the trained 784 -> 32 (ReLU) -> 10 -> argmax
network. `tb/tb_mnist_core.sv` checks the core against the existing Python
integer reference. The checkpoint, training code, and exported parameters
are unchanged.

## Run RTL simulation

To create the Basys 3 Vivado project and run both XSim testbenches:

```powershell
.\nn\Scripts\python.exe fpga\scripts\vivado_simulate.py
```

The runner discovers Vivado on PATH or under common Windows install locations.
For a different installation, pass `--vivado C:\path\to\Vivado\bin\vivado.bat`.
It validates and stages the original exports, creates or updates the project at
`fpga/build/vivado/mnist_basys3/mnist_basys3.xpr`, and runs these simulation sets:

- `sim_1`: `tb_mnist_core`, with every exported image and intermediate check.
- `sim_arithmetic`: `tb_mnist_arithmetic`, with the directed arithmetic checks.

The design top is `mnist_core`; the exact target is `xc7a35tcpg236-1`. The runner
generates the vector-count include file, adds memory files to the project, and
sets each simulation to run until the testbench finishes. It requires each PASS
summary and saves machine-readable results in `fpga/build/vivado/results.json`.
`--create-only` prepares the project without running simulation. `--build-dir`
selects a separate generated project directory.

Open the `.xpr` in Vivado and choose **Run Simulation > Run Behavioral Simulation**
to rerun the full core interactively. The default active simulation set is
`sim_1`. To run the arithmetic tests, make `sim_arithmetic` the active simulation
set in Simulation Sources first. The scripts explicitly select the active set
before each launch so that XSim uses the matching waveform setup.

Selected top-level and datapath signals are recorded in the simulation `.wdb`
files under each set's `behav/xsim` folder. Waveform configurations are saved
under `fpga/build/vivado/waveforms/`. Compile, elaborate, and simulation logs
remain in each simulation folder; the batch console is saved as
`fpga/build/vivado/console.log`. The project and generated results are ignored
by Git and can be regenerated from the checked-in scripts.

The Icarus Verilog runner remains available:

From the project root in PowerShell:

```powershell
.\nn\Scripts\python.exe fpga\scripts\simulate.py --negative-tests
```

The runner resolves source paths from its own location, validates every memory
file's length and word width, checks the manifest formats and checkpoint hash,
then stages copies under `fpga/build/sim/`. It generates the testbench's vector
count from the manifest, compiles both testbenches, and propagates failures via
a nonzero exit code. It never changes source memory files. Successful runs
produce `results.json` and compile/run logs in that ignored build directory.
No PyTorch import is needed by the runner itself; a normal Python 3 installation
also works for RTL simulation.

Icarus `iverilog` and `vvp` are needed. This machine has them under
`C:\oss-cad-suite\bin`, which the runner discovers automatically. It also adds
the suite's `lib` directory to the child process DLL search path on Windows.
Elsewhere, put both tools on PATH or specify:

```powershell
.\nn\Scripts\python.exe fpga\scripts\simulate.py --tool-dir C:\path\to\iverilog\bin
```

If missing, install/extract a Windows OSS CAD Suite release from
<https://github.com/YosysHQ/oss-cad-suite-build/releases> and pass its `bin`
directory. The runner does not install software. The original direct XSim CLI
path is also available, while the verified project-based workflow above is
recommended when using Vivado:

```powershell
.\nn\Scripts\python.exe fpga\scripts\simulate.py --simulator xsim --tool-dir C:\path\to\Vivado\bin
```

Memory filenames in the HDL are relative to the simulator's working directory.
The runner supplies that directory and the required files. To compile manually,
also generate `generated_vectors.vh` with `VECTOR_COUNT` and stage the memories;
using the runner avoids these manual steps.

## Architecture and cycle schedule

```text
pixel handshake -> registered normalization LUT -> normalized image RAM
                                                        |
weight ROMs -> registered operand selection -> signed 16x16 multiplier
                                                        |
bias ROMs -------------------------------> signed 48-bit accumulator
                                                        |
                       layer 1: ReLU/round/saturate -> hidden RAM
                       layer 2: signed streaming argmax -> prediction
```

There is one shared registered multiplier and one accumulator. The image RAM
and both weight ROMs use synchronous reads with block memory attributes. The
32-entry hidden RAM uses distributed storage and a registered read. Small bias
and lookup ROMs use automatic mapping. Output scores stream directly to argmax;
there is no need to store all ten scores in the synthesized core.

On input handshake edge E, the registered LUT reads the raw pixel. At E+1 its
normalized value is written to image RAM at the captured address. A new pixel
can be accepted every clock, including during the preceding pixel's write.

For each neuron, N is 784 in layer 1 and 32 in layer 2:

| State / operation | Clocks |
|---|---:|
| `BIAS_READ`: synchronous bias ROM read | 1 |
| `BIAS_LOAD`: initialize the accumulator | 1 |
| `RUN`: issue consecutive activation/weight reads | N |
| `DRAIN`: finish the final multiply and accumulation | 2 |
| `COMMIT`: store hidden activation or consume output score | 1 |

If operand read is issued at edge E, its multiplication is registered at E+1,
and its signed, extended product is added at E+2. Valid and last-product markers
follow those same stages. Bias loading occurs before any products arrive. The
last accumulation completes before `COMMIT`, and the multiplier pipeline is
empty before the next neuron begins.

After the last output commit, `RESULT` takes one clock to publish argmax and
pulse `done`. Measured accepted-start-to-done latency for every tested image:

```text
32 * (784 + 5) + 10 * (32 + 5) + 1 = 25,619 cycles
At a simulated 100 MHz clock: 256.19 microseconds
```

This excludes image loading. It is a simulated cycle count, not proof of
100 MHz timing closure on the FPGA.

## Core interface

All inputs are sampled on rising clock edges. Drive them early enough to meet
setup time; the testbench drives on falling edges.

| Port | Meaning |
|---|---|
| `clk` | Target 100 MHz clock |
| `rst` | Active-high synchronous reset; suppresses ready/busy while asserted |
| `pixel_data[7:0]` | Raw grayscale pixel |
| `pixel_valid`, `pixel_ready` | Transfer one pixel when both are high |
| `image_ready` | Complete normalized image is stored and start can be accepted |
| `start` | Assert for a clock when `image_ready` is high |
| `busy` | Inference is active |
| `done` | One-clock pulse with a valid prediction; busy is low |
| `predicted_digit[3:0]` | Digit 0..9, stable until the next result or reset |

Send exactly 784 pixels, row by row. Gaps in valid are allowed. `pixel_ready`
drops after the final accepted pixel, and `image_ready` rises after the pending
LUT write completes on the following edge. Wait for `image_ready` before start:
start on the final pixel handshake or while normalization is pending is ignored.
An early start does not discard already received pixels.

The core ignores start and rejects pixel writes while busy. After completion,
it can accept the next image without reset, including during the done cycle.
Start is a level sampled when ready; pulse it rather than leaving it high if
you want explicit control over subsequent launches. On reset, prediction and
control/valid registers clear; incomplete images and active computations are
abandoned. RAM contents are not reset. Validity tracking and full overwrites
prevent stale data from being used.

Simulation observation points are `dut.hidden_commit`, `dut.score_commit`,
`dut.neuron`, `dut.accumulator`, and `dut.hidden_value`. Sample at the rising
edge before nonblocking updates. The actual datapath's commits are checked;
no simulation-only duplicate inference engine is used.

## Verification results

On 4 November 2026, Vivado XSim 2026.1 passed both simulation sets in the generated
Basys 3 project: all 23 exported vectors, 25 complete inferences including reset
recovery, all intermediate comparisons, and 20 directed arithmetic checks.
Latency was 25,619 clocks per inference, consistent with Icarus. XSim compile,
elaboration, and simulation logs contained no warnings or errors. An optional
board-definition warning on project reopen concerns an unset board-part name;
the FPGA part is explicitly selected and no board definition is needed for
behavioral simulation. This run performed no synthesis or board programming.

Verified with Icarus Verilog 14.0 development build from the installed OSS CAD
Suite:

- All 23 exported vectors matched at all 32 first-layer accumulators, 32 hidden
  activations, 10 output scores, and final prediction.
- 25 complete inferences passed: all vectors plus two reset-recovery reruns.
- Input bubbles, early/final-handshake starts, extra pixels with start, start
  and pixel writes while busy, repeated images without reset, prediction
  stability, and one-cycle done behavior passed.
- Reset during a pending input write and during each layer's active MAC pipeline
  passed, followed by successful inference.
- 20 directed activation/argmax checks passed: negative and extreme inputs,
  rounding boundaries, saturation, all-negative scores, and ties.
- `--negative-tests` deliberately injects a score mismatch, X reference, missing
  parameter file, and short timeout into staged assets. Each was detected with
  a nonzero exit status. All staged assets are restored afterward.
- Icarus compilation produced no warnings. The four existing Python reference
  tests also passed.

The testbench compares predictions with the integer model, not MNIST labels.
For example, test image 8 is labeled 5 but the model predicts 6; a matching RTL
prediction of 6 is correct hardware behavior.

## Synthesis

Vivado 2026.1 core-only out-of-context synthesis passed on 4 November 2026
for `xc7a35tcpg236-1`, using a 10 ns clock constraint. Reproduce it with:

```powershell
vivado -mode batch -source fpga/scripts/synth.tcl
```

For this machine, if Vivado is not on PATH:

```powershell
& 'C:\AMDDesignTools\2026.1\Vivado\bin\vivado.bat' -mode batch -source fpga/scripts/synth.tcl
```

It writes utilization, synthesis timing, DRC, and a checkpoint under
`fpga/build/synth`. It does not assign board pins or generate a bitstream.

| Resource | Used | Available | Utilization |
|---|---:|---:|---:|
| Slice LUTs (Vivado combined count) | 236 | 20,800 | 1.13% |
| Flip-flops | 155 | 41,600 | 0.37% |
| DSP48E1 | 1 | 90 | 1.11% |
| Block RAM tiles (36 Kb equivalents) | 18.5 | 50 | 37.00% |

Block memory consists of 16 RAMB36E1 and 5 RAMB18E1 primitives. Vivado absorbed
both the registered multiplier and the 48-bit accumulator into one DSP48E1.
The synthesis command reported no errors or critical warnings. Estimated
register-to-register timing at 100 MHz has +3.800 ns worst setup slack and
+0.227 ns worst hold slack. These are synthesis estimates; placement and routing
must confirm timing after board integration. External core inputs and outputs
have no interface delay constraints in this isolated check.

The report stage warns that the out-of-context clock source is unspecified and
that some connectivity DRCs cannot run in this mode. The DRC report also flags
unset board configuration-voltage properties and recommends DSP input pipeline
registers (A, B, and C). Board configuration properties belong in the forthcoming
board constraints. Additional DSP pipeline stages would require matching control
changes and new simulation; they are an optimization option rather than proof
of a functional failure. See `build/synth/utilization.rpt`,
`synthesis_timing.rpt`, `synthesis_drc.rpt`, and `mnist_core_synth.dcp`.

This isolated core run did not include placement/routing. The complete UART
board design subsequently passed implementation at 100 MHz on 11 December 2026;
see BOARD_QUICKSTART.md and `build/board/build_results.json`. Physical board
testing remains pending.

An additional Yosys 7-series mapping check is available without Vivado:

```powershell
.\nn\Scripts\python.exe fpga\scripts\simulate.py --negative-tests --synth-yosys
```

The script uses legacy ABC because this installed Windows Yosys 0.69+136
development build crashes in its default ABC9 XAIGER2 backend. The mapped core
uses **1 DSP48E1**, **25 RAMB18E1**, **432 LUT2..LUT6 cells**, **251 flip-flops**,
and **3 RAM32M** distributed-memory primitives. These are Yosys mapping counts,
not Vivado utilization or placed/routed results. The mapper emits primitive-port
resize notices while normalizing its generic block-memory templates to the
RAMB18E1 port widths; these concern generated primitive ports, not truncation of
the HDL's 32-bit products/48-bit accumulators. Final structural checks report
zero problems. The Yosys log and mapped netlists are retained in the build folder.
No clock frequency is established by that check. Mapped-netlist simulation is
pending: the bundled Yosys `cells_sim.v` has timing-only RAMB18E1 declarations
without functional memory behavior, so that library produces unknown data.
Use the corresponding functional AMD UNISIM models for a netlist simulation;
the successful 23-vector regression above is RTL simulation.

The complete board layer is now available in `rtl/basys3_top.v`, `uart_rx.v`,
`uart_tx.v` and `mnist_uart.v`, with pin constraints in
`constraints/basys3_uart.xdc`. Run `python fpga/scripts/board.py --action build`
from the repository root to simulate and implement the complete board design.
Its generated results and reports live under `build/board`, separately from
the core-only results here. Follow BOARD_QUICKSTART.md for physical board checks.

## Python reference and export

Generate parameters, run the full MNIST test set, and export simulation vectors:

```powershell
.\nn\Scripts\python.exe fixed_point.py
.\nn\Scripts\python.exe -m unittest test_fixed_point -v
```

No retraining is needed. Defaults use `mnist_784_32_10.pt` and write to
`fpga/export`. `--checkpoint`, `--data-dir`, `--output-dir`, and `--vectors`
are available. The exporter rejects weight overflow rather than silently
clipping weights. These exports are consumed directly by the Verilog core and
testbench described above. The board wrapper uses these same exports; physical
board validation remains pending.

## Arithmetic contract

All arithmetic is signed unless explicitly stated. A value with F fractional
bits represents integer / 2^F. Python uses int64 to compute exact integer
results and checks 48-bit bounds; the eventual RTL must use the widths below.

| Value | Width | Fractional bits |
|---|---:|---:|
| Incoming pixel | 8 unsigned | 0 |
| Normalized input LUT output | 16 signed | 14 |
| Layer 1 and 2 weights | 16 signed | 14 |
| Layer 1 bias and accumulator | 48 signed | 28 |
| Hidden activation | 16 signed, nonnegative | 8 |
| Layer 2 bias, accumulator, and output score | 48 signed | 22 |

Parameter quantization is `floor(real_value * 2^F + 0.5)`: nearest rounding,
with exact halves toward positive infinity. Biases are quantized directly at
their layer's accumulator scale, not at the weight scale.

For every image:

1. Read 784 raw bytes in row order. For each byte p, look up
   `input_lut[p] = (p * 16384 + 127) // 255`. Thus black maps to 0 and white
   maps to 16384, approximating the training normalization p/255 without
   division in hardware.
2. For hidden neuron j, initialize a 48-bit accumulator with `fc1_biases[j]`.
   Add all 784 signed products `input_lut[p[i]] * fc1_weights[j,i]`.
   Each 16-by-16 product needs 32 signed bits and must be sign-extended
   to 48 bits before addition.
3. Apply ReLU, add 524288, shift right by 20, and saturate to 32767:
   `h[j] = min(32767, (max(0, accumulator) + 524288) >> 20)`.
4. For digit k, initialize with `fc2_biases[k]` and add the 32 products
   `h[j] * fc2_weights[k,j]` using the same product sign extension.
   Keep the full signed 48-bit result. Do not apply ReLU or another rescale
   to output scores; they all have the same scale.
5. Compare signed scores, returning the index of the largest. On ties,
   keep the lowest digit (update the winner only on a strict `>` comparison).

The exporter proves a conservative absolute bound on every partial sum:
`abs(bias) + max_input * sum(abs(weights))`. Layer 1 uses max_input=16384;
layer 2 uses max_input=32767. It includes rounding headroom for layer 1.
It also bounds the hidden activation across *every* valid image using the
sum of positive weights. See `export/validation.json` for actual values.
These checks concern arithmetic widths, not synthesis resource use or timing.

## Memory layout

Memory files contain one hex word per line, without prefixes or headers.
Signed words use two's complement. Use 16-bit ROMs for weights/LUT and
48-bit ROMs for biases. In Vivado, include the memory files as project sources
and use the synchronous ROM module in `rtl/mnist_sync_rom.v`.

| File | Words | Address |
|---|---:|---|
| `input_lut.mem` | 256 | pixel byte |
| `fc1_weights.mem` | 25088 | hidden_neuron * 784 + pixel_index |
| `fc1_biases.mem` | 32 | hidden_neuron |
| `fc2_weights.mem` | 320 | digit * 32 + hidden_neuron |
| `fc2_biases.mem` | 10 | digit |

`export/manifest.json` records the formats, ordering, source checkpoint SHA-256,
and vector descriptions. `export/validation.json` records accuracy, prediction
disagreements, saturation counts, and bounds. Evaluation reads the exported
memory files back before running, verifying encoding and layout.

## Simulation vectors

By default, the first 20 MNIST test images plus all-zero, all-white, and
checkerboard images are exported. Files in `export/vectors` concatenate
vectors in manifest order. Address each as `vector_index * values_per_vector
+ value_index`.

| File | Values per vector | Word width |
|---|---:|---:|
| `pixels.mem` | 784 | 8 unsigned |
| `fc1_accumulators.mem` | 32 | 48 signed |
| `hidden.mem` | 32 | 16 signed |
| `scores.mem` | 10 | 48 signed |
| `predictions.mem` | 1 | 4 unsigned |

Expected predictions are fixed-point model outputs, not ground-truth labels.
Labels for MNIST vectors are recorded separately in the manifest. The RTL
testbench compares all intermediate integer results exactly.
The Python tests independently replay every exported vector using serial MAC
loops, checking each partial sum, intermediate result, and argmax.
