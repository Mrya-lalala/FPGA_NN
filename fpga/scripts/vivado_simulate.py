"""Create an on-disk Basys 3 Vivado project and run its XSim simulation sets."""

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

from simulate import FPGA, stage


def find_vivado(explicit):
    if explicit:
        path = explicit.expanduser().resolve()
        if path.is_dir():
            for name in ("vivado.bat", "vivado"):
                if (path / name).is_file():
                    return path / name
        elif path.is_file():
            return path
        raise ValueError(f"Vivado executable not found: {explicit}")
    on_path = shutil.which("vivado")
    if on_path:
        return Path(on_path)
    if os.name == "nt":
        candidates = []
        for base in (Path("C:/AMDDesignTools"), Path("C:/AMD"), Path("C:/Xilinx")):
            if base.exists():
                candidates += list(base.glob("*/Vivado/bin/vivado.bat"))
                candidates += list(base.glob("Vivado/*/bin/vivado.bat"))
        if candidates:
            return sorted(candidates, key=lambda p: tuple(map(int, re.findall(r"\d+", str(p)))))[-1]
    raise RuntimeError("Vivado not found. Pass --vivado <path/to/Vivado/bin/vivado.bat>.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vivado", type=Path, help="Vivado executable or bin directory")
    parser.add_argument("--build-dir", type=Path, default=FPGA / "build/vivado")
    parser.add_argument("--create-only", action="store_true", help="Create/update project without running simulation")
    args = parser.parse_args()
    vivado = find_vivado(args.vivado)
    build = args.build_dir.resolve()
    export = FPGA / "export"
    if build == export or export in build.parents:
        raise ValueError("Build directory must be separate from exported source assets")
    count = stage(export, build / "assets")
    # A stale success record must not survive a failed rerun.
    (build / "results.json").unlink(missing_ok=True)
    print(f"Using {vivado}; validated {count} vectors and five parameter memories.", flush=True)
    command = [str(vivado), "-mode", "batch", "-notrace", "-source",
               str(FPGA / "scripts/create_vivado_project.tcl"),
               "-log", str(build / "vivado.log"), "-journal", str(build / "vivado.jou"),
               "-tclargs", str(build), "0" if args.create_only else "1"]
    process = subprocess.Popen(command, cwd=build, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, text=True, errors="replace")
    output = []
    with (build / "console.log").open("w", encoding="utf-8") as logfile:
        for line in process.stdout:
            output.append(line)
            logfile.write(line)
            logfile.flush()
            print(line, end="", flush=True)
    status = process.wait()
    if status:
        raise RuntimeError(f"Vivado exited with code {status}; see {build / 'console.log'}")
    output = "".join(output)
    expected = "PASS project creation:" if args.create_only else "PASS Vivado project simulation suite:"
    if expected not in output:
        raise RuntimeError(f"Vivado did not produce the expected success summary: {expected}")
    project = build / "mnist_basys3/mnist_basys3.xpr"
    if not project.is_file():
        raise RuntimeError("Vivado project file was not created")
    version = re.search(r"Vivado v([\d.]+)", output)
    core = re.search(r"PASS tb_mnist_core: (\d+) exported vectors, (\d+) complete inferences", output)
    arithmetic = re.search(r"PASS tb_mnist_arithmetic: (\d+) directed checks", output)
    if not args.create_only and (not core or int(core[1]) != count or not arithmetic):
        raise RuntimeError("Incomplete testbench results in Vivado output")
    result = {
        "result": "PASS", "simulator": "Vivado XSim", "project": str(project),
        "vivado_version": version[1] if version else None,
        "part": "xc7a35tcpg236-1", "exported_vectors": count,
        "simulation_run": not args.create_only,
        "latency_cycles": sorted(set(map(int, re.findall(r"latency=(\d+) cycles", output)))),
        "complete_inferences": int(core[2]) if core else 0,
        "arithmetic_checks": int(arithmetic[1]) if arithmetic else 0,
        "synthesis_run": False, "board_programmed": False,
    }
    (build / "results.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(f"Project ready: {project}", flush=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
