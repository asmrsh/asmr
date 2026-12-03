# src/task.s — Modern task runner for `asmr.toml` `[tasks]`
# Supports:
#   asmr task                  # list all [tasks] in asmr.toml
#   asmr task <name> [args...] # run [tasks].<name> via /bin/sh -c (forwards args)
#   asmr <name> [args...]      # shorthand fallback when <name> is a [tasks] entry

.include "std/syscall.inc"
.include "std/mem.inc"
.include "std/io.inc"
.include "std/proc.inc"
.include "clasm/args.inc"
.include "clasm/ansi.inc"
.include "toml/toml.inc"

.section .rodata
tsk_fn_toml:      .asciz "asmr.toml"
tsk_sec_tasks:    .asciz "tasks"
tsk_flag_list1:   .asciz "--list"
tsk_flag_list2:   .asciz "-l"
tsk_sh_path:      .asciz "/bin/sh"
tsk_sh_c:         .asciz "-c"
tsk_sh_arg0:      .asciz "asmr-task"
tsk_fwd_args:     .asciz " \"$@\""

tsk_hdr_list:     .asciz "\033[1mTasks in asmr.toml:\033[0m\n"
tsk_item_a:       .asciz "  \033[36m"
tsk_item_b:       .asciz "\033[0m  ->  "
tsk_run_a:        .asciz "\033[36m▸ "
tsk_run_b:        .asciz "\033[0m: "
tsk_nl:           .asciz "\n"

tsk_err_notoml:   .asciz "asmr.toml not found in current directory"
tsk_err_notasks:  .asciz "No [tasks] defined in asmr.toml"
tsk_err_notfound: .asciz "task not found in [tasks] of asmr.toml"

.section .bss
tsk_toml_buf:     .space 32768
tsk_cmd_buf:      .space 4096
tsk_sh_buf:       .space 4128
tsk_argv:         .space 544      # up to 68 pointers (sh, -c, cmd, $0, 63 args, NULL)

.text

# Callback for toml_iter_section: rdi = key, rsi = val, rdx = ctx
tsk_list_cb:
    pushq %r12
    pushq %r13
    movq  %rdi, %r12
    movq  %rsi, %r13

    leaq  tsk_item_a(%rip), %rdi
    call  std_print
    movq  %r12, %rdi
    call  std_print
    leaq  tsk_item_b(%rip), %rdi
    call  std_print
    movq  %r13, %rdi
    call  std_print
    leaq  tsk_nl(%rip), %rdi
    call  std_print

    popq  %r13
    popq  %r12
    ret

# Helper: check if cmd in %rdi already references "$@" or "$1" -> eax = 1/0
tsk_has_pos_ref:
1:
    movzbl (%rdi), %eax
    testl %eax, %eax
    jz    2f
    cmpl  $'$', %eax
    jne   11f
    movzbl 1(%rdi), %ecx
    cmpl  $'@', %ecx
    je    3f
    cmpl  $'*', %ecx
    je    3f
    cmpl  $'1', %ecx
    je    3f
11:
    incq  %rdi
    jmp   1b
2:
    xorl  %eax, %eax
    ret
3:
    movl  $1, %eax
    ret

# Execute task: rdi = task_name, rsi = cmd_str, rdx = extra_arg_start_idx -> rax = exit_code
tsk_exec:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq  %rdi, %r12           # task_name
    movq  %rsi, %r13           # cmd_str
    movq  %rdx, %r14           # extra_arg_start_idx

    # Print "▸ <name>: <cmd>\n"
    leaq  tsk_run_a(%rip), %rdi
    call  std_print
    movq  %r12, %rdi
    call  std_print
    leaq  tsk_run_b(%rip), %rdi
    call  std_print
    movq  %r13, %rdi
    call  std_print
    leaq  tsk_nl(%rip), %rdi
    call  std_print

    # Copy cmd into tsk_sh_buf
    leaq  tsk_sh_buf(%rip), %rdi
    movq  %r13, %rsi
    call  std_strcpy
    movq  %rax, %r15           # end of copied cmd

    # If extra args exist and cmd doesn't reference $@/$*/$1, append ` "$@"`
    movq  asmr_g_argc(%rip), %rbx
    cmpq  %rbx, %r14
    jge   1f
    movq  %r13, %rdi
    call  tsk_has_pos_ref
    testl %eax, %eax
    jnz   1f
    movq  %r15, %rdi
    leaq  tsk_fwd_args(%rip), %rsi
    call  std_strcpy
