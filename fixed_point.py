"""Integer reference and memory exporter for the Basys 3 MNIST core."""

import argparse
import hashlib
import json
from pathlib import Path

import torch

from model import load_mnist, restore

WEIGHT_FRAC = 14
INPUT_FRAC = 14
HIDDEN_FRAC = 8
ACC_BITS = 48
HIDDEN_SHIFT = INPUT_FRAC + WEIGHT_FRAC - HIDDEN_FRAC


def require_signed(values, bits, name):
    low, high = -(1 << (bits - 1)), (1 << (bits - 1)) - 1
    if (values < low).any() or (values > high).any():
        raise ValueError(f"{name} does not fit signed {bits}-bit arithmetic")


def quantize(values, fractional_bits, bits, name):
    # Round to nearest, with exact halves toward positive infinity.
    result = torch.floor(values.detach().double() * (1 << fractional_bits) + 0.5).long()
    require_signed(result, bits, name)
    return result


def round_shift(values, shift):
    return (values + (1 << (shift - 1))) >> shift


def parameters(model):
    layer1, layer2 = model.network[1], model.network[3]
    return {
        "input_lut": (torch.arange(256, dtype=torch.int64) * (1 << INPUT_FRAC) + 127) // 255,
        "fc1_weights": quantize(layer1.weight, WEIGHT_FRAC, 16, "fc1 weights"),
        "fc1_biases": quantize(layer1.bias, INPUT_FRAC + WEIGHT_FRAC, ACC_BITS, "fc1 biases"),
        "fc2_weights": quantize(layer2.weight, WEIGHT_FRAC, 16, "fc2 weights"),
        "fc2_biases": quantize(layer2.bias, HIDDEN_FRAC + WEIGHT_FRAC, ACC_BITS, "fc2 biases"),
    }


def infer(pixels, params):
    """Pixels: integer [N,784]. Return exact accumulators, activations, scores, digits."""
    if pixels.dtype not in (torch.uint8, torch.int16, torch.int32, torch.int64):
        raise ValueError("pixels must be integers")
    if pixels.ndim != 2 or pixels.shape[1] != 784 or (pixels < 0).any() or (pixels > 255).any():
        raise ValueError("pixels must have shape [N,784] with values 0..255")
    inputs = params["input_lut"][pixels.long()]
    acc1 = inputs @ params["fc1_weights"].T + params["fc1_biases"]
    require_signed(acc1, ACC_BITS, "fc1 accumulators")
    hidden = round_shift(acc1.clamp(min=0), HIDDEN_SHIFT).clamp(max=32767)
    scores = hidden @ params["fc2_weights"].T + params["fc2_biases"]
    require_signed(scores, ACC_BITS, "output accumulators")
    return acc1, hidden, scores, scores.argmax(dim=1)


def bounds(params):
    """Absolute bounds cover every partial sum, regardless of MAC input ordering."""
    first = params["fc1_weights"].abs().sum(1) * (1 << INPUT_FRAC) + params["fc1_biases"].abs()
    second = params["fc2_weights"].abs().sum(1) * 32767 + params["fc2_biases"].abs()
    require_signed(first + (1 << (HIDDEN_SHIFT - 1)), ACC_BITS, "fc1 bound including rounding")
    require_signed(second, ACC_BITS, "fc2 bound")
    hidden_upper = round_shift(
        (params["fc1_weights"].clamp(min=0).sum(1) * (1 << INPUT_FRAC)
         + params["fc1_biases"]).clamp(min=0), HIDDEN_SHIFT
    )
    return {
        "fc1_absolute_partial_sum_bound": first.max().item(),
        "fc2_absolute_partial_sum_bound": second.max().item(),
        "hidden_upper_bound_before_saturation": hidden_upper.max().item(),
        "hidden_saturation_possible": bool((hidden_upper > 32767).any()),
        "accumulator_overflow_possible": False,
    }


def write_mem(path, values, bits, signed=True):
    values = values.flatten().long()
    if signed:
        require_signed(values, bits, str(path))
    elif (values < 0).any() or (values >= (1 << bits)).any():
        raise ValueError(f"{path} does not fit unsigned {bits} bits")
    mask = (1 << bits) - 1
    path.write_text("".join(f"{value & mask:0{(bits + 3) // 4}x}\n" for value in values.tolist()), encoding="ascii")


def read_mem(path, shape, bits):
    values = [int(line, 16) for line in path.read_text(encoding="ascii").splitlines()]
    if any(value >= (1 << bits) for value in values):
        raise ValueError(f"{path}: value exceeds memory width")
    values = [value - (1 << bits) if value & (1 << (bits - 1)) else value for value in values]
    return torch.tensor(values, dtype=torch.int64).reshape(shape)


