.include "gas-macros/stack.inc"
.include "std/syscall.inc"
.include "mem/mem.inc"
.include "std/io.inc"
.include "clasm/args.inc"
.include "clasm/ansi.inc"
.include "include/asmr_ops.inc"

.section .rodata
wasm_package: .asciz "package"
wasm_target: .asciz "target"
wasm_build: .asciz "build"
wasm_key_assembler: .asciz "assembler"
wasm_key_abi: .asciz "abi"
wasm_key_os: .asciz "os"
wasm_key_entry: .asciz "entry"
wasm_wat: .asciz "wat"
wasm_wasi: .asciz "wasi"
wasm_wasip1: .asciz "wasip1"
wasm_core_target: .asciz "wasm32-unknown-unknown"
wasm_wasi_target: .asciz "wasm32-wasip1"
wasm_suffix: .asciz ".wat"
wasm_main: .asciz "/main.wat"
wasm_slash: .asciz "/"
wasm_ext: .asciz ".wasm"
wasm_tmp: .asciz ".tmp"
wasm_env: .asciz "/usr/bin/env"
wasm_compiler: .asciz "wat2wasm"
wasm_compiler_env: .asciz "ASMR_WAT2WASM="
wasm_output_flag: .asciz "-o"
wasm_separator: .asciz "--"
wasm_built: .asciz "Built WebAssembly -> "
wasm_missing: .asciz "WAT entry not found (set package.entry or provide the selected target's main.wat)"
wasm_compile_failed: .asciz "WAT compilation failed (install WABT wat2wasm or set ASMR_WAT2WASM)"
wasm_write_failed: .asciz "cannot write WebAssembly output"

.bss
wasm_manifest: .skip 8
wasm_name: .skip 8
wasm_output: .skip 8
wasm_value: .skip 256
wasm_input: .skip 4096
wasm_temporary: .skip 4096
wasm_message: .skip 4096
wasm_argv: .skip 64

.text
# The existing TOML reader leaves literal strings single-quoted.
wasm_unquote_literal:
    pushq %r12
    movq %rdi, %r12
    cmpb $39, (%rdi)
    jne .Lwasm_unquote_return
    call mem_strlen
    cmpq $2, %rax
    jb .Lwasm_unquote_return
    cmpb $39, -1(%r12,%rax)
    jne .Lwasm_unquote_return
    movb $0, -1(%r12,%rax)
    movq %r12, %rdi
    leaq 1(%r12), %rsi
    call mem_strcpy
.Lwasm_unquote_return:
    popq %r12
    ret

# Read target metadata, falling back to the package's legacy scalar fields.
wasm_read_metadata:
    pushq %r12
    movq %rdx, %r12
    movb $0, wasm_value(%rip)
    movq wasm_manifest(%rip), %rdi
    leaq wasm_target(%rip), %rsi
    leaq wasm_value(%rip), %rcx
    movl $256, %r8d
    call toml_get
    testq %rax, %rax
    jnz .Lwasm_metadata_compact
    movq wasm_manifest(%rip), %rdi
    leaq wasm_package(%rip), %rsi
    movq %r12, %rdx
    leaq wasm_value(%rip), %rcx
    movl $256, %r8d
    call toml_get
.Lwasm_metadata_compact:
    leaq wasm_value(%rip), %rsi
    movq %rsi, %rdi
.Lwasm_compact_next:
    lodsb
    testb %al, %al
    jz .Lwasm_compact_end
    cmpb $32, %al
    je .Lwasm_compact_next
    cmpb $9, %al
    je .Lwasm_compact_next
    cmpb $10, %al
    je .Lwasm_compact_next
    cmpb $13, %al
    je .Lwasm_compact_next
    cmpb $34, %al
    je .Lwasm_compact_next
    cmpb $39, %al
    je .Lwasm_compact_next
    cmpb $91, %al
    je .Lwasm_compact_next
    cmpb $93, %al
    je .Lwasm_compact_next
    cmpb $44, %al
    je .Lwasm_compact_next
    stosb
    jmp .Lwasm_compact_next
.Lwasm_compact_end:
    movb $0, (%rdi)
    popq %r12
    ret

# rdi = loaded manifest; return an explicit default or a WAT-only target.
.globl asmr_wasm_default_target
asmr_wasm_default_target:
    pushq %r12
    movq %rdi, wasm_manifest(%rip)
    movb $0, wasm_value(%rip)
    leaq wasm_build(%rip), %rsi
    leaq wasm_target(%rip), %rdx
    leaq wasm_value(%rip), %rcx
    movl $256, %r8d
    call toml_get
    leaq wasm_value(%rip), %rdi
    call wasm_unquote_literal
    cmpb $0, wasm_value(%rip)
    jne .Lwasm_default_value
    leaq wasm_key_assembler(%rip), %rdx
    call wasm_read_metadata
    leaq wasm_value(%rip), %rdi
    test_str wasm_wat
    jz .Lwasm_default_native
    leaq wasm_key_abi(%rip), %rdx
    call wasm_read_metadata
    leaq wasm_value(%rip), %rdi
    test_str wasm_wasip1
    jnz .Lwasm_default_wasi
    leaq wasm_key_os(%rip), %rdx
    call wasm_read_metadata
    leaq wasm_value(%rip), %rdi
    test_str wasm_wasi
    jnz .Lwasm_default_wasi
    leaq wasm_core_target(%rip), %rax
    jmp .Lwasm_default_return
.Lwasm_default_wasi:
    leaq wasm_wasi_target(%rip), %rax
    jmp .Lwasm_default_return
.Lwasm_default_value:
    leaq wasm_value(%rip), %rax
    jmp .Lwasm_default_return
.Lwasm_default_native:
    xorl %eax, %eax
.Lwasm_default_return:
    popq %r12
    ret

# rdi = manifest, rsi = package name, rdx = output path buffer.
# Compile one complete module on every invocation; WABT validates before output.
.globl asmr_wasm_build
asmr_wasm_build:
    gas_push r12, r13, r14
    movq %rdi, wasm_manifest(%rip)
    movq %rsi, wasm_name(%rip)
    movq %rdx, wasm_output(%rip)
    movq %rdx, %rdi
    leaq asmr_target_out_dir(%rip), %rsi
    call mem_strcpy
    append_str wasm_slash
    append_cstr wasm_name(%rip)
    append_str wasm_ext
    copy_cstr wasm_temporary, wasm_output(%rip)
    append_str wasm_tmp

    # Remove the previous result before validating the current source.
    call wasm_remove_output
    movb $0, wasm_input(%rip)
    movq wasm_manifest(%rip), %rdi
    leaq wasm_package(%rip), %rsi
    leaq wasm_key_entry(%rip), %rdx
    leaq wasm_input(%rip), %rcx
    movl $4096, %r8d
    call toml_get
    leaq wasm_input(%rip), %rdi
    call wasm_unquote_literal
    leaq wasm_input(%rip), %rdi
    leaq wasm_suffix(%rip), %rsi
    call mem_ends_with
    testl %eax, %eax
    jnz .Lwasm_entry_ready
    copy_str wasm_input, asmr_target_src_dir
    append_str wasm_main
.Lwasm_entry_ready:
    path_exists wasm_input
    jz .Lwasm_missing
    leaq asmr_target_out_dir(%rip), %rdi
    call std_mkdir_p
    testq %rax, %rax
    js .Lwasm_write_error

    movq asmr_g_envp(%rip), %rdi
    leaq wasm_compiler_env(%rip), %rsi
    call clasm_getenv
    testq %rax, %rax
    jz .Lwasm_default_compiler
    cmpb $0, (%rax)
    jne .Lwasm_compiler_ready
.Lwasm_default_compiler:
    leaq wasm_compiler(%rip), %rax
.Lwasm_compiler_ready:
    leaq wasm_argv(%rip), %r13
    movq %rax, 8(%r13)
    leaq wasm_env(%rip), %rax
    movq %rax, 0(%r13)
    leaq wasm_output_flag(%rip), %rax
    movq %rax, 16(%r13)
    leaq wasm_temporary(%rip), %rax
    movq %rax, 24(%r13)
    leaq wasm_separator(%rip), %rax
    movq %rax, 32(%r13)
    leaq wasm_input(%rip), %rax
    movq %rax, 40(%r13)
    movq $0, 48(%r13)
    leaq wasm_env(%rip), %rdi
    movq %r13, %rsi
    movq asmr_g_envp(%rip), %rdx
    call std_spawn_wait
    testq %rax, %rax
    jnz .Lwasm_compile_error

    movq $STD_SYS_RENAME, %rax
    leaq wasm_temporary(%rip), %rdi
    movq wasm_output(%rip), %rsi
    syscall
    testq %rax, %rax
    js .Lwasm_write_error
    copy_str wasm_message, wasm_built
    append_cstr wasm_output(%rip)
    leaq wasm_message(%rip), %rdi
    call clasm_print_ok
    xorl %eax, %eax
    jmp .Lwasm_build_return
.Lwasm_missing:
    print_error wasm_missing
    movl $1, %r12d
    jmp .Lwasm_build_failed
.Lwasm_write_error:
    print_error wasm_write_failed
    movl $1, %r12d
    jmp .Lwasm_build_failed
.Lwasm_compile_error:
    movq %rax, %r12
    print_error wasm_compile_failed
.Lwasm_build_failed:
    call wasm_remove_output
    movq %r12, %rax
.Lwasm_build_return:
    gas_pop r14, r13, r12
    ret

wasm_remove_output:
    movq $STD_SYS_UNLINK, %rax
    movq wasm_output(%rip), %rdi
    syscall
    movq $STD_SYS_UNLINK, %rax
    leaq wasm_temporary(%rip), %rdi
    syscall
    ret

.section .note.GNU-stack,"",@progbits