1:
    # Build argv: ["/bin/sh", "-c", tsk_sh_buf, "asmr-task", extra_args..., NULL]
    leaq  tsk_argv(%rip), %rax
    leaq  tsk_sh_path(%rip), %rcx
    movq  %rcx, 0(%rax)
    leaq  tsk_sh_c(%rip), %rcx
    movq  %rcx, 8(%rax)
    leaq  tsk_sh_buf(%rip), %rcx
    movq  %rcx, 16(%rax)
    leaq  tsk_sh_arg0(%rip), %rcx
    movq  %rcx, 24(%rax)

    movq  $4, %rcx             # dst idx in tsk_argv
    movq  asmr_g_argv(%rip), %rdx
2:
    cmpq  %rbx, %r14
    jge   3f
    cmpq  $66, %rcx
    jge   3f
    movq  (%rdx,%r14,8), %rdi
    movq  %rdi, (%rax,%rcx,8)
    incq  %rcx
    incq  %r14
    jmp   2b
3:
    movq  $0, (%rax,%rcx,8)

    leaq  tsk_sh_path(%rip), %rdi
    leaq  tsk_argv(%rip), %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  std_spawn_wait

    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# ============================================================================
# asmr task [--list | <name> [args...]]
# ============================================================================
.globl asmr_cmd_task
asmr_cmd_task:
    pushq %r12
    pushq %r13
    pushq %r14

    leaq  tsk_fn_toml(%rip), %rdi
    leaq  tsk_toml_buf(%rip), %rsi
    movq  $32767, %rdx
    call  std_read_file
    testq %rax, %rax
    jle   .Ltsk_no_toml
    leaq  tsk_toml_buf(%rip), %rcx
    movb  $0, (%rcx,%rax,1)

    movq  asmr_g_argc(%rip), %r12
    cmpq  $3, %r12
    jl    .Ltsk_list

    movq  asmr_g_argv(%rip), %r13
    movq  16(%r13), %r14       # argv[2]
    movq  %r14, %rdi
    leaq  tsk_flag_list1(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltsk_list
    movq  %r14, %rdi
    leaq  tsk_flag_list2(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltsk_list

    # Look up [tasks].<argv[2]>
    leaq  tsk_toml_buf(%rip), %rdi
    leaq  tsk_sec_tasks(%rip), %rsi
    movq  %r14, %rdx
    leaq  tsk_cmd_buf(%rip), %rcx
    movq  $4096, %r8
    call  toml_get
    testl %eax, %eax
    jz    .Ltsk_not_found

    movq  %r14, %rdi
    leaq  tsk_cmd_buf(%rip), %rsi
    movq  $3, %rdx
    call  tsk_exec
    jmp   .Ltsk_ret

.Ltsk_list:
    leaq  tsk_hdr_list(%rip), %rdi
    call  std_print
    leaq  tsk_toml_buf(%rip), %rdi
    leaq  tsk_sec_tasks(%rip), %rsi
    leaq  tsk_list_cb(%rip), %rdx
    xorq  %rcx, %rcx
    call  toml_iter_section
    testq %rax, %rax
    jnz   1f
    leaq  tsk_err_notasks(%rip), %rdi
    call  clasm_print_err
1:
    xorq  %rax, %rax
    jmp   .Ltsk_ret

.Ltsk_no_toml:
    leaq  tsk_err_notoml(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Ltsk_ret

.Ltsk_not_found:
    leaq  tsk_err_notfound(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax

.Ltsk_ret:
    popq  %r14
    popq  %r13
    popq  %r12
    ret

# ============================================================================
# Shorthand fallback: try running argv[1] as a [tasks] entry in ./asmr.toml
#   rdi = argv[1] -> rax = -1 if not found, else task exit code (0..255)
# ============================================================================
.globl asmr_try_run_task
asmr_try_run_task:
    pushq %r12
    movq  %rdi, %r12

    leaq  tsk_fn_toml(%rip), %rdi
    leaq  tsk_toml_buf(%rip), %rsi
    movq  $32767, %rdx
    call  std_read_file
    testq %rax, %rax
    jle   .Ltrt_none
    leaq  tsk_toml_buf(%rip), %rcx
    movb  $0, (%rcx,%rax,1)

    leaq  tsk_toml_buf(%rip), %rdi
    leaq  tsk_sec_tasks(%rip), %rsi
    movq  %r12, %rdx
    leaq  tsk_cmd_buf(%rip), %rcx
    movq  $4096, %r8
    call  toml_get
    testl %eax, %eax
    jz    .Ltrt_none

    movq  %r12, %rdi
    leaq  tsk_cmd_buf(%rip), %rsi
    movq  $2, %rdx
    call  tsk_exec
    jmp   .Ltrt_ret

.Ltrt_none:
    movq  $-1, %rax
.Ltrt_ret:
    popq  %r12
    ret
