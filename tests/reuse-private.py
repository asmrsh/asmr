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
code_fingerprints = true
split_local_sections = true
split_unwind_frames = true
split_merge_constants = true
""")
    (provider / "src/counter.s").write_text("""
.section .bss.counter_state,"aw",@nobits
    .balign 8
state:
    .zero 8
.section .text.counter_helper,"ax",@progbits
update:
    .cfi_startproc
    incq state(%rip)
    ret
    .cfi_endproc
.section .text.counter_inc,"ax",@progbits
.globl counter_inc
counter_inc:
    .cfi_startproc
    jmp update
    .cfi_endproc
.section .text.counter_get,"ax",@progbits
.globl counter_get
counter_get:
    .cfi_startproc
    pushq %rbp
    .cfi_def_cfa_offset 16
    .cfi_offset %rbp, -16
    movq state(%rip), %rax
    popq %rbp
    .cfi_def_cfa_offset 8
    .cfi_restore %rbp
    ret
    .cfi_endproc

.section .rodata.cst16,"aM",@progbits,16
.p2align 4
first_constant:
    .quad 123, 124
second_constant:
    .quad 455, 456
.section .text.counter_first,"ax",@progbits
.globl counter_first
counter_first:
    movq first_constant(%rip), %rax
    ret
.section .text.counter_second,"ax",@progbits
.globl counter_second
counter_second:
    movq second_constant+8(%rip), %rax
    ret
.section .data.counter_pointer,"aw",@progbits
.p2align 3
counter_pointer:
    .quad second_constant+8
.section .text.counter_load,"ax",@progbits
.globl counter_load
counter_load:
    movq counter_pointer(%rip), %rax
    movq (%rax), %rax
    ret
""")
    staged = root / "registry"
    subprocess.run([sys.executable, publish, "--out", staged, provider], check=True)
    index = staged / "index"
    env = dict(os.environ, ASMR_INDEX=index.as_uri(), XDG_CACHE_HOME=str(root / "cache"))
    (root / "asmr.toml").write_text('[package]\nname = "use-counter"\nversion = "1.0.0"\n')
    symbols = index / "reuse" / "v1" / "symbols"
    assert {path.stem for path in symbols.glob("*/*.json")} == {
        "counter_get", "counter_inc", "counter_first", "counter_second", "counter_load"
    }
    pointer = json.loads(next(symbols.glob("*/counter_load.json")).read_text())["counter"]["1.0.0"]
    metadata = index / "reuse/v1/packages/counter/1.0.0" / f"{pointer}.json"
    assert "private_code_sha256" in json.loads(metadata.read_text())

    subprocess.run([asmr, "reuse", "add", "counter::counter_get"], check=True, cwd=root, env=env)
    lock = root / "asmr.reuse.lock"
    get_files = json.loads(lock.read_text())["files"]
    assert len(get_files) == 2, get_files
    assert not any("counter_inc" in item["name"] for item in get_files)
    get_object = next(item for item in get_files if item["name"] == "counter::counter_get")
    path = staged / "assets/counter/1.0.0" / f'reuse-{get_object["sha256"]}.o'
    unwind = subprocess.check_output(["readelf", "-wf", path], text=True)
    assert unwind.count(" FDE ") == 1 and "DW_CFA_def_cfa_offset: 16" in unwind, unwind
    subprocess.run([asmr, "reuse", "add", "counter::counter_inc"], check=True, cwd=root, env=env)
    all_files = json.loads(lock.read_text())["files"]
    assert len(all_files) == 4, all_files
    assert {item["sha256"] for item in get_files} <= {item["sha256"] for item in all_files}

    subprocess.run([asmr, "reuse", "add", "counter::counter_second"], check=True, cwd=root, env=env)
    merged = json.loads(lock.read_text())["files"]
    assert len(merged) == 6 and not any("counter_first" in item["name"] for item in merged), merged
    subprocess.run([asmr, "reuse", "add", "counter::counter_load"], check=True, cwd=root, env=env)

    (root / "main.s").write_text("""
.globl _start
_start:
    call counter_inc
    call counter_inc
    call counter_get
    cmpq $2, %rax
    jne failure
    call counter_second
    cmpq $456, %rax
    jne failure
    call counter_load
    xorl %edi, %edi
    cmpq $456, %rax
    setne %dil
    jmp finish
failure:
    movl $1, %edi
finish:
    movl $60, %eax
    syscall
.section .rodata.cst16,"aM",@progbits,16
    .quad 455, 456
.section .note.GNU-stack,"",@progbits
""")
    subprocess.run(["as", "main.s", "-o", "main.o"], check=True, cwd=root)
    subprocess.run(["ld", "-o", "check", "main.o", ".asmr/lib/libasmr-reuse.a"], check=True, cwd=root)
    subprocess.run([root / "check"], check=True)

print("Verified independent downloads and one shared private state across both exports.")
