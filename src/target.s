# src/target.s — Cross-platform & cross-architecture target resolution, toolchain discovery, and QEMU runner
# Native target toolchains and WebAssembly core/WASIp1 source selection.

.include "asmr-reuse/gas-macros/gas_save_args.inc"
.include "asmr-reuse/gas-macros/gas_test_jz.inc"
.include "gas-macros/stack.inc"
.include "std/syscall.inc"
.include "mem/mem.inc"
.include "std/io.inc"
.include "clasm/args.inc"
.include "clasm/ansi.inc"
.include "include/asmr_ops.inc"

.section .rodata
tgt_flag_target:      .asciz "--target"
tgt_env_target:       .asciz "ASMR_TARGET="

# Canonical arch/os/triple names
.irp name, x86_64, aarch64, riscv64, wasm32
tgt_arch_\name: .asciz "\name"
.endr

.irp name, linux, macos, windows, none, wasi
tgt_os_\name: .asciz "\name"
.endr

# Accepted target strings & aliases
tgt_s_x86_linux:      .asciz "x86_64-linux"
tgt_s_x86_linux_gnu:  .asciz "x86_64-unknown-linux-gnu"
tgt_s_x86_linux_gnu2: .asciz "x86_64-linux-gnu"
tgt_s_a64_linux:      .asciz "aarch64-linux"
tgt_s_arm64_linux:    .asciz "arm64-linux"
tgt_s_a64_linux_gnu:  .asciz "aarch64-linux-gnu"
tgt_s_a64_linux_unk:  .asciz "aarch64-unknown-linux-gnu"
tgt_s_arm64:          .asciz "arm64"
tgt_s_rv64_linux:     .asciz "riscv64-linux"
tgt_s_rv64_linux_gnu: .asciz "riscv64-linux-gnu"
tgt_s_rv64_linux_unk: .asciz "riscv64-unknown-linux-gnu"
tgt_s_a64_macos:      .asciz "aarch64-macos"
tgt_s_arm64_macos:    .asciz "arm64-macos"
tgt_s_a64_darwin:     .asciz "aarch64-apple-darwin"
tgt_s_x86_macos:      .asciz "x86_64-macos"
tgt_s_x86_darwin:     .asciz "x86_64-apple-darwin"
tgt_s_x86_windows:    .asciz "x86_64-windows"
tgt_s_x86_win_msvc:   .asciz "x86_64-pc-windows-msvc"
tgt_s_x86_win_mingw:  .asciz "x86_64-w64-mingw32"
tgt_s_a64_windows:    .asciz "aarch64-windows"
tgt_s_arm64_windows:  .asciz "arm64-windows"
tgt_s_a64_win_msvc:   .asciz "aarch64-pc-windows-msvc"
tgt_s_wasm_core:      .asciz "wasm32-unknown-unknown"
tgt_s_wasm_wasi:      .asciz "wasm32-wasip1"
tgt_s_wasm_wasi_old:  .asciz "wasm32-wasi"

# Toolchain paths
tgt_path_as:          .asciz "/usr/bin/as"
tgt_path_ld:          .asciz "/usr/bin/ld"
tgt_path_ar:          .asciz "/usr/bin/ar"
tgt_path_clang:       .asciz "/usr/bin/clang"
tgt_path_lld:         .asciz "/usr/bin/ld.lld"
tgt_path_lld_link:    .asciz "/usr/bin/lld-link"
tgt_path_llvm_ar:     .asciz "/usr/bin/llvm-ar"
tgt_path_a64_as:      .asciz "/usr/bin/aarch64-linux-gnu-as"
tgt_path_a64_ld:      .asciz "/usr/bin/aarch64-linux-gnu-ld"
tgt_path_a64_ar:      .asciz "/usr/bin/aarch64-linux-gnu-ar"
tgt_path_rv64_as:     .asciz "/usr/bin/riscv64-linux-gnu-as"
tgt_path_rv64_ld:     .asciz "/usr/bin/riscv64-linux-gnu-ld"
tgt_path_rv64_ar:     .asciz "/usr/bin/riscv64-linux-gnu-ar"
tgt_path_qemu_a64:    .asciz "/usr/bin/qemu-aarch64"
tgt_path_qemu_a64_s:  .asciz "/usr/bin/qemu-aarch64-static"
tgt_path_qemu_rv64:   .asciz "/usr/bin/qemu-riscv64"
tgt_path_qemu_rv64_s: .asciz "/usr/bin/qemu-riscv64-static"

