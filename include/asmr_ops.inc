.ifndef ASMR_OPS_INC
.equ ASMR_OPS_INC, 1

# Copy into a static buffer. %rax points to the terminating NUL.
.macro copy_str dst, src, copy=std_strcpy
    leaq  \dst(%rip), %rdi
    leaq  \src(%rip), %rsi
    call  \copy
.endm

# Copy a NUL-terminated string from an operand into a static buffer.
.macro copy_cstr dst, src
    leaq  \dst(%rip), %rdi
    movq  \src, %rsi
    call  std_strcpy
.endm

# Append static strings in order at the cursor in %rax.
.macro append_str sources:vararg
    .irp src, \sources
        movq  %rax, %rdi
        leaq  \src(%rip), %rsi
        call  std_strcpy
    .endr
.endm

# Append static strings using the direct mem entry point.
.macro append_mem sources:vararg
    .irp src, \sources
        movq  %rax, %rdi
        leaq  \src(%rip), %rsi
        call  mem_strcpy
    .endr
.endm

# Append the string pointed to by an operand at the cursor in %rax.
.macro append_cstr src, copy=std_strcpy
    movq  %rax, %rdi
    movq  \src, %rsi
    call  \copy
.endm

# Test a static path. ZF is set when std_file_exists returns zero.
.macro path_exists path
    leaq  \path(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
.endm

# Open a static path with flags that do not require a creation mode.
.macro open_path path, flags=
    movq  $STD_SYS_OPEN, %rax
    leaq  \path(%rip), %rdi
    .ifb \flags
        xorq  %rsi, %rsi
    .else
        movq  \flags, %rsi
    .endif
    xorq  %rdx, %rdx
    syscall
.endm

# Read a directory batch into a static 8 KiB buffer.
.macro read_dirents fd, buffer
    movq  $STD_SYS_GETDENTS64, %rax
    movq  \fd, %rdi
    leaq  \buffer(%rip), %rsi
    movq  $8192, %rdx
    syscall
.endm

# Load three static pointers into the first three SysV argument registers.
.macro load_arg_ptrs first, second, third
    leaq  \first(%rip), %rdi
    leaq  \second(%rip), %rsi
    leaq  \third(%rip), %rdx
.endm

# Compare the string in %rdi with a static string. ZF means no match.
.macro test_str src, compare=std_streq
    leaq  \src(%rip), %rsi
    call  \compare
    testl %eax, %eax
.endm

.macro print_error message
    leaq  \message(%rip), %rdi
    call  clasm_print_err
.endm

# Print to stderr and leave the failing command status in %rax.
.macro fail_status message
    print_error \message
    movq  $1, %rax
.endm

.macro print_str sources:vararg
    .irp src, \sources
        leaq  \src(%rip), %rdi
        call  std_print
    .endr
.endm

# Add static argument pointers to argv[slot++] using %rax as scratch.
.macro argv_append argv, slot, sources:vararg
    .irp src, \sources
        leaq  \src(%rip), %rax
        movq  %rax, (\argv,\slot,8)
        incq  \slot
    .endr
.endm

# Read a field from a static TOML buffer into a named output buffer.
.macro read_toml doc, section, key, out, capacity
    leaq  \doc(%rip), %rdi
    leaq  \section(%rip), %rsi
    leaq  \key(%rip), %rdx
    leaq  \out(%rip), %rcx
    movq  $\capacity, %r8
    call  toml_get
.endm

# Read a string from the JSON span in %rdi/%rsi into the given buffer.
.macro read_json_str key, out, capacity
    leaq  \key(%rip), %rdx
    leaq  \out(%rip), %rcx
    movq  $\capacity, %r8
    call  json_get_str
.endm

# Read the path in %rdi into a static buffer with NUL space included.
.macro read_file_into out, capacity:vararg
    leaq  \out(%rip), %rsi
    movq  $\capacity, %rdx
    call  std_read_file
.endm

# Run a tool with argv at %rsp and ASMR's inherited environment.
.macro spawn_stack_argv tool
    leaq  \tool(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  std_spawn_wait
.endm

.endif
