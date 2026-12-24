# Basys 3 UART demonstration and laptop handoff

The complete top is `basys3_top`. It connects the existing trained NN core to
the Basys 3 USB-UART bridge, the rightmost seven-segment digit, and eight LEDs.
The NN weights are initialized from the supplied memory files. No retraining,
MNIST download, or PyTorch installation is required for the board demonstration.

Verified on 11 December 2026 with Vivado 2026.1: all four XSim sets passed,
the complete board design was placed/routed and a bitstream was generated.
Routed setup slack is +2.303 ns and hold slack +0.104 ns at 100 MHz. The board
wrapper plus NN uses 386 LUTs, 363 flip-flops, 1 DSP, and 37% block RAM. DRC
reported no errors, with three DSP input-pipelining recommendations. All 16
Python tests passed. A relocated source copy with spaces in its path also
passed all four XSim sets. **Physical board validation remains pending.**

## 1. Copy the project and prepare the laptop

Extract the supplied `FPGA_NN_basys3_uart.zip` and open PowerShell in its
`FPGA_NN` folder. Use the source files from this handoff, including the new UART
files; the original GitHub commit predates this interface.
Prefer a short extraction path such as `C:\FPGA_NN` to avoid Windows/Vivado
path-length limits. The project creation scripts also handle spaces in paths.

Install Python 3.10 or later and Vivado with **Artix-7 device support** for
`xc7a35tcpg236-1`. Install the Vivado cable drivers if Hardware Manager cannot
detect the board. Our verification uses Vivado 2026.1; other versions need a
fresh build and may produce different resource/timing results.

```powershell
py -m venv uart_env
.\uart_env\Scripts\python.exe -m pip install -r requirements_uart.txt
```

The host dependency is pyserial only. Run scripts from the extracted project
folder. Generated Vivado projects contain absolute paths, so **recreate the
project on the friend's laptop** using the following commands rather than
copying an old `.xpr` or the `fpga/build` folder.

## 2. Simulate and build in Vivado

```powershell
.\uart_env\Scripts\python.exe fpga\scripts\board.py --action simulate
.\uart_env\Scripts\python.exe fpga\scripts\board.py --action build
```

`build` runs the four simulation sets again, then synthesis, placement/routing,
and bitstream generation. To go directly through the full workflow, just run
the second command. The script requires successful testbench summaries and
nonnegative routed setup/hold slack before reporting a successful build.

If Vivado is not discovered automatically, add its executable or bin directory:

```powershell
.\uart_env\Scripts\python.exe fpga\scripts\board.py --action build --vivado 'D:\AMDDesignTools\2026.1\Vivado\bin\vivado.bat'
```

Generated outputs:

- Project: `fpga/build/board/mnist_uart_basys3/mnist_uart_basys3.xpr`.
- Programming file: `fpga/build/board/basys3_top.bit`.
- Evidence: `build_results.json`, `board_utilization.rpt`, `board_timing.rpt`,
  `board_drc.rpt`, and `console.log` in `fpga/build/board/`.

`results.json` describes the last action. `build_results.json` preserves the
successful implementation record across later create/simulate commands and
records source and bitstream SHA-256 hashes. Packaging rejects a changed bitstream.

To create the GUI project without running anything:

```powershell
.\uart_env\Scripts\python.exe fpga\scripts\board.py --action create
```

Open the generated project in Vivado. Design top: **basys3_top**. Simulation
top: **tb_basys3_uart** (sim_1). Other sets are sim_uart, sim_core, and
sim_arithmetic. Use **Run Simulation > Run Behavioral Simulation** to view
the selected testbench. Sim_1 accelerates UART baud for practical simulation;
the synthesized top retains 115200 baud. Sim_uart tests the real divider of 868.

## 3. Connect and program the board

1. Use a **data-capable micro-USB cable** on the board's USB-JTAG/UART connector
   (J4), turn the board on, and use USB power or the board's documented power
   configuration. The USB-A host connector is not the programming connection.
2. In Vivado, open **Hardware Manager > Open Target > Auto Connect**.
3. Select the Artix-7 device, choose **Program Device**, and select
   `fpga/build/board/basys3_top.bit`.
4. If the ZIP contains a verified `prebuilt/basys3_top.bit`, it can also be
   programmed directly into the same Basys 3 FPGA without rebuilding. This is
   an optional shortcut; rebuilding from source is useful for your presentation.
5. Press **button C** after programming. The seven-segment display starts blank.

This programs volatile FPGA configuration. Turning power off loses it; program
the `.bit` again after power-on. Programming nonvolatile configuration flash is
outside this demonstration.