# Path building pieces
tgt_str_src:          .asciz "src"
tgt_str_src_slash:    .asciz "src/"
tgt_str_build:        .asciz "build"
tgt_str_build_slash:  .asciz "build/"
tgt_str_build_obj:    .asciz "build/obj"
tgt_str_slash_obj:    .asciz "/obj"
tgt_str_inc_slash:    .asciz "include/"
tgt_str_dep_inc_sl:   .asciz ".asmr/include/"

# Error & doctor strings
tgt_err_unknown:      .asciz "unsupported --target (expected: x86_64-linux, aarch64-linux, riscv64-linux, aarch64-macos, x86_64-macos, x86_64-windows, aarch64-windows, wasm32-unknown-unknown, wasm32-wasip1)"
tgt_err_no_as:        .asciz "cross-assembler not found (install clang or <arch>-linux-gnu-as)"
tgt_err_no_ld:        .asciz "cross-linker not found (install lld/clang or <arch>-linux-gnu-ld)"
tgt_doc_cross_hdr:    .asciz "Cross: "
tgt_doc_comma:        .asciz ", "
tgt_doc_nl:           .asciz "\n"
tgt_doc_none:         .asciz "none installed (clang + lld or <arch>-linux-gnu-binutils + qemu-user)"

.align 4
tgt_doc_paths:
    .long tgt_path_clang - tgt_doc_paths, tgt_path_lld - tgt_doc_paths
    .long tgt_path_lld_link - tgt_doc_paths
    .long tgt_path_a64_as - tgt_doc_paths, tgt_path_a64_ld - tgt_doc_paths
    .long tgt_path_rv64_as - tgt_doc_paths, tgt_path_rv64_ld - tgt_doc_paths
    .long tgt_path_qemu_a64 - tgt_doc_paths, tgt_path_qemu_rv64 - tgt_doc_paths
tgt_doc_paths_end:

.section .bss
.globl asmr_target_arch
asmr_target_arch:         .space 32
.globl asmr_target_os
asmr_target_os:           .space 32
.globl asmr_target_triple
asmr_target_triple:       .space 64
.globl asmr_target_clang_triple
asmr_target_clang_triple: .space 64
.globl asmr_target_is_cross
asmr_target_is_cross:     .space 8
.globl asmr_target_is_wasm
asmr_target_is_wasm:      .space 8
.globl asmr_target_use_clang_as
asmr_target_use_clang_as: .space 8
.globl asmr_target_link_mode
asmr_target_link_mode:    .space 8
.globl asmr_target_as_bin
asmr_target_as_bin:       .space 128
.globl asmr_target_ld_bin
asmr_target_ld_bin:       .space 128
.globl asmr_target_ar_bin
asmr_target_ar_bin:       .space 128
.globl asmr_target_qemu_bin
asmr_target_qemu_bin:     .space 128
.globl asmr_target_src_dir
asmr_target_src_dir:      .space 128
.globl asmr_target_out_dir
asmr_target_out_dir:      .space 128
.globl asmr_target_obj_dir
asmr_target_obj_dir:      .space 128
.globl asmr_target_inc_t
asmr_target_inc_t:        .space 128
.globl asmr_target_inc_a
asmr_target_inc_a:        .space 128
.globl asmr_target_dep_inc_t
asmr_target_dep_inc_t:    .space 128
.globl asmr_target_dep_inc_a
asmr_target_dep_inc_a:    .space 128

.text

# Helper: rdi = primary_path, rsi = fallback_path, rdx = dst_buf -> rax = 1 if primary, 2 if fallback, 0 if neither
tgt_pick_tool:
    gas_push r12, r13, r14
    gas_save_args r12, r13, r14

    gas_test_jz q, %r12, 1f
    movq  %r12, %rdi
    call  std_file_exists
    gas_test_jz l, %eax, 1f
    movq  %r14, %rdi
    movq  %r12, %rsi
    call  mem_strcpy
    movq  $1, %rax
    jmp   3f
1:
    gas_test_jz q, %r13, 2f
    movq  %r13, %rdi
    call  std_file_exists
    gas_test_jz l, %eax, 2f
    movq  %r14, %rdi
    movq  %r13, %rsi
    call  mem_strcpy
    movq  $2, %rax
    jmp   3f
2:
    movb  $0, (%r14)
    xorq  %rax, %rax
3:
    gas_pop r14, r13, r12
    ret

