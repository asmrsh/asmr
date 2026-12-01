# src/registry.s — Sparse index, HTTP fetch, native SHA-256 CAS & hardlink projection
# Uses: asmr-std, asm-sha256, asm-json

.include "asmr-std/syscall.inc"
.include "asmr-std/mem.inc"
.include "asmr-std/io.inc"
.include "asmr-std/proc.inc"
.include "asm-sha256/sha256.inc"
.include "asm-json/json.inc"

.section .rodata
path_curl:       .asciz "/usr/bin/curl"
arg_curl_fssl:   .asciz "-fsSL"
arg_curl_o:      .asciz "-o"
path_tar:        .asciz "/usr/bin/tar"
arg_tar_xzf:     .asciz "-xzf"
arg_tar_C:       .asciz "-C"

str_slash:       .asciz "/"
str_1s:          .asciz "1/"
str_2s:          .asciz "2/"
str_3s:          .asciz "3/"
str_cache_cas:   .asciz "/.cache/asmr/cas/"
str_tarball_fn:  .asciz "/pkg.tar.gz"
str_extracted:   .asciz "/extracted"
str_inc_pfx:     .asciz "/include/"
str_dot_asmr:    .asciz ".asmr/include/"
str_j_vers:      .asciz "vers"
str_j_kind:      .asciz "kind"
str_j_dl:        .asciz "dl"
str_j_cksum:     .asciz "cksum"
str_j_asm:       .asciz "assembler"
str_sha_err:     .asciz "SHA-256 mismatch for downloaded package!"
str_fetch_err:   .asciz "failed to fetch from sparse index"
str_dl_err:      .asciz "failed to download package tarball"
str_tar_err:     .asciz "failed to extract package tarball"

.section .bss
.globl asmr_http_buf
asmr_http_buf:   .space 262144    # 256 KB HTTP response buffer
reg_url_buf:     .space 1024
reg_shard_buf:   .space 256
reg_cas_dir:     .space 1024
reg_tar_path:    .space 1024
reg_ext_dir:     .space 1024
reg_src_dir:     .space 1024
reg_dst_dir:     .space 1024
reg_src_file:    .space 1024
reg_dst_file:    .space 1024
reg_hex_buf:     .space 80
reg_dent_buf:    .space 8192
reg_line_len:    .space 8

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
    call  asmr_std_strlen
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
    call  asmr_std_strcpy
    jmp   .Lsh_done
.Lsh1:
    movq  %r13, %rdi
    leaq  str_1s(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    jmp   .Lsh_done
.Lsh2:
    movq  %r13, %rdi
    leaq  str_2s(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    jmp   .Lsh_done
.Lsh3:
    movq  %r13, %rdi
    leaq  str_3s(%rip), %rsi
    call  asmr_std_strcpy
    movb  0(%r12), %cl
    movb  %cl, 0(%rax)
    movb  $'/', 1(%rax)
    leaq  2(%rax), %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
.Lsh_done:
    movq  %r13, %rax
    popq  %r13
    popq  %r12
    ret

# HTTP GET url (rdi) into asmr_http_buf -> rax = bytes read (or <=0)
.globl asmr_http_get
asmr_http_get:
    subq  $40, %rsp
    leaq  path_curl(%rip), %rax
    movq  %rax, 0(%rsp)
    leaq  arg_curl_fssl(%rip), %rax
    movq  %rax, 8(%rsp)
    movq  %rdi, 16(%rsp)
    movq  $0, 24(%rsp)

    leaq  path_curl(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    leaq  asmr_http_buf(%rip), %rcx
    movq  $262144, %r8
    call  asmr_std_spawn_capture
    addq  $40, %rsp
    ret

# HTTP download url (rdi) to file path (rsi) -> rax = curl exit code
.globl asmr_http_download
asmr_http_download:
    subq  $56, %rsp
    leaq  path_curl(%rip), %rax
    movq  %rax, 0(%rsp)
    leaq  arg_curl_fssl(%rip), %rax
    movq  %rax, 8(%rsp)
    leaq  arg_curl_o(%rip), %rax
    movq  %rax, 16(%rsp)
    movq  %rsi, 24(%rsp)
    movq  %rdi, 32(%rsp)
    movq  $0, 40(%rsp)

    leaq  path_curl(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    addq  $56, %rsp
    ret

# Verify file SHA-256 using pure-asm asm-sha256!
# rdi = file_path, rsi = expected_hex_64 -> rax = 1 if match else 0
.globl asmr_verify_file_sha256
asmr_verify_file_sha256:
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq  %rdi, %r12       # path
    movq  %rsi, %r13       # expected hex

    # Allocate 4MB via mmap for tarball verification
    movq  $4194304, %rdi
    call  asmr_std_alloc
    testq %rax, %rax
    jz    .Lvsha_fail
    movq  %rax, %r14

    movq  %r12, %rdi
    movq  %r14, %rsi
    movq  $4194304, %rdx
    call  asmr_std_read_file
    cmpq  $0, %rax
    jl    .Lvsha_unmap_fail
    movq  %rax, %r15

    # Compute SHA-256 hex in pure x86_64 assembly!
    movq  %r14, %rdi
    movq  %r15, %rsi
    leaq  reg_hex_buf(%rip), %rdx
    call  asm_sha256_hex

    # munmap(r14, 4MB)
    movq  $ASMR_STD_SYS_MUNMAP, %rax
    movq  %r14, %rdi
    movq  $4194304, %rsi
    syscall

    leaq  reg_hex_buf(%rip), %rdi
    movq  %r13, %rsi
    call  asmr_std_streq
    jmp   .Lvsha_done

.Lvsha_unmap_fail:
    movq  $ASMR_STD_SYS_MUNMAP, %rax
    movq  %r14, %rdi
    movq  $4194304, %rsi
    syscall
.Lvsha_fail:
    xorl  %eax, %eax
.Lvsha_done:
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    ret

# Fetch latest shard metadata for pkg_name (rdi) into asmr_pkg_{vers,dl,cksum,asm}
# -> rax = 1 on success, 0 on failure
.globl asmr_fetch_latest_meta
asmr_fetch_latest_meta:
    pushq %r12
    movq  %rdi, %r12

    movq  %r12, %rdi
    leaq  reg_shard_buf(%rip), %rsi
    call  asmr_shard_path

    # url = <index>/<shard>
    leaq  reg_url_buf(%rip), %rdi
    movq  asmr_g_index(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_slash(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  reg_shard_buf(%rip), %rsi
    call  asmr_std_strcpy

    leaq  reg_url_buf(%rip), %rdi
    call  asmr_http_get
    cmpq  $0, %rax
    jle   .Lmeta_fail

    leaq  asmr_http_buf(%rip), %rdi
    movq  %rax, %rsi
    leaq  reg_line_len(%rip), %rdx
    call  asm_json_last_line
    testq %rax, %rax
    jz    .Lmeta_fail
    movq  %rax, %r12

    movq  %r12, %rdi
    movq  reg_line_len(%rip), %rsi
    leaq  str_j_vers(%rip), %rdx
    leaq  asmr_pkg_vers(%rip), %rcx
    movq  $64, %r8
    call  asm_json_get_str
    testl %eax, %eax
    jz    .Lmeta_fail

    movq  %r12, %rdi
    movq  reg_line_len(%rip), %rsi
    leaq  str_j_dl(%rip), %rdx
    leaq  asmr_pkg_dl(%rip), %rcx
    movq  $512, %r8
    call  asm_json_get_str
    testl %eax, %eax
    jz    .Lmeta_fail

    movq  %r12, %rdi
    movq  reg_line_len(%rip), %rsi
    leaq  str_j_cksum(%rip), %rdx
    leaq  asmr_pkg_cksum(%rip), %rcx
    movq  $80, %r8
    call  asm_json_get_str
    testl %eax, %eax
    jz    .Lmeta_fail

    movq  %r12, %rdi
    movq  reg_line_len(%rip), %rsi
    leaq  str_j_asm(%rip), %rdx
    leaq  asmr_pkg_asm(%rip), %rcx
    movq  $32, %r8
    call  asm_json_get_str

    movb  $0, asmr_pkg_kind(%rip)
    movq  %r12, %rdi
    movq  reg_line_len(%rip), %rsi
    leaq  str_j_kind(%rip), %rdx
    leaq  asmr_pkg_kind(%rip), %rcx
    movq  $16, %r8
    call  asm_json_get_str

    movl  $1, %eax
    popq  %r12
    ret
.Lmeta_fail:
    xorl  %eax, %eax
    popq  %r12
    ret

# Ensure current asmr_pkg_{dl,cksum} is downloaded, SHA-256 verified, and extracted in CAS
# -> rax = 0 on success (path stored in asmr_pkg_extdir), -1 on failure
.globl asmr_ensure_cas_extracted
asmr_ensure_cas_extracted:
    subq  $56, %rsp

    leaq  reg_cas_dir(%rip), %rdi
    movq  asmr_g_home(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_cache_cas(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_cksum(%rip), %rsi
    call  asmr_std_strcpy

    leaq  asmr_pkg_extdir(%rip), %rdi
    leaq  reg_cas_dir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_extracted(%rip), %rsi
    call  asmr_std_strcpy

    leaq  asmr_pkg_extdir(%rip), %rdi
    call  asmr_std_file_exists
    testl %eax, %eax
    jnz   .Lcas_ok

    leaq  asmr_pkg_extdir(%rip), %rdi
    call  asmr_std_mkdir_p

    leaq  reg_tar_path(%rip), %rdi
    leaq  reg_cas_dir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_tarball_fn(%rip), %rsi
    call  asmr_std_strcpy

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

    leaq  path_tar(%rip), %rax
    movq  %rax, 0(%rsp)
    leaq  arg_tar_xzf(%rip), %rax
    movq  %rax, 8(%rsp)
    leaq  reg_tar_path(%rip), %rax
    movq  %rax, 16(%rsp)
    leaq  arg_tar_C(%rip), %rax
    movq  %rax, 24(%rsp)
    leaq  asmr_pkg_extdir(%rip), %rax
    movq  %rax, 32(%rsp)
    movq  $0, 40(%rsp)

    leaq  path_tar(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    testq %rax, %rax
    jnz   .Lcas_err_tar

.Lcas_ok:
    xorq  %rax, %rax
    addq  $56, %rsp
    ret
.Lcas_err_dl:
    leaq  str_dl_err(%rip), %rdi
    call  clasm_print_err
    movq  $-1, %rax
    addq  $56, %rsp
    ret
.Lcas_err_sha:
    leaq  str_sha_err(%rip), %rdi
    call  clasm_print_err
    movq  $-1, %rax
    addq  $56, %rsp
    ret
.Lcas_err_tar:
    leaq  str_tar_err(%rip), %rdi
    call  clasm_print_err
    movq  $-1, %rax
    addq  $56, %rsp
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

    # 2. Build CAS paths: $HOME/.cache/asmr/cas/<cksum>
    leaq  reg_cas_dir(%rip), %rdi
    movq  asmr_g_home(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_cache_cas(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_cksum(%rip), %rsi
    call  asmr_std_strcpy

    leaq  reg_ext_dir(%rip), %rdi
    leaq  reg_cas_dir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_extracted(%rip), %rsi
    call  asmr_std_strcpy

    # Check if already in CAS
    leaq  reg_ext_dir(%rip), %rdi
    call  asmr_std_file_exists
    testl %eax, %eax
    jnz   .Lsync_project

    # Create CAS dirs
    leaq  reg_ext_dir(%rip), %rdi
    call  asmr_std_mkdir_p

    # Download tarball to <cas_dir>/pkg.tar.gz
    leaq  reg_tar_path(%rip), %rdi
    leaq  reg_cas_dir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_tarball_fn(%rip), %rsi
    call  asmr_std_strcpy

    leaq  asmr_pkg_dl(%rip), %rdi
    leaq  reg_tar_path(%rip), %rsi
    call  asmr_http_download
    testq %rax, %rax
    jnz   .Lsync_err_dl

    # Native pure-asm SHA-256 verification!
    leaq  reg_tar_path(%rip), %rdi
    leaq  asmr_pkg_cksum(%rip), %rsi
    call  asmr_verify_file_sha256
    testl %eax, %eax
    jz    .Lsync_err_sha

    # Extract tarball: /usr/bin/tar -xzf <tar> -C <ext_dir>
    leaq  path_tar(%rip), %rax
    movq  %rax, 0(%rsp)
    leaq  arg_tar_xzf(%rip), %rax
    movq  %rax, 8(%rsp)
    leaq  reg_tar_path(%rip), %rax
    movq  %rax, 16(%rsp)
    leaq  arg_tar_C(%rip), %rax
    movq  %rax, 24(%rsp)
    leaq  reg_ext_dir(%rip), %rax
    movq  %rax, 32(%rsp)
    movq  $0, 40(%rsp)

    leaq  path_tar(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    testq %rax, %rax
    jnz   .Lsync_err_tar

.Lsync_project:
    # Hardlink files from <ext_dir>/include/<pkg>/* -> .asmr/include/<pkg>/*
    leaq  reg_src_dir(%rip), %rdi
    leaq  reg_ext_dir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_inc_pfx(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy

    leaq  reg_dst_dir(%rip), %rdi
    leaq  str_dot_asmr(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy

    leaq  reg_dst_dir(%rip), %rdi
    call  asmr_std_mkdir_p

    # Open reg_src_dir and iterate entries with getdents64
    movq  $ASMR_STD_SYS_OPEN, %rax
    leaq  reg_src_dir(%rip), %rdi
    movq  $(ASMR_STD_O_RDONLY | ASMR_STD_O_DIRECTORY), %rsi
    xorq  %rdx, %rdx
    syscall
    cmpq  $0, %rax
    jl    .Lsync_done_zero
    movq  %rax, %r13       # dir fd
    xorq  %r14, %r14       # linked file count

.Ldents_loop:
    movq  $ASMR_STD_SYS_GETDENTS64, %rax
    movq  %r13, %rdi
    leaq  reg_dent_buf(%rip), %rsi
    movq  $8192, %rdx
    syscall
    cmpq  $0, %rax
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
    leaq  reg_src_file(%rip), %rdi
    leaq  reg_src_dir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_slash(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  (%rsp), %rsi
    call  asmr_std_strcpy

    # dst = reg_dst_dir + "/" + d_name
    leaq  reg_dst_file(%rip), %rdi
    leaq  reg_dst_dir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_slash(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    popq  %rsi
    call  asmr_std_strcpy

    leaq  reg_src_file(%rip), %rdi
    leaq  reg_dst_file(%rip), %rsi
    call  asmr_std_hardlink_or_copy
    incq  %r14
    jmp   .Ldents_entry

.Ldents_close:
    movq  $ASMR_STD_SYS_CLOSE, %rax
    movq  %r13, %rdi
    syscall
    movq  %r14, %rax
    jmp   .Lsync_ret

.Lsync_done_zero:
    xorq  %rax, %rax
    jmp   .Lsync_ret
.Lsync_err_fetch:
    leaq  str_fetch_err(%rip), %rdi
    call  clasm_print_err
    movq  $-1, %rax
    jmp   .Lsync_ret
.Lsync_err_dl:
    leaq  str_dl_err(%rip), %rdi
    call  clasm_print_err
    movq  $-1, %rax
    jmp   .Lsync_ret
.Lsync_err_sha:
    leaq  str_sha_err(%rip), %rdi
    call  clasm_print_err
    movq  $-1, %rax
    jmp   .Lsync_ret
.Lsync_err_tar:
    leaq  str_tar_err(%rip), %rdi
    call  clasm_print_err
    movq  $-1, %rax
.Lsync_ret:
    addq  $64, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret
