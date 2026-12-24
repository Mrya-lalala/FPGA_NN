"""Protocol tests without PyTorch, pyserial, or physical hardware."""
import unittest
from unittest.mock import patch
from pathlib import Path
import sys
import types
from fpga.host import uart_client
from fpga.host.uart_client import build_packet, read_response, transact, load_vector, ProtocolError


class Port:
    def __init__(self, response=b""):
        self.response = bytearray(response)
        self.written = bytearray()
        self.timeout = .1
    def read(self, count):
        result = bytes(self.response[:1]); del self.response[:1]
        return result
    def write(self, value):
        self.written.extend(value); return len(value)
    def flush(self):
        pass


class UARTClientTests(unittest.TestCase):
    def test_packet_has_header_and_little_endian_wrapping_checksum(self):
        pixels = bytes([255])*784
        packet = build_packet(pixels)
        self.assertEqual(len(packet), 788)
        self.assertEqual(packet[:2], b"\xa5\x5a")
        self.assertEqual(packet[2:786], pixels)
        self.assertEqual(packet[-2:], (255*784 % 65536).to_bytes(2,"little"))

    def test_rejects_incomplete_and_extra_pixel_data(self):
        for size in (0,783,785):
            with self.assertRaises(ValueError): build_packet(bytes(size))

    def test_response_resynchronizes_noise_and_fragmented_reads(self):
        self.assertEqual(read_response(Port(b"noise\x5a\x5a\xa5\x00\x07"), .1),7)

    def test_errors_and_invalid_digits_are_rejected(self):
        for status in (1,2,3,4,255):
            with self.assertRaises(ProtocolError):
                read_response(Port(bytes([0x5a,0xa5,status,0])), .1)
        with self.assertRaises(ProtocolError): read_response(Port(b"\x5a\xa5\x00\x0a"), .1)

    def test_missing_or_truncated_response_times_out(self):
        with self.assertRaises(TimeoutError): read_response(Port(b"\x5a\xa5\x00"), .001)

    def test_response_bounds_a_blocking_port_and_restores_timeout(self):
        class BlockingPort(Port):
            def read(self, count):
                if self.timeout is None or self.timeout > .05:
                    raise AssertionError("Read is not bounded by the response deadline")
                return super().read(count)
        port=BlockingPort(b"\x5a\xa5\x00\x07"); port.timeout=None
        # Large monotonic values expose cancellation rounding when computing
        # deadline - now before the next timer tick on Windows.
        with patch.object(uart_client.time,"monotonic",return_value=1000000.0):
            self.assertEqual(read_response(port,.05),7)
        self.assertIsNone(port.timeout)

    def test_transact_sends_exactly_one_packet(self):
        port=Port(b"\x5a\xa5\x00\x02")
        self.assertEqual(transact(port,bytes(784),.1),2)
        self.assertEqual(bytes(port.written),build_packet(bytes(784)))

    def test_exported_image_is_available_without_torch(self):
        pixels, expected, label = load_vector(0,Path(__file__).parent / "fpga/export")
        self.assertEqual((len(pixels),expected,label),(784,7,7))
        with self.assertRaises(ValueError): load_vector(-1,Path(__file__).parent / "fpga/export")

    def test_port_listing_does_not_require_model_exports(self):
        serial = types.ModuleType("serial")
        tools = types.ModuleType("serial.tools")
        tools.list_ports = types.SimpleNamespace(comports=lambda: [])
        with patch.dict(sys.modules, {"serial":serial,"serial.tools":tools}), \
             patch.object(sys,"argv",["uart_client.py","--list-ports"]), \
             patch.object(uart_client,"EXPORT",Path("missing-exports-for-port-list-test")):
            uart_client.main()


if __name__ == "__main__":
    unittest.main()
