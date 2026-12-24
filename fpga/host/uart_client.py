"""Send one 28x28 image to the Basys 3 UART classifier (115200 baud, 8N1)."""
import argparse
import json
from pathlib import Path
import time

EXPORT = Path(__file__).resolve().parents[1] / "export"
ERRORS = {1: "image checksum mismatch", 2: "partial-image timeout",
          3: "UART framing error", 4: "core input not ready"}


class ProtocolError(RuntimeError):
    pass


def build_packet(pixels):
    pixels = bytes(pixels)
    if len(pixels) != 784:
        raise ValueError(f"Image must contain exactly 784 bytes; got {len(pixels)}")
    return b"\xa5\x5a" + pixels + (sum(pixels) & 0xffff).to_bytes(2, "little")


def read_response(port, timeout=3.0):
    if timeout <= 0:
        raise ValueError("Response timeout must be positive")
    deadline = time.monotonic() + timeout
    header = 0
    payload = bytearray()
    original_timeout = port.timeout
    try:
        while True:
            # Clamp cancellation rounding at large monotonic timestamps.
            remaining = min(timeout,deadline-time.monotonic())
            if remaining <= 0:
                break
            # A pyserial port may otherwise block forever (timeout=None).
            port.timeout = remaining if original_timeout is None else min(original_timeout,remaining)
            value = port.read(1)
            if not value:
                if original_timeout == 0:
                    time.sleep(min(.001,remaining))
                continue
            byte = value[0]
            if header == 0:
                header = 1 if byte == 0x5a else 0
            elif header == 1:
                header = 2 if byte == 0xa5 else (1 if byte == 0x5a else 0)
            else:
                payload.append(byte)
                if len(payload) == 2:
                    status, digit = payload
                    if status:
                        raise ProtocolError(f"FPGA error {status}: {ERRORS.get(status, 'unknown status')}")
                    if digit > 9:
                        raise ProtocolError(f"Invalid predicted digit: {digit}")
                    return digit
    finally:
        port.timeout = original_timeout
    raise TimeoutError("No complete FPGA reply. Check COM port, baud and bitstream; "
                       "press button C before retrying an interrupted transfer.")


def transact(port, pixels, timeout=3.0):
    packet = build_packet(pixels)
    if port.write(packet) != len(packet):
        raise ProtocolError("Serial write was incomplete; reset the board before retrying")
    port.flush()
    return read_response(port, timeout)


def load_vector(index, export_dir=EXPORT):
    export_dir = Path(export_dir)
    manifest = json.loads((export_dir / "manifest.json").read_text())
    if not 0 <= index < len(manifest["vectors"]):
        raise ValueError(f"Vector index must be 0..{len(manifest['vectors'])-1}")
    words = (export_dir / "vectors/pixels.mem").read_text().splitlines()
    if len(words) != len(manifest["vectors"])*784:
        raise ValueError("Invalid exported pixel memory length")
    pixels = bytes(int(word,16) for word in words[index*784:(index+1)*784])
    entry = manifest["vectors"][index]
    return pixels, entry["prediction"], entry.get("label")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", help="e.g. COM5 on Windows or /dev/ttyUSB1 on Linux")
    parser.add_argument("--list-ports", action="store_true")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--vector", type=int, default=None, help="Exported image index (default 0)")
    source.add_argument("--all-vectors", action="store_true", help="Check all exported images")
    source.add_argument("--raw", type=Path, help="Raw 784-byte grayscale image, row-major")
    parser.add_argument("--export-dir", type=Path, default=EXPORT)
    parser.add_argument("--timeout", type=float, default=3.0)
    parser.add_argument("--packet-out", type=Path, help="Write a packet without needing a serial port")
    args = parser.parse_args()
    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    if args.list_ports:
        try:
            from serial.tools import list_ports
        except ImportError:
            parser.error("Install the UART dependency: python -m pip install -r requirements_uart.txt")
        for item in list_ports.comports():
            print(f"{item.device}: {item.description}")
        return
    if args.all_vectors:
        count = len(json.loads((args.export_dir / "manifest.json").read_text())["vectors"])
        images = [(i, *load_vector(i,args.export_dir)) for i in range(count)]
    elif args.raw:
        images = [(str(args.raw),args.raw.read_bytes(),None,None)]
    else:
        index = args.vector if args.vector is not None else 0
        images = [(index,*load_vector(index,args.export_dir))]
    for _,pixels,_,_ in images:
        build_packet(pixels)
    if args.packet_out:
        if len(images) != 1:
            parser.error("--packet-out requires a single image")
        args.packet_out.parent.mkdir(parents=True,exist_ok=True)
        args.packet_out.write_bytes(build_packet(images[0][1]))
        print(f"Wrote 788-byte packet: {args.packet_out}")
        return
    try:
        import serial
    except ImportError:
        parser.error("Install the UART dependency: python -m pip install -r requirements_uart.txt")
    if not args.port:
        parser.error("Use --port COMx, --list-ports, or --packet-out <file>")
    mismatches = 0
    with serial.Serial(args.port, baudrate=115200, bytesize=serial.EIGHTBITS,
                       parity=serial.PARITY_NONE, stopbits=serial.STOPBITS_ONE,
                       timeout=.1, write_timeout=3, xonxoff=False, rtscts=False, dsrdtr=False) as port:
        time.sleep(.1)
        port.reset_input_buffer()
        for index,pixels,expected,label in images:
            start = time.monotonic()
            predicted = transact(port,pixels,args.timeout)
            elapsed = (time.monotonic()-start)*1000
            print(f"Image {index}: FPGA={predicted}, expected model={expected}, label={label}, "
                  f"round trip={elapsed:.1f} ms")
            if expected is not None and predicted != expected:
                mismatches += 1
    if mismatches:
        raise ProtocolError(f"{mismatches} predictions differ from the exported fixed-point reference")
    print(f"Completed {len(images)} image(s). Hardware predictions matched all available reference values.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, ProtocolError, TimeoutError) as error:
        raise SystemExit(f"ERROR: {error}") from None
