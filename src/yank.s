# src/yank.s — `asmr yank <pkg>@<ver> [--undo]` (or `asmr yank <ver> [--undo]`)
# Flips `"yanked"` on a single version entry in asmr-index and opens a verified PR via `gh`.

.include "std/syscall.inc"
.include "std/mem.inc"
.include "std/io.inc"
.include "std/proc.inc"
.include "clasm/args.inc"
.include "clasm/ansi.inc"
.include "toml/toml.inc"

.section .rodata
yk_flag_undo:     .asciz "--undo"
yk_fn_toml:       .asciz "asmr.toml"
yk_sec_pkg:       .asciz "package"
yk_key_name:      .asciz "name"
yk_slash:         .asciz "/"
yk_needle_a:      .asciz "\"vers\":\""
yk_needle_b:      .asciz "\""
yk_yank_false:    .asciz "\"yanked\":false"
yk_yank_true:     .asciz "\"yanked\":true"
yk_ins_true:      .asciz ",\"yanked\":true}"
yk_tmp_file:      .asciz "/tmp/asmr-yank-shard.ndjson"
yk_sh_path:       .asciz "/bin/sh"
yk_sh_c:          .asciz "-c"
yk_action_yank:   .asciz "yank"
yk_action_unyank: .asciz "unyank"

yk_err_usage:     .asciz "usage: asmr yank [<pkg>@]<ver> [--undo]"
yk_err_toml:      .asciz "no <pkg>@<ver> given and failed to read package.name from asmr.toml"
yk_err_notfound:  .asciz "version not found in asmr-index shard"
yk_err_already_y: .asciz "version is already yanked"
yk_err_not_y:     .asciz "version is not yanked"
yk_err_pr:        .asciz "failed to open yank PR via `gh` (ensure `gh auth login` is configured)"
yk_ok_yank:       .asciz "Opened yank PR on asmrsh/asmr-index (auto-merges after ownership check)"
yk_ok_unyank:     .asciz "Opened unyank PR on asmrsh/asmr-index (auto-merges after ownership check)"

# Shell command receives: $1=action (yank|unyank), $2=pkg, $3=ver, $4=shard_path, $5=tmp_file
yk_sh_script:
    .ascii "set -eu; "
    .ascii "ACT=\"$1\"; PKG=\"$2\"; VER=\"$3\"; SHARD=\"$4\"; TMPF=\"$5\"; "
    .ascii "command -v gh >/dev/null 2>&1 || { echo 'error: gh CLI required' >&2; exit 1; }; "
    .ascii "D=$(mktemp -d /tmp/asmr-yank-XXXXXX); trap 'rm -rf \"$D\" \"$TMPF\"' EXIT; "
    .ascii "gh repo clone asmrsh/asmr-index \"$D\" -- --depth 1 --quiet; "
    .ascii "cd \"$D\"; "
    .ascii "BR=\"${ACT}-${PKG}-${VER}\"; "
    .ascii "git checkout -q -b \"$BR\"; "
    .ascii "cp \"$TMPF\" \"$SHARD\"; "
    .ascii "git add \"$SHARD\"; "
    .ascii "git commit -q -m \"${ACT}: ${PKG}@${VER}\"; "
    .ascii "if git push -q -u origin \"$BR\" 2>/dev/null; then "
    .ascii "  gh pr create --repo asmrsh/asmr-index --head \"$BR\" --title \"${ACT}: ${PKG}@${VER}\" --body \"Automated ${ACT} request via \\`asmr yank\\`.\"; "
    .ascii "else "
    .ascii "  gh repo fork asmrsh/asmr-index --remote=true --remote-name=fork >/dev/null 2>&1 || true; "
    .ascii "  git push -q -u fork \"$BR\"; "
    .ascii "  USER=$(gh api user -q .login); "
    .asciz "  gh pr create --repo asmrsh/asmr-index --head \"${USER}:${BR}\" --title \"${ACT}: ${PKG}@${VER}\" --body \"Automated ${ACT} request via \\`asmr yank\\`.\"; fi"

