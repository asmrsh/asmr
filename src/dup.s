# src/dup.s — `asmr dup` structural duplicate-logic detector in pure x86_64 GAS assembly (zero libc)
# Uses: asmr-std (syscall, mem, io, hash), clasm (ansi)

.include "asmr-std/syscall.inc"
.include "asmr-std/mem.inc"
.include "asmr-std/io.inc"
.include "asmr-std/hash.inc"
.include "clasm/ansi.inc"

.equ DUP_MAX_FILES,     256
.equ DUP_MAX_INSNS,     16384
.equ DUP_HT_SIZE,       32768
.equ DUP_HT_MASK,       32767
.equ DUP_FILE_BUF_CAP,  262144

.section .rodata
dup_str_dot:       .asciz "."
dup_str_dotdot:    .asciz ".."
dup_str_slash:     .asciz "/"
dup_str_skip_git:  .asciz ".git"
dup_str_skip_asmr: .asciz ".asmr"
dup_str_skip_ag:   .asciz ".agents"
dup_str_skip_tgt:  .asciz "target"
dup_str_ext_s:     .asciz ".s"
dup_str_ext_inc:   .asciz ".inc"
dup_flag_min:      .asciz "--min"
dup_ansi_yellow:   .asciz "\033[1;33m"
dup_ansi_reset:    .asciz "\033[0m"
dup_str_hdr:       .asciz "  DUP  "
dup_str_colon:     .asciz ":"
dup_str_arrow:     .asciz "  <->  "
dup_str_lparen:    .asciz "  ("
dup_str_insns:     .asciz " insns)\n"
dup_str_prev1:     .asciz "       | "
dup_str_semi:      .asciz " ; "
dup_str_nl:        .asciz "\n"
dup_str_sum1:      .asciz "Scanned "
dup_str_sum2:      .asciz " file(s) ("
dup_str_sum3:      .asciz " insns, min="
dup_str_sum4:      .asciz ") — "
dup_str_sum5:      .asciz " duplicate logic block(s) found"

.section .bss
dup_min_win:       .space 8
dup_file_cnt:      .space 8
dup_insn_cnt:      .space 8
dup_found_cnt:     .space 8
dup_file_paths:    .space DUP_MAX_FILES * 256
dup_insn_hash:     .space DUP_MAX_INSNS * 8
dup_insn_file:     .space DUP_MAX_INSNS * 4
dup_insn_line:     .space DUP_MAX_INSNS * 4
dup_insn_text:     .space DUP_MAX_INSNS * 64
dup_ht_hash:       .space DUP_HT_SIZE * 8
dup_ht_idx:        .space DUP_HT_SIZE * 4
dup_file_buf:      .space DUP_FILE_BUF_CAP
dup_norm_buf:      .space 256
dup_num_buf:       .space 32
dup_msg_buf:       .space 512

.text

# Helper: dup_ends_with(rdi=s, rsi=suffix) -> rax=1 if ends with suffix else 0
dup_ends_with:
    pushq %r12
    pushq %r13
    movq  %rdi, %r12
    movq  %rsi, %r13
    call  asmr_std_strlen
    movq  %rax, %rcx
    movq  %r13, %rdi
    pushq %rcx
    call  asmr_std_strlen
    popq  %rcx
    cmpq  %rax, %rcx
    jl    .Ldew_no
    subq  %rax, %rcx
    leaq  (%r12,%rcx,1), %rdi
    movq  %r13, %rsi
    call  asmr_std_streq
    popq  %r13
    popq  %r12
    ret
.Ldew_no:
    xorl  %eax, %eax
    popq  %r13
    popq  %r12
    ret

# Helper: dup_normalize_line(rdi=src, rsi=dst) -> rax=normalized len (0 if skip)
# Strips comments, skips directives and pure labels, collapses whitespace, normalizes .L* and [0-9]+[fb].
dup_normalize_line:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq  %rdi, %r12     # src cursor
    movq  %rsi, %r13     # dst start
    movq  %rsi, %rbx     # dst cursor

    # Skip leading spaces/tabs
.Ldnl_lead:
    movzbl (%r12), %eax
    cmpb  $' ', %al
    je    .Ldnl_lead_inc
    cmpb  $'\t', %al
    jne   .Ldnl_after_lead
