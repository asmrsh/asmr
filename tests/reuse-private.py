#!/usr/bin/env python3
"""Private ELF sections are shared by sparse entry points without becoming APIs."""

import hashlib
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
    source = provider / "src/counter.s"
    source.write_text("""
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
    .quad 999, 1000
duplicate_constant:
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
.section .text.counter_duplicate,"ax",@progbits
.globl counter_duplicate
counter_duplicate:
    movq duplicate_constant+8(%rip), %rax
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

.section .rodata.cst8.protected,"aM",@progbits,8
    .quad 13
protected_constant:
    .quad 23, 29
.section .text.counter_protected,"ax",@progbits
.globl counter_protected
counter_protected:
    movq protected_constant+8(%rip), %rax
    ret

.section .rodata.cst8.aligned,"aM",@progbits,8
.p2align 4
    .quad 31
aligned_constant:
    .quad 37
.section .text.counter_aligned,"ax",@progbits
.globl counter_aligned
counter_aligned:
    movq aligned_constant(%rip), %rax
    ret
""")
    staged = root / "registry"
    asset_url = (staged / "assets").as_uri() + "/{package}/{version}/{asset}"
    command = [sys.executable, publish, "--url", asset_url, "--compress", "--bundle"]
    subprocess.run([*command, "--out", staged, provider], check=True)
    original = source.read_text()
    source.write_text("".join(f".equ ASMR_TEST_GUARD_{num}, 1\n" for num in range(20)) + original)
    rebuilt = root / "rebuilt"
    subprocess.run([*command, "--out", rebuilt, provider], check=True)
    assert {p.relative_to(staged): p.read_bytes() for p in staged.rglob("*") if p.is_file()} == {
        p.relative_to(rebuilt): p.read_bytes() for p in rebuilt.rglob("*") if p.is_file()
    }, "Unused absolute symbols changed sparse artifacts or metadata"
    namespace = hashlib.sha256(b"counter/1.0.0").hexdigest()[:24]
    source.write_text(f".equ __asmr_private_{namespace}_0, 1\n" + original)
    collision = subprocess.run([*command, "--out", root / "collision", provider],
                               capture_output=True, text=True)
    assert collision.returncode and "sparse private alias conflicts" in collision.stderr, collision
    index = staged / "index"
    env = dict(os.environ, ASMR_INDEX=index.as_uri(), XDG_CACHE_HOME=str(root / "cache"))
    (root / "asmr.toml").write_text('[package]\nname = "use-counter"\nversion = "1.0.0"\n')
    symbols = index / "reuse" / "v1" / "symbols"
    assert {path.stem for path in symbols.glob("*/*.json")} == {
        "counter_get", "counter_inc", "counter_first", "counter_second", "counter_load",
        "counter_duplicate", "counter_protected", "counter_aligned",
    }
    pointer = json.loads(next(symbols.glob("*/counter_load.json")).read_text())["counter"]["1.0.0"]
    metadata = index / "reuse/v1/packages/counter/1.0.0" / f"{pointer}.json"
    assert "private_code_sha256" in json.loads(metadata.read_text())
    for suffix, values in (("protected", (13, 23, 29)), ("aligned", (31, 37))):
        exported = next(symbols.glob(f"*/counter_{suffix}.json"))
        pointer = json.loads(exported.read_text())["counter"]["1.0.0"]
        files = json.loads(metadata.with_name(f"{pointer}.json").read_text())["files"]
        pool_object = staged / "assets/counter/1.0.0" / f"reuse-{files[-1]['sha256']}.o"
        literal = root / suffix
        subprocess.run(["objcopy", "--dump-section", f".rodata.cst8.{suffix}={literal}", pool_object], check=True)
        assert literal.read_bytes() == b"".join(value.to_bytes(8, "little") for value in values)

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
    pool, = [item for item in merged if item not in all_files and ".support." in item["name"]]
    pool_object = staged / "assets/counter/1.0.0" / f'reuse-{pool["sha256"]}.o'
    literals = root / "literal-pool"
    subprocess.run(["objcopy", "--dump-section", f".rodata.cst16={literals}", pool_object], check=True)
    assert literals.read_bytes() == b"".join(value.to_bytes(8, "little") for value in (123, 124, 455, 456))
    preview = json.loads(subprocess.check_output([asmr, "reuse", "plan", "--brief", "counter::counter_duplicate"],
                                                cwd=root, env=env))
    assert preview["downloads"] == 1 and preview["objects"]["cached"] == len(merged), preview
    subprocess.run([asmr, "reuse", "add", "counter::counter_duplicate"], check=True, cwd=root, env=env)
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
    call counter_duplicate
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
