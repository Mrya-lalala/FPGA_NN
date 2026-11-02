"""Validate/stage exported assets, then run Icarus Verilog or Vivado XSim."""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

FPGA = Path(__file__).resolve().parents[1]
ROOT = FPGA.parent
PARAMETERS = {
    "input_lut.mem": (256, 16), "fc1_weights.mem": (25088, 16),
    "fc1_biases.mem": (32, 48), "fc2_weights.mem": (320, 16), "fc2_biases.mem": (10, 48),
}
VECTORS = {
    "pixels.mem": (784, 8), "fc1_accumulators.mem": (32, 48),
    "hidden.mem": (32, 16), "scores.mem": (10, 48), "predictions.mem": (1, 4),
}
RTL = [FPGA / "rtl" / name for name in
       ("mnist_sync_rom.v", "mnist_activation.v", "mnist_argmax.v", "mnist_core.v")]


def find_tool(name, tool_dir):
    executable = shutil.which(name, path=str(tool_dir)) if tool_dir else shutil.which(name)
    # Discover a common Windows OSS CAD Suite install without requiring PATH edits.
    if not executable and not tool_dir and os.name == "nt":
        executable = shutil.which(name, path=r"C:\oss-cad-suite\bin")
    if not executable:
        raise RuntimeError(f"Cannot find {name}. Install Icarus Verilog (iverilog and vvp) "
                           "or use --tool-dir pointing at its bin directory. "
                           "For Vivado use --simulator xsim --tool-dir <Vivado/bin>.")
    return executable


def check_mem(path, count, bits):
    lines = path.read_text(encoding="ascii").splitlines()
    if len(lines) != count:
        raise ValueError(f"{path}: expected {count} words, found {len(lines)}")
    for index, word in enumerate(lines):
        if not re.fullmatch(r"[0-9a-fA-F]+", word) or int(word, 16) >= 1 << bits:
            raise ValueError(f"{path}: invalid {bits}-bit hex word at line {index + 1}: {word!r}")
    return [int(word, 16) for word in lines]


def stage(export, build):
    manifest = json.loads((export / "manifest.json").read_text(encoding="utf-8"))
    required = {
        "schema_version": 1, "architecture": [784, 32, 10], "weight_bits": 16,
        "weight_fractional_bits": 14, "input_bits": 16, "input_fractional_bits": 14,
        "hidden_bits": 16, "hidden_fractional_bits": 8, "accumulator_bits": 48,
        "fc1_accumulator_fractional_bits": 28, "fc2_accumulator_fractional_bits": 22,
        "hidden_right_shift": 20, "hidden_saturation": [0, 32767],
        "rounding": "nearest; exact halves toward positive infinity",
        "argmax": "signed comparison; lowest digit wins ties",
        "weight_address": "output_neuron * input_count + input_index",
        "vector_address": "vector_index * values_per_vector + value_index",
    }
    for key, expected in required.items():
        if manifest.get(key) != expected:
            raise ValueError(f"Unsupported manifest {key}: {manifest.get(key)!r}; expected {expected!r}")
    count = len(manifest["vectors"])
    if not count or [v["vector"] for v in manifest["vectors"]] != list(range(count)):
        raise ValueError("Manifest vectors must be nonempty and consecutively numbered")
    checkpoint = ROOT / "mnist_784_32_10.pt"
    if checkpoint.exists() and hashlib.sha256(checkpoint.read_bytes()).hexdigest() != manifest["checkpoint_sha256"]:
        raise ValueError("Checkpoint and export SHA-256 differ; regenerate exports for this checkpoint")
    # Validate all source files before creating or copying build assets.
    for name, (words, bits) in PARAMETERS.items():
        info = manifest["parameter_files"].get(name, {})
        if math.prod(info.get("shape", [])) != words or info.get("bits") != bits:
            raise ValueError(f"Manifest layout mismatch for {name}")
        check_mem(export / name, words, bits)
    for name, (per_image, bits) in VECTORS.items():
        values = check_mem(export / "vectors" / name, count * per_image, bits)
        if name == "predictions.mem" and values != [v["prediction"] for v in manifest["vectors"]]:
            raise ValueError("Vector predictions disagree with manifest")
    build.mkdir(parents=True, exist_ok=True)
    for name in PARAMETERS:
        shutil.copyfile(export / name, build / name)
    for name in VECTORS:
        shutil.copyfile(export / "vectors" / name, build / name)
    (build / "generated_vectors.vh").write_text(
        f"localparam integer VECTOR_COUNT = {count};\n", encoding="ascii")
    return count


