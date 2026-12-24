"""Create, simulate, or build the complete Basys 3 UART design in Vivado."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
from simulate import FPGA, stage
from vivado_simulate import find_vivado


def design_fingerprint():
    paths = sorted([*(FPGA / "rtl").glob("*.v"),
                    *(FPGA / "constraints").glob("*.xdc"),
                    *(FPGA / "export").glob("*.mem"),
                    FPGA / "scripts/create_board_project.tcl"])
    digest = hashlib.sha256()
    for path in paths:
        digest.update(path.relative_to(FPGA).as_posix().encode()+b"\0")
        digest.update(path.read_bytes())
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--action", choices=("create","simulate","build"), default="simulate")
    parser.add_argument("--vivado", type=Path, help="Vivado executable or bin directory")
    parser.add_argument("--build-dir", type=Path, default=FPGA / "build/board")
    args = parser.parse_args()
    build = args.build_dir.resolve()
    export = FPGA / "export"
    if build == export or export in build.parents:
        parser.error("Build directory must be outside source exports")
    vivado = find_vivado(args.vivado)
    count = stage(export,build / "assets")
    source_hash = design_fingerprint()
    (build / "results.json").unlink(missing_ok=True)
    # Never leave a stale top-level bitstream after a failed build.
    if args.action == "build":
        (build / "basys3_top.bit").unlink(missing_ok=True)
        (build / "build_results.json").unlink(missing_ok=True)
    argv = [str(vivado),"-mode","batch","-notrace","-source",str(FPGA / "scripts/create_board_project.tcl"),
            "-log",str(build / "vivado.log"),"-journal",str(build / "vivado.jou"),
            "-tclargs",str(build),args.action]
    output = []
    process = subprocess.Popen(argv,cwd=build,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                               text=True,errors="replace")
    with (build / "console.log").open("w",encoding="utf-8") as logfile:
        for line in process.stdout:
            logfile.write(line); logfile.flush(); output.append(line)
            print(line,end="",flush=True)
    code = process.wait()
    output = "".join(output)
    if code:
        raise RuntimeError(f"Vivado failed ({code}); see {build / 'console.log'}")
    if design_fingerprint() != source_hash:
        raise RuntimeError("Design sources changed during the run; rerun before packaging")
    for marker in (["PASS board project creation:"] +
                   (["PASS board simulation suite"] if args.action != "create" else []) +
                   (["PASS board bitstream:"] if args.action == "build" else [])):
        if marker not in output:
            raise RuntimeError(f"Missing success marker: {marker}")
    version = re.search(r"Vivado v([\d.]+)",output)
    timing = re.search(r"PASS board implementation: setup_slack=([\d.-]+) hold_slack=([\d.-]+)",output)
    result = {"result":"PASS","action":args.action,"part":"xc7a35tcpg236-1",
              "vivado_version":version[1] if version else None,"exported_vectors":count,
              "project":str(build / "mnist_uart_basys3/mnist_uart_basys3.xpr"),
              "simulation_run":args.action != "create","implementation_run":args.action == "build",
              "physical_board_tested":False,"source_sha256":source_hash}
    if args.action == "build":
        if timing is None or not (build / "basys3_top.bit").is_file():
            raise RuntimeError("Missing bitstream or routed timing evidence")
        result.update(bitstream=str(build / "basys3_top.bit"),
                      setup_slack_ns=float(timing[1]),hold_slack_ns=float(timing[2]),
                      bitstream_sha256=hashlib.sha256((build / "basys3_top.bit").read_bytes()).hexdigest())
        (build / "build_results.json").write_text(json.dumps(result,indent=2)+"\n",encoding="utf-8")
    (build / "results.json").write_text(json.dumps(result,indent=2)+"\n",encoding="utf-8")
    print(f"PASS board workflow: {args.action}. Results: {build / 'results.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError,ValueError,RuntimeError) as error:
        raise SystemExit(f"ERROR: {error}") from None
