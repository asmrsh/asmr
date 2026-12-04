.include "std/syscall.inc"
.include "clasm/ansi.inc"
.include "include/asmr_ops.inc"
.include "asmr-reuse/linux/linux_syscall0.inc"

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
reuse_self_path:   .asciz "/proc/self/exe"
docs_exec_error:   .asciz "cannot start python3 for this asmr command"

.bss
reuse_executable:  .skip 4096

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
    open_path reuse_lock_path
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
    leaq  56(,%rcx,8), %rax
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
    leaq  reuse_program(%rip), %rax
    cmpq  %rax, 32(%rsp)
    jne   .Lpython_copy
    # Resolve this binary before execve switches /proc/self/exe to Python.
    leaq  reuse_self_path(%rip), %rdi
    leaq  reuse_executable(%rip), %rsi
    movl  $4096, %edx
    linux_syscall0 $STD_SYS_READLINK
    movq  asmr_g_argc(%rip), %rcx
    testq %rax, %rax
    jle   .Lpython_copy
    cmpq  $4096, %rax
    jae   .Lpython_copy
    leaq  reuse_executable(%rip), %rsi
    movb  $0, (%rsi,%rax)
    movq  %rsi, (%r10)
    addq  $8, %r10
.Lpython_copy:
    movq  asmr_g_argv(%rip), %r9
.Ldocs_copy:
    movq  (%r9,%r8,8), %rax
    movq  %rax, (%r10)
    addq  $8, %r10
    incq  %r8
    cmpq  %rcx, %r8
    jle   .Ldocs_copy
    leaq  docs_env(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    movq  $STD_SYS_EXECVE, %rax
    syscall
    movq  %rbp, %rsp
    print_error docs_exec_error
    popq  %rbp
    ret
