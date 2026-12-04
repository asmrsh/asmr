#!/usr/bin/env python3
"""Check explicit source contracts in the native API and project tree."""

from pathlib import Path
import subprocess
import sys
import tempfile


asmr = Path(sys.argv[1]).resolve()
declared = "in: rdi, rsi | clobber: rax, rdx | ret: rax, rdx"
inferred = "in: rdi | clobber: rax | ret: rax"

with tempfile.TemporaryDirectory(prefix="asmr-source-api-") as directory:
    project = Path(directory)
    (project / "asmr.toml").write_text('[package]\nname="sample"\nversion="0.1.0"\nkind="lib"\n')
    (project / "src").mkdir()
    source = f""".text
.macro sample_body
    movq %rdi, %rax
    movq %rsi, %rdx
.endm
.globl sample_declared
sample_declared: # asmr-api: {declared}
    sample_body
    ret
.globl sample_inferred
sample_inferred:
    movq %rdi, %rax
    ret
.globl sample_incomplete
sample_incomplete: # asmr-api: in: rsi
    movq %rdi, %rax
    ret
"""
    (project / "src" / "main.s").write_bytes(source.replace("\n", "\r\n").encode())
    for command in ("api", "tree"):
        output = subprocess.check_output([asmr, command], cwd=project, text=True)
        assert "sample_declared" in output and f"# {declared}" in output, output
        assert output.count(f"# {inferred}") == 2, output
        assert output.count(f"# {declared}") == 1, output
print("Declared contracts and ordinary source inference verified.")
