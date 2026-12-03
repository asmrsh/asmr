#!/usr/bin/env python3
"""Private ELF sections are shared by sparse entry points without becoming APIs."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


asmr = Path(sys.argv[1]).resolve()
publish = Path(__file__).resolve().parents[1] / "scripts/publish-reuse.py"


with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    provider = root / "counter"
    (provider / "src").mkdir(parents=True)
    (provider / "asmr.toml").write_text("""[package]
name = "counter"
version = "1.0.0"
symbol_prefix = "counter_"

[reuse]
split_local_sections = true
""")
    (provider / "src/counter.s").write_text("""
.section .bss.counter_state,"aw",@nobits
    .balign 8
state:
    .zero 8
.section .text.counter_helper,"ax",@progbits
update:
    incq state(%rip)
    ret
.section .text.counter_inc,"ax",@progbits
.globl counter_inc
counter_inc:
    jmp update
.section .text.counter_get,"ax",@progbits
.globl counter_get
counter_get:
    movq state(%rip), %rax
    ret
""")
    staged = root / "registry"
    subprocess.run([sys.executable, publish, "--out", staged, provider], check=True)
    index = staged / "index"
    env = dict(os.environ, ASMR_INDEX=index.as_uri(), XDG_CACHE_HOME=str(root / "cache"))
    (root / "asmr.toml").write_text('[package]\nname = "use-counter"\nversion = "1.0.0"\n')
    symbols = index / "reuse" / "v1" / "symbols"
    assert {path.stem for path in symbols.glob("*/*.json")} == {"counter_get", "counter_inc"}

    subprocess.run([asmr, "reuse", "add", "counter::counter_get"], check=True, cwd=root, env=env)
    lock = root / "asmr.reuse.lock"
    get_files = json.loads(lock.read_text())["files"]
    assert len(get_files) == 2, get_files
    assert not any("counter_inc" in item["name"] for item in get_files)
    subprocess.run([asmr, "reuse", "add", "counter::counter_inc"], check=True, cwd=root, env=env)
    all_files = json.loads(lock.read_text())["files"]
    assert len(all_files) == 4, all_files
    assert {item["sha256"] for item in get_files} <= {item["sha256"] for item in all_files}

    (root / "main.s").write_text("""
.globl _start
_start:
    call counter_inc
    call counter_inc
    call counter_get
    xorl %edi, %edi
    cmpq $2, %rax
    setne %dil
    movl $60, %eax
    syscall
.section .note.GNU-stack,"",@progbits
""")
    subprocess.run(["as", "main.s", "-o", "main.o"], check=True, cwd=root)
    subprocess.run(["ld", "-o", "check", "main.o", ".asmr/lib/libasmr-reuse.a"], check=True, cwd=root)
    subprocess.run([root / "check"], check=True)

print("Verified independent downloads and one shared private state across both exports.")
