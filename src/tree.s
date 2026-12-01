# src/tree.s — `asmr tree [--deps|--api]` dependency tree & live API register-contract map
# Pure x86_64 GAS assembly, zero libc. Designed to give AI agents & developers
# an instant, low-token overview of package metadata, dependencies, include paths,
# and live register contracts (`in / clobber / ret`).

.include "asmr-std/syscall.inc"
.include "asmr-std/mem.inc"
.include "asmr-std/io.inc"

.equ TREE_TOML_CAP,  65536
.equ TREE_LOCK_CAP,  65536
.equ TREE_API_CAP,   65536
.equ TREE_DENT_CAP,  8192

.section .rodata
tr_f_toml:       .asciz "asmr.toml"
tr_f_lock:       .asciz "asmr.lock"
tr_dir_src:      .asciz "src"
tr_sec_pkg:      .asciz "package"
tr_sec_deps:     .asciz "dependencies"
tr_k_name:       .asciz "name"
tr_k_ver:        .asciz "version"
tr_k_kind:       .asciz "kind"
tr_k_pfx:        .asciz "symbol_prefix"
tr_k_entry:      .asciz "entry"
tr_k_asm:        .asciz "assembler"
tr_k_abi:        .asciz "abi"
tr_k_cksum:      .asciz "cksum"

tr_def_name:     .asciz "unnamed"
tr_def_ver:      .asciz "0.0.0"
tr_def_kind:     .asciz "bin"
tr_def_asm:      .asciz "gas"
tr_def_abi:      .asciz "sysv"
tr_def_entry:    .asciz "src/main.s"

tr_flag_deps:    .asciz "--deps"
tr_flag_api1:    .asciz "--api"
tr_flag_api2:    .asciz "-a"

tr_err_toml:     .asciz "asmr.toml not found in current directory"

tr_s_v:          .asciz " v"
tr_s_lb:         .asciz " ["
tr_s_pipe_pfx:   .asciz " | prefix: "
tr_s_pipe_ent:   .asciz " | entry: "
tr_s_pipe:       .asciz " | "
tr_s_slash:      .asciz "/"
tr_s_rb_nl:      .asciz "]\n"
tr_s_nl:         .asciz "\n"
tr_s_sp:         .asciz " "
tr_s_arrow:      .asciz " -> "
tr_s_locked:     .asciz " [locked]"
tr_s_unlocked:   .asciz " [unlocked]"
tr_s_comma:      .asciz ", "
tr_s_lp:         .asciz "  ("
tr_s_rp:         .asciz ")"
tr_s_inc_pfx:    .asciz ".include \""
tr_s_quote:      .asciz "\""
tr_s_lib_tag:    .asciz " [lib"
tr_s_a_tag:      .asciz ".a]"

tr_hdr_deps:     .asciz "├── Dependencies\n"
tr_hdr_deps_end: .asciz "└── Dependencies\n"
tr_hdr_local:    .asciz "└── Local API Map (src/)\n"
tr_dep_branch:   .asciz "│   ├── "
tr_dep_branch_e: .asciz "    ├── "
tr_dep_none:     .asciz "│   └── (none)\n"
tr_dep_none_e:   .asciz "    └── (none)\n"
tr_dep_api_pfx:  .asciz "│   │   ├── "
tr_dep_api_pfxe: .asciz "    │   ├── "
tr_src_file_pfx: .asciz "    ├── "
tr_src_sym_pfx:  .asciz "    │   ├── "

tr_pkg_dot:      .asciz "pkg."
tr_asmr_inc:     .asciz ".asmr/include/"
tr_asmr_lib:     .asciz ".asmr/lib/lib"
tr_ext_a:        .asciz ".a"
tr_ext_inc:      .asciz ".inc"
tr_cas_mid:      .asciz "/.cache/asmr/cas/"
tr_cas_api:      .asciz "/extracted/api.inc"
tr_extern_pfx:   .asciz ".extern "

.section .bss
tr_opt_deps_only: .space 8
tr_opt_show_api:  .space 8
tr_has_lock:      .space 8
tr_dep_count:     .space 8

tr_toml_buf:      .space TREE_TOML_CAP
tr_lock_buf:      .space TREE_LOCK_CAP
tr_api_buf:       .space TREE_API_CAP
tr_dent_buf:      .space TREE_DENT_CAP

