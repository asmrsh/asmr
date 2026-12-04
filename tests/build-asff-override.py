#!/usr/bin/env python3
"""Select an explicit ASFF path on native builds and tests."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile


asmr = Path(sys.argv[1]).resolve()
main = ".text\n.globl _start\n_start:\n    xorl %edi, %edi\n    movl $60, %eax\n    syscall\n"

with tempfile.TemporaryDirectory(prefix="asmr-asff-override-") as directory:
    root = Path(directory)
    verifier = root / "workspace asff"
    verifier.write_text('#!/bin/sh\nprintf "%s %s\\n" "$1" "$2" >> "$ASMR_TEST_CHECKS"\nexit "$ASMR_TEST_STATUS"\n')
    verifier.chmod(0o755)
    log = root / "checks"
    env = os.environ | {"ASMR_ASFF": str(verifier), "ASMR_TEST_CHECKS": str(log), "ASMR_TEST_STATUS": "0"}

    project = root / "bin"
    (project / "src").mkdir(parents=True)
    (project / "tests").mkdir()
    (project / "asmr.toml").write_text('[package]\nname="checked"\nversion="0.1.0"\nkind="bin"\n')
    (project / "src/main.s").write_text(main)
    (project / "tests/test_main.s").write_text(main)

    def run(*args, **overrides):
        return subprocess.run([asmr, *args], cwd=project, env=env | overrides, text=True, capture_output=True)

    result = run("build")
    assert result.returncode == 0 and log.read_text() == "check src\n", result
    result = run("test")
    assert result.returncode == 0 and "1 passed" in result.stdout, result
    assert log.read_text() == "check src\ncheck src\n"

    result = run("build", ASMR_TEST_STATUS="42")
    assert result.returncode != 0 and "pre-build safety check failed" in result.stdout + result.stderr, result
    assert log.read_text().splitlines() == ["check src"] * 3
    result = run("build", ASMR_ASFF=str(root / "missing"))
    assert result.returncode != 0 and "pre-build safety check failed" in result.stdout + result.stderr, result
    result = run("build", "--no-check", ASMR_TEST_STATUS="42")
    assert result.returncode == 0 and log.read_text().splitlines() == ["check src"] * 3, result

    project = root / "headers"
    (project / "include").mkdir(parents=True)
    (project / "asmr.toml").write_text('[package]\nname="headers"\nversion="0.1.0"\nkind="lib"\n')
    (project / "include/headers.inc").write_text(".equ EXAMPLE, 1\n")
    result = run("build")
    assert result.returncode == 0, result
    assert log.read_text().splitlines()[-2:] == ["check src", "check include"]

print("Explicit ASFF path verified for binary builds, tests and header-only libraries.")