.Ldnl_lead_inc:
    incq  %r12
    jmp   .Ldnl_lead

.Ldnl_after_lead:
    movzbl (%r12), %eax
    testb %al, %al
    jz    .Ldnl_skip
    cmpb  $'#', %al
    je    .Ldnl_skip
    cmpb  $'\n', %al
    je    .Ldnl_skip
    cmpb  $'\r', %al
    je    .Ldnl_skip

    # Check if line starts with a label (colon before whitespace/comment/EOL)
    movq  %r12, %rcx
.Ldnl_chk_lbl:
    movzbl (%rcx), %eax
    testb %al, %al
    jz    .Ldnl_no_lbl
    cmpb  $'\n', %al
    je    .Ldnl_no_lbl
    cmpb  $'\r', %al
    je    .Ldnl_no_lbl
    cmpb  $'#', %al
    je    .Ldnl_no_lbl
    cmpb  $' ', %al
    je    .Ldnl_no_lbl
    cmpb  $'\t', %al
    je    .Ldnl_no_lbl
    cmpb  $':', %al
    je    .Ldnl_has_lbl
    incq  %rcx
    jmp   .Ldnl_chk_lbl

.Ldnl_has_lbl:
    leaq  1(%rcx), %r12
    jmp   .Ldnl_lead

.Ldnl_no_lbl:
    # Skip assembler directives (start with '.')
    cmpb  $'.', (%r12)
    je    .Ldnl_skip

    # Copy normalized tokens into dst (max 62 chars)
    xorl  %edx, %edx     # last_was_space = 0
.Ldnl_loop:
    movzbl (%r12), %eax
    testb %al, %al
    jz    .Ldnl_done
    cmpb  $'\n', %al
    je    .Ldnl_done
    cmpb  $'\r', %al
    je    .Ldnl_done
    cmpb  $'#', %al
    je    .Ldnl_done

    # Whitespace collapse
    cmpb  $' ', %al
    je    .Ldnl_sp
    cmpb  $'\t', %al
    je    .Ldnl_sp

    # Normalize .L<ident> -> .L
    cmpb  $'.', %al
    jne   .Ldnl_chk_numlbl
    cmpb  $'L', 1(%r12)
    jne   .Ldnl_chk_numlbl
    leaq  60(%r13), %rcx
    cmpq  %rcx, %rbx
    jae   .Ldnl_done
    movb  $'.', (%rbx)
    movb  $'L', 1(%rbx)
    addq  $2, %rbx
    addq  $2, %r12
    xorl  %edx, %edx
.Ldnl_skip_L:
    movzbl (%r12), %eax
    cmpb  $'0', %al
    jl    .Ldnl_loop
    cmpb  $'9', %al
    jle   .Ldnl_skip_L_inc
    cmpb  $'A', %al
    jl    .Ldnl_loop
    cmpb  $'Z', %al
    jle   .Ldnl_skip_L_inc
    cmpb  $'_', %al
    je    .Ldnl_skip_L_inc
    cmpb  $'a', %al
    jl    .Ldnl_loop
    cmpb  $'z', %al
    jg    .Ldnl_loop
.Ldnl_skip_L_inc:
    incq  %r12
    jmp   .Ldnl_skip_L

.Ldnl_chk_numlbl:
    # Normalize numeric local label target [0-9]+[fb] after space or comma -> .L
    cmpb  $'0', %al
    jl    .Ldnl_emit
    cmpb  $'9', %al
    jg    .Ldnl_emit
    cmpq  %r13, %rbx
    je    .Ldnl_emit
    movzbl -1(%rbx), %ecx
    cmpb  $' ', %cl
    je    .Ldnl_try_numlbl
    cmpb  $',', %cl
    jne   .Ldnl_emit
.Ldnl_try_numlbl:
    movq  %r12, %rcx
.Ldnl_scan_dig:
    movzbl (%rcx), %r8d
    cmpb  $'0', %r8b
    jl    .Ldnl_end_dig
    cmpb  $'9', %r8b
    jg    .Ldnl_end_dig
    incq  %rcx
    jmp   .Ldnl_scan_dig
.Ldnl_end_dig:
    movzbl (%rcx), %r8d
    cmpb  $'f', %r8b
    je    .Ldnl_is_fb
    cmpb  $'b', %r8b
    jne   .Ldnl_emit
.Ldnl_is_fb:
    movzbl 1(%rcx), %r8d
    testb %r8b, %r8b
    jz    .Ldnl_emit_L
    cmpb  $' ', %r8b
    je    .Ldnl_emit_L
    cmpb  $'\t', %r8b
    je    .Ldnl_emit_L
    cmpb  $'\n', %r8b
    je    .Ldnl_emit_L
    cmpb  $'\r', %r8b
    je    .Ldnl_emit_L
    cmpb  $'#', %r8b
    je    .Ldnl_emit_L
    jmp   .Ldnl_emit
.Ldnl_emit_L:
    leaq  60(%r13), %r8
    cmpq  %r8, %rbx
    jae   .Ldnl_done
    movb  $'.', (%rbx)
    movb  $'L', 1(%rbx)
    addq  $2, %rbx
    leaq  1(%rcx), %r12
    xorl  %edx, %edx
    jmp   .Ldnl_loop

.Ldnl_sp:
    testl %edx, %edx
    jnz   .Ldnl_sp_next
    leaq  61(%r13), %rcx
    cmpq  %rcx, %rbx
    jae   .Ldnl_done
    movb  $' ', (%rbx)
    incq  %rbx
    movl  $1, %edx
.Ldnl_sp_next:
    incq  %r12
    jmp   .Ldnl_loop

.Ldnl_emit:
    leaq  61(%r13), %rcx
    cmpq  %rcx, %rbx
    jae   .Ldnl_done
    movb  %al, (%rbx)
    incq  %rbx
    incq  %r12
    xorl  %edx, %edx
    jmp   .Ldnl_loop

.Ldnl_done:
    # Trim trailing space
    cmpq  %r13, %rbx
    je    .Ldnl_skip
    cmpb  $' ', -1(%rbx)
    jne   .Ldnl_term
    decq  %rbx
.Ldnl_term:
    movb  $0, (%rbx)
    movq  %rbx, %rax
    subq  %r13, %rax
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

.Ldnl_skip:
    movb  $0, (%r13)
    xorq  %rax, %rax
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# Helper: dup_ingest_file(rdi=path)
dup_ingest_file:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15

    movq  dup_file_cnt(%rip), %r12
    cmpq  $DUP_MAX_FILES, %r12
    jae   .Ldif_ret

    # Store file path in dup_file_paths[r12 * 256]
    movq  %r12, %rax
    shlq  $8, %rax
    leaq  dup_file_paths(%rip), %r13
    addq  %rax, %r13
    movq  %rdi, %rsi
    movq  %r13, %rdi
    call  asmr_std_strcpy

    # Read file into dup_file_buf
    movq  %r13, %rdi
    leaq  dup_file_buf(%rip), %rsi
    movq  $DUP_FILE_BUF_CAP - 1, %rdx
    call  asmr_std_read_file
    cmpq  $0, %rax
    jle   .Ldif_ret

    incq  dup_file_cnt(%rip)

    leaq  dup_file_buf(%rip), %r14   # line ptr
    movq  $1, %r15                   # 1-based line number

.Ldif_line:
    cmpb  $0, (%r14)
    je    .Ldif_ret

    # Find end of current line
    movq  %r14, %rbx
.Ldif_eol:
    movzbl (%rbx), %eax
    testb %al, %al
    jz    .Ldif_have_eol
    cmpb  $'\n', %al
    je    .Ldif_have_eol
    incq  %rbx
    jmp   .Ldif_eol
.Ldif_have_eol:
    movzbl (%rbx), %ecx
    pushq %rcx
    movb  $0, (%rbx)

    # Normalize line
    movq  %r14, %rdi
    leaq  dup_norm_buf(%rip), %rsi
    call  dup_normalize_line
    testq %rax, %rax
    jz    .Ldif_next_line

    # Store normalized instruction if space remains
    movq  dup_insn_cnt(%rip), %r9
    cmpq  $DUP_MAX_INSNS, %r9
    jae   .Ldif_next_line

    # Hash normalized text with FNV-1a 64
    leaq  dup_norm_buf(%rip), %rdi
    movq  %rax, %rsi
    asmr_std_fnv1a64_body
    # rax = hash
    leaq  dup_insn_hash(%rip), %rcx
    movq  %rax, (%rcx,%r9,8)

    leaq  dup_insn_file(%rip), %rcx
    movl  %r12d, (%rcx,%r9,4)

    leaq  dup_insn_line(%rip), %rcx
    movl  %r15d, (%rcx,%r9,4)

    # Copy preview text (up to 63 bytes) into dup_insn_text[r9 * 64]
    movq  %r9, %rax
    shlq  $6, %rax
    leaq  dup_insn_text(%rip), %rdi
    addq  %rax, %rdi
    leaq  dup_norm_buf(%rip), %rsi
    call  asmr_std_strcpy

    incq  dup_insn_cnt(%rip)

.Ldif_next_line:
    popq  %rcx
    testl %ecx, %ecx
    jz    .Ldif_ret
    movb  %cl, (%rbx)
    leaq  1(%rbx), %r14
    incq  %r15
    jmp   .Ldif_line

.Ldif_ret:
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# Helper: dup_walk_dir(rdi=dir_path) — recursively walk dir for .s and .inc files
dup_walk_dir:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $4608, %rsp
    # Local stack layout:
    #   0..4095    : getdents64 buffer (4096 bytes)
    #   4096..4607 : child path buffer (512 bytes)

    movq  %rdi, %r12     # dir_path

    # Open directory
    movq  $ASMR_STD_SYS_OPEN, %rax
    movq  %r12, %rdi
    movq  $(ASMR_STD_O_RDONLY | ASMR_STD_O_DIRECTORY), %rsi
    xorq  %rdx, %rdx
    syscall
    cmpq  $0, %rax
    jl    .Ldwd_ret
    movq  %rax, %r13     # fd

.Ldwd_read:
    movq  $ASMR_STD_SYS_GETDENTS64, %rax
    movq  %r13, %rdi
    movq  %rsp, %rsi
    movq  $4096, %rdx
    syscall
    cmpq  $0, %rax
    jle   .Ldwd_close
    movq  %rax, %r14     # nread
    xorq  %r15, %r15     # offset

.Ldwd_ent:
    cmpq  %r14, %r15
    jge   .Ldwd_read

    leaq  (%rsp,%r15,1), %rbx
    movzwl 16(%rbx), %eax      # d_reclen
    pushq %rax
    movzbl 18(%rbx), %ecx      # d_type
    pushq %rcx
    leaq  19(%rbx), %rbx       # d_name

    # Skip ., .., .git, .asmr, .agents, target
    movq  %rbx, %rdi
    leaq  dup_str_dot(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jnz   .Ldwd_next

    movq  %rbx, %rdi
    leaq  dup_str_dotdot(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jnz   .Ldwd_next

    movq  %rbx, %rdi
    leaq  dup_str_skip_git(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jnz   .Ldwd_next

    movq  %rbx, %rdi
    leaq  dup_str_skip_asmr(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jnz   .Ldwd_next

    movq  %rbx, %rdi
    leaq  dup_str_skip_ag(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jnz   .Ldwd_next

    movq  %rbx, %rdi
    leaq  dup_str_skip_tgt(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jnz   .Ldwd_next

    # Build child path at 4096(%rsp + 16) because 2 qwords pushed!
    leaq  4112(%rsp), %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  dup_str_slash(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %rbx, %rsi
    call  asmr_std_strcpy

    movq  (%rsp), %rcx         # d_type
    cmpb  $4, %cl              # DT_DIR
    jne   .Ldwd_chk_file
    leaq  4112(%rsp), %rdi
    call  dup_walk_dir
    jmp   .Ldwd_next

.Ldwd_chk_file:
    cmpb  $8, %cl              # DT_REG
    je    .Ldwd_is_reg
    cmpb  $0, %cl              # DT_UNKNOWN
    jne   .Ldwd_next
.Ldwd_is_reg:
    movq  %rbx, %rdi
    leaq  dup_str_ext_s(%rip), %rsi
    call  dup_ends_with
    testl %eax, %eax
    jnz   .Ldwd_do_ingest

    movq  %rbx, %rdi
    leaq  dup_str_ext_inc(%rip), %rsi
    call  dup_ends_with
    testl %eax, %eax
    jz    .Ldwd_next

.Ldwd_do_ingest:
    leaq  4112(%rsp), %rdi
    call  dup_ingest_file

.Ldwd_next:
    popq  %rcx
    popq  %rax
    addq  %rax, %r15
    jmp   .Ldwd_ent

.Ldwd_close:
    movq  $ASMR_STD_SYS_CLOSE, %rax
    movq  %r13, %rdi
    syscall

.Ldwd_ret:
    addq  $4608, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    popq  %rbp
    ret

# Helper: dup_window_hash(rdi=start_idx, rsi=win_len) -> rax=combined hash (non-zero)
dup_window_hash:
    movabsq $0xcbf29ce484222325, %rax
    movabsq $0x100000001b3, %r8
    leaq  dup_insn_hash(%rip), %r9
    xorq  %rcx, %rcx
.Ldwh_loop:
    cmpq  %rsi, %rcx
    jae   .Ldwh_done
    movq  %rdi, %rdx
    addq  %rcx, %rdx
    xorq  (%r9,%rdx,8), %rax
    imulq %r8, %rax
    incq  %rcx
    jmp   .Ldwh_loop
.Ldwh_done:
    testq %rax, %rax
    jnz   .Ldwh_ret
    movq  $1, %rax
.Ldwh_ret:
    ret

# Helper: dup_report_match(rdi=idxA, rsi=idxB, rdx=len)
dup_report_match:
    pushq %r12
    pushq %r13
    pushq %r14
    movq  %rdi, %r12
    movq  %rsi, %r13
    movq  %rdx, %r14

    # Yellow "  DUP  "
    leaq  dup_ansi_yellow(%rip), %rdi
    call  asmr_std_print
    leaq  dup_str_hdr(%rip), %rdi
    call  asmr_std_print
    leaq  dup_ansi_reset(%rip), %rdi
    call  asmr_std_print

    # fileA:lineA
    leaq  dup_insn_file(%rip), %rcx
    movl  (%rcx,%r12,4), %eax
    shlq  $8, %rax
    leaq  dup_file_paths(%rip), %rdi
    addq  %rax, %rdi
    call  asmr_std_print

    leaq  dup_str_colon(%rip), %rdi
    call  asmr_std_print

    leaq  dup_insn_line(%rip), %rcx
    movl  (%rcx,%r12,4), %edi
    leaq  dup_num_buf(%rip), %rsi
    call  asmr_std_u64_to_dec
    leaq  dup_num_buf(%rip), %rdi
    call  asmr_std_print

    # "  <->  "
    leaq  dup_str_arrow(%rip), %rdi
    call  asmr_std_print

    # fileB:lineB
    leaq  dup_insn_file(%rip), %rcx
    movl  (%rcx,%r13,4), %eax
    shlq  $8, %rax
    leaq  dup_file_paths(%rip), %rdi
    addq  %rax, %rdi
    call  asmr_std_print

    leaq  dup_str_colon(%rip), %rdi
    call  asmr_std_print

    leaq  dup_insn_line(%rip), %rcx
    movl  (%rcx,%r13,4), %edi
    leaq  dup_num_buf(%rip), %rsi
    call  asmr_std_u64_to_dec
    leaq  dup_num_buf(%rip), %rdi
    call  asmr_std_print

    # "  (<len> insns)\n"
    leaq  dup_str_lparen(%rip), %rdi
    call  asmr_std_print
    movq  %r14, %rdi
    leaq  dup_num_buf(%rip), %rsi
    call  asmr_std_u64_to_dec
    leaq  dup_num_buf(%rip), %rdi
    call  asmr_std_print
    leaq  dup_str_insns(%rip), %rdi
    call  asmr_std_print

    # Preview first 2 normalized instructions
    leaq  dup_str_prev1(%rip), %rdi
    call  asmr_std_print
    movq  %r12, %rax
    shlq  $6, %rax
    leaq  dup_insn_text(%rip), %rdi
    addq  %rax, %rdi
    call  asmr_std_print
    leaq  dup_str_semi(%rip), %rdi
    call  asmr_std_print
    leaq  1(%r12), %rax
    shlq  $6, %rax
    leaq  dup_insn_text(%rip), %rdi
    addq  %rax, %rdi
    call  asmr_std_print
    leaq  dup_str_nl(%rip), %rdi
    call  asmr_std_print

    popq  %r14
    popq  %r13
    popq  %r12
    ret

# ============================================================================
# asmr dup [--min N] [dir1 dir2 ...]
# ============================================================================
.globl asmr_cmd_dup
asmr_cmd_dup:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15

    # Reset state
    movq  $6, dup_min_win(%rip)
    movq  $0, dup_file_cnt(%rip)
    movq  $0, dup_insn_cnt(%rip)
    movq  $0, dup_found_cnt(%rip)

    # Clear hash table
    leaq  dup_ht_hash(%rip), %rdi
    xorq  %rsi, %rsi
    movq  $(DUP_HT_SIZE * 8), %rdx
    call  asmr_std_memset

    # Parse args starting at argv[2]: --min N and directory list
    movq  $2, %r12       # arg index
    xorq  %r13, %r13     # dir_count = 0

.Ldcd_arg:
    cmpq  asmr_g_argc(%rip), %r12
    jge   .Ldcd_args_done
    movq  asmr_g_argv(%rip), %rax
    movq  (%rax,%r12,8), %r14

    movq  %r14, %rdi
    leaq  dup_flag_min(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jz    .Ldcd_walk_arg

    # Consume next arg as integer N
    incq  %r12
    cmpq  asmr_g_argc(%rip), %r12
    jge   .Ldcd_args_done
    movq  asmr_g_argv(%rip), %rax
    movq  (%rax,%r12,8), %rdi
    call  asm_mem_dec_to_u64
    cmpq  $3, %rax
    jge   .Ldcd_min_ok1
    movq  $3, %rax
.Ldcd_min_ok1:
    cmpq  $32, %rax
    jle   .Ldcd_min_ok2
    movq  $32, %rax
.Ldcd_min_ok2:
    movq  %rax, dup_min_win(%rip)
    incq  %r12
    jmp   .Ldcd_arg

.Ldcd_walk_arg:
    incq  %r13
    movq  %r14, %rdi
    call  dup_walk_dir
    incq  %r12
    jmp   .Ldcd_arg

.Ldcd_args_done:
    testq %r13, %r13
    jnz   .Ldcd_scan
    leaq  dup_str_dot(%rip), %rdi
    call  dup_walk_dir

.Ldcd_scan:
    movq  dup_insn_cnt(%rip), %r14
    movq  dup_min_win(%rip), %r15
    cmpq  %r15, %r14
    jl    .Ldcd_summary

    xorq  %r12, %r12     # window start j = 0
    subq  %r15, %r14     # max_j = insn_cnt - W

.Ldcd_win_loop:
    cmpq  %r14, %r12
    jg    .Ldcd_summary

    # Ensure all W instructions in [r12 .. r12+W-1] belong to the same file
    leaq  dup_insn_file(%rip), %rcx
    movl  (%rcx,%r12,4), %eax
    leaq  -1(%r12,%r15,1), %rdx
    cmpl  (%rcx,%rdx,4), %eax
    jne   .Ldcd_win_next

    # Compute window hash
    movq  %r12, %rdi
    movq  %r15, %rsi
    call  dup_window_hash
    movq  %rax, %rbx     # h

    # Probe open-addressing hash table
    movq  %rbx, %r13
    andq  $DUP_HT_MASK, %r13
.Ldcd_probe:
    leaq  dup_ht_hash(%rip), %rcx
    movq  (%rcx,%r13,8), %rax
    testq %rax, %rax
    jz    .Ldcd_insert
    cmpq  %rbx, %rax
    je    .Ldcd_hit
    incq  %r13
    andq  $DUP_HT_MASK, %r13
    jmp   .Ldcd_probe

.Ldcd_insert:
    movq  %rbx, (%rcx,%r13,8)
    leaq  dup_ht_idx(%rip), %rcx
    movl  %r12d, (%rcx,%r13,4)
    jmp   .Ldcd_win_next

.Ldcd_hit:
    # i = dup_ht_idx[slot]
    leaq  dup_ht_idx(%rip), %rcx
    movl  (%rcx,%r13,4), %r8d     # r8 = i

    # Verify all W hashes match exactly
    leaq  dup_insn_hash(%rip), %r9
    xorq  %rcx, %rcx
.Ldcd_ver:
    cmpq  %r15, %rcx
    jae   .Ldcd_ver_ok
    leaq  (%r8,%rcx,1), %rax
    leaq  (%r12,%rcx,1), %rdx
    movq  (%r9,%rax,8), %rax
    cmpq  (%r9,%rdx,8), %rax
    jne   .Ldcd_probe_next
    incq  %rcx
    jmp   .Ldcd_ver

.Ldcd_probe_next:
    incq  %r13
    andq  $DUP_HT_MASK, %r13
    jmp   .Ldcd_probe

.Ldcd_ver_ok:
    # Skip self-overlap in same file (j < i + W)
    leaq  dup_insn_file(%rip), %rcx
    movl  (%rcx,%r8,4), %eax
    cmpl  (%rcx,%r12,4), %eax
    jne   .Ldcd_chk_max
    leaq  (%r8,%r15,1), %rax
    cmpq  %rax, %r12
    jl    .Ldcd_win_next

.Ldcd_chk_max:
    # Report only maximal starts (previous instruction does not match)
    testq %r8, %r8
    jz    .Ldcd_extend
    testq %r12, %r12
    jz    .Ldcd_extend
    leaq  dup_insn_file(%rip), %rcx
    movl  (%rcx,%r8,4), %eax
    cmpl  -4(%rcx,%r8,4), %eax
    jne   .Ldcd_extend
    movl  (%rcx,%r12,4), %eax
    cmpl  -4(%rcx,%r12,4), %eax
    jne   .Ldcd_extend
    leaq  dup_insn_hash(%rip), %rcx
    movq  -8(%rcx,%r8,8), %rax
    cmpq  -8(%rcx,%r12,8), %rax
    je    .Ldcd_win_next

.Ldcd_extend:
    # Extend match length k >= W while same file and equal hash
    movq  %r15, %rcx
    movq  dup_insn_cnt(%rip), %r9
    leaq  dup_insn_file(%rip), %r10
    leaq  dup_insn_hash(%rip), %r11
    movl  (%r10,%r8,4), %eax
    movl  (%r10,%r12,4), %edx
.Ldcd_ext_loop:
    leaq  (%r12,%rcx,1), %rsi
    cmpq  %r9, %rsi
    jae   .Ldcd_do_rep
    cmpl  (%r10,%rsi,4), %edx
    jne   .Ldcd_do_rep
    leaq  (%r8,%rcx,1), %rdi
    cmpl  (%r10,%rdi,4), %eax
    jne   .Ldcd_do_rep
    movq  (%r11,%rdi,8), %rdi
    cmpq  (%r11,%rsi,8), %rdi
    jne   .Ldcd_do_rep
    incq  %rcx
    jmp   .Ldcd_ext_loop

.Ldcd_do_rep:
    incq  dup_found_cnt(%rip)
    movq  %r8, %rdi
    movq  %r12, %rsi
    movq  %rcx, %rdx
    call  dup_report_match

.Ldcd_win_next:
    incq  %r12
    jmp   .Ldcd_win_loop

.Ldcd_summary:
    leaq  dup_msg_buf(%rip), %rdi
    leaq  dup_str_sum1(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %r12

    movq  dup_file_cnt(%rip), %rdi
    leaq  dup_num_buf(%rip), %rsi
    call  asmr_std_u64_to_dec
    movq  %r12, %rdi
    leaq  dup_num_buf(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  dup_str_sum2(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %r12

    movq  dup_insn_cnt(%rip), %rdi
    leaq  dup_num_buf(%rip), %rsi
    call  asmr_std_u64_to_dec
    movq  %r12, %rdi
    leaq  dup_num_buf(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  dup_str_sum3(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %r12

    movq  dup_min_win(%rip), %rdi
    leaq  dup_num_buf(%rip), %rsi
    call  asmr_std_u64_to_dec
    movq  %r12, %rdi
    leaq  dup_num_buf(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  dup_str_sum4(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %r12

    movq  dup_found_cnt(%rip), %rdi
    leaq  dup_num_buf(%rip), %rsi
    call  asmr_std_u64_to_dec
    movq  %r12, %rdi
    leaq  dup_num_buf(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  dup_str_sum5(%rip), %rsi
    call  asmr_std_strcpy

    leaq  dup_msg_buf(%rip), %rdi
    call  clasm_print_ok

    xorq  %rax, %rax
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret
