.include "gas-macros/stack.inc"
.include "std/syscall.inc"
.include "clasm/ansi.inc"
.include "include/asmr_ops.inc"
.include "asmr-reuse/linux/linux_syscall0.inc"

.equ ASMR_MEMFD_CREATE, 319

.section .rodata
docs_env:          .asciz "/usr/bin/env"
docs_python:       .asciz "python3"
docs_isolated:     .asciz "-I"
docs_execute:      .asciz "-c"
docs_fd_name:      .asciz "asmr-python"
docs_bootstrap:
    .ascii "import os, sys\n"
    .ascii "fd = int(sys.argv.pop(1))\n"
    .ascii "with os.fdopen(fd, 'rb') as script:\n"
    .ascii "    script.seek(0)\n"
    .ascii "    source = script.read()\n"
    .asciz "exec(compile(source, '<asmr>', 'exec'))\n"
docs_program:
    .incbin "include/asmr-docs.py.inc"
docs_program_end:
reuse_program:
    .incbin "include/asmr-reuse.py.inc"
reuse_program_end:
package_program:
    .incbin "include/asmr-package.py.inc"
package_program_end:
reuse_lock_path:   .asciz "asmr.reuse.lock"
reuse_self_path:   .asciz "/proc/self/exe"
docs_exec_error:   .asciz "cannot start python3 for this asmr command"

.bss
reuse_executable:  .skip 4096
docs_fd_text:      .skip 21

.text
## Generate a static site from a project's manifest and source files.
.globl asmr_cmd_docs
asmr_cmd_docs:
    leaq  docs_program(%rip), %r10
    movq  $docs_program_end-docs_program, %r9
    movq  $2, %r8
    jmp   .Lpython

## Run the sparse dependency subcommands.
.globl asmr_cmd_reuse
asmr_cmd_reuse:
    movq  $2, %r8
    jmp   .Lreuse_python

.globl asmr_cmd_package
asmr_cmd_package:
    movq  $1, %r8
    leaq  package_program(%rip), %r10
    movq  $package_program_end-package_program, %r9
    jmp   .Lpython

## Restore sparse dependencies after native sync, when a sparse lock exists.
.globl asmr_reuse_after_sync
asmr_reuse_after_sync:
    open_path reuse_lock_path
    testq %rax, %rax
    js    .Lreuse_absent
    movq  %rax, %rdi
    linux_syscall0 $STD_SYS_CLOSE
    movq  $1, %r8
.Lreuse_python:
    leaq  reuse_program(%rip), %r10
    movq  $reuse_program_end-reuse_program, %r9
    jmp   .Lpython
.Lreuse_absent:
    xorq  %rax, %rax
    ret

.Lpython:
    gas_push rbp, r12, r13, r14, r15
    movq  %rsp, %rbp
    movq  %r10, %r12
    movq  %r9, %r13
    movq  %r8, %r14
    # Keep the embedded program outside argv, whose individual entries are bounded.
    leaq  docs_fd_name(%rip), %rdi
    xorl  %esi, %esi
    linux_syscall0 $ASMR_MEMFD_CREATE
    testq %rax, %rax
    js    .Lpython_error
    movq  %rax, %r15
    movq  %rax, %rdi
    movq  %r12, %rsi
    movq  %r13, %rdx
    call  std_write_all
    cmpq  %r13, %rax
    jne   .Lpython_close
    movq  %r15, %rdi
    leaq  docs_fd_text(%rip), %rsi
    call  mem_u64_to_dec
    # /usr/bin/env python3 -I -c <bootstrap> <fd> [arguments...] NULL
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
    leaq  docs_bootstrap(%rip), %rax
    movq  %rax, 32(%rsp)
    leaq  docs_fd_text(%rip), %rax
    movq  %rax, 40(%rsp)
    leaq  48(%rsp), %r10
    leaq  reuse_program(%rip), %rax
    cmpq  %rax, %r12
    je    .Lpython_self
    leaq  package_program(%rip), %rax
    cmpq  %rax, %r12
    jne   .Lpython_copy
.Lpython_self:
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
    movq  (%r9,%r14,8), %rax
    movq  %rax, (%r10)
    addq  $8, %r10
    incq  %r14
    cmpq  %rcx, %r14
    jle   .Ldocs_copy
    leaq  docs_env(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    linux_syscall0 $STD_SYS_EXECVE
.Lpython_close:
    movq  %r15, %rdi
    linux_syscall0 $STD_SYS_CLOSE
.Lpython_error:
    movq  %rbp, %rsp
    print_error docs_exec_error
    movl  $1, %eax
    gas_pop r15, r14, r13, r12, rbp
    ret
