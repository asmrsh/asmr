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
docs_exec_error:   .asciz "cannot start python3 for asmr docs"

.text
## Generate a static site from a project's manifest and source files.
.globl asmr_cmd_docs
asmr_cmd_docs:
    pushq %rbp
    movq  %rsp, %rbp
    # /usr/bin/env python3 -I -c <program> [arguments...] NULL
    movq  asmr_g_argc(%rip), %rcx
    leaq  32(,%rcx,8), %rax
    subq  %rax, %rsp
    leaq  docs_env(%rip), %rdi
    movq  %rdi, 0(%rsp)
    leaq  docs_python(%rip), %rax
    movq  %rax, 8(%rsp)
    leaq  docs_isolated(%rip), %rax
    movq  %rax, 16(%rsp)
    leaq  docs_execute(%rip), %rax
    movq  %rax, 24(%rsp)
    leaq  docs_program(%rip), %rax
    movq  %rax, 32(%rsp)
    movq  $2, %r8
    movq  asmr_g_argv(%rip), %r9
.Ldocs_copy:
    movq  (%r9,%r8,8), %rax
    movq  %rax, 24(%rsp,%r8,8)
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
