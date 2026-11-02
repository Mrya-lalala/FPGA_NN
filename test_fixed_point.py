"""Arithmetic edge cases and an independent serial-MAC check of exported vectors."""

import tempfile
import unittest
from pathlib import Path

import torch

from fixed_point import PARAM_LAYOUT, bounds, infer, quantize, read_mem, round_shift, write_mem


class FixedPointTests(unittest.TestCase):
    def test_rounding_signed_half_cases(self):
        self.assertEqual(round_shift(torch.tensor([-7, -6, -5, -2, 2, 5, 6, 7]), 2).tolist(),
                         [-2, -1, -1, 0, 1, 1, 2, 2])
        self.assertEqual(quantize(torch.tensor([-1.5, -0.5, 0.5, 1.5]), 0, 16, "test").tolist(),
                         [-1, 0, 1, 2])
        with self.assertRaises(ValueError):
            quantize(torch.tensor([2.0]), 14, 16, "overflow")

    def test_signed_hex_round_trip(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "values.mem"
            for bits in (16, 48):
                values = torch.tensor([-(1 << (bits - 1)), -1, 0, (1 << (bits - 1)) - 1])
                write_mem(path, values, bits)
                self.assertTrue(torch.equal(values, read_mem(path, (4,), bits)))

    def test_relu_saturation_and_argmax_ties(self):
        params = {
            "input_lut": torch.zeros(256, dtype=torch.int64),
            "fc1_weights": torch.zeros((32, 784), dtype=torch.int64),
            "fc1_biases": torch.tensor([-1, 40000 << 20] + [0] * 30),
            "fc2_weights": torch.zeros((10, 32), dtype=torch.int64),
            "fc2_biases": torch.zeros(10, dtype=torch.int64),
        }
        _, hidden, _, digits = infer(torch.zeros((1, 784), dtype=torch.uint8), params)
        self.assertEqual(hidden[0, :2].tolist(), [0, 32767])
        self.assertEqual(digits.tolist(), [0])
        params["fc1_biases"][0] = 1 << 47
        with self.assertRaises(ValueError):
            bounds(params)

    def test_exported_vectors_against_serial_mac(self):
        root = Path(__file__).parent / "fpga" / "export"
        params = {name: read_mem(root / f"{name}.mem", shape, bits)
                  for name, (shape, bits) in PARAM_LAYOUT.items()}
        raw = [int(line, 16) for line in (root / "vectors/pixels.mem").read_text().splitlines()]
        count = len(raw) // 784
        expected_acc = read_mem(root / "vectors/fc1_accumulators.mem", (count, 32), 48).tolist()
        expected_hidden = read_mem(root / "vectors/hidden.mem", (count, 32), 16).tolist()
        expected_scores = read_mem(root / "vectors/scores.mem", (count, 10), 48).tolist()
        expected_digits = [int(line, 16) for line in (root / "vectors/predictions.mem").read_text().splitlines()]
        lut, w1, b1, w2, b2 = [params[name].tolist() for name in
                               ("input_lut", "fc1_weights", "fc1_biases", "fc2_weights", "fc2_biases")]
        for sample in range(count):
            inputs = [lut[value] for value in raw[sample * 784:(sample + 1) * 784]]
            accumulators = []
            for neuron in range(32):
                acc = b1[neuron]
                for index in range(784):
                    acc += inputs[index] * w1[neuron][index]
                    self.assertTrue(-(1 << 47) <= acc < (1 << 47))
                accumulators.append(acc)
            hidden = [min(32767, (max(0, value) + 524288) >> 20) for value in accumulators]
            scores = []
            for neuron in range(10):
                acc = b2[neuron]
                for index in range(32):
                    acc += hidden[index] * w2[neuron][index]
                    self.assertTrue(-(1 << 47) <= acc < (1 << 47))
                scores.append(acc)
            digit = max(range(10), key=lambda index: scores[index])
            self.assertEqual(accumulators, expected_acc[sample])
            self.assertEqual(hidden, expected_hidden[sample])
            self.assertEqual(scores, expected_scores[sample])
            self.assertEqual(digit, expected_digits[sample])


if __name__ == "__main__":
    unittest.main()