def command(argv, cwd, log_name, env, expected_failure=None):
    print("Running: " + subprocess.list2cmdline([str(arg) for arg in argv]), flush=True)
    result = subprocess.run([str(arg) for arg in argv], cwd=cwd, env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, errors="replace", timeout=180)
    (cwd / log_name).write_text(result.stdout, encoding="utf-8")
    if expected_failure:
        if result.returncode == 0 or expected_failure not in result.stdout:
            print(result.stdout)
            raise RuntimeError(f"Expected nonzero failure containing {expected_failure!r}")
        print(f"PASS failure detection: {expected_failure}")
    else:
        print(result.stdout, end="")
        if result.returncode:
            raise RuntimeError(f"Command failed with exit code {result.returncode}; see {cwd / log_name}")
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--simulator", choices=("iverilog", "xsim"), default="iverilog")
    parser.add_argument("--tool-dir", type=Path)
    parser.add_argument("--export-dir", type=Path, default=FPGA / "export")
    parser.add_argument("--build-dir", type=Path, default=FPGA / "build" / "sim")
    parser.add_argument("--negative-tests", action="store_true", help="Also prove mismatch, missing-file, X, and timeout failures")
    parser.add_argument("--synth-yosys", action="store_true", help="Also map the core to Xilinx 7-series primitives using Yosys")
    args = parser.parse_args()
    if args.build_dir.resolve() == args.export_dir.resolve() or args.export_dir.resolve() in args.build_dir.resolve().parents:
        parser.error("build directory must be separate from exported source assets")
    build = args.build_dir.resolve()
    count = stage(args.export_dir.resolve(), build)
    print(f"Validated {count} vectors and all five parameter memories.", flush=True)
    tool_names = ("iverilog", "vvp") if args.simulator == "iverilog" else ("xvlog", "xelab", "xsim")
    found = {name: find_tool(name, args.tool_dir) for name in tool_names}
    env = dict(os.environ)
    tool_bin = Path(next(iter(found.values()))).parent
    search_paths = [str(tool_bin)]
    # OSS CAD Suite keeps Windows runtime DLLs alongside its lib directory.
    if os.name == "nt" and (tool_bin.parent / "environment.bat").exists():
        search_paths.append(str(tool_bin.parent / "lib"))
    env["PATH"] = os.pathsep.join(search_paths + [env.get("PATH", "")])
    pass_outputs = []
    for top in ("tb_mnist_arithmetic", "tb_mnist_core"):
        testbench = FPGA / "tb" / f"{top}.sv"
        if args.simulator == "iverilog":
            command([found["iverilog"], "-g2012", "-Wall", "-I", build, "-s", top,
                     "-o", build / f"{top}.vvp", *RTL, testbench], build, f"{top}_compile.log", env)
            run = [found["vvp"], build / f"{top}.vvp"]
        else:
            command([found["xvlog"], "--sv", "-i", build, *RTL, testbench], build, f"{top}_compile.log", env)
            command([found["xelab"], top, "-s", top + "_snapshot"], build, f"{top}_elaborate.log", env)
            run = [found["xsim"], top + "_snapshot", "-runall"]
        output = command(run, build, f"{top}_run.log", env)
        if f"PASS {top}:" not in output:
            raise RuntimeError(f"Simulator did not produce the {top} PASS summary")
        pass_outputs.append(output)
    if args.negative_tests:
        # Modify only staged copies, restoring every file even on an exception.
        for filename, replacement, expected in (
            ("scores.mem", "flip_low_bit", "Score mismatch"),
            ("scores.mem", "xxxxxxxxxxxx", "Unknown or missing score"),
            ("fc1_weights.mem", None, "Cannot open parameter ROM"),
        ):
            path = build / filename
            original = path.read_bytes()
            try:
                if replacement is None:
                    path.unlink()
                else:
                    lines = path.read_text().splitlines()
                    lines[0] = (f"{int(lines[0], 16) ^ 1:012x}"
                                if replacement == "flip_low_bit" else replacement)
                    path.write_text("\n".join(lines) + "\n", encoding="ascii")
                command(run, build, "negative_" + expected.split()[0] + ".log", env, expected)
            finally:
                path.write_bytes(original)
        timeout_args = (["+timeout_cycles=32"] if args.simulator == "iverilog"
                        else ["-testplusarg", "timeout_cycles=32"])
        command([*run, *timeout_args], build, "negative_timeout.log", env, "Inference timeout")
    if args.synth_yosys:
        yosys = find_tool("yosys", args.tool_dir)
        # Generate absolute source paths so --build-dir can be anywhere.
        synthesis = (FPGA / "scripts" / "synth_yosys.ys").read_text(encoding="utf-8")
        for source in RTL:
            synthesis = synthesis.replace("../../rtl/" + source.name, '"' + source.as_posix() + '"')
        script = build / "synth_yosys.ys"
        script.write_text(synthesis, encoding="utf-8")
        command([yosys, "-Q", "-T", "-q", "-l", "yosys_synth.log", "-s", script],
                build, "yosys_console.log", env)
    latencies = sorted(set(int(value) for value in re.findall(r"latency=(\d+) cycles", "\n".join(pass_outputs))))
    summary = {"simulator": args.simulator, "exported_vectors": count,
               "latency_cycles": latencies, "negative_tests": args.negative_tests,
               "yosys_mapping": args.synth_yosys, "result": "PASS"}
    (build / "results.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(f"PASS simulation suite. Logs and results: {build}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.TimeoutExpired) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