# Helper: rdi = arch, rsi = os, rdx = triple, rcx = clang_triple
tgt_set_names:
    gas_push r12, r13, r14, r15
    gas_save_args r12, r13, r14, r15

    copy_cstr asmr_target_arch, %r12
    copy_cstr asmr_target_os, %r13
    copy_cstr asmr_target_triple, %r14
    copy_cstr asmr_target_clang_triple, %r15

    gas_pop r15, r14, r13, r12
    ret

# ============================================================================
# asmr_target_resolve(rdi = manifest) -> rax = 0 on success, 1 on error
# Resolves --target (or ASMR_TARGET env, default x86_64-linux), toolchains,
# source directory, output/obj directories, and include paths.
# ============================================================================
.globl asmr_target_resolve
asmr_target_resolve:
    gas_push r12, r13
    movq  %rdi, %r13

    movq  $0, asmr_target_is_cross(%rip)
    movq  $0, asmr_target_is_wasm(%rip)
    movq  $0, asmr_target_use_clang_as(%rip)
    movq  $0, asmr_target_link_mode(%rip)
    movb  $0, asmr_target_qemu_bin(%rip)

    # Check CLI --target <val>
    movq  asmr_g_argc(%rip), %rdi
    movq  asmr_g_argv(%rip), %rsi
    leaq  tgt_flag_target(%rip), %rdx
    call  clasm_get_opt
    testq %rax, %rax
    jnz   .Ltgt_got

    # Fallback: ASMR_TARGET env var
    movq  asmr_g_envp(%rip), %rdi
    leaq  tgt_env_target(%rip), %rsi
    call  clasm_getenv
    gas_test_jz q, %rax, .Ltgt_default
    cmpb  $0, (%rax)
    je    .Ltgt_default
    jmp   .Ltgt_got

.Ltgt_default:
    movq  %r13, %rdi
    call  asmr_wasm_default_target
    gas_test_jz q, %rax, .Ltgt_x86_linux

.Ltgt_got:
    movq  %rax, %r12
    branch_str_any %r12, .Ltgt_wasm_core, tgt_s_wasm_core, tgt_arch_wasm32
    branch_str_any %r12, .Ltgt_wasm_wasi, tgt_s_wasm_wasi, tgt_s_wasm_wasi_old

    # --- x86_64-linux ---
    branch_str_any %r12, .Ltgt_x86_linux, tgt_s_x86_linux, tgt_arch_x86_64, tgt_s_x86_linux_gnu, tgt_s_x86_linux_gnu2

    # --- aarch64-linux ---
    branch_str_any %r12, .Ltgt_a64_linux, tgt_s_a64_linux, tgt_s_arm64_linux, tgt_s_a64_linux_gnu, tgt_s_a64_linux_unk, tgt_arch_aarch64, tgt_s_arm64

    # --- riscv64-linux ---
    branch_str_any %r12, .Ltgt_rv64_linux, tgt_s_rv64_linux, tgt_s_rv64_linux_gnu, tgt_s_rv64_linux_unk, tgt_arch_riscv64

    # --- aarch64-macos ---
    branch_str_any %r12, .Ltgt_a64_macos, tgt_s_a64_macos, tgt_s_arm64_macos, tgt_s_a64_darwin

    # --- x86_64-macos ---
    branch_str_any %r12, .Ltgt_x86_macos, tgt_s_x86_macos, tgt_s_x86_darwin

    # --- x86_64-windows ---
    branch_str_any %r12, .Ltgt_x86_windows, tgt_s_x86_windows, tgt_s_x86_win_msvc, tgt_s_x86_win_mingw

    # --- aarch64-windows ---
    branch_str_any %r12, .Ltgt_a64_windows, tgt_s_a64_windows, tgt_s_arm64_windows, tgt_s_a64_win_msvc

    fail_status tgt_err_unknown
    jmp   .Ltgt_ret

# ---- Target configurations ----
.Ltgt_wasm_core:
    load_arg_ptrs tgt_arch_wasm32, tgt_os_none, tgt_s_wasm_core
    leaq  tgt_s_wasm_core(%rip), %rcx
    call  tgt_set_names
    movq  $1, asmr_target_is_wasm(%rip)
    jmp   .Ltgt_wasm_paths

.Ltgt_wasm_wasi:
    load_arg_ptrs tgt_arch_wasm32, tgt_os_wasi, tgt_s_wasm_wasi
    leaq  tgt_s_wasm_wasi(%rip), %rcx
    call  tgt_set_names
    movq  $2, asmr_target_is_wasm(%rip)
.Ltgt_wasm_paths:
    movq  $1, asmr_target_is_cross(%rip)
    movq  $3, asmr_target_link_mode(%rip)
    jmp   .Ltgt_paths

