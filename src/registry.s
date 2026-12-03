# src/registry.s — Sparse index, HTTP fetch, native SHA-256 CAS & hardlink projection
# Uses: std, sha256, json

.include "std/syscall.inc"
.include "std/mem.inc"
.include "std/io.inc"
.include "std/proc.inc"
.include "sha256/sha256.inc"
.include "json/json.inc"
.include "include/asmr_ops.inc"

.section .rodata
path_curl:       .asciz "/usr/bin/curl"
arg_curl_fssl:   .asciz "-fsSL"
arg_curl_o:      .asciz "-o"
arg_curl_no_rc:  .asciz "-q"
arg_curl_max:    .asciz "--max-redirs"
arg_zero:        .asciz "0"
arg_curl_glob:   .asciz "--globoff"
arg_curl_proto:  .asciz "--proto"
arg_curl_schemes:.asciz "=http,https,file"
arg_curl_redir:  .asciz "--proto-redir"
arg_curl_tls:    .asciz "=https"
str_release_url: .asciz "https://github.com/asmrsh/"
str_release_tag: .asciz "/releases/download/v"
str_dash:        .asciz "-"
str_tar_suffix:  .asciz ".tar.gz"
str_old_suffix:  .asciz "-x86_64-linux.tar.gz"
str_source_err:  .asciz "package source does not match the configured registry policy"
path_tar:        .asciz "/usr/bin/tar"
path_mktemp:     .asciz "/usr/bin/mktemp"
path_rm:         .asciz "/usr/bin/rm"
arg_temp_dir:    .asciz "-d"
arg_rm_tree:     .asciz "-rf"
arg_end_options: .asciz "--"
.equ REG_SYS_FLOCK, 73
.equ REG_LOCK_EX, 2
arg_tar_xzf:     .asciz "-xzf"
arg_tar_C:       .asciz "-C"

str_slash:       .asciz "/"
str_1s:          .asciz "1/"
str_2s:          .asciz "2/"
str_3s:          .asciz "3/"
str_cache_cas:   .asciz "/.cache/asmr/cas/"
str_tarball_fn:  .asciz "/download-v2.tar.gz"
str_extracted:   .asciz "/verified-v2"
str_cas_lock:   .asciz "/install.lock"
str_staging:    .asciz "/staging.XXXXXXXXXX"
str_cas_err:    .asciz "failed to prepare or commit package cache"
str_inc_pfx:     .asciz "/include/"
str_dot_asmr:    .asciz ".asmr/include/"
str_j_vers:      .asciz "vers"
str_j_kind:      .asciz "kind"
str_j_dl:        .asciz "dl"
str_j_cksum:     .asciz "cksum"
str_j_asm:       .asciz "assembler"
str_j_yanked:    .asciz "\"yanked\":true"
str_j_yanked_sp: .asciz "\"yanked\": true"
str_sha_err:     .asciz "SHA-256 mismatch for downloaded package!"
str_fetch_err:   .asciz "failed to fetch from sparse index"
str_dl_err:      .asciz "failed to download package tarball"
str_tar_err:     .asciz "failed to extract package tarball"

.section .bss
.globl asmr_http_buf
asmr_http_buf:   .space 262144    # 256 KB HTTP response buffer
reg_url_buf:     .space 1024
reg_release_buf: .space 512
reg_shard_buf:   .space 256
reg_cas_dir:     .space 1024
reg_tar_path:    .space 1024
reg_cas_lock:    .space 1024
reg_temp_arg:    .space 1024
reg_temp_path:   .space 1024
reg_ext_dir:     .space 1024
reg_src_dir:     .space 1024
reg_dst_dir:     .space 1024
reg_src_file:    .space 1024
reg_dst_file:    .space 1024
reg_hex_buf:     .space 80
reg_dent_buf:    .space 8192
reg_line_len:    .space 8
reg_tmp_vers:    .space 64

.globl asmr_pkg_vers
asmr_pkg_vers:   .space 64
.globl asmr_pkg_kind
asmr_pkg_kind:   .space 16
.globl asmr_pkg_dl
asmr_pkg_dl:     .space 512
.globl asmr_pkg_cksum
asmr_pkg_cksum:  .space 80
.globl asmr_pkg_asm
asmr_pkg_asm:    .space 32
.globl asmr_pkg_extdir
asmr_pkg_extdir: .space 1024

