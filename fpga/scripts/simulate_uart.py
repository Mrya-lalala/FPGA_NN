"""Run independent UART-wire and complete Basys 3 serial-interface tests."""
import json
import os
from pathlib import Path
import argparse
from simulate import FPGA, RTL, stage, find_tool, command

BOARD_RTL = [FPGA / "rtl" / name for name in
             ("uart_rx.v", "uart_tx.v", "mnist_uart.v", "basys3_top.v")]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tool-dir", type=Path)
    args = parser.parse_args()
    build = FPGA / "build/uart_sim"
    count = stage(FPGA / "export", build)
    (build / "results.json").unlink(missing_ok=True)
    compiler, simulator = (find_tool(name, args.tool_dir) for name in ("iverilog", "vvp"))
    tool_bin = Path(compiler).parent
    env = dict(os.environ)
    env["PATH"] = os.pathsep.join([str(tool_bin), str(tool_bin.parent / "lib"), env.get("PATH", "")])
    for top in ("tb_uart", "tb_basys3_uart"):
        command([compiler, "-g2012", "-Wall", "-I", build, "-s", top, "-o", build / f"{top}.vvp",
                 *RTL, *BOARD_RTL, FPGA / "tb" / f"{top}.sv"], build, f"{top}_compile.log", env)
        output = command([simulator, build / f"{top}.vvp"], build, f"{top}_run.log", env)
        if f"PASS {top}:" not in output:
            raise RuntimeError(f"Missing {top} success summary")
    (build / "results.json").write_text(json.dumps({"result": "PASS", "exported_vectors": count,
        "uart_divider_tested": 868, "board_sim_divider": 16, "board_inferences": 3,
        "physical_board_tested": False}, indent=2)+"\n")
    print(f"PASS UART simulation suite: {build}")


if __name__ == "__main__":
    main()