## 4. Send an image from Python

Close serial terminals that might hold the COM port. Find the USB serial port:

```powershell
.\uart_env\Scripts\python.exe fpga\host\uart_client.py --list-ports
```

Replace COM5 with the detected USB serial port:

```powershell
.\uart_env\Scripts\python.exe fpga\host\uart_client.py --port COM5 --vector 0
.\uart_env\Scripts\python.exe fpga\host\uart_client.py --port COM5 --all-vectors
```

Vector 0 is an MNIST digit 7; the expected FPGA prediction is **7**. The
rightmost display should show 7. `--all-vectors` sends 23 images one at a time
and checks every returned prediction against the exported integer reference.
The final display holds the last prediction.

For a custom input, `--raw image.bin` accepts exactly 784 unsigned grayscale
bytes, row by row: black background 0, white digit 255, intermediate grayscale
values allowed. This is not a PNG/JPEG file; resizing, inversion and centering
must be performed before creating the raw bytes. The model was trained on MNIST
and handwritten inputs may differ from its training distribution.

To generate a packet offline without a board or pyserial:

```powershell
python fpga\host\uart_client.py --vector 0 --packet-out fpga\build\image0.packet
```

LED meanings:

| LED | Meaning |
|---|---|
| 0 | NN core busy (brief pulse, about 256 microseconds) |
| 1 | Receiving an image packet |
| 2 | A successful prediction is available |
| 3 | Packet error; cleared by a successful prediction or button C |
| 7:4 | Predicted digit as a four-bit binary number |

The display retains the last good result after a packet error. Button C clears
the result, abandons any partial image/inference, and returns to packet search.
Button bounce can cause several resets while pressed; release it before sending.

## Serial protocol

115200 baud, 8 data bits, no parity, one stop bit, LSB first; no RTS/CTS or
XON/XOFF flow control. Requests contain raw binary bytes, not ASCII hex strings.

```text
Request (788 bytes): A5 5A | 784 pixel bytes | checksum low | checksum high
checksum = sum(pixel bytes) modulo 65536

Response (4 bytes): 5A A5 | status | value
status 00: value is the predicted digit 00..09 (binary)
status 01: checksum mismatch; value 00
status 02: inter-byte timeout; value 00
status 03: UART framing error; value 00
status 04: core could not accept a pixel; value 00
```

Wait for a response before sending the next image. Bytes sent during NN
computation or response transmission are ignored. Headers inside the 784-byte
payload are treated as ordinary pixels. The 250 ms inter-byte timeout abandons
a partial packet and resets the core. Invalid packets never launch inference.
The additive checksum is lightweight error detection and does not detect every
possible multi-byte corruption.

At 115200 8N1, the 788-byte request takes about **68.4 ms** on the wire. Core
inference is **0.25619 ms** at 100 MHz, and the four-byte reply takes about
0.35 ms. Host round-trip measurements also include USB and operating-system
latency; use the core cycle count when reporting NN computation time.

## Verification and recovery

Icarus alternative (optional installation):

```powershell
python fpga\scripts\simulate_uart.py
python fpga\scripts\simulate.py --negative-tests
python -m unittest test_uart_client -v
```

UART tests use independent bit-level transmit/receive drivers, including false
starts, approximately +/-1.7% baud drift, a bad stop bit, and interrupted reset.
Board tests send real serialized images through the wrapper and check prediction,
display, checksum rejection, timeout, framing-error recovery, busy input rejection
and reset recovery. The original NN tests still check all intermediate values.

For no reply: verify board power/programming, COM port, 115200 setting and cable.
Press button C, close other serial apps, then run vector 0 again. After an
interrupted transfer, reset before retrying; the client does not resend
automatically. A visible model/label disagreement is not necessarily an RTL
fault: exported vector 8 has label 5 but both the trained model and correct RTL
predict 6. Check hardware against the expected model prediction first.

The automated build and simulations do not establish physical board success.
On the board, record all 23 returned predictions, cable/COM setup, resource and
routed timing reports, and a photo/video of the display for your project evidence.

## Pin references

Pins and 100 MHz clock are taken from the [Digilent Basys 3 Master XDC](https://github.com/Digilent/Basys3/blob/master/Resources/XDC/Basys3_Master.xdc).
FPGA UART RX is B18; FPGA UART TX is A18. The XDC targets the board's existing
USB-UART bridge; no additional external UART wiring is needed for this demo.
The [Basys 3 reference manual](https://digilent.com/reference/_media/basys3:basys3_rm.pdf)
documents the USB-JTAG/UART connector and board operation.