tr_name_buf:      .space 128
tr_ver_buf:       .space 64
tr_kind_buf:      .space 32
tr_pfx_buf:       .space 64
tr_entry_buf:     .space 128
tr_asm_buf:       .space 32
tr_abi_buf:       .space 32

tr_sec_buf:       .space 160
tr_lver_buf:      .space 64
tr_sha_buf:       .space 96
tr_path_buf:      .space 512
tr_inc_file_buf:  .space 512

.text

# Internal: tr_ends_with(rdi=str, rsi=suffix) -> eax = 1 if match else 0
tr_ends_with:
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
    call  asmr_std_streq
    popq  %r13
    popq  %r12
    ret
.Ltew_no:
    xorl  %eax, %eax
    popq  %r13
    popq  %r12
    ret

# Internal: tr_print_inc_list(rdi=dep_name) — prints ` (.include "<dep>/a.inc", ...)` if any
tr_print_inc_list:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15

    movq  %rdi, %r12            # dep_name
    xorq  %r15, %r15            # printed count

    # path = ".asmr/include/<dep>"
    leaq  tr_path_buf(%rip), %rdi
    leaq  tr_asmr_inc(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy

    # open(path, O_RDONLY|O_DIRECTORY)
    movq  $ASMR_STD_SYS_OPEN, %rax
    leaq  tr_path_buf(%rip), %rdi
    movq  $0x10000, %rsi        # O_DIRECTORY
    xorq  %rdx, %rdx
    syscall
    testq %rax, %rax
    js    .Ltpil_done
    movq  %rax, %r13            # dir_fd

.Ltpil_read:
    movq  $217, %rax            # SYS_GETDENTS64
    movq  %r13, %rdi
    leaq  tr_dent_buf(%rip), %rsi
    movq  $TREE_DENT_CAP, %rdx
    syscall
    cmpq  $0, %rax
    jle   .Ltpil_close
    movq  %rax, %r14            # nread
    xorq  %rbx, %rbx            # offset

.Ltpil_ent:
    cmpq  %r14, %rbx
    jge   .Ltpil_read
    leaq  tr_dent_buf(%rip), %rcx
    addq  %rbx, %rcx
    movzwl 16(%rcx), %edx       # d_reclen
    addq  %rdx, %rbx
    leaq  19(%rcx), %rdi        # d_name
    cmpb  $'.', (%rdi)
    je    .Ltpil_ent

    pushq %rdi
    leaq  tr_ext_inc(%rip), %rsi
    call  tr_ends_with
    popq  %rdi
    testl %eax, %eax
    jz    .Ltpil_ent

    pushq %rdi
    testq %r15, %r15
    jnz   .Ltpil_comma
    leaq  tr_s_lp(%rip), %rdi
    call  asmr_std_print
    jmp   .Ltpil_item
.Ltpil_comma:
    leaq  tr_s_comma(%rip), %rdi
    call  asmr_std_print
.Ltpil_item:
    leaq  tr_s_inc_pfx(%rip), %rdi
    call  asmr_std_print
    movq  %r12, %rdi
    call  asmr_std_print
    leaq  tr_s_slash(%rip), %rdi
    call  asmr_std_print
    popq  %rdi
    call  asmr_std_print
    leaq  tr_s_quote(%rip), %rdi
    call  asmr_std_print
    incq  %r15
    jmp   .Ltpil_ent

.Ltpil_close:
    movq  $ASMR_STD_SYS_CLOSE, %rax
    movq  %r13, %rdi
    syscall
    testq %r15, %r15
    jz    .Ltpil_done
    leaq  tr_s_rp(%rip), %rdi
    call  asmr_std_print

.Ltpil_done:
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# Internal: tr_print_dep_api_inc(rdi=api_inc_path, rsi=line_prefix) -> rax = 1 if printed else 0
# Reads an api.inc file and prints every `.extern <sym> ...` line with line_prefix.
tr_print_dep_api_inc:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14

    movq  %rsi, %r13            # line_prefix
    leaq  tr_api_buf(%rip), %rsi
    movq  $TREE_API_CAP - 1, %rdx
    call  asmr_std_read_file
    cmpq  $0, %rax
    jle   .Ltpd_none

    leaq  tr_api_buf(%rip), %r12
    movb  $0, (%r12,%rax,1)
    xorq  %r14, %r14            # printed count

.Ltpd_line:
    cmpb  $0, (%r12)
    je    .Ltpd_done
    # Find end of line
    movq  %r12, %rbx
.Ltpd_eol:
    movzbl (%rbx), %eax
    testb %al, %al
    jz    .Ltpd_check
    cmpb  $'\n', %al
    je    .Ltpd_check
    incq  %rbx
    jmp   .Ltpd_eol

.Ltpd_check:
    movzbl (%rbx), %ecx
    pushq %rcx
    movb  $0, (%rbx)

    # Check if line starts with ".extern "
    movq  %r12, %rdi
    leaq  tr_extern_pfx(%rip), %rsi
    call  asmr_std_starts_with
    testl %eax, %eax
    jz    .Ltpd_next

    movq  %r13, %rdi
    call  asmr_std_print
    leaq  8(%r12), %rdi         # skip ".extern "
    call  asmr_std_print
    leaq  tr_s_nl(%rip), %rdi
    call  asmr_std_print
    incq  %r14

.Ltpd_next:
    popq  %rcx
    testl %ecx, %ecx
    jz    .Ltpd_done
    movb  %cl, (%rbx)
    leaq  1(%rbx), %r12
    jmp   .Ltpd_line

.Ltpd_done:
    movq  %r14, %rax
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

.Ltpd_none:
    xorq  %rax, %rax
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# Internal: tr_print_dep_api(rdi=dep_name, rsi=cksum_str)
# In --api mode, prints all exported symbols + register contracts for a dependency.
tr_print_dep_api:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14

    movq  %rdi, %r12            # dep_name
    movq  %rsi, %r13            # cksum (may be empty)

    # Pick prefix depending on --deps flag
    leaq  tr_dep_api_pfx(%rip), %r14
    cmpq  $0, tr_opt_deps_only(%rip)
    je    .Ltpda_try_cas
    leaq  tr_dep_api_pfxe(%rip), %r14

.Ltpda_try_cas:
    # 1. Try ~/.cache/asmr/cas/<cksum>/extracted/api.inc (covers compiled .a libs too!)
    cmpb  $0, (%r13)
    je    .Ltpda_scan_inc
    leaq  tr_path_buf(%rip), %rdi
    movq  asmr_g_home(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  tr_cas_mid(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r13, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  tr_cas_api(%rip), %rsi
    call  asmr_std_strcpy

    leaq  tr_path_buf(%rip), %rdi
    movq  %r14, %rsi
    call  tr_print_dep_api_inc
    testq %rax, %rax
    jnz   .Ltpda_done

.Ltpda_scan_inc:
    # 2. Fallback: scan .asmr/include/<dep>/*.inc with live register-contract scanner
    leaq  tr_path_buf(%rip), %rdi
    leaq  tr_asmr_inc(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy

    movq  $ASMR_STD_SYS_OPEN, %rax
    leaq  tr_path_buf(%rip), %rdi
    movq  $0x10000, %rsi
    xorq  %rdx, %rdx
    syscall
    testq %rax, %rax
    js    .Ltpda_done
    movq  %rax, %rbx            # dir_fd

.Ltpda_read:
    movq  $217, %rax            # SYS_GETDENTS64
    movq  %rbx, %rdi
    leaq  tr_dent_buf(%rip), %rsi
    movq  $TREE_DENT_CAP, %rdx
    syscall
    cmpq  $0, %rax
    jle   .Ltpda_close
    pushq %rax                  # nread
    xorq  %rcx, %rcx            # off

.Ltpda_ent:
    cmpq  (%rsp), %rcx
    jge   .Ltpda_next_read
    leaq  tr_dent_buf(%rip), %rdx
    addq  %rcx, %rdx
    movzwl 16(%rdx), %eax
    addq  %rax, %rcx
    leaq  19(%rdx), %rdi
    cmpb  $'.', (%rdi)
    je    .Ltpda_ent

    pushq %rcx
    pushq %rdi
    leaq  tr_ext_inc(%rip), %rsi
    call  tr_ends_with
    popq  %rdi
    testl %eax, %eax
    jz    .Ltpda_ent_pop

    # Build ".asmr/include/<dep>/<file>"
    pushq %rdi
    leaq  tr_inc_file_buf(%rip), %rdi
    leaq  tr_path_buf(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  tr_s_slash(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    popq  %rsi
    call  asmr_std_strcpy

    leaq  tr_inc_file_buf(%rip), %rdi
    movq  %r14, %rsi
    call  asmr_api_scan_file_prefixed

.Ltpda_ent_pop:
    popq  %rcx
    jmp   .Ltpda_ent

.Ltpda_next_read:
    popq  %rax
    jmp   .Ltpda_read

.Ltpda_close:
    movq  $ASMR_STD_SYS_CLOSE, %rax
    movq  %rbx, %rdi
    syscall

.Ltpda_done:
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# Callback for asm_toml_iter_section(rdi=dep_name, rsi=range_str, rdx=ctx)
tr_dep_cb:
    pushq %r12
    pushq %r13
    movq  %rdi, %r12            # dep_name
    movq  %rsi, %r13            # range_str
    incq  tr_dep_count(%rip)

    # Branch prefix
    leaq  tr_dep_branch(%rip), %rdi
    cmpq  $0, tr_opt_deps_only(%rip)
    je    .Ltdc_p
    leaq  tr_dep_branch_e(%rip), %rdi
.Ltdc_p:
    call  asmr_std_print

    movq  %r12, %rdi
    call  asmr_std_print
    leaq  tr_s_sp(%rip), %rdi
    call  asmr_std_print
    movq  %r13, %rdi
    call  asmr_std_print

    # Look up locked version & cksum in asmr.lock ([pkg.<dep>])
    movb  $0, tr_lver_buf(%rip)
    movb  $0, tr_sha_buf(%rip)
    cmpq  $0, tr_has_lock(%rip)
    je    .Ltdc_unlocked

    leaq  tr_sec_buf(%rip), %rdi
    leaq  tr_pkg_dot(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy

    leaq  tr_lock_buf(%rip), %rdi
    leaq  tr_sec_buf(%rip), %rsi
    leaq  tr_k_ver(%rip), %rdx
    leaq  tr_lver_buf(%rip), %rcx
    movq  $64, %r8
    call  asm_toml_get
    testl %eax, %eax
    jz    .Ltdc_unlocked

    leaq  tr_lock_buf(%rip), %rdi
    leaq  tr_sec_buf(%rip), %rsi
    leaq  tr_k_cksum(%rip), %rdx
    leaq  tr_sha_buf(%rip), %rcx
    movq  $96, %r8
    call  asm_toml_get

    leaq  tr_s_arrow(%rip), %rdi
    call  asmr_std_print
    leaq  tr_lver_buf(%rip), %rdi
    call  asmr_std_print
    leaq  tr_s_locked(%rip), %rdi
    call  asmr_std_print
    jmp   .Ltdc_extras

.Ltdc_unlocked:
    leaq  tr_s_unlocked(%rip), %rdi
    call  asmr_std_print

.Ltdc_extras:
    # Check if .asmr/lib/lib<dep>.a exists
    leaq  tr_path_buf(%rip), %rdi
    leaq  tr_asmr_lib(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  tr_ext_a(%rip), %rsi
    call  asmr_std_strcpy
    leaq  tr_path_buf(%rip), %rdi
    call  asmr_std_file_exists
    testl %eax, %eax
    jz    .Ltdc_inc
    leaq  tr_s_lib_tag(%rip), %rdi
    call  asmr_std_print
    movq  %r12, %rdi
    call  asmr_std_print
    leaq  tr_s_a_tag(%rip), %rdi
    call  asmr_std_print

.Ltdc_inc:
    # Print available .asmr/include/<dep>/*.inc headers
    movq  %r12, %rdi
    call  tr_print_inc_list
    leaq  tr_s_nl(%rip), %rdi
    call  asmr_std_print

    # If --api mode, expand dependency's exported symbols + register contracts
    cmpq  $0, tr_opt_show_api(%rip)
    je    .Ltdc_ret
    movq  %r12, %rdi
    leaq  tr_sha_buf(%rip), %rsi
    call  tr_print_dep_api

.Ltdc_ret:
    popq  %r13
    popq  %r12
    ret

# Callback for asmr_std_walk_asm(rdi=src_file_path)
tr_src_file_cb:
    pushq %r12
    movq  %rdi, %r12
    leaq  tr_src_file_pfx(%rip), %rdi
    call  asmr_std_print
    movq  %r12, %rdi
    call  asmr_std_print
    leaq  tr_s_nl(%rip), %rdi
    call  asmr_std_print

    movq  %r12, %rdi
    leaq  tr_src_sym_pfx(%rip), %rsi
    call  asmr_api_scan_file_prefixed
    popq  %r12
    ret

# ============================================================================
# asmr tree [--deps|--api]
# ============================================================================
.globl asmr_cmd_tree
asmr_cmd_tree:
    pushq %r12
    pushq %r13

    movq  $0, tr_opt_deps_only(%rip)
    movq  $0, tr_opt_show_api(%rip)
    movq  $0, tr_has_lock(%rip)
    movq  $0, tr_dep_count(%rip)

    # Parse CLI flags
    movq  $2, %r12
.Lact_arg:
    cmpq  asmr_g_argc(%rip), %r12
    jge   .Lact_args_done
    movq  asmr_g_argv(%rip), %rax
    movq  (%rax,%r12,8), %r13

    movq  %r13, %rdi
    leaq  tr_flag_deps(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jz    .Lact_chk_api1
    movq  $1, tr_opt_deps_only(%rip)
    jmp   .Lact_next_arg

.Lact_chk_api1:
    movq  %r13, %rdi
    leaq  tr_flag_api1(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Lact_set_api
    movq  %r13, %rdi
    leaq  tr_flag_api2(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jz    .Lact_next_arg
.Lact_set_api:
    movq  $1, tr_opt_show_api(%rip)

.Lact_next_arg:
    incq  %r12
    jmp   .Lact_arg

.Lact_args_done:
    # Read asmr.toml
    leaq  tr_f_toml(%rip), %rdi
    leaq  tr_toml_buf(%rip), %rsi
    movq  $TREE_TOML_CAP - 1, %rdx
    call  asmr_std_read_file
    cmpq  $0, %rax
    jle   .Lact_no_toml
    leaq  tr_toml_buf(%rip), %rcx
    movb  $0, (%rcx,%rax,1)

    # Read optional asmr.lock
    leaq  tr_f_lock(%rip), %rdi
    leaq  tr_lock_buf(%rip), %rsi
    movq  $TREE_LOCK_CAP - 1, %rdx
    call  asmr_std_read_file
    cmpq  $0, %rax
    jle   .Lact_meta
    leaq  tr_lock_buf(%rip), %rcx
    movb  $0, (%rcx,%rax,1)
    movq  $1, tr_has_lock(%rip)

.Lact_meta:
    # Extract package metadata with defaults
    leaq  tr_name_buf(%rip), %rdi
    leaq  tr_def_name(%rip), %rsi
    call  asmr_std_strcpy
    leaq  tr_toml_buf(%rip), %rdi
    leaq  tr_sec_pkg(%rip), %rsi
    leaq  tr_k_name(%rip), %rdx
    leaq  tr_name_buf(%rip), %rcx
    movq  $128, %r8
    call  asm_toml_get

    leaq  tr_ver_buf(%rip), %rdi
    leaq  tr_def_ver(%rip), %rsi
    call  asmr_std_strcpy
    leaq  tr_toml_buf(%rip), %rdi
    leaq  tr_sec_pkg(%rip), %rsi
    leaq  tr_k_ver(%rip), %rdx
    leaq  tr_ver_buf(%rip), %rcx
    movq  $64, %r8
    call  asm_toml_get

    leaq  tr_kind_buf(%rip), %rdi
    leaq  tr_def_kind(%rip), %rsi
    call  asmr_std_strcpy
    leaq  tr_toml_buf(%rip), %rdi
    leaq  tr_sec_pkg(%rip), %rsi
    leaq  tr_k_kind(%rip), %rdx
    leaq  tr_kind_buf(%rip), %rcx
    movq  $32, %r8
    call  asm_toml_get

    movb  $0, tr_pfx_buf(%rip)
    leaq  tr_toml_buf(%rip), %rdi
    leaq  tr_sec_pkg(%rip), %rsi
    leaq  tr_k_pfx(%rip), %rdx
    leaq  tr_pfx_buf(%rip), %rcx
    movq  $64, %r8
    call  asm_toml_get

    leaq  tr_entry_buf(%rip), %rdi
    leaq  tr_def_entry(%rip), %rsi
    call  asmr_std_strcpy
    leaq  tr_toml_buf(%rip), %rdi
    leaq  tr_sec_pkg(%rip), %rsi
    leaq  tr_k_entry(%rip), %rdx
    leaq  tr_entry_buf(%rip), %rcx
    movq  $128, %r8
    call  asm_toml_get

    leaq  tr_asm_buf(%rip), %rdi
    leaq  tr_def_asm(%rip), %rsi
    call  asmr_std_strcpy
    leaq  tr_toml_buf(%rip), %rdi
    leaq  tr_sec_pkg(%rip), %rsi
    leaq  tr_k_asm(%rip), %rdx
    leaq  tr_asm_buf(%rip), %rcx
    movq  $32, %r8
    call  asm_toml_get

    leaq  tr_abi_buf(%rip), %rdi
    leaq  tr_def_abi(%rip), %rsi
    call  asmr_std_strcpy
    leaq  tr_toml_buf(%rip), %rdi
    leaq  tr_sec_pkg(%rip), %rsi
    leaq  tr_k_abi(%rip), %rdx
    leaq  tr_abi_buf(%rip), %rcx
    movq  $32, %r8
    call  asm_toml_get

    # Print header: <name> v<ver> [<kind> | prefix: <pfx> | entry: <entry> | <asm>/<abi>]
    leaq  tr_name_buf(%rip), %rdi
    call  asmr_std_print
    leaq  tr_s_v(%rip), %rdi
    call  asmr_std_print
    leaq  tr_ver_buf(%rip), %rdi
    call  asmr_std_print
    leaq  tr_s_lb(%rip), %rdi
    call  asmr_std_print
    leaq  tr_kind_buf(%rip), %rdi
    call  asmr_std_print
    cmpb  $0, tr_pfx_buf(%rip)
    je    .Lact_h_ent
    leaq  tr_s_pipe_pfx(%rip), %rdi
    call  asmr_std_print
    leaq  tr_pfx_buf(%rip), %rdi
    call  asmr_std_print
.Lact_h_ent:
    leaq  tr_s_pipe_ent(%rip), %rdi
    call  asmr_std_print
    leaq  tr_entry_buf(%rip), %rdi
    call  asmr_std_print
    leaq  tr_s_pipe(%rip), %rdi
    call  asmr_std_print
    leaq  tr_asm_buf(%rip), %rdi
    call  asmr_std_print
    leaq  tr_s_slash(%rip), %rdi
    call  asmr_std_print
    leaq  tr_abi_buf(%rip), %rdi
    call  asmr_std_print
    leaq  tr_s_rb_nl(%rip), %rdi
    call  asmr_std_print

    # Print Dependencies section
    leaq  tr_hdr_deps(%rip), %rdi
    cmpq  $0, tr_opt_deps_only(%rip)
    je    .Lact_dh
    leaq  tr_hdr_deps_end(%rip), %rdi
.Lact_dh:
    call  asmr_std_print

    leaq  tr_toml_buf(%rip), %rdi
    leaq  tr_sec_deps(%rip), %rsi
    leaq  tr_dep_cb(%rip), %rdx
    xorq  %rcx, %rcx
    call  asm_toml_iter_section

    cmpq  $0, tr_dep_count(%rip)
    jne   .Lact_local
    leaq  tr_dep_none(%rip), %rdi
    cmpq  $0, tr_opt_deps_only(%rip)
    je    .Lact_dn
    leaq  tr_dep_none_e(%rip), %rdi
.Lact_dn:
    call  asmr_std_print

.Lact_local:
    cmpq  $0, tr_opt_deps_only(%rip)
    jne   .Lact_ok

    leaq  tr_hdr_local(%rip), %rdi
    call  asmr_std_print

    leaq  tr_dir_src(%rip), %rdi
    leaq  tr_src_file_cb(%rip), %rsi
    call  asmr_std_walk_asm

.Lact_ok:
    xorq  %rax, %rax
    popq  %r13
    popq  %r12
    ret

.Lact_no_toml:
    leaq  tr_err_toml(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    popq  %r13
    popq  %r12
    ret