PARAM_LAYOUT = {
    "input_lut": ((256,), 16),
    "fc1_weights": ((32, 784), 16),
    "fc1_biases": ((32,), 48),
    "fc2_weights": ((10, 32), 16),
    "fc2_biases": ((10,), 48),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkpoint", type=Path, default=Path("mnist_784_32_10.pt"))
    parser.add_argument("--data-dir", type=Path, default=Path("data"))
    parser.add_argument("--output-dir", type=Path, default=Path("fpga/export"))
    parser.add_argument("--vectors", type=int, default=20, help="Number of MNIST test vectors, plus 3 synthetic vectors")
    args = parser.parse_args()
    if not 1 <= args.vectors <= 10000:
        parser.error("vectors must be between 1 and 10000")
    torch.set_num_threads(4)
    model = restore(args.checkpoint, torch.device("cpu"))
    params = parameters(model)
    arithmetic_bounds = bounds(params)
    args.output_dir.mkdir(parents=True, exist_ok=True)
    for name, (_, bits) in PARAM_LAYOUT.items():
        write_mem(args.output_dir / f"{name}.mem", params[name], bits)
    # Evaluate the actual exported values after a two's-complement round trip.
    reloaded = {name: read_mem(args.output_dir / f"{name}.mem", shape, bits)
                for name, (shape, bits) in PARAM_LAYOUT.items()}
    for name in params:
        if not torch.equal(params[name], reloaded[name]):
            raise RuntimeError(f"Memory round-trip failed: {name}")
    params = reloaded
    images, labels = load_mnist(args.data_dir, train=False).tensors
    pixels = torch.round(images * 255).long()
    fixed_digits, float_digits = [], []
    saturation_count = 0
    with torch.inference_mode():
        for offset in range(0, len(images), 256):
            acc1, _, _, digits = infer(pixels[offset:offset + 256], params)
            saturation_count += (round_shift(acc1.clamp(min=0), HIDDEN_SHIFT) > 32767).sum().item()
            fixed_digits.append(digits)
            float_digits.append(model.predict(images[offset:offset + 256]))
    fixed_digits, float_digits = torch.cat(fixed_digits), torch.cat(float_digits)
    report = {
        "test_images": len(images),
        "float_correct": (float_digits == labels).sum().item(),
        "fixed_correct": (fixed_digits == labels).sum().item(),
        "prediction_disagreements": (fixed_digits != float_digits).sum().item(),
        "disagreement_test_indices": (fixed_digits != float_digits).nonzero().flatten().tolist(),
        "hidden_saturation_count": saturation_count,
        **arithmetic_bounds,
    }
    report["float_accuracy_percent"] = 100 * report["float_correct"] / len(images)
    report["fixed_accuracy_percent"] = 100 * report["fixed_correct"] / len(images)
    synthetic = torch.stack([
        torch.zeros(784, dtype=torch.int64), torch.full((784,), 255, dtype=torch.int64),
        (torch.arange(28)[:, None] + torch.arange(28)[None, :]).remainder(2).flatten() * 255,
    ])
    vector_pixels = torch.cat([pixels[:args.vectors], synthetic])
    acc1, hidden, scores, digits = infer(vector_pixels, params)
    vector_dir = args.output_dir / "vectors"
    vector_dir.mkdir(exist_ok=True)
    for name, values, bits, signed in (
        ("pixels", vector_pixels, 8, False), ("fc1_accumulators", acc1, 48, True),
        ("hidden", hidden, 16, True), ("scores", scores, 48, True),
        ("predictions", digits, 4, False),
    ):
        write_mem(vector_dir / f"{name}.mem", values, bits, signed)
    vector_description = [
        {"vector": i, "test_index": i, "label": labels[i].item(), "prediction": digits[i].item()}
        for i in range(args.vectors)
    ] + [
        {"vector": args.vectors + i, "synthetic": name, "prediction": digits[args.vectors + i].item()}
        for i, name in enumerate(("all_zero", "all_white", "checkerboard"))
    ]
    manifest = {
        "schema_version": 1, "architecture": [784, 32, 10],
        "checkpoint_sha256": hashlib.sha256(args.checkpoint.read_bytes()).hexdigest(),
        "weight_bits": 16, "weight_fractional_bits": WEIGHT_FRAC,
        "input_bits": 16, "input_fractional_bits": INPUT_FRAC,
        "hidden_bits": 16, "hidden_fractional_bits": HIDDEN_FRAC,
        "accumulator_bits": ACC_BITS, "fc1_accumulator_fractional_bits": 28,
        "fc2_accumulator_fractional_bits": 22, "hidden_right_shift": HIDDEN_SHIFT,
        "rounding": "nearest; exact halves toward positive infinity",
        "hidden_saturation": [0, 32767],
        "argmax": "signed comparison; lowest digit wins ties",
        "weight_address": "output_neuron * input_count + input_index",
        "vector_address": "vector_index * values_per_vector + value_index",
        "memory_encoding": "one lowercase hex word per line; signed values in two's complement",
        "parameter_files": {name + ".mem": {"shape": list(shape), "bits": bits}
                            for name, (shape, bits) in PARAM_LAYOUT.items()},
        "vectors": vector_description,
    }
    for name, content in (("manifest.json", manifest), ("validation.json", report)):
        (args.output_dir / name).write_text(json.dumps(content, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, indent=2))
    print(f"Exported parameters and {len(vector_pixels)} vectors to {args.output_dir}")


if __name__ == "__main__":
    main()
