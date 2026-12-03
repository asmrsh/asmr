# src/tools.s — Binary tool management: install, update (self/--all/tool@ver), uninstall
# Pure x86_64 GAS assembly, zero libc

.include "std/syscall.inc"
.include "std/mem.inc"
.include "std/io.inc"
.include "std/proc.inc"
.include "clasm/args.inc"
.include "clasm/ansi.inc"
.include "json/json.inc"

.section .rodata
tls_slash:         .asciz "/"
tls_local_bin:     .asciz "/.local/bin"
tls_meta_sub:      .asciz "/.local/share/asmr/installed"
tls_dot_new:       .asciz ".new"
tls_nl:            .asciz "\n"
tls_proc_exe:      .asciz "/proc/self/exe"
tls_search_path:   .asciz "/search.json"

tls_pkg_asmr:      .asciz "asmr"
tls_pkg_self:      .asciz "self"
tls_val_bin:       .asciz "bin"
tls_j_name:        .asciz "name"
tls_j_kind:        .asciz "kind"
tls_dot:           .asciz "."
tls_dotdot:        .asciz ".."

tls_flag_all:      .asciz "--all"
tls_flag_a:        .asciz "-a"
tls_flag_check:    .asciz "--check"
tls_flag_force:    .asciz "--force"
tls_flag_ver:      .asciz "--version"
tls_flag_v:        .asciz "-v"

tls_inst_usage:    .asciz "usage: asmr install <tool>[@<ver>] [--version <ver>]"
tls_uninst_usage:  .asciz "usage: asmr uninstall <tool> [tool...]"
tls_err_bad_name:  .asciz "invalid tool name"
tls_err_pkg_nf:    .asciz "package or version not found in sparse index"
tls_err_not_bin:   .asciz "package is a library (kind=\"lib\"), not an executable tool — use `asmr add <pkg>` instead"
tls_err_bin_miss:  .asciz "executable binary not found inside package archive"
tls_err_upd_self:  .asciz "self-update failed"
tls_err_upd_tool:  .asciz "failed to update tool: "
tls_err_not_inst1: .asciz "tool is not installed in ~/.local/bin: "
tls_err_unlink:    .asciz "failed to remove binary: "

tls_inst_ok1:      .asciz "Installed "
tls_inst_ok2:      .asciz " v"
tls_inst_ok3:      .asciz " -> "

tls_upd_ok1:       .asciz "Updated "
tls_upd_ok2:       .asciz " to v"
tls_upd_cur1:      .asciz " v"
tls_upd_cur2:      .asciz " is already up to date"
tls_upd_batch_ok:  .asciz " tool(s) already up to date"
tls_upd_avail1:    .asciz ": update available (v"
tls_upd_arrow:     .asciz " -> v"
tls_rparen:        .asciz ")"

tls_uninst_ok1:    .asciz "Uninstalled "
tls_uninst_ok2:    .asciz " (removed "

.section .bss
tls_pkg_buf:       .space 64
tls_ver_buf:       .space 64
tls_cur_ver:       .space 64
tls_src_path:      .space 1024
tls_dst_path:      .space 1024
tls_tmp_path:      .space 1024
tls_meta_buf:      .space 1024
tls_msg_buf:       .space 512
tls_dent_buf:      .space 8192
tls_j_name_buf:    .space 64
tls_j_kind_buf:    .space 32
tls_batch_current: .space 8
tls_batch_update:  .space 8
tls_list_cnt:      .space 8
tls_list_buf:      .space 4096    # up to 64 tools * 64 bytes each

.text

# ============================================================================
# asmr_split_pkg_ver(rdi=spec, rsi=out_pkg, rdx=out_ver)
# Splits "<pkg>[@<ver>]" (or "@<ver>") and strips optional leading 'v'/'=' from ver.
# ============================================================================
.globl asmr_split_pkg_ver
asmr_split_pkg_ver:
    movb  $0, (%rsi)
    movb  $0, (%rdx)
    xorl  %ecx, %ecx
.Lspv_pkg:
    movzbl (%rdi), %eax
    testb %al, %al
    jz    .Lspv_pkg_end
    cmpb  $'@', %al
    je    .Lspv_at
    cmpq  $62, %rcx
    jae   .Lspv_pkg_next
    movb  %al, (%rsi,%rcx,1)
    incq  %rcx
.Lspv_pkg_next:
    incq  %rdi
    jmp   .Lspv_pkg
.Lspv_pkg_end:
    movb  $0, (%rsi,%rcx,1)
    ret
.Lspv_at:
    movb  $0, (%rsi,%rcx,1)
    incq  %rdi
    # Strip optional leading 'v' or '='
    movzbl (%rdi), %eax
    cmpb  $'v', %al
    je    .Lspv_skip_pfx
    cmpb  $'=', %al
    jne   .Lspv_ver_init
.Lspv_skip_pfx:
    incq  %rdi
.Lspv_ver_init:
    xorl  %ecx, %ecx