.section .bss
yk_undo:          .space 8
yk_found:         .space 8
yk_pkg:           .space 128
yk_ver:           .space 64
yk_shard:         .space 256
yk_url:           .space 512
yk_needle:        .space 128
yk_toml_buf:      .space 16384
yk_out_buf:       .space 262144
yk_argv:          .space 80

.text

# Helper: find substring rsi inside [rdi .. rdx) -> rax = ptr or 0
yk_find_sub:
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq  %rdi, %r12           # cur
    movq  %rdx, %r13           # end
    movq  %rsi, %r14           # needle
    movq  %rsi, %rdi
    call  std_strlen
    movq  %rax, %r15           # nlen
    testq %r15, %r15
    jz    .Lyfs_fail
1:
    leaq  (%r12,%r15,1), %rax
    cmpq  %r13, %rax
    jg    .Lyfs_fail
    xorq  %rcx, %rcx
2:
    cmpq  %r15, %rcx
    jge   .Lyfs_ok
    movb  (%r12,%rcx,1), %al
    cmpb  %al, (%r14,%rcx,1)
    jne   3f
    incq  %rcx
    jmp   2b
3:
    incq  %r12
    jmp   1b
.Lyfs_ok:
    movq  %r12, %rax
    jmp   .Lyfs_ret
.Lyfs_fail:
    xorq  %rax, %rax
.Lyfs_ret:
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    ret

# Copy [rsi .. rdx) to rdi, return updated rdi in rax
yk_copy_range:
    movq  %rdi, %rax
1:
    cmpq  %rdx, %rsi
    jge   2f
    movb  (%rsi), %cl
    movb  %cl, (%rax)
    incq  %rsi
    incq  %rax
    jmp   1b
2:
    ret

# ============================================================================
# asmr yank [<pkg>@]<ver> [--undo]
# ============================================================================
.globl asmr_cmd_yank
asmr_cmd_yank:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $24, %rsp

    movq  $0, yk_undo(%rip)
    movq  $0, yk_found(%rip)

    # Check --undo flag
    movq  asmr_g_argc(%rip), %rdi
    movq  asmr_g_argv(%rip), %rsi
    leaq  yk_flag_undo(%rip), %rdx
    call  clasm_has_flag
    movq  %rax, yk_undo(%rip)

    # Find first positional arg after argv[1]
    movq  asmr_g_argc(%rip), %r12
    movq  asmr_g_argv(%rip), %r13
    movq  $2, %r14
    xorq  %rbx, %rbx
1:
    cmpq  %r12, %r14
    jge   2f
    movq  (%r13,%r14,8), %rdi
    call  clasm_is_flag
    testl %eax, %eax
    jnz   11f
    movq  (%r13,%r14,8), %rbx
    jmp   2f
11:
    incq  %r14
    jmp   1b
2:
    testq %rbx, %rbx
    jz    .Lyk_usage

    # Check if positional arg contains '@' -> split <pkg>@<ver>
    movq  %rbx, %rcx
    xorq  %r12, %r12
3:
    movzbl (%rcx), %eax
    testl %eax, %eax
    jz    4f
    cmpl  $'@', %eax
    jne   31f
    movq  %rcx, %r12
    jmp   4f
31:
    incq  %rcx
    jmp   3b
4:
    testq %r12, %r12
    jz    .Lyk_from_toml

    # Copy pkg [rbx..r12) -> yk_pkg, ver (r12+1..) -> yk_ver
    movq  %r12, %rdx
    subq  %rbx, %rdx
    testq %rdx, %rdx
    jle   .Lyk_usage
    cmpq  $127, %rdx
    jge   .Lyk_usage
    leaq  yk_pkg(%rip), %rdi
    movq  %rbx, %rsi
    movq  %r12, %rdx
    call  yk_copy_range
    movb  $0, (%rax)

    leaq  1(%r12), %rsi
    cmpb  $0, (%rsi)
    je    .Lyk_usage
    leaq  yk_ver(%rip), %rdi
    call  std_strcpy
    jmp   .Lyk_fetch

.Lyk_from_toml:
    # Read package.name from ./asmr.toml
    leaq  yk_fn_toml(%rip), %rdi
    leaq  yk_toml_buf(%rip), %rsi
    movq  $16383, %rdx
    call  std_read_file
    testq %rax, %rax
    jle   .Lyk_err_toml
    leaq  yk_toml_buf(%rip), %rdi
    leaq  yk_sec_pkg(%rip), %rsi
    leaq  yk_key_name(%rip), %rdx
    leaq  yk_pkg(%rip), %rcx
    movq  $128, %r8
    call  toml_get
    testl %eax, %eax
    jz    .Lyk_err_toml

    leaq  yk_ver(%rip), %rdi
    movq  %rbx, %rsi
    call  std_strcpy

.Lyk_fetch:
    # Build shard path and URL: <asmr_g_index>/<shard>
    leaq  yk_pkg(%rip), %rdi
    leaq  yk_shard(%rip), %rsi
    call  asmr_shard_path

    leaq  yk_url(%rip), %rdi
    movq  asmr_g_index(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  yk_slash(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  yk_shard(%rip), %rsi
    call  std_strcpy

    leaq  yk_url(%rip), %rdi
    call  asmr_http_get
    testq %rax, %rax
    jle   .Lyk_fail_ret
    movq  %rax, %r15           # http body len

    # Build version needle: "vers":"<yk_ver>"
    leaq  yk_needle(%rip), %rdi
    leaq  yk_needle_a(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  yk_ver(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  yk_needle_b(%rip), %rsi
    call  std_strcpy

    # Transform NDJSON line-by-line into yk_out_buf
    leaq  asmr_http_buf(%rip), %r12
    leaq  (%r12,%r15,1), %r13  # end of input
    leaq  yk_out_buf(%rip), %rbp   # output cursor

.Lyk_line:
    cmpq  %r13, %r12
    jge   .Lyk_eof

    # Find end of line -> %rbx
    movq  %r12, %rbx
5:
    cmpq  %r13, %rbx
    jge   6f
    cmpb  $'\n', (%rbx)
    je    6f
    incq  %rbx
    jmp   5b
6:
    # Check if this line matches yk_needle
    movq  %r12, %rdi
    leaq  yk_needle(%rip), %rsi
    movq  %rbx, %rdx
    call  yk_find_sub
    testq %rax, %rax
    jz    .Lyk_copy_verbatim

    movq  $1, yk_found(%rip)
    cmpq  $0, yk_undo(%rip)
    jne   .Lyk_do_unyank

    # Yank: replace "yanked":false -> "yanked":true, or insert before '}'
    movq  %r12, %rdi
    leaq  yk_yank_true(%rip), %rsi
    movq  %rbx, %rdx
    call  yk_find_sub
    testq %rax, %rax
    jnz   .Lyk_err_already_y

    movq  %r12, %rdi
    leaq  yk_yank_false(%rip), %rsi
    movq  %rbx, %rdx
    call  yk_find_sub
    testq %rax, %rax
    jz    .Lyk_insert_true

    # Copy [r12..rax), write "yanked":true, copy [rax+14..rbx)
    movq  %rax, %r14
    movq  %rbp, %rdi
    movq  %r12, %rsi
    movq  %r14, %rdx
    call  yk_copy_range
    movq  %rax, %rdi
    leaq  yk_yank_true(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  14(%r14), %rsi
    movq  %rbx, %rdx
    call  yk_copy_range
    movq  %rax, %rbp
    jmp   .Lyk_emit_nl

.Lyk_insert_true:
    # Find last '}' in [r12..rbx)
    movq  %rbx, %r14
7:
    cmpq  %r12, %r14
    jle   .Lyk_copy_verbatim
    decq  %r14
    cmpb  $'}', (%r14)
    jne   7b
    movq  %rbp, %rdi
    movq  %r12, %rsi
    movq  %r14, %rdx
    call  yk_copy_range
    movq  %rax, %rdi
    leaq  yk_ins_true(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rbp
    jmp   .Lyk_emit_nl

.Lyk_do_unyank:
    movq  %r12, %rdi
    leaq  yk_yank_true(%rip), %rsi
    movq  %rbx, %rdx
    call  yk_find_sub
    testq %rax, %rax
    jz    .Lyk_err_not_y

    # Copy [r12..rax), write "yanked":false, copy [rax+13..rbx)
    movq  %rax, %r14
    movq  %rbp, %rdi
    movq  %r12, %rsi
    movq  %r14, %rdx
    call  yk_copy_range
    movq  %rax, %rdi
    leaq  yk_yank_false(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  13(%r14), %rsi
    movq  %rbx, %rdx
    call  yk_copy_range
    movq  %rax, %rbp
    jmp   .Lyk_emit_nl

.Lyk_copy_verbatim:
    movq  %rbp, %rdi
    movq  %r12, %rsi
    movq  %rbx, %rdx
    call  yk_copy_range
    movq  %rax, %rbp

.Lyk_emit_nl:
    movb  $'\n', (%rbp)
    incq  %rbp
    movq  %rbx, %r12
    cmpq  %r13, %r12
    jge   .Lyk_eof
    incq  %r12
    jmp   .Lyk_line

.Lyk_eof:
    cmpq  $0, yk_found(%rip)
    je    .Lyk_err_notfound

    # Write updated NDJSON to /tmp/asmr-yank-shard.ndjson
    leaq  yk_out_buf(%rip), %rax
    movq  %rbp, %rdx
    subq  %rax, %rdx
    leaq  yk_tmp_file(%rip), %rdi
    leaq  yk_out_buf(%rip), %rsi
    call  std_write_file

    # Spawn /bin/sh -c <script> -- <action> <pkg> <ver> <shard> <tmp_file>
    leaq  yk_argv(%rip), %rax
    leaq  yk_sh_path(%rip), %rcx
    movq  %rcx, 0(%rax)
    leaq  yk_sh_c(%rip), %rcx
    movq  %rcx, 8(%rax)
    leaq  yk_sh_script(%rip), %rcx
    movq  %rcx, 16(%rax)
    leaq  yk_sh_path(%rip), %rcx
    movq  %rcx, 24(%rax)
    leaq  yk_action_yank(%rip), %rcx
    cmpq  $0, yk_undo(%rip)
    je    8f
    leaq  yk_action_unyank(%rip), %rcx
8:
    movq  %rcx, 32(%rax)
    leaq  yk_pkg(%rip), %rcx
    movq  %rcx, 40(%rax)
    leaq  yk_ver(%rip), %rcx
    movq  %rcx, 48(%rax)
    leaq  yk_shard(%rip), %rcx
    movq  %rcx, 56(%rax)
    leaq  yk_tmp_file(%rip), %rcx
    movq  %rcx, 64(%rax)
    movq  $0, 72(%rax)

    leaq  yk_sh_path(%rip), %rdi
    leaq  yk_argv(%rip), %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  std_spawn_wait
    testq %rax, %rax
    jnz   .Lyk_err_pr

    leaq  yk_ok_yank(%rip), %rdi
    cmpq  $0, yk_undo(%rip)
    je    9f
    leaq  yk_ok_unyank(%rip), %rdi
9:
    call  clasm_print_ok
    xorq  %rax, %rax
    jmp   .Lyk_done

.Lyk_usage:
    leaq  yk_err_usage(%rip), %rdi
    call  clasm_print_err
    jmp   .Lyk_fail_ret
.Lyk_err_toml:
    leaq  yk_err_toml(%rip), %rdi
    call  clasm_print_err
    jmp   .Lyk_fail_ret
.Lyk_err_notfound:
    leaq  yk_err_notfound(%rip), %rdi
    call  clasm_print_err
    jmp   .Lyk_fail_ret
.Lyk_err_already_y:
    leaq  yk_err_already_y(%rip), %rdi
    call  clasm_print_err
    jmp   .Lyk_fail_ret
.Lyk_err_not_y:
    leaq  yk_err_not_y(%rip), %rdi
    call  clasm_print_err
    jmp   .Lyk_fail_ret
.Lyk_err_pr:
    leaq  yk_err_pr(%rip), %rdi
    call  clasm_print_err
.Lyk_fail_ret:
    movq  $1, %rax
.Lyk_done:
    addq  $24, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    popq  %rbp
    ret