.text

# Compute crates.io-style shard path: rdi = pkg_name, rsi = out_buf -> rax = out_buf
.globl asmr_shard_path
asmr_shard_path:
    pushq %r12
    pushq %r13
    movq  %rdi, %r12
    movq  %rsi, %r13
    call  std_strlen
    cmpq  $1, %rax
    je    .Lsh1
    cmpq  $2, %rax
    je    .Lsh2
    cmpq  $3, %rax
    je    .Lsh3
    # >= 4: <c0><c1>/<c2><c3>/<name>
    movb  0(%r12), %al
    movb  %al, 0(%r13)
    movb  1(%r12), %al
    movb  %al, 1(%r13)
    movb  $'/', 2(%r13)
    movb  2(%r12), %al
    movb  %al, 3(%r13)
    movb  3(%r12), %al
    movb  %al, 4(%r13)
    movb  $'/', 5(%r13)
    leaq  6(%r13), %rdi
    movq  %r12, %rsi
    call  std_strcpy
    jmp   .Lsh_done
.Lsh1:
    movq  %r13, %rdi
    leaq  str_1s(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    jmp   .Lsh_done
.Lsh2:
    movq  %r13, %rdi
    leaq  str_2s(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    jmp   .Lsh_done
.Lsh3:
    movq  %r13, %rdi
    leaq  str_3s(%rip), %rsi
    call  std_strcpy
    movb  0(%r12), %cl
    movb  %cl, 0(%rax)
    movb  $'/', 1(%rax)
    leaq  2(%rax), %rdi
    movq  %r12, %rsi
    call  std_strcpy
.Lsh_done:
    movq  %r13, %rax
    popq  %r13
    popq  %r12
    ret

# HTTP GET url (rdi) into asmr_http_buf -> rax = bytes read (or <=0)
.globl asmr_http_get
asmr_http_get:
    subq  $88, %rsp
    xorl  %ecx, %ecx
    argv_append %rsp, %rcx, path_curl, arg_curl_no_rc, arg_curl_fssl, arg_curl_glob, arg_curl_proto, arg_curl_schemes, arg_curl_max, arg_zero, arg_end_options
    movq  %rdi, (%rsp,%rcx,8)
    movq  $0, 8(%rsp,%rcx,8)

    leaq  path_curl(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    leaq  asmr_http_buf(%rip), %rcx
    movq  $262144, %r8
    call  std_spawn_capture
    addq  $88, %rsp
    ret

# HTTP download url (rdi) to file path (rsi) -> rax = curl exit code
.globl asmr_http_download
asmr_http_download:
    subq  $104, %rsp
    xorl  %ecx, %ecx
    argv_append %rsp, %rcx, path_curl, arg_curl_no_rc, arg_curl_fssl, arg_curl_glob, arg_curl_proto, arg_curl_schemes, arg_curl_redir, arg_curl_tls, arg_curl_o
    movq  %rsi, (%rsp,%rcx,8)
    incq  %rcx
    argv_append %rsp, %rcx, arg_end_options
    movq  %rdi, (%rsp,%rcx,8)
    movq  $0, 8(%rsp,%rcx,8)
    spawn_stack_argv path_curl
    addq  $104, %rsp
    ret

# Public releases must match the requested package and version before using the
# archive or its cache entry. An explicit custom index has its own trust policy.
# rdi = package, rsi = version, rdx = archive URL -> eax = 1 if allowed.
.globl asmr_release_source_allowed
asmr_release_source_allowed:
    pushq %r12
    pushq %r13
    pushq %r14
    movq  %rdi, %r12
    movq  %rsi, %r13
    movq  %rdx, %r14
    movq  asmr_g_index(%rip), %rdi
    test_str asmr_default_index
    jz    .Lsource_custom
    movq  %r12, %rdi
    xorl  %esi, %esi
    call  reg_release_component
    testl %eax, %eax
    jz    .Lsource_denied
    movq  %r13, %rdi
    movl  $1, %esi
    call  reg_release_component
    testl %eax, %eax
    jz    .Lsource_denied

    copy_str reg_release_buf, str_release_url
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    append_str str_release_tag
    movq  %rax, %rdi
    movq  %r13, %rsi
    call  std_strcpy
    append_str str_slash
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    append_str str_dash
    movq  %rax, %rdi
    movq  %r13, %rsi
    call  std_strcpy
    movq  %rax, %r12
    append_str str_tar_suffix
    movq  %r14, %rdi
    test_str reg_release_buf
    jnz   .Lsource_allowed
    movq  %r12, %rax
    append_str str_old_suffix
    movq  %r14, %rdi
    test_str reg_release_buf
    jnz   .Lsource_allowed
    jmp   .Lsource_denied
.Lsource_custom:
    movq  asmr_g_index(%rip), %rax
    cmpl  $0x656c6966, (%rax)  # file
    jne   1f
    cmpb  $':', 4(%rax)
    je    .Lsource_allowed
1:
    cmpl  $0x70747468, (%r14)  # http
    jne   .Lsource_denied
    cmpb  $':', 4(%r14)
    je    .Lsource_allowed
    cmpw  $0x3a73, 4(%r14)    # s:
    je    .Lsource_allowed
.Lsource_denied:
    print_error str_source_err
    xorl  %eax, %eax
    jmp   .Lsource_return
.Lsource_allowed:
    movl  $1, %eax
.Lsource_return:
    popq  %r14
    popq  %r13
    popq  %r12
    ret

# Accept bounded URL components. Only version fields may contain dots or plus.
reg_release_component:
    xorl  %ecx, %ecx
.Lcomponent_next:
    movzbl (%rdi,%rcx,1), %eax
    testb %al, %al
    jz    .Lcomponent_end
    cmpq  $63, %rcx
    jae   .Lcomponent_fail
    cmpb  $'-', %al
    je    .Lcomponent_advance
    cmpb  $'_', %al
    je    .Lcomponent_advance
    testl %esi, %esi
    jz    .Lcomponent_alnum
    cmpb  $'.', %al
    je    .Lcomponent_advance
    cmpb  $'+', %al
    je    .Lcomponent_advance
.Lcomponent_alnum:
    subl  $'0', %eax
    cmpl  $9, %eax
    jbe   .Lcomponent_advance
    addl  $'0', %eax
    orl   $32, %eax
    subl  $'a', %eax
    cmpl  $25, %eax
    ja    .Lcomponent_fail
.Lcomponent_advance:
    incq  %rcx
    jmp   .Lcomponent_next
.Lcomponent_end:
    xorl  %eax, %eax
    testq %rcx, %rcx
    setnz %al
    ret
.Lcomponent_fail:
    xorl  %eax, %eax
    ret

# Verify file SHA-256 using pure-asm sha256!
# rdi = file_path, rsi = expected_hex_64 -> rax = 1 if match else 0
.globl asmr_verify_file_sha256
asmr_verify_file_sha256:
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $152, %rsp
    movq  %rsi, %r13
    movq  $(STD_O_RDONLY | LINUX_O_CLOEXEC | LINUX_O_NOFOLLOW), %rsi
    xorq  %rdx, %rdx
    movq  $STD_SYS_OPEN, %rax
    syscall
    testq %rax, %rax
    js    .Lvsha_fail
    movq  %rax, %r12
    movq  %r12, %rdi
    movq  %rsp, %rsi
    movq  $STD_SYS_FSTAT, %rax
    syscall
    testq %rax, %rax
    js    .Lvsha_close_fail
    movl  24(%rsp), %eax         # Linux x86-64 stat.st_mode
    andl  $0170000, %eax
    cmpl  $0100000, %eax
    jne   .Lvsha_close_fail
    movq  48(%rsp), %r15         # stat.st_size
    testq %r15, %r15
    js    .Lvsha_close_fail
    movq  $0, %r14
    jz    .Lvsha_close
    xorq  %rdi, %rdi
    movq  %r15, %rsi
    movq  $STD_PROT_READ, %rdx
    movq  $STD_MAP_PRIVATE, %r10
    movq  %r12, %r8
    xorq  %r9, %r9
    movq  $STD_SYS_MMAP, %rax
    syscall
    cmpq  $-4095, %rax
    jae   .Lvsha_close_fail
    movq  %rax, %r14

.Lvsha_close:
    movq  %r12, %rdi
    movq  $STD_SYS_CLOSE, %rax
    syscall
    movq  %r14, %rdi
    movq  %r15, %rsi
    leaq  reg_hex_buf(%rip), %rdx
    call  sha256_hex
    testq %r15, %r15
    jz    .Lvsha_compare
    movq  %r14, %rdi
    movq  %r15, %rsi
    movq  $STD_SYS_MUNMAP, %rax
    syscall
.Lvsha_compare:
    leaq  reg_hex_buf(%rip), %rdi
    movq  %r13, %rsi
    call  std_streq
    jmp   .Lvsha_done

.Lvsha_close_fail:
    movq  %r12, %rdi
    movq  $STD_SYS_CLOSE, %rax
    syscall
.Lvsha_fail:
    xorl  %eax, %eax
.Lvsha_done:
    addq  $152, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    ret

# Helper: reg_buf_contains(rdi=buf, rsi=len, rdx=needle_cstr) -> eax=1 if found else 0
reg_buf_contains:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    movq  %rdi, %r12
    movq  %rsi, %r13
    movq  %rdx, %r14
    movq  %rdx, %rdi
    call  std_strlen
    movq  %rax, %rbx          # needle len
    testq %rbx, %rbx
    jz    .Lrbc_yes
    cmpq  %rbx, %r13
    jb    .Lrbc_no
    subq  %rbx, %r13          # max start offset
    xorq  %rcx, %rcx
.Lrbc_outer:
    cmpq  %r13, %rcx
    ja    .Lrbc_no
    xorq  %rdx, %rdx
.Lrbc_inner:
    cmpq  %rbx, %rdx
    jae   .Lrbc_yes
    leaq  (%r12,%rcx,1), %r8
    movzbl (%r8,%rdx,1), %eax
    cmpb  (%r14,%rdx,1), %al
    jne   .Lrbc_next
    incq  %rdx
    jmp   .Lrbc_inner
.Lrbc_next:
    incq  %rcx
    jmp   .Lrbc_outer
.Lrbc_yes:
    movl  $1, %eax
    jmp   .Lrbc_ret
.Lrbc_no:
    xorl  %eax, %eax
.Lrbc_ret:
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# Fetch shard metadata for pkg_name (rdi), optionally matching exact target_ver (rsi, NULL/"" = latest non-yanked)
# Populates asmr_pkg_{vers,dl,cksum,asm,kind} -> rax = 1 on success, 0 on failure
.globl asmr_fetch_version_meta
asmr_fetch_version_meta:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $32, %rsp
    # 0(%rsp) = target_ver (or 0), 8(%rsp) = best_ptr, 16(%rsp) = best_len
    movq  %rdi, %r12
    movq  %rdi, 24(%rsp)
    movq  $0, 0(%rsp)
    testq %rsi, %rsi
    jz    .Lfvm_no_ver
    cmpb  $0, (%rsi)
    je    .Lfvm_no_ver
    movq  %rsi, 0(%rsp)
.Lfvm_no_ver:
    movq  $0, 8(%rsp)
    movq  $0, 16(%rsp)

    movq  %r12, %rdi
    leaq  reg_shard_buf(%rip), %rsi
    call  asmr_shard_path

    # url = <index>/<shard>
    leaq  reg_url_buf(%rip), %rdi
    movq  asmr_g_index(%rip), %rsi
    call  std_strcpy
    append_str str_slash, reg_shard_buf

    leaq  reg_url_buf(%rip), %rdi
    call  asmr_http_get
    testq %rax, %rax
    jle   .Lmeta_fail

    # Scan NDJSON lines in asmr_http_buf[0..rax)
    leaq  asmr_http_buf(%rip), %r13
    leaq  (%r13,%rax,1), %r14

.Lfvm_line:
    cmpq  %r14, %r13
    jae   .Lfvm_done_scan
    # Skip leading whitespace / empty lines
    movzbl (%r13), %eax
    cmpb  $'\n', %al
    je    .Lfvm_skip_ch
    cmpb  $'\r', %al
    je    .Lfvm_skip_ch
    cmpb  $' ', %al
    je    .Lfvm_skip_ch
    cmpb  $'\t', %al
    je    .Lfvm_skip_ch

    # Find end of line
    movq  %r13, %rbx          # line start
    movq  %r13, %r15
.Lfvm_eol:
    cmpq  %r14, %r15
    jae   .Lfvm_got_line
    cmpb  $'\n', (%r15)
    je    .Lfvm_got_line
    incq  %r15
    jmp   .Lfvm_eol

.Lfvm_got_line:
    movq  %r15, %r13
    cmpq  %r14, %r13
    jae   1f
    incq  %r13                # advance past '\n'
1:
    subq  %rbx, %r15          # r15 = line_len
    cmpq  $2, %r15
    jb    .Lfvm_line
    cmpb  $'{', (%rbx)
    jne   .Lfvm_line

    # Branch on whether target_ver is specified
    movq  0(%rsp), %rax
    testq %rax, %rax
    jnz   .Lfvm_match_exact

    # Latest mode: skip yanked lines
    movq  %rbx, %rdi
    movq  %r15, %rsi
    leaq  str_j_yanked(%rip), %rdx
    call  reg_buf_contains
    testl %eax, %eax
    jnz   .Lfvm_line
    movq  %rbx, %rdi
    movq  %r15, %rsi
    leaq  str_j_yanked_sp(%rip), %rdx
    call  reg_buf_contains
    testl %eax, %eax
    jnz   .Lfvm_line
    movq  %rbx, 8(%rsp)
    movq  %r15, 16(%rsp)
    jmp   .Lfvm_line

.Lfvm_match_exact:
    movq  %rbx, %rdi
    movq  %r15, %rsi
    leaq  str_j_vers(%rip), %rdx
    leaq  reg_tmp_vers(%rip), %rcx
    movq  $64, %r8
    call  json_get_str
    testl %eax, %eax
    jz    .Lfvm_line
    leaq  reg_tmp_vers(%rip), %rdi
    movq  0(%rsp), %rsi
    call  std_streq
    testl %eax, %eax
    jz    .Lfvm_line
    movq  %rbx, 8(%rsp)
    movq  %r15, 16(%rsp)
    jmp   .Lfvm_done_scan

.Lfvm_skip_ch:
    incq  %r13
    jmp   .Lfvm_line

.Lfvm_done_scan:
    movq  8(%rsp), %r12
    testq %r12, %r12
    jz    .Lmeta_fail
    movq  16(%rsp), %rax
    movq  %rax, reg_line_len(%rip)

    movq  %r12, %rdi
    movq  reg_line_len(%rip), %rsi
    leaq  str_j_vers(%rip), %rdx
    leaq  asmr_pkg_vers(%rip), %rcx
    movq  $64, %r8
    call  json_get_str
    testl %eax, %eax
    jz    .Lmeta_fail

    movq  %r12, %rdi
    movq  reg_line_len(%rip), %rsi
    leaq  str_j_dl(%rip), %rdx
    leaq  asmr_pkg_dl(%rip), %rcx
    movq  $512, %r8
    call  json_get_str
    testl %eax, %eax
    jz    .Lmeta_fail

    movq  24(%rsp), %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    leaq  asmr_pkg_dl(%rip), %rdx
    call  asmr_release_source_allowed
    testl %eax, %eax
    jz    .Lmeta_fail

    movq  %r12, %rdi
    movq  reg_line_len(%rip), %rsi
    leaq  str_j_cksum(%rip), %rdx
    leaq  asmr_pkg_cksum(%rip), %rcx
    movq  $80, %r8
    call  json_get_str
    testl %eax, %eax
    jz    .Lmeta_fail

    movq  %r12, %rdi
    movq  reg_line_len(%rip), %rsi
    leaq  str_j_asm(%rip), %rdx
    leaq  asmr_pkg_asm(%rip), %rcx
    movq  $32, %r8
    call  json_get_str

    movb  $0, asmr_pkg_kind(%rip)
    movq  %r12, %rdi
    movq  reg_line_len(%rip), %rsi
    leaq  str_j_kind(%rip), %rdx
    leaq  asmr_pkg_kind(%rip), %rcx
    movq  $16, %r8
    call  json_get_str

    movl  $1, %eax
    jmp   .Lmeta_ret
.Lmeta_fail:
    xorl  %eax, %eax
.Lmeta_ret:
    addq  $32, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# Fetch latest non-yanked shard metadata for pkg_name (rdi) into asmr_pkg_{vers,dl,cksum,asm,kind}
# -> rax = 1 on success, 0 on failure
.globl asmr_fetch_latest_meta
asmr_fetch_latest_meta:
    xorl  %esi, %esi
    jmp   asmr_fetch_version_meta

# Ensure current asmr_pkg_{dl,cksum} is downloaded, SHA-256 verified, and extracted in CAS
# -> rax = 0 on success (path stored in asmr_pkg_extdir), -1 on failure
.globl asmr_ensure_cas_extracted
asmr_ensure_cas_extracted:
    pushq %r12
    subq  $48, %rsp
    movq  $-1, %r12

    # Validate the digest before using it as a path component.
    leaq  asmr_pkg_cksum(%rip), %rsi
    xorl  %ecx, %ecx
.Lcas_hex_digit:
    movzbl (%rsi,%rcx,1), %eax
    subl  $'0', %eax
    cmpl  $9, %eax
    jbe   .Lcas_hex_next
    subl  $('a' - '0'), %eax
    cmpl  $5, %eax
    ja    .Lcas_err_sha
.Lcas_hex_next:
    incq  %rcx
    cmpq  $64, %rcx
    jb    .Lcas_hex_digit
    cmpb  $0, (%rsi,%rcx,1)
    jne   .Lcas_err_sha

    leaq  reg_cas_dir(%rip), %rdi
    movq  asmr_g_home(%rip), %rsi
    call  std_strcpy
    append_str str_cache_cas, asmr_pkg_cksum
    copy_str asmr_pkg_extdir, reg_cas_dir
    append_str str_extracted

    leaq  asmr_pkg_extdir(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jnz   .Lcas_ok

    leaq  reg_cas_dir(%rip), %rdi
    call  std_mkdir_p
    copy_str reg_cas_lock, reg_cas_dir
    append_str str_cas_lock
    leaq  reg_cas_lock(%rip), %rdi
    movq  $(STD_O_WRONLY | STD_O_CREAT | LINUX_O_CLOEXEC | LINUX_O_NOFOLLOW), %rsi
    movq  $0600, %rdx
    movq  $STD_SYS_OPEN, %rax
    syscall
    testq %rax, %rax
    js    .Lcas_err_cache
    movq  %rax, %r12
.Lcas_flock:
    movq  %r12, %rdi
    movq  $REG_LOCK_EX, %rsi
    movq  $REG_SYS_FLOCK, %rax
    syscall
    cmpq  $-4, %rax
    je    .Lcas_flock
    testq %rax, %rax
    js    .Lcas_err_cache

    leaq  asmr_pkg_extdir(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jnz   .Lcas_ok

    copy_str reg_tar_path, reg_cas_dir
    append_str str_tarball_fn
    leaq  asmr_pkg_dl(%rip), %rdi
    leaq  reg_tar_path(%rip), %rsi
    call  asmr_http_download
    testq %rax, %rax
    jnz   .Lcas_err_dl

    leaq  reg_tar_path(%rip), %rdi
    leaq  asmr_pkg_cksum(%rip), %rsi
    call  asmr_verify_file_sha256
    testl %eax, %eax
    jz    .Lcas_err_sha

    copy_str reg_temp_arg, reg_cas_dir
    append_str str_staging
    xorl  %ecx, %ecx
    argv_append %rsp, %rcx, path_mktemp, arg_temp_dir, reg_temp_arg
    movq  $0, (%rsp,%rcx,8)
    leaq  path_mktemp(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    leaq  reg_temp_path(%rip), %rcx
    movq  $1024, %r8
    call  std_spawn_capture
    testq %rax, %rax
    jle   .Lcas_err_cache
    leaq  reg_temp_path(%rip), %rdx
    cmpb  $'\n', -1(%rdx,%rax,1)
    jne   .Lcas_err_cache
    movb  $0, -1(%rdx,%rax,1)
    xorl  %ecx, %ecx
    argv_append %rsp, %rcx, path_tar, arg_tar_xzf, reg_tar_path, arg_tar_C, reg_temp_path
    movq  $0, (%rsp,%rcx,8)
    spawn_stack_argv path_tar
    testq %rax, %rax
    jnz   .Lcas_err_stage

    # Publish only a verified, fully extracted directory. Both paths share a mount.
    leaq  reg_temp_path(%rip), %rdi
    leaq  asmr_pkg_extdir(%rip), %rsi
    movq  $STD_SYS_RENAME, %rax
    syscall
    testq %rax, %rax
    js    .Lcas_err_stage

.Lcas_ok:
    xorl  %eax, %eax
    jmp   .Lcas_done
.Lcas_err_stage:
    xorl  %ecx, %ecx
    argv_append %rsp, %rcx, path_rm, arg_rm_tree, arg_end_options, reg_temp_path
    movq  $0, (%rsp,%rcx,8)
    spawn_stack_argv path_rm
    leaq  str_tar_err(%rip), %rdi
    jmp   .Lcas_error
.Lcas_err_dl:
    leaq  str_dl_err(%rip), %rdi
    jmp   .Lcas_error
.Lcas_err_sha:
    leaq  str_sha_err(%rip), %rdi
    jmp   .Lcas_error
.Lcas_err_cache:
    leaq  str_cas_err(%rip), %rdi
.Lcas_error:
    call  clasm_print_err
    movq  $-1, %rax
.Lcas_done:
    testq %r12, %r12
    js    .Lcas_return
    movq  %rax, 0(%rsp)
    movq  %r12, %rdi
    movq  $STD_SYS_CLOSE, %rax
    syscall
    movq  0(%rsp), %rax
.Lcas_return:
    addq  $48, %rsp
    popq  %r12
    ret

# Sync one package: rdi = pkg_name -> rax = number of files hardlinked (or <0 on error)
.globl asmr_sync_one_pkg
asmr_sync_one_pkg:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $64, %rsp
    movq  %rdi, %r12       # pkg_name

    # 1. Fetch metadata from sparse index
    movq  %r12, %rdi
    call  asmr_fetch_latest_meta
    testl %eax, %eax
    jz    .Lsync_err_fetch

    # 2. Ensure tarball is downloaded, SHA-256 verified, and extracted in CAS
    call  asmr_ensure_cas_extracted
    testq %rax, %rax
    jl    .Lsync_err_cas

.Lsync_project:
    # Hardlink files from <asmr_pkg_extdir>/include/<pkg>/* -> .asmr/include/<pkg>/*
    copy_str reg_src_dir, asmr_pkg_extdir
    append_str str_inc_pfx
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy

    copy_str reg_dst_dir, str_dot_asmr
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy

    leaq  reg_dst_dir(%rip), %rdi
    call  std_mkdir_p

    # Open reg_src_dir and iterate entries with getdents64
    movq  $STD_SYS_OPEN, %rax
    leaq  reg_src_dir(%rip), %rdi
    movq  $(STD_O_RDONLY | STD_O_DIRECTORY), %rsi
    xorq  %rdx, %rdx
    syscall
    testq %rax, %rax
    jl    .Lsync_done_zero
    movq  %rax, %r13       # dir fd
    xorq  %r14, %r14       # linked file count

.Ldents_loop:
    movq  $STD_SYS_GETDENTS64, %rax
    movq  %r13, %rdi
    leaq  reg_dent_buf(%rip), %rsi
    movq  $8192, %rdx
    syscall
    testq %rax, %rax
    jle   .Ldents_close
    movq  %rax, %r15       # bytes in buf
    xorq  %rbx, %rbx       # offset
.Ldents_entry:
    cmpq  %r15, %rbx
    jge   .Ldents_loop
    leaq  reg_dent_buf(%rip), %rax
    addq  %rbx, %rax
    movzwl 16(%rax), %ecx  # d_reclen
    addq  %rcx, %rbx
    leaq  19(%rax), %rdi   # d_name
    cmpb  $'.', (%rdi)     # skip . and ..
    je    .Ldents_entry
    pushq %rdi

    # src = reg_src_dir + "/" + d_name
    copy_str reg_src_file, reg_src_dir
    append_str str_slash
    movq  %rax, %rdi
    movq  (%rsp), %rsi
    call  std_strcpy

    # dst = reg_dst_dir + "/" + d_name
    copy_str reg_dst_file, reg_dst_dir
    append_str str_slash
    movq  %rax, %rdi
    popq  %rsi
    call  std_strcpy

    leaq  reg_src_file(%rip), %rdi
    leaq  reg_dst_file(%rip), %rsi
    call  std_hardlink_or_copy
    incq  %r14
    jmp   .Ldents_entry

.Ldents_close:
    movq  $STD_SYS_CLOSE, %rax
    movq  %r13, %rdi
    syscall
    movq  %r14, %rax
    jmp   .Lsync_ret

.Lsync_done_zero:
    xorq  %rax, %rax
    jmp   .Lsync_ret
.Lsync_err_fetch:
    print_error str_fetch_err
.Lsync_err_cas:
    movq  $-1, %rax
.Lsync_ret:
    addq  $64, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret
