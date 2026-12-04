#!/usr/bin/env python3
"""Exercise sparse install, transitives, macros, cache, and native build."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

asmr, index = map(lambda path: Path(path).resolve(), sys.argv[1:])
with tempfile.TemporaryDirectory() as directory:
    project = Path(directory)
    env = os.environ | {"ASMR_INDEX": index.as_uri(), "XDG_CACHE_HOME": str(project / "cache")}
    def command(*args):
        return subprocess.check_output([asmr, *args], cwd=project, env=env, text=True)

    (project / "asmr.toml").write_text('[package]\nname = "sparse-demo"\nversion = "0.0.1"\nkind = "bin"\n')
    (project / "src").mkdir()
    (project / "src/main.s").write_text('''
.include "asmr-reuse/gas-macros/gas_nop5.inc"
.section .rodata
text: .asciz "hello"
.text
.globl _start
_start:
    gas_nop5
    lea text(%rip), %rdi
    call mem_strlen
    cmp $5, %rax
    jne fail
    lea text(%rip), %rdi
    call std_print
    xor %edi, %edi
    jmp exit
fail:
    mov $1, %edi
exit:
    mov $60, %eax
    syscall
.section .note.GNU-stack,"",@progbits
''')
    assert "mem::mem_strlen" in command("reuse", "find", "mem_strlen")
    command("reuse", "add", "mem::mem_strlen")
    lock = project / "asmr.reuse.lock"
    leaf = json.loads(lock.read_text())
    assert [f["name"] for f in leaf["files"]] == ["mem::mem_strlen"], leaf
    command("reuse", "add", "std::std_print", "gas-macros::gas_nop5")
    plan = json.loads(lock.read_text())
    # Older std releases call a separate strlen helper from std_print.
    assert {f["name"] for f in plan["files"]} - {"std::std_strlen"} == {
        "gas-macros/gas_nop5", "mem::mem_strlen", "std::std_print", "std::std_write_all"
    }, plan
    assert "0 implementation bytes" in command("reuse", "plan", "std::std_print")
    shutil.rmtree(project / ".asmr")
    command("sync")
    command("build", "--no-check")
    assert subprocess.check_output([project / "build/sparse-demo"], text=True) == "hello"
    symbols = subprocess.check_output(["nm", project / "build/sparse-demo"], text=True)
    assert symbols.count(" T mem_strlen\n") == 1
    assert "mem_memcpy" not in symbols
    command("reuse", "remove", "std::std_print", "gas-macros::gas_nop5")
    assert not (project / ".asmr/include/asmr-reuse/gas-macros/gas_nop5.inc").exists()
    assert json.loads(lock.read_text()) == leaf
print("sparse ASMR smoke test passed")
