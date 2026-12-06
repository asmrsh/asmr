#!/usr/bin/env python3
"""Check explicit source contracts in the native API and project tree."""

import os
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
.globl sample_declared,sample_inferred
sample_declared: # asmr-api: {declared}
    sample_body
    ret
.globl sample_declared_tail
gas_tail sample_declared_tail, sample_declared # asmr-api: {declared}
sample_inferred:
    movq %rdi, %rax
    .macro sample_unused
        call other
    .endm
    ret
.global sample_incomplete, sample_stack_raw # symbols in one declaration
sample_incomplete: # asmr-api: in: rsi
    movq %rdi, %rax
    ret
sample_stack_raw:
    pushq %r12
    pushq %rsi
    pushq %r9
    movq %rdi, %r12
    movq %r12, %rax
    popq %r9
    popq %rsi
    popq %r12
    ret
.globl sample_stack_macro
sample_stack_macro:
    gas_push r12, rsi, r9 # preserve args
    movq %rdi, %r12
    movq %r12, %rax
    gas_pop r9, rsi, r12
    ret
.globl sample_stack_cfi
sample_stack_cfi:
    gas_cfi_push 16, r12, rsi, r9
    movq %rdi, %r12
    movq %r12, %rax
    gas_cfi_pop 24, r9, rsi, r12
    ret
.globl sample_cases_raw
sample_cases_raw:
    cmpb $'h', %dil
    jz 1f
    cmpb $'v', %dil
    je 1f
1:
    ret
.globl sample_cases_macro
sample_cases_macro:
    gas_je_cases b, %dil, $'h', 1f, $'v', 1f
1:
    ret
.globl sample_test_raw
sample_test_raw:
    testq %rdi, %rdi
    jz 1f
    testl %esi, %esi
    jnz 1f
    testb %dl, %dl
    js 1f
    testq %rcx, %rcx
    jl 1f
    testq %r8, %r8
    jle 1f
1:
    ret
.globl sample_test_macro
sample_test_macro:
    gas_test_jz q, %rdi, 1f
    gas_test_jnz l, %esi, 1f
    gas_test_js b, %dl, 1f
    gas_test_jl q, %rcx, 1f
    gas_test_jle q, %r8, 1f
1:
    ret
.globl sample_address_raw
sample_address_raw:
    movq %rsi, %rdx
    leaq data(%rip), %rdi
    call consume
    ret
.globl sample_address_macro
sample_address_macro:
    movq %rsi, %rdx
    gas_call_addr data, consume
    ret
.globl sample_cstr_raw
sample_cstr_raw:
    movq %rdx, %rdi
    leaq data(%rip), %rsi
    call consume
    testl %eax, %eax
    ret
.globl sample_cstr_macro
sample_cstr_macro:
    movq %rdx, %rdi
    gas_test_cstr data, consume
    ret
.globl sample_save_raw
sample_save_raw:
    movq %rdi, %rsi
    movq %rsi, %r11
    movq %rcx, %rdx
    movq %r9, %rax
    ret
.globl sample_save_positional
sample_save_positional:
    gas_save_args "rsi", r11, , rdx, , rax
    ret
.globl sample_save_keywords
sample_save_keywords:
    gas_save_args sixth=rax, fourth = rdx, second=r11, first=rsi
    ret
.globl sample_pass_raw, sample_pass_macro
sample_pass_raw:
    movq %rsi, %rdi
    movq %rdi, %rsi
    movq %r8, %rcx
    ret
sample_pass_macro:
    gas_pass_args fourth=r8, first=rsi, second=rdi
    ret
.globl sample_syscall_raw
sample_syscall_raw:
    movq %rsi, %rax
    syscall
    ret
.globl sample_syscall_macro
sample_syscall_macro:
    linux_syscall0 %rsi
    ret
.globl sample_syscall32_raw, sample_syscall32_macro
sample_syscall32_raw:
    movl %esi, %eax
    syscall
    ret
sample_syscall32_macro:
    linux_sysl %esi
    ret
.globl sample_cmp_branch_raw, sample_cmp_branch_macro
sample_cmp_branch_raw:
    cmpq $4, %rax
    jne 1f
1:
    ret
sample_cmp_branch_macro:
    gas_raxne 4, 1f
1:
    ret
.globl sample_digit_raw, sample_digit_macro, sample_digit_named, sample_digit_space
sample_digit_raw:
    subl $'0', %edi
    cmpl $9, %edi
    ja 1f
1:
    ret
sample_digit_macro:
    gas_digit 1f, %edi