.Lspv_ver:
    movzbl (%rdi), %eax
    testb %al, %al
    jz    .Lspv_ver_end
    cmpq  $62, %rcx
    jae   .Lspv_ver_next
    movb  %al, (%rdx,%rcx,1)
    incq  %rcx
.Lspv_ver_next:
    incq  %rdi
    jmp   .Lspv_ver
.Lspv_ver_end:
    movb  $0, (%rdx,%rcx,1)
    ret

# Helper: tls_copy_ver(rdi=dst, rsi=src) — copies version string stripping leading 'v'/'='
tls_copy_ver:
    movb  $0, (%rdi)
    testq %rsi, %rsi
    jz    .Lcv_done
    movzbl (%rsi), %eax
    cmpb  $'v', %al
    je    .Lcv_skip
    cmpb  $'=', %al
    jne   .Lcv_loop_init
.Lcv_skip:
    incq  %rsi
.Lcv_loop_init:
    xorl  %ecx, %ecx
.Lcv_loop:
    movzbl (%rsi,%rcx,1), %eax
    testb %al, %al
    jz    .Lcv_term
    cmpq  $62, %rcx
    jae   .Lcv_term
    movb  %al, (%rdi,%rcx,1)
    incq  %rcx
    jmp   .Lcv_loop
.Lcv_term:
    movb  $0, (%rdi,%rcx,1)
.Lcv_done:
    ret

