"""Train and run a 784 -> 32 (ReLU) -> 10 MNIST classifier."""

import argparse
import gzip
import struct
import urllib.request
from pathlib import Path

import torch
from torch import nn
from torch.utils.data import DataLoader, TensorDataset, random_split


class MNISTClassifier(nn.Module):
    """Input: normalized [N, 784] or [N, 1, 28, 28]. Output: [N, 10] logits."""

    def __init__(self):
        super().__init__()
        self.network = nn.Sequential(
            nn.Flatten(start_dim=1),
            nn.Linear(784, 32),
            nn.ReLU(),
            nn.Linear(32, 10),
        )

    def forward(self, images):
        return self.network(images)

    @torch.inference_mode()
    def predict(self, images):
        """Return one digit per image; ties select the lowest digit."""
        return self(images).argmax(dim=1)


def load_mnist(directory, train=True):
    """Read official IDX data. Download missing files; no torchvision required."""
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    prefix = "train" if train else "t10k"
    contents = []
    for suffix in ("images-idx3-ubyte", "labels-idx1-ubyte"):
        name = f"{prefix}-{suffix}.gz"
        path = directory / name
        if not path.exists():
            print(f"Downloading {name}...", flush=True)
            temporary = path.with_suffix(".part")
            try:
                with urllib.request.urlopen(
                    f"https://ossci-datasets.s3.amazonaws.com/mnist/{name}", timeout=60
                ) as response, temporary.open("wb") as output:
                    while chunk := response.read(1024 * 1024):
                        output.write(chunk)
                # Check the gzip before moving it into the cache.
                with gzip.open(temporary, "rb") as source:
                    source.read()
                temporary.replace(path)
            finally:
                temporary.unlink(missing_ok=True)
        with gzip.open(path, "rb") as source:
            contents.append(source.read())
    image_data, label_data = contents
    magic, count, rows, cols = struct.unpack(">IIII", image_data[:16])
    label_magic, label_count = struct.unpack(">II", label_data[:8])
    if (magic, rows, cols) != (2051, 28, 28) or label_magic != 2049:
        raise ValueError("Invalid MNIST IDX headers")
    if count != label_count or len(image_data) != 16 + count * 784 or len(label_data) != 8 + count:
        raise ValueError("Invalid MNIST IDX lengths")
    images = torch.frombuffer(bytearray(image_data[16:]), dtype=torch.uint8)
    images = images.reshape(count, 784).float().div_(255.0)
    labels = torch.frombuffer(bytearray(label_data[8:]), dtype=torch.uint8).long()
    if (labels > 9).any():
        raise ValueError("MNIST labels must be digits 0 through 9")
    return TensorDataset(images, labels)


@torch.inference_mode()
def evaluate(model, loader, device):
    model.eval()
    correct = total = 0
    for images, labels in loader:
        predictions = model.predict(images.to(device))
        correct += (predictions == labels.to(device)).sum().item()
        total += labels.numel()
    return correct / total


def restore(path, device):
    checkpoint = torch.load(path, map_location=device, weights_only=True)
    model = MNISTClassifier().to(device)
    model.load_state_dict(checkpoint["model_state_dict"])
    model.eval()
    return model


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("train", "evaluate", "predict"))
    parser.add_argument("--data-dir", type=Path, default=Path("data"))
    parser.add_argument("--checkpoint", type=Path, default=Path("mnist_784_32_10.pt"))
    parser.add_argument("--epochs", type=int, default=10)
    parser.add_argument("--batch-size", type=int, default=128)
    parser.add_argument("--lr", type=float, default=0.001)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--threads", type=int, default=4)
    parser.add_argument("--index", type=int, default=0, help="MNIST test image index for prediction")
    args = parser.parse_args()
    if args.epochs < 1 or args.batch_size < 1 or args.lr <= 0 or args.threads < 1:
        parser.error("epochs, batch-size, lr, and threads must be positive")
    torch.manual_seed(args.seed)
    torch.set_num_threads(args.threads)
    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    print(f"Device: {device}", flush=True)

    if args.command == "train":
        dataset = load_mnist(args.data_dir, train=True)
        training, validation = random_split(
            dataset, [55000, 5000], generator=torch.Generator().manual_seed(args.seed)
        )
        train_loader = DataLoader(training, batch_size=args.batch_size, shuffle=True)
        validation_loader = DataLoader(validation, batch_size=args.batch_size)
        model = MNISTClassifier().to(device)
        optimizer = torch.optim.Adam(model.parameters(), lr=args.lr)
        loss_fn = nn.CrossEntropyLoss()
        best_accuracy = -1.0
        for epoch in range(1, args.epochs + 1):
            model.train()
            loss_sum = 0.0
            for images, labels in train_loader:
                images, labels = images.to(device), labels.to(device)
                optimizer.zero_grad(set_to_none=True)
                loss = loss_fn(model(images), labels)
                loss.backward()
                optimizer.step()
                loss_sum += loss.item() * labels.numel()
            accuracy = evaluate(model, validation_loader, device)
            print(f"Epoch {epoch:02d}/{args.epochs}: loss={loss_sum / len(training):.4f}, "
                  f"validation accuracy={accuracy:.2%}", flush=True)
            if accuracy > best_accuracy:
                best_accuracy = accuracy
                args.checkpoint.parent.mkdir(parents=True, exist_ok=True)
                torch.save({
                    "model_state_dict": model.state_dict(),
                    "architecture": [784, 32, 10],
                    "input_scale": "pixel / 255",
                    "epoch": epoch,
                    "validation_accuracy": accuracy,
                    "seed": args.seed,
                }, args.checkpoint)
        print(f"Best checkpoint: {args.checkpoint}", flush=True)

    model = restore(args.checkpoint, device)
    test_dataset = load_mnist(args.data_dir, train=False)
    if args.command == "predict":
        if not 0 <= args.index < len(test_dataset):
            parser.error(f"index must be between 0 and {len(test_dataset) - 1}")
        image, label = test_dataset[args.index]
        prediction = model.predict(image.unsqueeze(0).to(device)).item()
        print(f"Test image {args.index}: predicted digit={prediction}, actual digit={label.item()}")
    else:
        accuracy = evaluate(model, DataLoader(test_dataset, batch_size=args.batch_size), device)
        print(f"Test accuracy: {accuracy:.2%} ({len(test_dataset)} images)")


if __name__ == "__main__":
    main()