1:
    ret
sample_digit_named:
    gas_digit value = "%edi", target = 1f
1:
    ret
sample_digit_space:
    gas_digit 1f %edi
1:
    ret
.globl sample_digit_default
sample_digit_default:
    gas_digit target=1f # optional %edi does not appear here
1:
    ret
.globl sample_span_raw, sample_span_macro, sample_span32_macro
sample_span_raw:
    movq 8(%rdi,%r8,8), %rdi
    leaq data(%rip), %rsi
    movq $32, %rdx
    ret
sample_span_macro:
    gas_span "8(%rdi,%r8,8)", data, 32
    ret
sample_span32_macro:
    gas_span32 length=32, label=data, source="8(%rdi,%r8,8)" # do not read %r9
    ret
.globl sample_syscall3_raw
sample_syscall3_raw:
    movq %rdx, %rax
    movq %rsi, %rdi
    movq 8(%rdi,%r8,8), %rsi
    movq %rdi, %rdx
    syscall
    ret
.globl sample_syscall3_macro
sample_syscall3_macro:
    linux_syscall3 %rdx, %rsi, "8(%rdi,%r8,8)", %rdi
    ret
.globl sample_close_raw
sample_close_raw:
    movq $3, %rax
    movq %rsi, %rdi
    syscall
    ret
.globl sample_close_macro
sample_close_macro:
    close_fd %rsi
    ret
.rodata
.globl sample_compiler_section
gas_rust_section sample_compiler_section, none, .text.unlikely
sample_compiler_section:
    movq %rsi, %rax
    ret
"""
    (project / "src" / "main.s").write_bytes(source.replace("\n", "\r\n").encode())
    for command in ("api", "tree"):
        output = subprocess.check_output([asmr, command], cwd=project, text=True)
        assert "sample_declared" in output and f"# {declared}" in output, output
        assert output.count(f"# {inferred}") == 2, output
        assert output.count(f"# {declared}") == 2, output
        assert any("sample_declared_tail" in line and line.endswith(f"# {declared}")
                   for line in output.splitlines()), output
        lines = output.splitlines()
        contracts = [line.split("# ", 1)[1] for line in lines
                     if "sample_stack_" in line]
        assert contracts == ["in: rdi, rsi, r9 | clobber: rax, rsi, r9 | ret: rax"] * 3, output
        contracts = [line.split("# ", 1)[1] for line in lines
                     if "sample_cases_raw " in line or "sample_cases_macro " in line]
        assert contracts == ["in: rdi | clobber: none | ret: void"] * 2, output
        contracts = [line.split("# ", 1)[1] for line in lines
                     if "sample_test_raw " in line or "sample_test_macro " in line]
        assert contracts == ["in: rdi, rsi, rdx, rcx, r8 | clobber: none | ret: void"] * 2, output
        contracts = [line.split("# ", 1)[1] for line in lines
                     if "sample_address_raw " in line or "sample_address_macro " in line]
        assert contracts == ["in: rsi | clobber: rax, rcx, rdx, rsi, rdi, r8, r9, r10, r11 | ret: rax"] * 2, output
        contracts = [line.split("# ", 1)[1] for line in lines
                     if "sample_cstr_raw " in line or "sample_cstr_macro " in line]
        assert contracts == ["in: rdx | clobber: rax, rcx, rdx, rsi, rdi, r8, r9, r10, r11 | ret: rax"] * 2, output
        contracts = [line.split("# ", 1)[1] for line in lines if "sample_save_" in line]
        assert contracts == ["in: rdi, rcx, r9 | clobber: rax, rdx, rsi, r11 | ret: rax"] * 3, output
        contracts = [line.split("# ", 1)[1] for line in lines if "sample_pass_" in line]
        assert contracts == ["in: rsi, r8 | clobber: rcx, rsi, rdi | ret: void"] * 2, output
        contracts = [line.split("# ", 1)[1] for line in lines
                     if "sample_syscall_raw " in line or "sample_syscall_macro " in line]
        assert contracts == ["in: rsi | clobber: rax, rcx, r11 | ret: rax"] * 2, output
        contracts = [line.split("# ", 1)[1] for line in lines if "sample_syscall32_" in line]
        assert contracts == ["in: rsi | clobber: rax, rcx, r11 | ret: rax"] * 2, output
        contracts = [line.split("# ", 1)[1] for line in lines if "sample_cmp_branch_" in line]
        assert contracts == ["in: none | clobber: none | ret: void"] * 2, output
        contracts = [line.split("# ", 1)[1] for line in lines if "sample_digit_" in line]
        assert contracts == (["in: rdi | clobber: rdi | ret: void"] * 4
                             + ["in: none | clobber: rax | ret: rax"]), output
        contracts = [line.split("# ", 1)[1] for line in lines if "sample_span" in line]
        assert contracts == ["in: rdi, r8 | clobber: rdx, rsi, rdi | ret: void"] * 3, output
        contracts = [line.split("# ", 1)[1] for line in lines
                     if "sample_syscall3_raw " in line or "sample_syscall3_macro " in line]
        assert contracts == ["in: rsi, rdx, r8 | clobber: rax, rcx, rdx, rsi, rdi, r11 | ret: rax"] * 2, output
        contracts = [line.split("# ", 1)[1] for line in lines
                     if "sample_close_raw " in line or "sample_close_macro " in line]
        assert contracts == ["in: rsi | clobber: rax, rcx, rdi, r11 | ret: rax"] * 2, output
        assert any("sample_compiler_section " in line and
                   line.endswith("# in: rsi | clobber: rax | ret: rax") for line in lines), output

    limit = int(subprocess.check_output([asmr, "api", "--max-source-bytes"], text=True))
    assert limit > 256 * 1024
    tail = b".text\n.globl sample_tail\nsample_tail:\n    movq %rdi, %rax\n    ret"
    large = project / "large.s"
    padding = limit - len(tail)
    large.write_bytes(b"#" + b" " * (padding - 2) + b"\n" + tail)
    output = subprocess.check_output([asmr, "api", large], text=True)
    assert "sample_tail" in output and f"# {inferred}" in output, output
    with large.open("ab") as append:
        append.write(b"\n")
    result = subprocess.run([asmr, "api", large], capture_output=True, text=True)
    assert result.returncode == 1 and "source exceeds byte limit" in result.stderr, result
    assert "sample_tail" not in result.stdout

    # A checkout build must use its own API extractor even when another asmr
    # appears first on PATH.
    tools = project / "bin"
    tools.mkdir()
    stale = tools / "asmr"
    stale.write_text("#!/bin/sh\nexit 42\n")
    stale.chmod(0o755)
    scanner = tools / "gas-macro"
    scanner.write_text("#!/bin/sh\nexec \"$ASMR_API\" api src/main.s\n")
    scanner.chmod(0o755)
    subprocess.run(["git", "init", "-q"], cwd=project, check=True)
    subprocess.run(["git", "add", "src/main.s"], cwd=project, check=True)
    env = os.environ.copy()
    env.pop("ASMR_API", None)
    env.update(PATH=f"{tools}{os.pathsep}{env.get('PATH', os.defpath)}", GAS_MACRO=str(scanner))
    command = [asmr, "reuse", "scan", "--staged", "--api-check"]
    output = subprocess.check_output(command, cwd=project, env=env, text=True)
    assert f"# {declared}" in output
    result = subprocess.run(command, cwd=project, env=env | {"ASMR_API": str(stale)})
    assert result.returncode == 42

    scanner.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\n')
    output = subprocess.check_output(
        [asmr, "reuse", "scan", "--workspace", "first", "--workspace", "second", "--apply", "--api-check",
         "--asff-check", "--compact-includes", "--rust-call-aliases", "--rust-declarations", "--skip-failed",
         "--data-runs", "--cfi-runs", "--repeat-data", "--only-rule", "gas_nop5", "--only-rule", "gas_nop8"],
        cwd=project, env=env, text=True,
    )
    assert output.splitlines() == ["apply", "--verify", "--workspace", "--api-check", "--asff-check",
                                   "--compact-includes", "--skip-failed", "--data-runs", "--cfi-runs", "--repeat-data",
                                   "--rust-call-aliases", "--rust-declarations",
                                   "--only-rule", "gas_nop5", "--only-rule", "gas_nop8",
                                   "--", "first", "second"], output
    output = subprocess.check_output(
        [asmr, "reuse", "scan", "--workspace", "first", "--suggest-imports"],
        cwd=project, env=env, text=True,
    )
    assert output.splitlines() == ["scan", "--verify", "--workspace", "--suggest-imports", "--", "first"], output
    output = subprocess.check_output(
        [asmr, "reuse", "scan", "--staged", "--discover", "3", "--vary-immediates"],
        cwd=project, env=env, text=True,
    )
    assert "--vary-immediates" in output.splitlines(), output
print("Declared contracts and ordinary source inference verified.")
