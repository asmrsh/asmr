.include "std/syscall.inc"
.include "clasm/ansi.inc"

.section .rodata
docs_env:          .asciz "/usr/bin/env"
docs_python:       .asciz "python3"
docs_isolated:     .asciz "-I"
docs_execute:      .asciz "-c"
docs_program:
    .incbin "include/asmr-docs.py.inc"
    .byte 0
reuse_program:
    .incbin "include/asmr-reuse.py.inc"
    .byte 0
reuse_lock_path:   .asciz "asmr.reuse.lock"
docs_exec_error:   .asciz "cannot start python3 for this asmr command"

.text
## Generate a static site from a project's manifest and source files.
.globl asmr_cmd_docs
asmr_cmd_docs:
    leaq  docs_program(%rip), %r10
    movq  $2, %r8
    jmp   .Lpython

## Run the sparse dependency subcommands.
.globl asmr_cmd_reuse
asmr_cmd_reuse:
    leaq  reuse_program(%rip), %r10
    movq  $2, %r8
    jmp   .Lpython

## Restore sparse dependencies after native sync, when a sparse lock exists.
.globl asmr_reuse_after_sync
asmr_reuse_after_sync:
    movq  $STD_SYS_OPEN, %rax
    leaq  reuse_lock_path(%rip), %rdi
    xorq  %rsi, %rsi
    xorq  %rdx, %rdx
    syscall
    testq %rax, %rax
    js    .Lreuse_absent
    movq  %rax, %rdi
    movq  $STD_SYS_CLOSE, %rax
    syscall
    leaq  reuse_program(%rip), %r10
    movq  $1, %r8
    jmp   .Lpython
.Lreuse_absent:
    xorq  %rax, %rax
    ret

.Lpython:
    pushq %rbp
    movq  %rsp, %rbp
    # /usr/bin/env python3 -I -c <program> [arguments...] NULL
    movq  asmr_g_argc(%rip), %rcx
    leaq  48(,%rcx,8), %rax
    subq  %rax, %rsp
    leaq  docs_env(%rip), %rdi
    movq  %rdi, 0(%rsp)
    leaq  docs_python(%rip), %rax
    movq  %rax, 8(%rsp)
    leaq  docs_isolated(%rip), %rax
    movq  %rax, 16(%rsp)
    leaq  docs_execute(%rip), %rax
    movq  %rax, 24(%rsp)
    movq  %r10, 32(%rsp)
    leaq  40(%rsp), %r10
    movq  asmr_g_argv(%rip), %r9
.Ldocs_copy:
    movq  (%r9,%r8,8), %rax
    movq  %rax, (%r10)
    addq  $8, %r10
    incq  %r8
    cmpq  %rcx, %r8
    jle   .Ldocs_copy
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    movq  $STD_SYS_EXECVE, %rax
    syscall
    movq  %rbp, %rsp
    leaq  docs_exec_error(%rip), %rdi
    call  clasm_print_err
    popq  %rbp
    ret
