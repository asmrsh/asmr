# src/target.s — Cross-platform & cross-architecture target resolution, toolchain discovery, and QEMU runner
# Supports: x86_64-linux, aarch64-linux, riscv64-linux, aarch64-macos, x86_64-macos, x86_64-windows, aarch64-windows

.include "std/syscall.inc"
.include "std/mem.inc"
.include "std/io.inc"
.include "clasm/args.inc"
.include "clasm/ansi.inc"

.section .rodata
tgt_flag_target:      .asciz "--target"
tgt_env_target:       .asciz "ASMR_TARGET="

# Canonical arch/os/triple names
tgt_arch_x86_64:      .asciz "x86_64"
tgt_arch_aarch64:     .asciz "aarch64"
tgt_arch_riscv64:     .asciz "riscv64"

tgt_os_linux:         .asciz "linux"
tgt_os_macos:         .asciz "macos"
tgt_os_windows:       .asciz "windows"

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
tgt_err_unknown:      .asciz "unsupported --target (expected: x86_64-linux, aarch64-linux, riscv64-linux, aarch64-macos, x86_64-macos, x86_64-windows, aarch64-windows)"
tgt_err_no_as:        .asciz "cross-assembler not found (install clang or <arch>-linux-gnu-as)"
tgt_err_no_ld:        .asciz "cross-linker not found (install lld/clang or <arch>-linux-gnu-ld)"
tgt_doc_cross_hdr:    .asciz "  • cross-compile toolchains:\n"
tgt_doc_ok_pfx:       .asciz "      ✓ "
tgt_doc_nl:           .asciz "\n"
tgt_doc_none:         .asciz "      (none installed — install clang + lld or <arch>-linux-gnu-binutils + qemu-user)\n"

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
    pushq %r12
    pushq %r13
    pushq %r14
    movq  %rdi, %r12
    movq  %rsi, %r13
    movq  %rdx, %r14

    testq %r12, %r12
    jz    1f
    movq  %r12, %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    1f
    movq  %r14, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  $1, %rax
    jmp   3f
1:
    testq %r13, %r13
    jz    2f
    movq  %r13, %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    2f
    movq  %r14, %rdi
    movq  %r13, %rsi
    call  std_strcpy
    movq  $2, %rax
    jmp   3f
2:
    movb  $0, (%r14)
    xorq  %rax, %rax
3:
    popq  %r14
    popq  %r13
    popq  %r12
    ret

# Helper: rdi = arch, rsi = os, rdx = triple, rcx = clang_triple
tgt_set_names:
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq  %rdi, %r12
    movq  %rsi, %r13
    movq  %rdx, %r14
    movq  %rcx, %r15

    leaq  asmr_target_arch(%rip), %rdi
    movq  %r12, %rsi
    call  std_strcpy
    leaq  asmr_target_os(%rip), %rdi
    movq  %r13, %rsi
    call  std_strcpy
    leaq  asmr_target_triple(%rip), %rdi
    movq  %r14, %rsi
    call  std_strcpy
    leaq  asmr_target_clang_triple(%rip), %rdi
    movq  %r15, %rsi
    call  std_strcpy

    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    ret

# ============================================================================
# asmr_target_resolve() -> rax = 0 on success, 1 on error
# Resolves --target (or ASMR_TARGET env, default x86_64-linux), toolchains,
# source directory, output/obj directories, and include paths.
# ============================================================================
.globl asmr_target_resolve
asmr_target_resolve:
    pushq %r12
    pushq %r13

    movq  $0, asmr_target_is_cross(%rip)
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
    testq %rax, %rax
    jz    .Ltgt_x86_linux
    cmpb  $0, (%rax)
    je    .Ltgt_x86_linux

.Ltgt_got:
    movq  %rax, %r12

    # --- x86_64-linux ---
    movq  %r12, %rdi
    leaq  tgt_s_x86_linux(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_x86_linux

    movq  %r12, %rdi
    leaq  tgt_arch_x86_64(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_x86_linux

    movq  %r12, %rdi
    leaq  tgt_s_x86_linux_gnu(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_x86_linux

    movq  %r12, %rdi
    leaq  tgt_s_x86_linux_gnu2(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_x86_linux

    # --- aarch64-linux ---
    movq  %r12, %rdi
    leaq  tgt_s_a64_linux(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_a64_linux

    movq  %r12, %rdi
    leaq  tgt_s_arm64_linux(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_a64_linux

    movq  %r12, %rdi
    leaq  tgt_s_a64_linux_gnu(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_a64_linux

    movq  %r12, %rdi
    leaq  tgt_s_a64_linux_unk(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_a64_linux

    movq  %r12, %rdi
    leaq  tgt_arch_aarch64(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_a64_linux

    movq  %r12, %rdi
    leaq  tgt_s_arm64(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_a64_linux

    # --- riscv64-linux ---
    movq  %r12, %rdi
    leaq  tgt_s_rv64_linux(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_rv64_linux

    movq  %r12, %rdi
    leaq  tgt_s_rv64_linux_gnu(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_rv64_linux

    movq  %r12, %rdi
    leaq  tgt_s_rv64_linux_unk(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_rv64_linux

    movq  %r12, %rdi
    leaq  tgt_arch_riscv64(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_rv64_linux

    # --- aarch64-macos ---
    movq  %r12, %rdi
    leaq  tgt_s_a64_macos(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_a64_macos

    movq  %r12, %rdi
    leaq  tgt_s_arm64_macos(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_a64_macos

    movq  %r12, %rdi
    leaq  tgt_s_a64_darwin(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_a64_macos

    # --- x86_64-macos ---
    movq  %r12, %rdi
    leaq  tgt_s_x86_macos(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_x86_macos

    movq  %r12, %rdi
    leaq  tgt_s_x86_darwin(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_x86_macos

    # --- x86_64-windows ---
    movq  %r12, %rdi
    leaq  tgt_s_x86_windows(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_x86_windows

    movq  %r12, %rdi
    leaq  tgt_s_x86_win_msvc(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_x86_windows

    movq  %r12, %rdi
    leaq  tgt_s_x86_win_mingw(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_x86_windows

    # --- aarch64-windows ---
    movq  %r12, %rdi
    leaq  tgt_s_a64_windows(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_a64_windows

    movq  %r12, %rdi
    leaq  tgt_s_arm64_windows(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_a64_windows

    movq  %r12, %rdi
    leaq  tgt_s_a64_win_msvc(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ltgt_a64_windows

    leaq  tgt_err_unknown(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Ltgt_ret

# ---- Target configurations ----
.Ltgt_x86_linux:
    leaq  tgt_arch_x86_64(%rip), %rdi
    leaq  tgt_os_linux(%rip), %rsi
    leaq  tgt_s_x86_linux(%rip), %rdx
    leaq  tgt_s_x86_linux_gnu(%rip), %rcx
    call  tgt_set_names
    movq  $0, asmr_target_is_cross(%rip)
    leaq  asmr_target_as_bin(%rip), %rdi
    leaq  tgt_path_as(%rip), %rsi
    call  std_strcpy
    leaq  asmr_target_ld_bin(%rip), %rdi
    leaq  tgt_path_ld(%rip), %rsi
    call  std_strcpy
    leaq  asmr_target_ar_bin(%rip), %rdi
    leaq  tgt_path_ar(%rip), %rsi
    call  std_strcpy
    jmp   .Ltgt_paths

.Ltgt_a64_linux:
    leaq  tgt_arch_aarch64(%rip), %rdi
    leaq  tgt_os_linux(%rip), %rsi
    leaq  tgt_s_a64_linux(%rip), %rdx
    leaq  tgt_s_a64_linux_unk(%rip), %rcx
    call  tgt_set_names
    movq  $1, asmr_target_is_cross(%rip)

    leaq  tgt_path_a64_as(%rip), %rdi
    leaq  tgt_path_clang(%rip), %rsi
    leaq  asmr_target_as_bin(%rip), %rdx
    call  tgt_pick_tool
    testq %rax, %rax
    jz    .Ltgt_err_as
    cmpq  $2, %rax
    jne   1f
    movq  $1, asmr_target_use_clang_as(%rip)
1:
    leaq  tgt_path_a64_ld(%rip), %rdi
    leaq  tgt_path_lld(%rip), %rsi
    leaq  asmr_target_ld_bin(%rip), %rdx
    call  tgt_pick_tool
    testq %rax, %rax
    jz    .Ltgt_err_ld

    leaq  tgt_path_a64_ar(%rip), %rdi
    leaq  tgt_path_llvm_ar(%rip), %rsi
    leaq  asmr_target_ar_bin(%rip), %rdx
    call  tgt_pick_tool
    testq %rax, %rax
    jnz   2f
    leaq  asmr_target_ar_bin(%rip), %rdi
    leaq  tgt_path_ar(%rip), %rsi
    call  std_strcpy
2:
    leaq  tgt_path_qemu_a64(%rip), %rdi
    leaq  tgt_path_qemu_a64_s(%rip), %rsi
    leaq  asmr_target_qemu_bin(%rip), %rdx
    call  tgt_pick_tool
    jmp   .Ltgt_paths

.Ltgt_rv64_linux:
    leaq  tgt_arch_riscv64(%rip), %rdi
    leaq  tgt_os_linux(%rip), %rsi
    leaq  tgt_s_rv64_linux(%rip), %rdx
    leaq  tgt_s_rv64_linux_unk(%rip), %rcx
    call  tgt_set_names
    movq  $1, asmr_target_is_cross(%rip)

    leaq  tgt_path_rv64_as(%rip), %rdi
    leaq  tgt_path_clang(%rip), %rsi
    leaq  asmr_target_as_bin(%rip), %rdx
    call  tgt_pick_tool
    testq %rax, %rax
    jz    .Ltgt_err_as
    cmpq  $2, %rax
    jne   1f
    movq  $1, asmr_target_use_clang_as(%rip)
1:
    leaq  tgt_path_rv64_ld(%rip), %rdi
    leaq  tgt_path_lld(%rip), %rsi
    leaq  asmr_target_ld_bin(%rip), %rdx
    call  tgt_pick_tool
    testq %rax, %rax
    jz    .Ltgt_err_ld

    leaq  tgt_path_rv64_ar(%rip), %rdi
    leaq  tgt_path_llvm_ar(%rip), %rsi
    leaq  asmr_target_ar_bin(%rip), %rdx
    call  tgt_pick_tool
    testq %rax, %rax
    jnz   2f
    leaq  asmr_target_ar_bin(%rip), %rdi
    leaq  tgt_path_ar(%rip), %rsi
    call  std_strcpy
2:
    leaq  tgt_path_qemu_rv64(%rip), %rdi
    leaq  tgt_path_qemu_rv64_s(%rip), %rsi
    leaq  asmr_target_qemu_bin(%rip), %rdx
    call  tgt_pick_tool
    jmp   .Ltgt_paths

.Ltgt_a64_macos:
    leaq  tgt_arch_aarch64(%rip), %rdi
    leaq  tgt_os_macos(%rip), %rsi
    leaq  tgt_s_a64_macos(%rip), %rdx
    leaq  tgt_s_a64_darwin(%rip), %rcx
    call  tgt_set_names
    jmp   .Ltgt_macos_common

.Ltgt_x86_macos:
    leaq  tgt_arch_x86_64(%rip), %rdi
    leaq  tgt_os_macos(%rip), %rsi
    leaq  tgt_s_x86_macos(%rip), %rdx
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
    testq %rax, %rax
    jz    .Ltgt_err_as
    leaq  asmr_target_ld_bin(%rip), %rdi
    leaq  tgt_path_clang(%rip), %rsi
    call  std_strcpy
    leaq  tgt_path_llvm_ar(%rip), %rdi
    leaq  tgt_path_ar(%rip), %rsi
    leaq  asmr_target_ar_bin(%rip), %rdx
    call  tgt_pick_tool
    jmp   .Ltgt_paths

.Ltgt_x86_windows:
    leaq  tgt_arch_x86_64(%rip), %rdi
    leaq  tgt_os_windows(%rip), %rsi
    leaq  tgt_s_x86_windows(%rip), %rdx
    leaq  tgt_s_x86_win_msvc(%rip), %rcx
    call  tgt_set_names
    jmp   .Ltgt_win_common

.Ltgt_a64_windows:
    leaq  tgt_arch_aarch64(%rip), %rdi
    leaq  tgt_os_windows(%rip), %rsi
    leaq  tgt_s_a64_windows(%rip), %rdx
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
    testq %rax, %rax
    jz    .Ltgt_err_as
    leaq  tgt_path_lld_link(%rip), %rdi
    xorq  %rsi, %rsi
    leaq  asmr_target_ld_bin(%rip), %rdx
    call  tgt_pick_tool
    testq %rax, %rax
    jz    .Ltgt_err_ld
    leaq  tgt_path_llvm_ar(%rip), %rdi
    leaq  tgt_path_ar(%rip), %rsi
    leaq  asmr_target_ar_bin(%rip), %rdx
    call  tgt_pick_tool

# ---- Compute target-aware src, out, obj, and include paths ----
.Ltgt_paths:
    # Include dirs: include/<triple>, include/<arch>, .asmr/include/<triple>, .asmr/include/<arch>
    leaq  asmr_target_inc_t(%rip), %rdi
    leaq  tgt_str_inc_slash(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_target_triple(%rip), %rsi
    call  std_strcpy

    leaq  asmr_target_inc_a(%rip), %rdi
    leaq  tgt_str_inc_slash(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_target_arch(%rip), %rsi
    call  std_strcpy

    leaq  asmr_target_dep_inc_t(%rip), %rdi
    leaq  tgt_str_dep_inc_sl(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_target_triple(%rip), %rsi
    call  std_strcpy

    leaq  asmr_target_dep_inc_a(%rip), %rdi
    leaq  tgt_str_dep_inc_sl(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_target_arch(%rip), %rsi
    call  std_strcpy

    # Source dir: prefer src/<triple> -> src/<arch> -> src
    leaq  asmr_target_src_dir(%rip), %rdi
    leaq  tgt_str_src_slash(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_target_triple(%rip), %rsi
    call  std_strcpy
    leaq  asmr_target_src_dir(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jnz   .Ltgt_out_dirs

    leaq  asmr_target_src_dir(%rip), %rdi
    leaq  tgt_str_src_slash(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_target_arch(%rip), %rsi
    call  std_strcpy
    leaq  asmr_target_src_dir(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jnz   .Ltgt_out_dirs

    leaq  asmr_target_src_dir(%rip), %rdi
    leaq  tgt_str_src(%rip), %rsi
    call  std_strcpy

.Ltgt_out_dirs:
    cmpq  $0, asmr_target_is_cross(%rip)
    jne   .Ltgt_out_cross
    leaq  asmr_target_out_dir(%rip), %rdi
    leaq  tgt_str_build(%rip), %rsi
    call  std_strcpy
    leaq  asmr_target_obj_dir(%rip), %rdi
    leaq  tgt_str_build_obj(%rip), %rsi
    call  std_strcpy
    xorq  %rax, %rax
    jmp   .Ltgt_ret

.Ltgt_out_cross:
    leaq  asmr_target_out_dir(%rip), %rdi
    leaq  tgt_str_build_slash(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_target_triple(%rip), %rsi
    call  std_strcpy

    leaq  asmr_target_obj_dir(%rip), %rdi
    leaq  asmr_target_out_dir(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tgt_str_slash_obj(%rip), %rsi
    call  std_strcpy

    xorq  %rax, %rax
    jmp   .Ltgt_ret

.Ltgt_err_as:
    leaq  tgt_err_no_as(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Ltgt_ret

.Ltgt_err_ld:
    leaq  tgt_err_no_ld(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax

.Ltgt_ret:
    popq  %r13
    popq  %r12
    ret

# Helper for doctor: rdi = path -> prints "      ✓ <path>\n" if exists; rax = 1 if found else 0
tgt_doc_probe:
    pushq %r13
    movq  %rdi, %r13
    call  std_file_exists
    testl %eax, %eax
    jz    1f
    leaq  tgt_doc_ok_pfx(%rip), %rdi
    call  std_print
    movq  %r13, %rdi
    call  std_print
    leaq  tgt_doc_nl(%rip), %rdi
    call  std_print
    movq  $1, %rax
    jmp   2f
1:
    xorq  %rax, %rax
2:
    popq  %r13
    ret

# ============================================================================
# asmr_target_doctor() — Print available cross-compilation toolchains & QEMU
# ============================================================================
.globl asmr_target_doctor
asmr_target_doctor:
    pushq %r12
    xorq  %r12, %r12
    leaq  tgt_doc_cross_hdr(%rip), %rdi
    call  std_print

    leaq  tgt_path_clang(%rip), %rdi
    call  tgt_doc_probe
    addq  %rax, %r12
    leaq  tgt_path_lld(%rip), %rdi
    call  tgt_doc_probe
    addq  %rax, %r12
    leaq  tgt_path_lld_link(%rip), %rdi
    call  tgt_doc_probe
    addq  %rax, %r12
    leaq  tgt_path_a64_as(%rip), %rdi
    call  tgt_doc_probe
    addq  %rax, %r12
    leaq  tgt_path_a64_ld(%rip), %rdi
    call  tgt_doc_probe
    addq  %rax, %r12
    leaq  tgt_path_rv64_as(%rip), %rdi
    call  tgt_doc_probe
    addq  %rax, %r12
    leaq  tgt_path_rv64_ld(%rip), %rdi
    call  tgt_doc_probe
    addq  %rax, %r12
    leaq  tgt_path_qemu_a64(%rip), %rdi
    call  tgt_doc_probe
    addq  %rax, %r12
    leaq  tgt_path_qemu_rv64(%rip), %rdi
    call  tgt_doc_probe
    addq  %rax, %r12

    testq %r12, %r12
    jnz   1f
    leaq  tgt_doc_none(%rip), %rdi
    call  std_print
1:
    popq  %r12
    ret
