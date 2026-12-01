# src/test_bench.s — `asmr test` and `asmr bench` subcommands (pure x86_64 GAS, zero libc)
# Auto-discovers tests/run_test.sh or tests/test_*.s; benchmarks benches/bench_*.s or targets
# with Linux CLOCK_MONOTONIC + hardware RDTSC cycle counters.

.include "asmr-std/syscall.inc"
.include "asmr-std/mem.inc"
.include "asmr-std/io.inc"
.include "asmr-std/proc.inc"
.include "clasm/args.inc"
.include "clasm/ansi.inc"
.include "asm-toml/toml.inc"

.equ TB_SYS_ACCESS,        21
.equ TB_SYS_CLOCK_GETTIME, 228
.equ TB_CLOCK_MONOTONIC,   1
.equ TB_SYS_GETDENTS64,    217

.section .rodata
tb_run_test_sh:   .asciz "tests/run_test.sh"
tb_tests_dir:     .asciz "tests"
tb_benches_dir:   .asciz "benches"
tb_asmr_lib_dir:  .asciz ".asmr/lib"
tb_asmr_toml:     .asciz "asmr.toml"
tb_pkg_sec:       .asciz "package"
tb_key_name:      .asciz "name"
tb_key_kind:      .asciz "kind"
tb_val_lib:       .asciz "lib"
tb_val_bin:       .asciz "bin"
tb_prefix_test:   .asciz "test_"
tb_prefix_bench:  .asciz "bench_"
tb_sfx_s:         .asciz ".s"
tb_sfx_a:         .asciz ".a"

tb_bin_env:       .asciz "/usr/bin/env"
tb_arg_bash:      .asciz "bash"
tb_bin_as:        .asciz "/usr/bin/as"
tb_bin_ld:        .asciz "/usr/bin/ld"
tb_arg_I:         .asciz "-I"
tb_arg_inc:       .asciz "include"
tb_arg_asmr_inc:  .asciz ".asmr/include"
tb_arg_o:         .asciz "-o"
tb_flag_iters:    .asciz "--iters"
tb_flag_n:        .asciz "-n"
tb_flag_ver:      .asciz "--version"

tb_str_pass:      .asciz "  ✓ PASS "
tb_str_fail:      .asciz "  ✗ FAIL "
tb_str_lparen:    .asciz " ("
tb_str_ms_end:    .asciz " ms)\n"
tb_str_us_end:    .asciz " µs)\n"
tb_str_exit:      .asciz "exit "
tb_str_comma:     .asciz ", "
tb_str_no_tests:  .asciz "asmr test: no tests/run_test.sh or tests/test_*.s found\n"
tb_str_no_bench:  .asciz "asmr bench: no benches/bench_*.s or runnable target found\n"
tb_str_sum_1:     .asciz "Tests: "
tb_str_sum_2:     .asciz " passed, "
tb_str_sum_3:     .asciz " failed ("

tb_str_b_hdr:     .asciz "asmr bench — "
tb_str_b_iters:   .asciz " iters)\n"
tb_str_b_min:     .asciz "  min: "
tb_str_b_avg:     .asciz " µs   avg: "
tb_str_b_max:     .asciz " µs   max: "
tb_str_b_cyc:     .asciz " µs   avg_cycles: "
tb_str_nl:        .asciz "\n"
tb_str_slash:     .asciz "/"
tb_str_build_obj: .asciz "build/obj/"
tb_str_build_dir: .asciz "build/"
tb_str_build_lib: .asciz "build/lib"
tb_str_dot_o:     .asciz ".o"
tb_str_dot_a:     .asciz ".a"
tb_str_asmr_lib_p: .asciz ".asmr/lib/"

.section .bss
.align 8
tb_toml_buf:      .skip 4096
tb_pkg_name:      .skip 128
tb_pkg_kind:      .skip 32
tb_dirent_buf:    .skip 8192
tb_lib_dirents:   .skip 4096
tb_src_path:      .skip 256
tb_obj_path:      .skip 256
tb_bin_path:      .skip 256
tb_own_lib:       .skip 256
tb_dep_libs:      .skip 2048    # packed NUL-terminated strings for .asmr/lib/*.a
tb_ld_argv:       .skip 512     # up to 64 argv pointers
tb_num_buf:       .skip 32

.section .text

# Internal: tb_now_ns() -> rax = monotonic nanoseconds
tb_now_ns:
    subq  $24, %rsp
    movq  $TB_SYS_CLOCK_GETTIME, %rax
    movq  $TB_CLOCK_MONOTONIC, %rdi
    movq  %rsp, %rsi
    syscall
    movq  0(%rsp), %rax         # tv_sec
    imulq $1000000000, %rax, %rax
    addq  8(%rsp), %rax         # + tv_nsec
    addq  $24, %rsp
    ret

# Internal: tb_rdtsc() -> rax = 64-bit cycle counter
tb_rdtsc:
    rdtsc
    shlq  $32, %rdx
    orq   %rdx, %rax
    ret

# Internal: tb_print_u64(rdi=val)
tb_print_u64:
    pushq %rbx
    movq  %rdi, %rax
    leaq  tb_num_buf(%rip), %r8
    testq %rax, %rax
    jnz   .Ltpu_conv
    movb  $'0', (%r8)
    movb  $0, 1(%r8)
    jmp   .Ltpu_out
.Ltpu_conv:
    xorq  %rcx, %rcx
    movq  $10, %rbx
.Ltpu_div:
    xorq  %rdx, %rdx
    divq  %rbx
    addb  $'0', %dl
    movb  %dl, (%r8,%rcx,1)
    incq  %rcx
    testq %rax, %rax
    jnz   .Ltpu_div
    movb  $0, (%r8,%rcx,1)
    xorq  %r9, %r9
    leaq  -1(%rcx), %r10
.Ltpu_rev:
    cmpq  %r10, %r9
    jae   .Ltpu_out
    movb  (%r8,%r9,1), %bl
    movb  (%r8,%r10,1), %r11b
    movb  %r11b, (%r8,%r9,1)
    movb  %bl, (%r8,%r10,1)
    incq  %r9
    decq  %r10
    jmp   .Ltpu_rev
.Ltpu_out:
    movq  %r8, %rdi
    call  asmr_std_print
    popq  %rbx
    ret

# Internal: tb_parse_u64(rdi=str) -> rax
tb_parse_u64:
    xorq  %rax, %rax
.Ltp6_l:
    movzbl (%rdi), %ecx
    cmpb  $'0', %cl
    jb    .Ltp6_d
    cmpb  $'9', %cl
    ja    .Ltp6_d
    imulq $10, %rax, %rax
    subq  $'0', %rcx
    addq  %rcx, %rax
    incq  %rdi
    jmp   .Ltp6_l
.Ltp6_d:
    ret

# Internal: tb_access_ok(rdi=path) -> rax = 1 if exists, 0 else
tb_access_ok:
    movq  $TB_SYS_ACCESS, %rax
    xorq  %rsi, %rsi            # F_OK
    syscall
    testq %rax, %rax
    jz    .Ltao_yes
    xorq  %rax, %rax
    ret
.Ltao_yes:
    movq  $1, %rax
    ret

# Internal: tb_starts_with(rdi=str, rsi=prefix) -> rax (1/0)
tb_starts_with:
    xorq  %rcx, %rcx
.Ltsw_l:
    movzbl (%rsi,%rcx,1), %edx
    testb %dl, %dl
    jz    .Ltsw_yes
    cmpb  %dl, (%rdi,%rcx,1)
    jne   .Ltsw_no
    incq  %rcx
    jmp   .Ltsw_l
.Ltsw_yes:
    movq  $1, %rax
    ret
.Ltsw_no:
    xorq  %rax, %rax
    ret

# Internal: tb_ends_with(rdi=str, rsi=sfx) -> rax (1/0)
tb_ends_with:
    pushq %r12
    pushq %r13
    movq  %rdi, %r12
    movq  %rsi, %r13
    call  asmr_std_strlen
    movq  %rax, %rcx
    movq  %r13, %rdi
    call  asmr_std_strlen
    cmpq  %rax, %rcx
    jb    .Ltew_no
    subq  %rax, %rcx
    leaq  (%r12,%rcx,1), %rdi
    movq  %r13, %rsi
    call  clasm_streq
    jmp   .Ltew_done
.Ltew_no:
    xorq  %rax, %rax
.Ltew_done:
    popq  %r13
    popq  %r12
    ret

# Internal: tb_strcpy(rdi=dst, rsi=src) -> rax=end_ptr
tb_strcpy:
    movq  %rdi, %rax
.Ltsc_l:
    movzbl (%rsi), %edx
    movb  %dl, (%rax)
    testb %dl, %dl
    jz    .Ltsc_d
    incq  %rsi
    incq  %rax
    jmp   .Ltsc_l
.Ltsc_d:
    ret

# Internal: tb_load_manifest() -> populates tb_pkg_name and tb_pkg_kind
tb_load_manifest:
    pushq %r12
    movb  $0, tb_pkg_name(%rip)
    movb  $0, tb_pkg_kind(%rip)
    leaq  tb_asmr_toml(%rip), %rdi
    leaq  tb_toml_buf(%rip), %rsi
    movq  $4096, %rdx
    call  asmr_std_read_file
    cmpq  $0, %rax
    jle   .Ltlm_done

    leaq  tb_toml_buf(%rip), %rdi
    leaq  tb_pkg_sec(%rip), %rsi
    leaq  tb_key_name(%rip), %rdx
    leaq  tb_pkg_name(%rip), %rcx
    movq  $128, %r8
    call  asm_toml_get

    leaq  tb_toml_buf(%rip), %rdi
    leaq  tb_pkg_sec(%rip), %rsi
    leaq  tb_key_kind(%rip), %rdx
    leaq  tb_pkg_kind(%rip), %rcx
    movq  $32, %r8
    call  asm_toml_get
.Ltlm_done:
    popq  %r12
    ret

# Internal: tb_compile_and_link_s(rdi=src_path, rsi=out_bin_path) -> rax = 0 ok, !=0 err
tb_compile_and_link_s:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $88, %rsp

    movq  %rdi, %r12            # src_path
    movq  %rsi, %r13            # out_bin_path

    # Build obj path: "<out_bin_path>.o"
    leaq  tb_obj_path(%rip), %rdi
    movq  %r13, %rsi
    call  tb_strcpy
    movq  %rax, %rdi
    leaq  tb_str_dot_o(%rip), %rsi
    call  tb_strcpy

    # 1. Assemble: /usr/bin/as -I include -I .asmr/include <src> -o <obj>
    leaq  tb_bin_as(%rip), %rax
    movq  %rax, 0(%rsp)
    leaq  tb_arg_I(%rip), %rax
    movq  %rax, 8(%rsp)
    leaq  tb_arg_inc(%rip), %rax
    movq  %rax, 16(%rsp)
    leaq  tb_arg_I(%rip), %rax
    movq  %rax, 24(%rsp)
    leaq  tb_arg_asmr_inc(%rip), %rax
    movq  %rax, 32(%rsp)
    movq  %r12, 40(%rsp)
    leaq  tb_arg_o(%rip), %rax
    movq  %rax, 48(%rsp)
    leaq  tb_obj_path(%rip), %rax
    movq  %rax, 56(%rsp)
    movq  $0, 64(%rsp)

    leaq  tb_bin_as(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    testq %rax, %rax
    jnz   .Ltcal_done

    # 2. Build ld argv: /usr/bin/ld <obj> [build/lib<name>.a] [.asmr/lib/*.a] -o <bin>
    leaq  tb_ld_argv(%rip), %r14
    xorq  %r15, %r15            # argc_ld

    leaq  tb_bin_ld(%rip), %rax
    movq  %rax, (%r14,%r15,8)
    incq  %r15
    leaq  tb_obj_path(%rip), %rax
    movq  %rax, (%r14,%r15,8)
    incq  %r15

    # If kind == "lib", include build/lib<name>.a
    leaq  tb_pkg_kind(%rip), %rdi
    leaq  tb_val_lib(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jz    .Ltcal_deps

    leaq  tb_own_lib(%rip), %rdi
    leaq  tb_str_build_lib(%rip), %rsi
    call  tb_strcpy
    movq  %rax, %rdi
    leaq  tb_pkg_name(%rip), %rsi
    call  tb_strcpy
    movq  %rax, %rdi
    leaq  tb_str_dot_a(%rip), %rsi
    call  tb_strcpy
    leaq  tb_own_lib(%rip), %rdi
    call  tb_access_ok
    testq %rax, %rax
    jz    .Ltcal_deps
    leaq  tb_own_lib(%rip), %rax
    movq  %rax, (%r14,%r15,8)
    incq  %r15

.Ltcal_deps:
    # Scan .asmr/lib/ for *.a
    movq  $ASMR_STD_SYS_OPEN, %rax
    leaq  tb_asmr_lib_dir(%rip), %rdi
    movq  $ASMR_STD_O_RDONLY, %rsi
    xorq  %rdx, %rdx
    syscall
    testq %rax, %rax
    js    .Ltcal_link
    movq  %rax, %rbx            # dirfd

    movq  $TB_SYS_GETDENTS64, %rax
    movq  %rbx, %rdi
    leaq  tb_lib_dirents(%rip), %rsi
    movq  $4096, %rdx
    syscall
    pushq %rax                  # nread
    movq  $ASMR_STD_SYS_CLOSE, %rax
    movq  %rbx, %rdi
    syscall
    popq  %rcx                  # nread
    cmpq  $0, %rcx
    jle   .Ltcal_link

    xorq  %rbx, %rbx            # offset in tb_lib_dirents
    leaq  tb_dep_libs(%rip), %r8
.Ltcal_dloop:
    cmpq  %rcx, %rbx
    jae   .Ltcal_link
    leaq  tb_lib_dirents(%rip), %rax
    leaq  (%rax,%rbx,1), %r9
    movzwl 16(%r9), %edx        # d_reclen
    leaq  19(%r9), %rdi         # d_name
    pushq %rcx
    pushq %rdx
    pushq %r8
    pushq %rdi
    leaq  tb_sfx_a(%rip), %rsi
    call  tb_ends_with
    popq  %rdi
    popq  %r8
    popq  %rdx
    popq  %rcx
    testl %eax, %eax
    jz    .Ltcal_dnext
    cmpq  $56, %r15
    jae   .Ltcal_dnext

    # Copy ".asmr/lib/<d_name>" into tb_dep_libs cursor r8
    pushq %rcx
    pushq %rdx
    pushq %rdi
    movq  %r8, (%r14,%r15,8)
    incq  %r15
    movq  %r8, %rdi
    leaq  tb_str_asmr_lib_p(%rip), %rsi
    call  tb_strcpy
    popq  %rsi                  # d_name
    movq  %rax, %rdi
    call  tb_strcpy
    leaq  1(%rax), %r8
    popq  %rdx
    popq  %rcx

.Ltcal_dnext:
    addq  %rdx, %rbx
    jmp   .Ltcal_dloop

.Ltcal_link:
    leaq  tb_arg_o(%rip), %rax
    movq  %rax, (%r14,%r15,8)
    incq  %r15
    movq  %r13, (%r14,%r15,8)
    incq  %r15
    movq  $0, (%r14,%r15,8)

    leaq  tb_bin_ld(%rip), %rdi
    movq  %r14, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait

.Ltcal_done:
    addq  $88, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    popq  %rbp
    ret

# =============================================================================
# asmr_cmd_test — `asmr test`
# =============================================================================
.globl asmr_cmd_test
asmr_cmd_test:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $72, %rsp             # [rsp..31]=argv, [rsp+32]=passed, [rsp+40]=failed, [rsp+48]=total_t0

    call  asmr_cmd_build
    testq %rax, %rax
    jnz   .Ltct_ret

    call  tb_load_manifest
    movq  $0, 32(%rsp)          # passed = 0
    movq  $0, 40(%rsp)          # failed = 0
    call  tb_now_ns
    movq  %rax, 48(%rsp)        # total_t0

    # Priority 1: tests/run_test.sh
    leaq  tb_run_test_sh(%rip), %rdi
    call  tb_access_ok
    testq %rax, %rax
    jz    .Ltct_scan_dir

    call  tb_now_ns
    movq  %rax, %r12            # t0

    leaq  tb_bin_env(%rip), %rax
    movq  %rax, 0(%rsp)
    leaq  tb_arg_bash(%rip), %rax
    movq  %rax, 8(%rsp)
    leaq  tb_run_test_sh(%rip), %rax
    movq  %rax, 16(%rsp)
    movq  $0, 24(%rsp)

    leaq  tb_bin_env(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    movq  %rax, %r13            # exit_code

    call  tb_now_ns
    subq  %r12, %rax
    xorq  %rdx, %rdx
    movq  $1000000, %rcx
    divq  %rcx
    movq  %rax, %r14            # elapsed_ms

    testq %r13, %r13
    jnz   .Ltct_sh_fail
    incq  32(%rsp)
    leaq  tb_str_pass(%rip), %rdi
    call  asmr_std_print
    leaq  tb_run_test_sh(%rip), %rdi
    call  asmr_std_print
    leaq  tb_str_lparen(%rip), %rdi
    call  asmr_std_print
    movq  %r14, %rdi
    call  tb_print_u64
    leaq  tb_str_ms_end(%rip), %rdi
    call  asmr_std_print
    jmp   .Ltct_summary

.Ltct_sh_fail:
    incq  40(%rsp)
    leaq  tb_str_fail(%rip), %rdi
    call  asmr_std_print
    leaq  tb_run_test_sh(%rip), %rdi
    call  asmr_std_print
    leaq  tb_str_lparen(%rip), %rdi
    call  asmr_std_print
    leaq  tb_str_exit(%rip), %rdi
    call  asmr_std_print
    movq  %r13, %rdi
    call  tb_print_u64
    leaq  tb_str_comma(%rip), %rdi
    call  asmr_std_print
    movq  %r14, %rdi
    call  tb_print_u64
    leaq  tb_str_ms_end(%rip), %rdi
    call  asmr_std_print
    jmp   .Ltct_summary

.Ltct_scan_dir:
    # Priority 2: scan tests/ for test_*.s
    movq  $ASMR_STD_SYS_OPEN, %rax
    leaq  tb_tests_dir(%rip), %rdi
    movq  $ASMR_STD_O_RDONLY, %rsi
    xorq  %rdx, %rdx
    syscall
    testq %rax, %rax
    js    .Ltct_none
    movq  %rax, %rbx

    movq  $TB_SYS_GETDENTS64, %rax
    movq  %rbx, %rdi
    leaq  tb_dirent_buf(%rip), %rsi
    movq  $8192, %rdx
    syscall
    movq  %rax, %r12            # nread
    movq  $ASMR_STD_SYS_CLOSE, %rax
    movq  %rbx, %rdi
    syscall
    cmpq  $0, %r12
    jle   .Ltct_none

    xorq  %r13, %r13            # offset
.Ltct_dloop:
    cmpq  %r12, %r13
    jae   .Ltct_check_any
    leaq  tb_dirent_buf(%rip), %rax
    leaq  (%rax,%r13,1), %r14
    movzwl 16(%r14), %r15d      # d_reclen
    leaq  19(%r14), %rbx        # d_name

    movq  %rbx, %rdi
    leaq  tb_prefix_test(%rip), %rsi
    call  tb_starts_with
    testq %rax, %rax
    jz    .Ltct_dnext

    movq  %rbx, %rdi
    leaq  tb_sfx_s(%rip), %rsi
    call  tb_ends_with
    testl %eax, %eax
    jz    .Ltct_dnext

    # Build src = "tests/<d_name>" and bin = "build/<d_name>.bin"
    leaq  tb_src_path(%rip), %rdi
    leaq  tb_tests_dir(%rip), %rsi
    call  tb_strcpy
    movq  %rax, %rdi
    leaq  tb_str_slash(%rip), %rsi
    call  tb_strcpy
    movq  %rax, %rdi
    movq  %rbx, %rsi
    call  tb_strcpy

    leaq  tb_bin_path(%rip), %rdi
    leaq  tb_str_build_dir(%rip), %rsi
    call  tb_strcpy
    movq  %rax, %rdi
    movq  %rbx, %rsi
    call  tb_strcpy

    call  tb_now_ns
    movq  %rax, 56(%rsp)        # t0

    leaq  tb_src_path(%rip), %rdi
    leaq  tb_bin_path(%rip), %rsi
    call  tb_compile_and_link_s
    testq %rax, %rax
    jnz   .Ltct_one_fail

    leaq  tb_bin_path(%rip), %rax
    movq  %rax, 0(%rsp)
    movq  $0, 8(%rsp)
    leaq  tb_bin_path(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    testq %rax, %rax
    jnz   .Ltct_one_fail

    call  tb_now_ns
    subq  56(%rsp), %rax
    xorq  %rdx, %rdx
    movq  $1000, %rcx
    divq  %rcx
    movq  %rax, %rcx            # elapsed_us
    pushq %rcx

    incq  32(%rsp)
    leaq  tb_str_pass(%rip), %rdi
    call  asmr_std_print
    leaq  tb_src_path(%rip), %rdi
    call  asmr_std_print
    leaq  tb_str_lparen(%rip), %rdi
    call  asmr_std_print
    popq  %rdi
    call  tb_print_u64
    leaq  tb_str_us_end(%rip), %rdi
    call  asmr_std_print
    jmp   .Ltct_dnext

.Ltct_one_fail:
    pushq %rax
    incq  40(%rsp)
    leaq  tb_str_fail(%rip), %rdi
    call  asmr_std_print
    leaq  tb_src_path(%rip), %rdi
    call  asmr_std_print
    leaq  tb_str_lparen(%rip), %rdi
    call  asmr_std_print
    leaq  tb_str_exit(%rip), %rdi
    call  asmr_std_print
    popq  %rdi
    call  tb_print_u64
    leaq  tb_str_nl(%rip), %rdi
    call  asmr_std_print

.Ltct_dnext:
    addq  %r15, %r13
    jmp   .Ltct_dloop

.Ltct_check_any:
    movq  32(%rsp), %rax
    addq  40(%rsp), %rax
    testq %rax, %rax
    jnz   .Ltct_summary

.Ltct_none:
    leaq  tb_str_no_tests(%rip), %rdi
    call  asmr_std_eprint
    movq  $1, %rax
    jmp   .Ltct_ret

.Ltct_summary:
    call  tb_now_ns
    subq  48(%rsp), %rax
    xorq  %rdx, %rdx
    movq  $1000000, %rcx
    divq  %rcx
    pushq %rax                  # total_ms

    leaq  tb_str_sum_1(%rip), %rdi
    call  asmr_std_print
    movq  40(%rsp), %rdi        # passed (shifted +8 by push)
    call  tb_print_u64
    leaq  tb_str_sum_2(%rip), %rdi
    call  asmr_std_print
    movq  48(%rsp), %rdi        # failed (shifted +8 by push)
    call  tb_print_u64
    leaq  tb_str_sum_3(%rip), %rdi
    call  asmr_std_print
    popq  %rdi
    call  tb_print_u64
    leaq  tb_str_ms_end(%rip), %rdi
    call  asmr_std_print

    xorq  %rax, %rax
    cmpq  $0, 40(%rsp)
    je    .Ltct_ret
    movq  $1, %rax

.Ltct_ret:
    addq  $72, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    popq  %rbp
    ret

# =============================================================================
# Internal: tb_bench_one(rdi=exe_path, rsi=iters, rdx=arg1_or_null)
# =============================================================================
tb_bench_one:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $88, %rsp             # [0..23]=argv, [24]=min_ns, [32]=max_ns, [40]=sum_ns, [48]=sum_cyc, [56]=t0, [64]=c0

    movq  %rdi, %r12            # exe
    movq  %rsi, %r13            # iters
    movq  %rdi, 0(%rsp)
    movq  %rdx, 8(%rsp)
    movq  $0, 16(%rsp)

    # 1 warmup run
    movq  %r12, %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait

    movq  $-1, 24(%rsp)         # min_ns = UINT64_MAX
    movq  $0, 32(%rsp)          # max_ns = 0
    movq  $0, 40(%rsp)          # sum_ns = 0
    movq  $0, 48(%rsp)          # sum_cyc = 0

    xorq  %r14, %r14            # i = 0
.Ltbo_loop:
    cmpq  %r13, %r14
    jae   .Ltbo_report

    call  tb_now_ns
    movq  %rax, 56(%rsp)
    call  tb_rdtsc
    movq  %rax, 64(%rsp)

    movq  %r12, %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait

    call  tb_rdtsc
    subq  64(%rsp), %rax
    addq  %rax, 48(%rsp)

    call  tb_now_ns
    subq  56(%rsp), %rax        # dt_ns
    addq  %rax, 40(%rsp)
    cmpq  24(%rsp), %rax
    jae   .Ltbo_chk_max
    movq  %rax, 24(%rsp)
.Ltbo_chk_max:
    cmpq  32(%rsp), %rax
    jbe   .Ltbo_next
    movq  %rax, 32(%rsp)
.Ltbo_next:
    incq  %r14
    jmp   .Ltbo_loop

.Ltbo_report:
    leaq  tb_str_b_hdr(%rip), %rdi
    call  asmr_std_print
    movq  %r12, %rdi
    call  asmr_std_print
    leaq  tb_str_lparen(%rip), %rdi
    call  asmr_std_print
    movq  %r13, %rdi
    call  tb_print_u64
    leaq  tb_str_b_iters(%rip), %rdi
    call  asmr_std_print

    # min_us = min_ns / 1000
    leaq  tb_str_b_min(%rip), %rdi
    call  asmr_std_print
    movq  24(%rsp), %rax
    xorq  %rdx, %rdx
    movq  $1000, %rcx
    divq  %rcx
    movq  %rax, %rdi
    call  tb_print_u64

    # avg_us = (sum_ns / iters) / 1000
    leaq  tb_str_b_avg(%rip), %rdi
    call  asmr_std_print
    movq  40(%rsp), %rax
    xorq  %rdx, %rdx
    divq  %r13
    xorq  %rdx, %rdx
    movq  $1000, %rcx
    divq  %rcx
    movq  %rax, %rdi
    call  tb_print_u64

    # max_us = max_ns / 1000
    leaq  tb_str_b_max(%rip), %rdi
    call  asmr_std_print
    movq  32(%rsp), %rax
    xorq  %rdx, %rdx
    movq  $1000, %rcx
    divq  %rcx
    movq  %rax, %rdi
    call  tb_print_u64

    # avg_cycles = sum_cyc / iters
    leaq  tb_str_b_cyc(%rip), %rdi
    call  asmr_std_print
    movq  48(%rsp), %rax
    xorq  %rdx, %rdx
    divq  %r13
    movq  %rax, %rdi
    call  tb_print_u64

    leaq  tb_str_nl(%rip), %rdi
    call  asmr_std_print

    addq  $88, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    popq  %rbp
    ret

# =============================================================================
# asmr_cmd_bench — `asmr bench [--iters N] [target]`
# =============================================================================
.globl asmr_cmd_bench
asmr_cmd_bench:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $24, %rsp

    call  asmr_cmd_build
    testq %rax, %rax
    jnz   .Ltcb_ret

    call  tb_load_manifest

    # Parse optional args: [--iters N | -n N] [target]
    movq  $5, %r12              # default iters = 5
    xorq  %r13, %r13            # explicit target = NULL
    movq  $2, %rbx              # arg index
    movq  asmr_g_argc(%rip), %r14
    movq  asmr_g_argv(%rip), %r15

.Ltcb_arg_l:
    cmpq  %r14, %rbx
    jae   .Ltcb_arg_done
    movq  (%r15,%rbx,8), %rdi
    leaq  tb_flag_iters(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ltcb_get_n

    movq  (%r15,%rbx,8), %rdi
    leaq  tb_flag_n(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ltcb_get_n

    movq  (%r15,%rbx,8), %r13
    incq  %rbx
    jmp   .Ltcb_arg_l

.Ltcb_get_n:
    incq  %rbx
    cmpq  %r14, %rbx
    jae   .Ltcb_arg_done
    movq  (%r15,%rbx,8), %rdi
    call  tb_parse_u64
    testq %rax, %rax
    jz    .Ltcb_next_a
    movq  %rax, %r12
.Ltcb_next_a:
    incq  %rbx
    jmp   .Ltcb_arg_l

.Ltcb_arg_done:
    # 1. Explicit target?
    testq %r13, %r13
    jz    .Ltcb_scan_benches

    movq  %r13, %rdi
    leaq  tb_sfx_s(%rip), %rsi
    call  tb_ends_with
    testl %eax, %eax
    jz    .Ltcb_run_bin_target

    leaq  tb_bin_path(%rip), %rdi
    leaq  tb_str_build_dir(%rip), %rsi
    call  tb_strcpy
    movq  %rax, %rdi
    leaq  tb_prefix_bench(%rip), %rsi
    call  tb_strcpy
    movq  %r13, %rdi
    leaq  tb_bin_path(%rip), %rsi
    call  tb_compile_and_link_s
    testq %rax, %rax
    jnz   .Ltcb_ret
    leaq  tb_bin_path(%rip), %rdi
    movq  %r12, %rsi
    xorq  %rdx, %rdx
    call  tb_bench_one
    xorq  %rax, %rax
    jmp   .Ltcb_ret

.Ltcb_run_bin_target:
    movq  %r13, %rdi
    movq  %r12, %rsi
    xorq  %rdx, %rdx
    call  tb_bench_one
    xorq  %rax, %rax
    jmp   .Ltcb_ret

.Ltcb_scan_benches:
    # 2. Check benches/bench_*.s
    movq  $ASMR_STD_SYS_OPEN, %rax
    leaq  tb_benches_dir(%rip), %rdi
    movq  $ASMR_STD_O_RDONLY, %rsi
    xorq  %rdx, %rdx
    syscall
    testq %rax, %rax
    js    .Ltcb_fallback_bin
    movq  %rax, %rbx

    movq  $TB_SYS_GETDENTS64, %rax
    movq  %rbx, %rdi
    leaq  tb_dirent_buf(%rip), %rsi
    movq  $8192, %rdx
    syscall
    movq  %rax, %r14            # nread
    movq  $ASMR_STD_SYS_CLOSE, %rax
    movq  %rbx, %rdi
    syscall
    cmpq  $0, %r14
    jle   .Ltcb_fallback_bin

    xorq  %r15, %r15            # offset
    movq  $0, 0(%rsp)           # found_count
.Ltcb_bloop:
    cmpq  %r14, %r15
    jae   .Ltcb_bcheck
    leaq  tb_dirent_buf(%rip), %rax
    leaq  (%rax,%r15,1), %rcx
    movzwl 16(%rcx), %edx       # d_reclen
    leaq  19(%rcx), %rbx        # d_name
    pushq %rdx

    movq  %rbx, %rdi
    leaq  tb_prefix_bench(%rip), %rsi
    call  tb_starts_with
    testq %rax, %rax
    jz    .Ltcb_bnext
    movq  %rbx, %rdi
    leaq  tb_sfx_s(%rip), %rsi
    call  tb_ends_with
    testl %eax, %eax
    jz    .Ltcb_bnext

    leaq  tb_src_path(%rip), %rdi
    leaq  tb_benches_dir(%rip), %rsi
    call  tb_strcpy
    movq  %rax, %rdi
    leaq  tb_str_slash(%rip), %rsi
    call  tb_strcpy
    movq  %rax, %rdi
    movq  %rbx, %rsi
    call  tb_strcpy

    leaq  tb_bin_path(%rip), %rdi
    leaq  tb_str_build_dir(%rip), %rsi
    call  tb_strcpy
    movq  %rax, %rdi
    movq  %rbx, %rsi
    call  tb_strcpy

    leaq  tb_src_path(%rip), %rdi
    leaq  tb_bin_path(%rip), %rsi
    call  tb_compile_and_link_s
    testq %rax, %rax
    jnz   .Ltcb_bnext

    incq  8(%rsp)               # found_count (shifted +8 by push rdx)
    leaq  tb_bin_path(%rip), %rdi
    movq  %r12, %rsi
    xorq  %rdx, %rdx
    call  tb_bench_one

.Ltcb_bnext:
    popq  %rdx
    addq  %rdx, %r15
    jmp   .Ltcb_bloop

.Ltcb_bcheck:
    cmpq  $0, 0(%rsp)
    je    .Ltcb_fallback_bin
    xorq  %rax, %rax
    jmp   .Ltcb_ret

.Ltcb_fallback_bin:
    # 3. Fallback: if kind == "bin", benchmark build/<name> --version
    leaq  tb_pkg_kind(%rip), %rdi
    leaq  tb_val_bin(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jz    .Ltcb_no_bench

    leaq  tb_bin_path(%rip), %rdi
    leaq  tb_str_build_dir(%rip), %rsi
    call  tb_strcpy
    movq  %rax, %rdi
    leaq  tb_pkg_name(%rip), %rsi
    call  tb_strcpy
    leaq  tb_bin_path(%rip), %rdi
    call  tb_access_ok
    testq %rax, %rax
    jz    .Ltcb_no_bench

    leaq  tb_bin_path(%rip), %rdi
    movq  %r12, %rsi
    leaq  tb_flag_ver(%rip), %rdx
    call  tb_bench_one
    xorq  %rax, %rax
    jmp   .Ltcb_ret

.Ltcb_no_bench:
    leaq  tb_str_no_bench(%rip), %rdi
    call  asmr_std_eprint
    movq  $1, %rax

.Ltcb_ret:
    addq  $24, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    popq  %rbp
    ret