.Ltgt_x86_linux:
    load_arg_ptrs tgt_arch_x86_64, tgt_os_linux, tgt_s_x86_linux
    leaq  tgt_s_x86_linux_gnu(%rip), %rcx
    call  tgt_set_names
    movq  $0, asmr_target_is_cross(%rip)
    copy_str asmr_target_as_bin, tgt_path_as
    copy_str asmr_target_ld_bin, tgt_path_ld
    copy_str asmr_target_ar_bin, tgt_path_ar
    jmp   .Ltgt_paths

.Ltgt_a64_linux:
    load_arg_ptrs tgt_arch_aarch64, tgt_os_linux, tgt_s_a64_linux
    leaq  tgt_s_a64_linux_unk(%rip), %rcx
    call  tgt_set_names
    movq  $1, asmr_target_is_cross(%rip)

    load_arg_ptrs tgt_path_a64_as, tgt_path_clang, asmr_target_as_bin
    call  tgt_pick_tool
    gas_test_jz q, %rax, .Ltgt_err_as
    cmpq  $2, %rax
    jne   1f
    movq  $1, asmr_target_use_clang_as(%rip)
1:
    load_arg_ptrs tgt_path_a64_ld, tgt_path_lld, asmr_target_ld_bin
    call  tgt_pick_tool
    gas_test_jz q, %rax, .Ltgt_err_ld

    load_arg_ptrs tgt_path_a64_ar, tgt_path_llvm_ar, asmr_target_ar_bin
    call  tgt_pick_tool
    testq %rax, %rax
    jnz   2f
    copy_str asmr_target_ar_bin, tgt_path_ar
2:
    load_arg_ptrs tgt_path_qemu_a64, tgt_path_qemu_a64_s, asmr_target_qemu_bin
    call  tgt_pick_tool
    jmp   .Ltgt_paths

.Ltgt_rv64_linux:
    load_arg_ptrs tgt_arch_riscv64, tgt_os_linux, tgt_s_rv64_linux
    leaq  tgt_s_rv64_linux_unk(%rip), %rcx
    call  tgt_set_names
    movq  $1, asmr_target_is_cross(%rip)

    load_arg_ptrs tgt_path_rv64_as, tgt_path_clang, asmr_target_as_bin
    call  tgt_pick_tool
    gas_test_jz q, %rax, .Ltgt_err_as
    cmpq  $2, %rax
    jne   1f
    movq  $1, asmr_target_use_clang_as(%rip)
1:
    load_arg_ptrs tgt_path_rv64_ld, tgt_path_lld, asmr_target_ld_bin
    call  tgt_pick_tool
    gas_test_jz q, %rax, .Ltgt_err_ld

    load_arg_ptrs tgt_path_rv64_ar, tgt_path_llvm_ar, asmr_target_ar_bin
    call  tgt_pick_tool
    testq %rax, %rax
    jnz   2f
    copy_str asmr_target_ar_bin, tgt_path_ar
2:
    load_arg_ptrs tgt_path_qemu_rv64, tgt_path_qemu_rv64_s, asmr_target_qemu_bin
    call  tgt_pick_tool
    jmp   .Ltgt_paths

.Ltgt_a64_macos:
    load_arg_ptrs tgt_arch_aarch64, tgt_os_macos, tgt_s_a64_macos
    leaq  tgt_s_a64_darwin(%rip), %rcx
    call  tgt_set_names
    jmp   .Ltgt_macos_common

.Ltgt_x86_macos:
    load_arg_ptrs tgt_arch_x86_64, tgt_os_macos, tgt_s_x86_macos
    leaq  tgt_s_x86_darwin(%rip), %rcx
    call  tgt_set_names

.Ltgt_macos_common:
    movq  $1, asmr_target_is_cross(%rip)
    movq  $1, asmr_target_use_clang_as(%rip)
    movq  $1, asmr_target_link_mode(%rip)
    leaq  tgt_path_clang(%rip), %rdi
    xorq  %rsi, %rsi
    leaq  asmr_target_as_bin(%rip), %rdx
    call  tgt_pick_tool
    gas_test_jz q, %rax, .Ltgt_err_as
    copy_str asmr_target_ld_bin, tgt_path_clang
    load_arg_ptrs tgt_path_llvm_ar, tgt_path_ar, asmr_target_ar_bin
    call  tgt_pick_tool
    jmp   .Ltgt_paths

.Ltgt_x86_windows:
    load_arg_ptrs tgt_arch_x86_64, tgt_os_windows, tgt_s_x86_windows
    leaq  tgt_s_x86_win_msvc(%rip), %rcx
    call  tgt_set_names
    jmp   .Ltgt_win_common

.Ltgt_a64_windows:
    load_arg_ptrs tgt_arch_aarch64, tgt_os_windows, tgt_s_a64_windows
    leaq  tgt_s_a64_win_msvc(%rip), %rcx
    call  tgt_set_names

.Ltgt_win_common:
    movq  $1, asmr_target_is_cross(%rip)
    movq  $1, asmr_target_use_clang_as(%rip)
    movq  $2, asmr_target_link_mode(%rip)
    leaq  tgt_path_clang(%rip), %rdi
    xorq  %rsi, %rsi
    leaq  asmr_target_as_bin(%rip), %rdx
    call  tgt_pick_tool
    gas_test_jz q, %rax, .Ltgt_err_as
    leaq  tgt_path_lld_link(%rip), %rdi
    xorq  %rsi, %rsi
    leaq  asmr_target_ld_bin(%rip), %rdx
    call  tgt_pick_tool
    gas_test_jz q, %rax, .Ltgt_err_ld
    load_arg_ptrs tgt_path_llvm_ar, tgt_path_ar, asmr_target_ar_bin
    call  tgt_pick_tool

# ---- Compute target-aware src, out, obj, and include paths ----
.Ltgt_paths:
    # Include dirs: include/<triple>, include/<arch>, .asmr/include/<triple>, .asmr/include/<arch>
    copy_str asmr_target_inc_t, tgt_str_inc_slash
    append_str asmr_target_triple

    copy_str asmr_target_inc_a, tgt_str_inc_slash
    append_str asmr_target_arch

    copy_str asmr_target_dep_inc_t, tgt_str_dep_inc_sl
    append_str asmr_target_triple

    copy_str asmr_target_dep_inc_a, tgt_str_dep_inc_sl
    append_str asmr_target_arch

    # Source dir: prefer src/<triple> -> src/<arch> -> src
    copy_str asmr_target_src_dir, tgt_str_src_slash
    append_str asmr_target_triple
    path_exists asmr_target_src_dir
    jnz   .Ltgt_out_dirs

    copy_str asmr_target_src_dir, tgt_str_src_slash
    append_str asmr_target_arch
    path_exists asmr_target_src_dir
    jnz   .Ltgt_out_dirs

    copy_str asmr_target_src_dir, tgt_str_src

.Ltgt_out_dirs:
    cmpq  $0, asmr_target_is_cross(%rip)
    jne   .Ltgt_out_cross
    copy_str asmr_target_out_dir, tgt_str_build
    copy_str asmr_target_obj_dir, tgt_str_build_obj
    xorq  %rax, %rax
    jmp   .Ltgt_ret

.Ltgt_out_cross:
    copy_str asmr_target_out_dir, tgt_str_build_slash
    append_str asmr_target_triple

    copy_str asmr_target_obj_dir, asmr_target_out_dir
    append_str tgt_str_slash_obj

    xorq  %rax, %rax
    jmp   .Ltgt_ret

.Ltgt_err_as:
    fail_status tgt_err_no_as
    jmp   .Ltgt_ret

.Ltgt_err_ld:
    fail_status tgt_err_no_ld

.Ltgt_ret:
    gas_pop r13, r12
    ret

# asmr_target_doctor() — Print available cross-compilation toolchains & QEMU
.globl asmr_target_doctor
asmr_target_doctor:
    gas_push rbx, r12, r13, r14, r15
    print_str tgt_doc_cross_hdr
    leaq  tgt_doc_paths(%rip), %r12
    leaq  tgt_doc_paths_end(%rip), %r13
    movq  %r12, %r14
    xorl  %ebx, %ebx
.Ltgt_doc_tool:
    cmpq  %r13, %r14
    jae   .Ltgt_doc_end
    movslq (%r14), %r15
    addq  %r12, %r15
    addq  $4, %r14
    movq  %r15, %rdi
    call  std_file_exists
    gas_test_jz l, %eax, .Ltgt_doc_tool
    gas_test_jz l, %ebx, .Ltgt_doc_print
    print_str tgt_doc_comma
.Ltgt_doc_print:
    movl  $1, %ebx
    movq  %r15, %rdi
    call  std_print
    jmp   .Ltgt_doc_tool

.Ltgt_doc_end:
    testl %ebx, %ebx
    jnz   .Ltgt_doc_newline
    print_str tgt_doc_none
.Ltgt_doc_newline:
    print_str tgt_doc_nl
    gas_pop r15, r14, r13, r12, rbx
    ret