# Helper: tls_is_safe_name(rdi=name) -> eax = 1 if valid single path component, else 0
tls_is_safe_name:
    pushq %r12
    movq  %rdi, %r12
    testq %r12, %r12
    jz    .Lisn_no
    cmpb  $0, (%r12)
    je    .Lisn_no
    movq  %r12, %rdi
    leaq  tls_dot(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Lisn_no
    movq  %r12, %rdi
    leaq  tls_dotdot(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Lisn_no
    movq  %r12, %rcx
.Lisn_scan:
    movzbl (%rcx), %eax
    testb %al, %al
    jz    .Lisn_yes
    cmpb  $'/', %al
    je    .Lisn_no
    incq  %rcx
    jmp   .Lisn_scan
.Lisn_yes:
    movl  $1, %eax
    popq  %r12
    ret
.Lisn_no:
    xorl  %eax, %eax
    popq  %r12
    ret

# Helper: tls_bin_path(rdi=out_buf, rsi=tool) -> rax = out_buf
tls_bin_path:
    pushq %r12
    pushq %r13
    movq  %rdi, %r12
    movq  %rsi, %r13
    movq  %r12, %rdi
    movq  asmr_g_home(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_local_bin(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_slash(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r13, %rsi
    call  std_strcpy
    movq  %r12, %rax
    popq  %r13
    popq  %r12
    ret

# Helper: tls_meta_path(rdi=out_buf, rsi=tool) -> rax = out_buf
tls_meta_path:
    pushq %r12
    pushq %r13
    movq  %rdi, %r12
    movq  %rsi, %r13
    movq  %r12, %rdi
    movq  asmr_g_home(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_meta_sub(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_slash(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r13, %rsi
    call  std_strcpy
    movq  %r12, %rax
    popq  %r13
    popq  %r12
    ret

# Helper: tls_read_installed_ver(rdi=tool, rsi=out_ver) -> eax = 1 if found else 0
tls_read_installed_ver:
    pushq %r12
    movq  %rsi, %r12
    movb  $0, (%r12)
    movq  %rdi, %rsi
    leaq  tls_meta_buf(%rip), %rdi
    call  tls_meta_path
    leaq  tls_meta_buf(%rip), %rdi
    movq  %r12, %rsi
    movq  $63, %rdx
    call  std_read_file
    testq %rax, %rax
    jle   .Lriv_no
    movb  $0, (%r12,%rax,1)
    # Trim trailing whitespace / CR / LF
.Lriv_trim:
    testq %rax, %rax
    jz    .Lriv_no
    movzbl -1(%r12,%rax,1), %ecx
    cmpb  $'\n', %cl
    je    .Lriv_chop
    cmpb  $'\r', %cl
    je    .Lriv_chop
    cmpb  $' ', %cl
    je    .Lriv_chop
    jmp   .Lriv_yes
.Lriv_chop:
    decq  %rax
    movb  $0, (%r12,%rax,1)
    jmp   .Lriv_trim
.Lriv_yes:
    movl  $1, %eax
    popq  %r12
    ret
.Lriv_no:
    xorl  %eax, %eax
    popq  %r12
    ret

# Helper: tls_write_installed_ver(rdi=tool, rsi=vers)
tls_write_installed_ver:
    pushq %r12
    pushq %r13
    movq  %rdi, %r12
    movq  %rsi, %r13
    # Ensure ~/.local/share/asmr/installed exists
    leaq  tls_meta_buf(%rip), %rdi
    movq  asmr_g_home(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_meta_sub(%rip), %rsi
    call  std_strcpy
    leaq  tls_meta_buf(%rip), %rdi
    call  std_mkdir_p

    leaq  tls_meta_buf(%rip), %rdi
    movq  %r12, %rsi
    call  tls_meta_path

    leaq  tls_msg_buf(%rip), %rdi
    movq  %r13, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_nl(%rip), %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  std_strlen
    movq  %rax, %rdx
    leaq  tls_meta_buf(%rip), %rdi
    leaq  tls_msg_buf(%rip), %rsi
    call  std_write_file
    popq  %r13
    popq  %r12
    ret

# Helper: asmr_fetch_bin_tool_ver(rdi=tool, rsi=ver_or_null, rdx=out_bin_path)
# -> rax = 0 on success, 1 on error
.globl asmr_fetch_bin_tool_ver
asmr_fetch_bin_tool_ver:
    pushq %r12
    pushq %r13
    movq  %rdi, %r12
    movq  %rdx, %r13

    call  asmr_fetch_version_meta
    testl %eax, %eax
    jz    .Lfbtv_nf

    leaq  asmr_pkg_kind(%rip), %rdi
    leaq  tls_val_bin(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jz    .Lfbtv_not_bin

    call  asmr_ensure_cas_extracted
    testq %rax, %rax
    js    .Lfbtv_fail

    movq  %r13, %rdi
    leaq  asmr_pkg_extdir(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_slash(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy

    movq  %r13, %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    .Lfbtv_miss

    xorl  %eax, %eax
    popq  %r13
    popq  %r12
    ret
.Lfbtv_nf:
    leaq  tls_err_pkg_nf(%rip), %rdi
    call  clasm_print_err
    jmp   .Lfbtv_fail
.Lfbtv_not_bin:
    leaq  tls_err_not_bin(%rip), %rdi
    call  clasm_print_err
    jmp   .Lfbtv_fail
.Lfbtv_miss:
    leaq  tls_err_bin_miss(%rip), %rdi
    call  clasm_print_err
.Lfbtv_fail:
    movq  $1, %rax
    popq  %r13
    popq  %r12
    ret

# Helper: tls_install_binary(rdi=tool, rsi=src_bin_path) -> rax = 0 ok, 1 err
# Installs src_bin_path atomically into ~/.local/bin/<tool> (stored in tls_dst_path) and records version.
tls_install_binary:
    pushq %r12
    pushq %r13
    movq  %rdi, %r12
    movq  %rsi, %r13

    # Ensure ~/.local/bin exists
    leaq  tls_dst_path(%rip), %rdi
    movq  asmr_g_home(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_local_bin(%rip), %rsi
    call  std_strcpy
    leaq  tls_dst_path(%rip), %rdi
    call  std_mkdir_p

    # tls_dst_path = ~/.local/bin/<tool>
    leaq  tls_dst_path(%rip), %rdi
    movq  %r12, %rsi
    call  tls_bin_path

    # tls_tmp_path = <dst>.new
    leaq  tls_tmp_path(%rip), %rdi
    leaq  tls_dst_path(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_dot_new(%rip), %rsi
    call  std_strcpy

    movq  %r13, %rdi
    leaq  tls_tmp_path(%rip), %rsi
    call  std_hardlink_or_copy
    testq %rax, %rax
    jnz   .Lib_fail

    movq  $STD_SYS_CHMOD, %rax
    leaq  tls_tmp_path(%rip), %rdi
    movq  $0755, %rsi
    syscall

    movq  $STD_SYS_RENAME, %rax
    leaq  tls_tmp_path(%rip), %rdi
    leaq  tls_dst_path(%rip), %rsi
    syscall
    testq %rax, %rax
    jnz   .Lib_fail

    # POSIX rename(2) is a no-op if src & dst are hardlinks to the same inode; unlink any leftover .new
    movq  $STD_SYS_UNLINK, %rax
    leaq  tls_tmp_path(%rip), %rdi
    syscall

    movq  %r12, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  tls_write_installed_ver

    xorl  %eax, %eax
    popq  %r13
    popq  %r12
    ret
.Lib_fail:
    movq  $1, %rax
    popq  %r13
    popq  %r12
    ret

# ============================================================================
# asmr install <tool>[@<ver>] [--version <ver>]
# ============================================================================
.globl asmr_cmd_install
asmr_cmd_install:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    xorl  %r12d, %r12d        # raw spec
    xorl  %r13d, %r13d        # explicit --version arg
    movq  $2, %rbx
    movq  asmr_g_argc(%rip), %r14
.Lci_arg:
    cmpq  %r14, %rbx
    jge   .Lci_parsed
    movq  asmr_g_argv(%rip), %rax
    movq  (%rax,%rbx,8), %rcx
    # Check --version / -v
    pushq %rcx
    movq  %rcx, %rdi
    leaq  tls_flag_ver(%rip), %rsi
    call  clasm_streq
    popq  %rcx
    testl %eax, %eax
    jnz   .Lci_take_ver
    pushq %rcx
    movq  %rcx, %rdi
    leaq  tls_flag_v(%rip), %rsi
    call  clasm_streq
    popq  %rcx
    testl %eax, %eax
    jnz   .Lci_take_ver
    # Skip other flags
    cmpb  $'-', (%rcx)
    je    .Lci_next
    testq %r12, %r12
    jnz   .Lci_next
    movq  %rcx, %r12
    jmp   .Lci_next
.Lci_take_ver:
    incq  %rbx
    cmpq  %r14, %rbx
    jge   .Lci_usage
    movq  asmr_g_argv(%rip), %rax
    movq  (%rax,%rbx,8), %r13
.Lci_next:
    incq  %rbx
    jmp   .Lci_arg

.Lci_parsed:
    testq %r12, %r12
    jz    .Lci_usage

    movq  %r12, %rdi
    leaq  tls_pkg_buf(%rip), %rsi
    leaq  tls_ver_buf(%rip), %rdx
    call  asmr_split_pkg_ver

    testq %r13, %r13
    jz    1f
    leaq  tls_ver_buf(%rip), %rdi
    movq  %r13, %rsi
    call  tls_copy_ver
1:
    leaq  tls_pkg_buf(%rip), %rdi
    call  tls_is_safe_name
    testl %eax, %eax
    jz    .Lci_bad_name

    leaq  tls_pkg_buf(%rip), %rdi
    leaq  tls_ver_buf(%rip), %rsi
    leaq  tls_src_path(%rip), %rdx
    call  asmr_fetch_bin_tool_ver
    testq %rax, %rax
    jnz   .Lci_fail

    leaq  tls_pkg_buf(%rip), %rdi
    leaq  tls_src_path(%rip), %rsi
    call  tls_install_binary
    testq %rax, %rax
    jnz   .Lci_fail

    # Print "Installed <tool> v<vers> -> <dst>"
    leaq  tls_msg_buf(%rip), %rdi
    leaq  tls_inst_ok1(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_pkg_buf(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_inst_ok2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_inst_ok3(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_dst_path(%rip), %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorl  %eax, %eax
    jmp   .Lci_ret

.Lci_bad_name:
    leaq  tls_err_bad_name(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lci_ret
.Lci_usage:
    leaq  tls_inst_usage(%rip), %rdi
    call  clasm_print_err
.Lci_fail:
    movq  $1, %rax
.Lci_ret:
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# ============================================================================
# Helper: tls_update_self(rdi=target_ver_or_null, rsi=is_check, rdx=is_force)
# -> rax = 0 on success, 1 on failure
# ============================================================================
tls_update_self:
    pushq %r12
    pushq %r13
    pushq %r14
    movq  %rdi, %r14          # target_ver (or 0)
    movq  %rsi, %r12          # is_check
    movq  %rdx, %r13          # is_force

    leaq  tls_pkg_asmr(%rip), %rdi
    movq  %r14, %rsi
    call  asmr_fetch_version_meta
    testl %eax, %eax
    jz    .Lus_fail

    leaq  asmr_pkg_vers(%rip), %rdi
    leaq  asmr_version_str(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jz    .Lus_diff
    testq %r12, %r12
    jnz   .Lus_current
    testq %r13, %r13
    jnz   .Lus_do
.Lus_current:

    # Batch updates summarize tools already at the requested version.
    cmpq  $0, tls_batch_update(%rip)
    je    .Lus_print_current
    incq  tls_batch_current(%rip)
    xorl  %eax, %eax
    jmp   .Lus_ret
.Lus_print_current:
    leaq  tls_msg_buf(%rip), %rdi
    leaq  tls_pkg_asmr(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_upd_cur1(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_version_str(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_upd_cur2(%rip), %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorl  %eax, %eax
    jmp   .Lus_ret

.Lus_diff:
    testq %r12, %r12
    jz    .Lus_do
    leaq  tls_msg_buf(%rip), %rdi
    leaq  tls_pkg_asmr(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_upd_avail1(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_version_str(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_upd_arrow(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_rparen(%rip), %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorl  %eax, %eax
    jmp   .Lus_ret

.Lus_do:
    call  asmr_ensure_cas_extracted
    testq %rax, %rax
    js    .Lus_fail

    # src = <asmr_pkg_extdir>/asmr
    leaq  tls_src_path(%rip), %rdi
    leaq  asmr_pkg_extdir(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_slash(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_pkg_asmr(%rip), %rsi
    call  std_strcpy

    leaq  tls_src_path(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    .Lus_fail

    # readlink("/proc/self/exe", tls_dst_path, 1023)
    movq  $STD_SYS_READLINK, %rax
    leaq  tls_proc_exe(%rip), %rdi
    leaq  tls_dst_path(%rip), %rsi
    movq  $1023, %rdx
    syscall
    testq %rax, %rax
    jle   .Lus_fail
    leaq  tls_dst_path(%rip), %rcx
    movb  $0, (%rcx,%rax,1)

    # tmp = <self_exe>.new
    leaq  tls_tmp_path(%rip), %rdi
    leaq  tls_dst_path(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_dot_new(%rip), %rsi
    call  std_strcpy

    leaq  tls_src_path(%rip), %rdi
    leaq  tls_tmp_path(%rip), %rsi
    call  std_hardlink_or_copy
    testq %rax, %rax
    jnz   .Lus_fail

    movq  $STD_SYS_CHMOD, %rax
    leaq  tls_tmp_path(%rip), %rdi
    movq  $0755, %rsi
    syscall

    movq  $STD_SYS_RENAME, %rax
    leaq  tls_tmp_path(%rip), %rdi
    leaq  tls_dst_path(%rip), %rsi
    syscall
    testq %rax, %rax
    jnz   .Lus_fail

    movq  $STD_SYS_UNLINK, %rax
    leaq  tls_tmp_path(%rip), %rdi
    syscall

    leaq  tls_msg_buf(%rip), %rdi
    leaq  tls_upd_ok1(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_pkg_asmr(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_upd_ok2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorl  %eax, %eax
    jmp   .Lus_ret

.Lus_fail:
    leaq  tls_err_upd_self(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
.Lus_ret:
    popq  %r14
    popq  %r13
    popq  %r12
    ret

# ============================================================================
# Helper: tls_update_tool(rdi=tool, rsi=target_ver_or_null, rdx=is_check, rcx=is_force)
# -> rax = 0 on success, 1 on failure
# ============================================================================
tls_update_tool:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq  %rdi, %r12          # tool
    movq  %rsi, %r13          # target_ver (or 0)
    movq  %rdx, %r14          # is_check
    movq  %rcx, %r15          # is_force

    movq  %r12, %rdi
    call  tls_is_safe_name
    testl %eax, %eax
    jz    .Lut_bad_name

    movq  %r12, %rdi
    movq  %r13, %rsi
    call  asmr_fetch_version_meta
    testl %eax, %eax
    jz    .Lut_nf

    leaq  asmr_pkg_kind(%rip), %rdi
    leaq  tls_val_bin(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jz    .Lut_not_bin

    # Check if already installed at this version
    leaq  tls_dst_path(%rip), %rdi
    movq  %r12, %rsi
    call  tls_bin_path
    leaq  tls_dst_path(%rip), %rdi
    call  std_file_exists
    movl  %eax, %ebx          # ebx = 1 if binary exists on disk

    movq  %r12, %rdi
    leaq  tls_cur_ver(%rip), %rsi
    call  tls_read_installed_ver
    testl %eax, %eax
    jz    .Lut_needs_upd
    testl %ebx, %ebx
    jz    .Lut_needs_upd

    leaq  tls_cur_ver(%rip), %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jz    .Lut_needs_upd
    testq %r14, %r14
    jnz   .Lut_current
    testq %r15, %r15
    jnz   .Lut_do
.Lut_current:

    cmpq  $0, tls_batch_update(%rip)
    je    .Lut_print_current
    incq  tls_batch_current(%rip)
    xorl  %eax, %eax
    jmp   .Lut_ret
.Lut_print_current:
    leaq  tls_msg_buf(%rip), %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_upd_cur1(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_upd_cur2(%rip), %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorl  %eax, %eax
    jmp   .Lut_ret

.Lut_needs_upd:
    testq %r14, %r14
    jz    .Lut_do
    # --check mode
    leaq  tls_msg_buf(%rip), %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_upd_avail1(%rip), %rsi
    call  std_strcpy
    cmpb  $0, tls_cur_ver(%rip)
    je    .Lut_chk_nocur
    movq  %rax, %rdi
    leaq  tls_cur_ver(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_upd_arrow(%rip), %rsi
    call  std_strcpy
.Lut_chk_nocur:
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_rparen(%rip), %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorl  %eax, %eax
    jmp   .Lut_ret

.Lut_do:
    call  asmr_ensure_cas_extracted
    testq %rax, %rax
    js    .Lut_fail

    leaq  tls_src_path(%rip), %rdi
    leaq  asmr_pkg_extdir(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_slash(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy

    leaq  tls_src_path(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    .Lut_miss

    movq  %r12, %rdi
    leaq  tls_src_path(%rip), %rsi
    call  tls_install_binary
    testq %rax, %rax
    jnz   .Lut_fail

    leaq  tls_msg_buf(%rip), %rdi
    leaq  tls_upd_ok1(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_upd_ok2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_inst_ok3(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_dst_path(%rip), %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorl  %eax, %eax
    jmp   .Lut_ret

.Lut_bad_name:
    leaq  tls_err_bad_name(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lut_ret
.Lut_nf:
    leaq  tls_err_pkg_nf(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lut_ret
.Lut_not_bin:
    leaq  tls_err_not_bin(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lut_ret
.Lut_miss:
    leaq  tls_err_bin_miss(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lut_ret
.Lut_fail:
    leaq  tls_msg_buf(%rip), %rdi
    leaq  tls_err_upd_tool(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
.Lut_ret:
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# ============================================================================
# Helper: tls_add_discovered_tool(rdi=name)
# Adds name to tls_list_buf if safe, != "asmr", exists in ~/.local/bin, and not duplicate.
# ============================================================================
tls_add_discovered_tool:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq  %rdi, %r12

    movq  %r12, %rdi
    call  tls_is_safe_name
    testl %eax, %eax
    jz    .Ladt_ret

    movq  %r12, %rdi
    leaq  tls_pkg_asmr(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ladt_ret

    # Check binary actually exists in ~/.local/bin/<name>
    leaq  tls_dst_path(%rip), %rdi
    movq  %r12, %rsi
    call  tls_bin_path
    leaq  tls_dst_path(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    .Ladt_ret

    # Deduplicate against tls_list_buf[0..tls_list_cnt)
    movq  tls_list_cnt(%rip), %r13
    cmpq  $64, %r13
    jae   .Ladt_ret
    xorl  %ebx, %ebx
.Ladt_dup:
    cmpq  %r13, %rbx
    jae   .Ladt_ins
    movq  %rbx, %rax
    shlq  $6, %rax
    leaq  tls_list_buf(%rip), %rdi
    addq  %rax, %rdi
    movq  %r12, %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ladt_ret
    incq  %rbx
    jmp   .Ladt_dup

.Ladt_ins:
    movq  %r13, %rax
    shlq  $6, %rax
    leaq  tls_list_buf(%rip), %rdi
    addq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    incq  %r13
    movq  %r13, tls_list_cnt(%rip)
.Ladt_ret:
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# ============================================================================
# Helper: tls_discover_installed_tools() -> rax = count in tls_list_buf
# Combines ~/.local/share/asmr/installed/* and registry search.json kind="bin"
# ============================================================================
tls_discover_installed_tools:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq  $0, tls_list_cnt(%rip)

    # Pass 1: iterate ~/.local/share/asmr/installed
    leaq  tls_meta_buf(%rip), %rdi
    movq  asmr_g_home(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_meta_sub(%rip), %rsi
    call  std_strcpy

    movq  $STD_SYS_OPEN, %rax
    leaq  tls_meta_buf(%rip), %rdi
    movq  $STD_O_RDONLY, %rsi
    xorl  %edx, %edx
    syscall
    testq %rax, %rax
    js    .Ldit_search
    movq  %rax, %r12          # dirfd

.Ldit_gd:
    movq  $STD_SYS_GETDENTS64, %rax
    movq  %r12, %rdi
    leaq  tls_dent_buf(%rip), %rsi
    movq  $8192, %rdx
    syscall
    testq %rax, %rax
    jle   .Ldit_gd_close
    movq  %rax, %r13
    xorl  %r14d, %r14d
.Ldit_gd_ent:
    cmpq  %r13, %r14
    jge   .Ldit_gd
    leaq  tls_dent_buf(%rip), %rbx
    addq  %r14, %rbx
    movzwl 16(%rbx), %r15d    # d_reclen
    leaq  19(%rbx), %rdi      # d_name
    call  tls_add_discovered_tool
    addq  %r15, %r14
    jmp   .Ldit_gd_ent
.Ldit_gd_close:
    movq  $STD_SYS_CLOSE, %rax
    movq  %r12, %rdi
    syscall

    # Pass 2: fetch <index>/search.json to also discover pre-existing bin tools in ~/.local/bin
.Ldit_search:
    leaq  tls_tmp_path(%rip), %rdi
    movq  asmr_g_index(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_search_path(%rip), %rsi
    call  std_strcpy

    leaq  tls_tmp_path(%rip), %rdi
    call  asmr_http_get
    testq %rax, %rax
    jle   .Ldit_done

    leaq  asmr_http_buf(%rip), %r13
    leaq  (%r13,%rax,1), %r14
.Ldit_sloop:
    cmpq  %r14, %r13
    jae   .Ldit_done
    cmpb  $'{', (%r13)
    jne   .Ldit_snext
    movq  %r13, %r15
.Ldit_find_r:
    cmpq  %r14, %r15
    jae   .Ldit_done
    cmpb  $'}', (%r15)
    je    .Ldit_got_obj
    incq  %r15
    jmp   .Ldit_find_r
.Ldit_got_obj:
    movq  %r15, %rbx
    subq  %r13, %rbx
    incq  %rbx                # obj len

    movb  $0, tls_j_kind_buf(%rip)
    movq  %r13, %rdi
    movq  %rbx, %rsi
    leaq  tls_j_kind(%rip), %rdx
    leaq  tls_j_kind_buf(%rip), %rcx
    movq  $32, %r8
    call  json_get_str
    testl %eax, %eax
    jz    .Ldit_adv

    leaq  tls_j_kind_buf(%rip), %rdi
    leaq  tls_val_bin(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jz    .Ldit_adv

    movb  $0, tls_j_name_buf(%rip)
    movq  %r13, %rdi
    movq  %rbx, %rsi
    leaq  tls_j_name(%rip), %rdx
    leaq  tls_j_name_buf(%rip), %rcx
    movq  $64, %r8
    call  json_get_str
    testl %eax, %eax
    jz    .Ldit_adv

    leaq  tls_j_name_buf(%rip), %rdi
    call  tls_add_discovered_tool
.Ldit_adv:
    leaq  1(%r15), %r13
    jmp   .Ldit_sloop
.Ldit_snext:
    incq  %r13
    jmp   .Ldit_sloop

.Ldit_done:
    movq  tls_list_cnt(%rip), %rax
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# ============================================================================
# asmr update [tool[@ver] | --all] [--version <ver>] [--check] [--force]
# ============================================================================
.globl asmr_cmd_update
asmr_cmd_update:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $48, %rsp
    # 0(%rsp)=is_all, 8(%rsp)=is_check, 16(%rsp)=is_force,
    # 24(%rsp)=target_arg, 32(%rsp)=explicit_ver, 40(%rsp)=had_err
    movq  $0, 0(%rsp)
    movq  $0, 8(%rsp)
    movq  $0, 16(%rsp)
    movq  $0, 24(%rsp)
    movq  $0, 32(%rsp)
    movq  $0, 40(%rsp)

    movq  $2, %rbx
    movq  asmr_g_argc(%rip), %r14
.Lcu_arg:
    cmpq  %r14, %rbx
    jge   .Lcu_parsed
    movq  asmr_g_argv(%rip), %rax
    movq  (%rax,%rbx,8), %r12

    movq  %r12, %rdi
    leaq  tls_flag_all(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Lcu_set_all

    movq  %r12, %rdi
    leaq  tls_flag_a(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Lcu_set_all

    movq  %r12, %rdi
    leaq  tls_flag_check(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Lcu_set_check

    movq  %r12, %rdi
    leaq  tls_flag_force(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Lcu_set_force

    movq  %r12, %rdi
    leaq  tls_flag_ver(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Lcu_take_ver

    movq  %r12, %rdi
    leaq  tls_flag_v(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Lcu_take_ver

    # Positional argument
    cmpb  $'-', (%r12)
    je    .Lcu_next
    cmpq  $0, 24(%rsp)
    jne   .Lcu_pos2
    movq  %r12, 24(%rsp)
    jmp   .Lcu_next
.Lcu_pos2:
    cmpq  $0, 32(%rsp)
    jne   .Lcu_next
    movq  %r12, 32(%rsp)
    jmp   .Lcu_next

.Lcu_set_all:
    movq  $1, 0(%rsp)
    jmp   .Lcu_next
.Lcu_set_check:
    movq  $1, 8(%rsp)
    jmp   .Lcu_next
.Lcu_set_force:
    movq  $1, 16(%rsp)
    jmp   .Lcu_next
.Lcu_take_ver:
    incq  %rbx
    cmpq  %r14, %rbx
    jge   .Lcu_fail
    movq  asmr_g_argv(%rip), %rax
    movq  (%rax,%rbx,8), %r12
    movq  %r12, 32(%rsp)
.Lcu_next:
    incq  %rbx
    jmp   .Lcu_arg

.Lcu_parsed:
    # Mode 1: --all (update all installed tools AND self)
    cmpq  $0, 0(%rsp)
    je    .Lcu_single

    movq  $1, tls_batch_update(%rip)
    movq  $0, tls_batch_current(%rip)
    call  tls_discover_installed_tools
    movq  %rax, %r15          # count
    xorl  %ebx, %ebx
.Lcu_all_loop:
    cmpq  %r15, %rbx
    jae   .Lcu_all_self
    movq  %rbx, %rax
    shlq  $6, %rax
    leaq  tls_list_buf(%rip), %rdi
    addq  %rax, %rdi
    xorl  %esi, %esi          # latest version
    movq  8(%rsp), %rdx       # is_check
    movq  16(%rsp), %rcx      # is_force
    call  tls_update_tool
    testq %rax, %rax
    jz    1f
    movq  $1, 40(%rsp)
1:
    incq  %rbx
    jmp   .Lcu_all_loop

.Lcu_all_self:
    xorl  %edi, %edi
    movq  8(%rsp), %rsi
    movq  16(%rsp), %rdx
    call  tls_update_self
    testq %rax, %rax
    jz    2f
    movq  $1, 40(%rsp)
2:
    movq  $0, tls_batch_update(%rip)
    movq  tls_batch_current(%rip), %rdi
    testq %rdi, %rdi
    jz    .Lcu_all_done
    leaq  tls_msg_buf(%rip), %rsi
    call  std_u64_to_dec
    leaq  tls_msg_buf(%rip), %rdi
    addq  %rax, %rdi
    leaq  tls_upd_batch_ok(%rip), %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  clasm_print_ok
.Lcu_all_done:
    movq  40(%rsp), %rax
    jmp   .Lcu_ret

    # Mode 2: single target (default = self)
.Lcu_single:
    movb  $0, tls_pkg_buf(%rip)
    movb  $0, tls_ver_buf(%rip)
    movq  24(%rsp), %rdi
    testq %rdi, %rdi
    jz    .Lcu_apply_ver
    leaq  tls_pkg_buf(%rip), %rsi
    leaq  tls_ver_buf(%rip), %rdx
    call  asmr_split_pkg_ver

.Lcu_apply_ver:
    movq  32(%rsp), %rsi
    testq %rsi, %rsi
    jz    .Lcu_dispatch
    leaq  tls_ver_buf(%rip), %rdi
    call  tls_copy_ver

.Lcu_dispatch:
    # Empty pkg, "self", or "asmr" -> self-update
    cmpb  $0, tls_pkg_buf(%rip)
    je    .Lcu_do_self
    leaq  tls_pkg_buf(%rip), %rdi
    leaq  tls_pkg_self(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Lcu_do_self
    leaq  tls_pkg_buf(%rip), %rdi
    leaq  tls_pkg_asmr(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Lcu_do_self

    # Specific tool update
    leaq  tls_pkg_buf(%rip), %rdi
    leaq  tls_ver_buf(%rip), %rsi
    movq  8(%rsp), %rdx
    movq  16(%rsp), %rcx
    call  tls_update_tool
    jmp   .Lcu_ret

.Lcu_do_self:
    leaq  tls_ver_buf(%rip), %rdi
    movq  8(%rsp), %rsi
    movq  16(%rsp), %rdx
    call  tls_update_self
    jmp   .Lcu_ret

.Lcu_fail:
    movq  $1, %rax
.Lcu_ret:
    addq  $48, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# ============================================================================
# asmr uninstall <tool> [tool...]
# ============================================================================
.globl asmr_cmd_uninstall
asmr_cmd_uninstall:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq  asmr_g_argc(%rip), %r14
    cmpq  $3, %r14
    jl    .Lun_usage

    xorl  %r15d, %r15d        # had_err
    movq  $2, %rbx
.Lun_loop:
    cmpq  %r14, %rbx
    jge   .Lun_done
    movq  asmr_g_argv(%rip), %rax
    movq  (%rax,%rbx,8), %r12

    movq  %r12, %rdi
    call  tls_is_safe_name
    testl %eax, %eax
    jz    .Lun_bad

    # Check ~/.local/bin/<tool> and ~/.local/share/asmr/installed/<tool>
    leaq  tls_dst_path(%rip), %rdi
    movq  %r12, %rsi
    call  tls_bin_path
    leaq  tls_dst_path(%rip), %rdi
    call  std_file_exists
    movl  %eax, %r13d         # r13 = bin exists

    leaq  tls_meta_buf(%rip), %rdi
    movq  %r12, %rsi
    call  tls_meta_path
    leaq  tls_meta_buf(%rip), %rdi
    call  std_file_exists
    orl   %eax, %r13d
    testl %r13d, %r13d
    jz    .Lun_not_inst

    # Unlink binary if present
    leaq  tls_dst_path(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    .Lun_rm_meta
    movq  $STD_SYS_UNLINK, %rax
    leaq  tls_dst_path(%rip), %rdi
    syscall
    testq %rax, %rax
    js    .Lun_unlink_err

.Lun_rm_meta:
    # Remove installed metadata record (best-effort)
    movq  $STD_SYS_UNLINK, %rax
    leaq  tls_meta_buf(%rip), %rdi
    syscall

    leaq  tls_msg_buf(%rip), %rdi
    leaq  tls_uninst_ok1(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_uninst_ok2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_dst_path(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_rparen(%rip), %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  clasm_print_ok
    jmp   .Lun_next

.Lun_bad:
    leaq  tls_err_bad_name(%rip), %rdi
    call  clasm_print_err
    movq  $1, %r15
    jmp   .Lun_next
.Lun_not_inst:
    leaq  tls_msg_buf(%rip), %rdi
    leaq  tls_err_not_inst1(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  clasm_print_err
    movq  $1, %r15
    jmp   .Lun_next
.Lun_unlink_err:
    leaq  tls_msg_buf(%rip), %rdi
    leaq  tls_err_unlink(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  tls_dst_path(%rip), %rsi
    call  std_strcpy
    leaq  tls_msg_buf(%rip), %rdi
    call  clasm_print_err
    movq  $1, %r15
.Lun_next:
    incq  %rbx
    jmp   .Lun_loop

.Lun_usage:
    leaq  tls_uninst_usage(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lun_ret
.Lun_done:
    movq  %r15, %rax
.Lun_ret:
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret
