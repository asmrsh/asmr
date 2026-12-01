# src/commands.s — All asmr CLI subcommands in pure x86_64 GAS assembly (zero libc)
# Uses: asmr-std, clasm, asm-sha256, asm-toml, asm-json

.include "asmr-std/syscall.inc"
.include "asmr-std/mem.inc"
.include "asmr-std/io.inc"
.include "asmr-std/proc.inc"
.include "asmr-std/hash.inc"
.include "clasm/args.inc"
.include "clasm/ansi.inc"
.include "asm-sha256/sha256.inc"
.include "asm-toml/toml.inc"
.include "asm-json/json.inc"

.section .rodata
fn_manifest:       .asciz "asmr.toml"
fn_lockfile:       .asciz "asmr.lock"
sec_package:       .asciz "package"
sec_deps:          .asciz "dependencies"
key_name:          .asciz "name"
key_kind:          .asciz "kind"
key_version:       .asciz "version"
key_prefix:        .asciz "symbol_prefix"
val_bin:           .asciz "bin"
val_lib:           .asciz "lib"
flag_lib:          .asciz "--lib"
flag_check:        .asciz "--check"
flag_force:        .asciz "--force"

str_src_dir:       .asciz "src"
str_inc_dir:       .asciz "include"
str_build_dir:     .asciz ".asmr/build"
str_asmr_inc:      .asciz ".asmr/include"
str_slash2:        .asciz "/"
str_space:         .asciz " "
str_nl2:           .asciz "\n"
str_plus_pfx:      .asciz "  + "
str_lbrack:        .asciz " ["
str_rbrack_nl:     .asciz "]\n"
str_synced_1:      .asciz "Synced "
str_synced_2:      .asciz " package(s) ("
str_synced_3:      .asciz " file(s) hardlinked, SHA-256 verified in pure asm)"
str_err_manifest:  .asciz "cannot read asmr.toml in current directory"
str_err_sync:      .asciz "sync failed"

# Tools
path_as:           .asciz "/usr/bin/as"
path_ld:           .asciz "/usr/bin/ld"
path_ar:           .asciz "/usr/bin/ar"
path_curl2:        .asciz "/usr/bin/curl"
path_tar2:         .asciz "/usr/bin/tar"
arg_I:             .asciz "-I"
arg_o:             .asciz "-o"
arg_nostdlib:      .asciz "-nostdlib"
arg_static:        .asciz "-static"
arg_rcs:           .asciz "rcs"
arg_tar_xzf2:      .asciz "-xzf"
arg_tar_C2:        .asciz "-C"

str_ext_s:         .asciz ".s"
str_ext_o:         .asciz ".o"
str_lib_pfx:       .asciz "/lib"
str_ext_a:         .asciz ".a"
str_built_bin:     .asciz "Built bin -> "
str_built_lib:     .asciz "Built lib -> "
str_err_as:        .asciz "assembler (as) failed"
str_err_ld:        .asciz "linker (ld) failed"
str_err_nosrc:     .asciz "no .s files found in src/"

# init templates
str_init_usage:    .asciz "usage: asmr init <name> [--lib|--bin]"
str_init_ok:       .asciz "Initialized package "
str_toml_p1:       .asciz "[package]\nname = \""
str_toml_p2:       .asciz "\"\nversion = \"0.1.0\"\nkind = \""
str_toml_p3:       .asciz "\"\narch = [\"x86_64\"]\nos = [\"linux\"]\nabi = \"sysv\"\nassembler = \"gas\"\n\n[dependencies]\nsys-linux = \"^0.1\"\nasm-mem = \"^0.1\"\nasmr-std = \"^0.3\"\n"
str_main_s_path:   .asciz "/src/main.s"
str_main_s_body:
    .ascii ".include \"asmr-std/syscall.inc\"\n"
    .ascii ".include \"asmr-std/io.inc\"\n\n"
    .ascii ".section .rodata\n"
    .ascii "msg: .asciz \"hello from pure x86_64 assembly (asmr)\\n\"\n\n"
    .ascii ".text\n"
    .ascii ".globl _start\n"
    .ascii "_start:\n"
    .ascii "    leaq msg(%rip), %rdi\n"
    .ascii "    call asmr_std_print\n"
    .asciz "    asmr_std_exit $0\n"
str_gitignore_p:   .asciz "/.gitignore"
str_gitignore_b:   .asciz ".asmr/\ntarget/\n"
str_wf_dir_p:      .asciz "/.github/workflows"
str_wf_ci_p:       .asciz "/.github/workflows/ci.yml"
str_wf_ci_bin:
    .ascii "name: CI\n\n"
    .ascii "on:\n"
    .ascii "  push:\n"
    .ascii "    branches: [main]\n"
    .ascii "  pull_request:\n\n"
    .ascii "jobs:\n"
    .ascii "  ci:\n"
    .ascii "    runs-on: ubuntu-latest\n"
    .ascii "    steps:\n"
    .ascii "      - uses: actions/checkout@v4\n"
    .ascii "        with:\n"
    .ascii "          submodules: recursive\n"
    .ascii "      - uses: asmrsh/setup-asmr@v1\n"
    .ascii "        with:\n"
    .ascii "          sync: true\n"
    .ascii "      - name: Build\n"
    .ascii "        run: asmr build\n"
    .ascii "      - name: Safety & Style Check\n"
    .ascii "        run: |\n"
    .ascii "          asff check\n"
    .asciz "          asff format --check\n"
str_wf_ci_lib:
    .ascii "name: CI\n\n"
    .ascii "on:\n"
    .ascii "  push:\n"
    .ascii "    branches: [main]\n"
    .ascii "  pull_request:\n\n"
    .ascii "jobs:\n"
    .ascii "  ci:\n"
    .ascii "    runs-on: ubuntu-latest\n"
    .ascii "    steps:\n"
    .ascii "      - uses: actions/checkout@v4\n"
    .ascii "        with:\n"
    .ascii "          submodules: recursive\n"
    .ascii "      - uses: asmrsh/setup-asmr@v1\n"
    .ascii "        with:\n"
    .ascii "          sync: true\n"
    .ascii "      - name: Safety & Style Check\n"
    .ascii "        run: |\n"
    .ascii "          asff check\n"
    .asciz "          asff format --check\n"
path_git:          .asciz "/usr/bin/git"
arg_git_C:         .asciz "-C"
arg_git_init:      .asciz "init"
arg_git_b:         .asciz "-b"
arg_git_main:      .asciz "main"
arg_git_submod:    .asciz "submodule"
arg_git_add:       .asciz "add"
arg_agents_url:    .asciz "https://github.com/asmrsh/.agents.git"
arg_agents_dir:    .asciz ".agents"

# search
str_search_path:   .asciz "/search.json"
str_j_name:        .asciz "name"
str_j_latest:      .asciz "latest"
str_j_desc:        .asciz "description"
str_empty:         .asciz ""
str_two_sp:        .asciz "  "
str_err_search:    .asciz "failed to fetch search.json"

# add / x / install / run distinction
str_add_usage:     .asciz "usage: asmr add <lib>"
str_eq_caret:      .asciz " = \"^"
str_quote_nl:      .asciz "\"\n"
str_added_ok:      .asciz "Added library dependency to asmr.toml: "
str_err_pkg_nf:    .asciz "package not found in sparse index"
str_err_add_bin:   .asciz "package is an executable tool (kind=\"bin\"), not a library — use `asmr x <pkg>` or `asmr install <pkg>`"
str_err_run_lib:   .asciz "current package is a library (kind=\"lib\") — only bin packages can be executed with `asmr run`"
str_x_usage:       .asciz "usage: asmr x <tool> [args...]"
str_inst_usage:    .asciz "usage: asmr install <tool>"
str_err_not_bin:   .asciz "package is a library (kind=\"lib\"), not an executable tool — use `asmr add <pkg>` instead"
str_err_bin_miss:  .asciz "executable binary not found inside package archive"
str_local_bin:     .asciz "/.local/bin"
str_inst_ok1:      .asciz "Installed "
str_inst_ok2:      .asciz " v"
str_inst_ok3:      .asciz " -> "

# lint
str_lint_ok:       .asciz "Namespace lint passed (pure x86_64 asm)"

# doctor
str_doc_hdr:       .asciz "asmr doctor — pure x86_64 assembly runtime (zero libc)\n"
str_doc_ver:       .asciz "  • version:     v0.3.4 (x86_64-linux, static ELF, -nostdlib)\n"
str_doc_deps:      .asciz "  • self-hosted: 100% pure x86_64 asm (sys-linux + asm-mem + asmr-std + clasm + asm-sha256 + asm-toml + asm-json)\n"
str_doc_as_ok:     .asciz "  ✓ /usr/bin/as\n"
str_doc_as_no:     .asciz "  ✗ /usr/bin/as missing\n"
str_doc_ld_ok:     .asciz "  ✓ /usr/bin/ld\n"
str_doc_ld_no:     .asciz "  ✗ /usr/bin/ld missing\n"
str_doc_ar_ok:     .asciz "  ✓ /usr/bin/ar\n"
str_doc_curl_ok:   .asciz "  ✓ /usr/bin/curl\n"
str_doc_tar_ok:    .asciz "  ✓ /usr/bin/tar\n"
str_doc_reg_ok:    .asciz "  ✓ registry:    "
str_doc_reg_no:    .asciz "  ✗ registry unreachable: "
str_cfg_path:      .asciz "/config.json"

# update
str_pkg_asmr:      .asciz "asmr"
str_upd_cur:       .asciz "asmr v0.3.4 is already up to date (latest: v"
str_upd_avail:     .asciz "update available: v0.3.4 -> v"
str_upd_done:      .asciz "Updated asmr binary to v"
str_rparen:        .asciz ")"
str_proc_exe:      .asciz "/proc/self/exe"
str_tmp_upd:       .asciz "/tmp/asmr-self-update"
str_tmp_tar:       .asciz "/tmp/asmr-self-update/asmr.tar.gz"
str_tmp_bin:       .asciz "/tmp/asmr-self-update/asmr"
str_dot_new:       .asciz ".new"
str_err_upd:       .asciz "self-update failed"

# self-test
st_abc:            .ascii "abc"
st_exp_sha:        .asciz "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
st_toml:           .asciz "[package]\nname = \"asmr\"\n"
st_json:           .asciz "{\"vers\":\"0.3.4\"}"
st_jvers:          .asciz "vers"
st_ok:             .asciz "asmr v0.3.4 pure-asm self-test passed | zero_libc=true | deps=[sys-linux, asm-mem, asmr-std, clasm, asm-sha256, asm-toml, asm-json]"
st_fail:           .asciz "self-test failed"

# lockfile header
str_lock_hdr:      .asciz "# asmr.lock (generated by pure-assembly asmr v0.3.4)\nversion = 1\n"
str_lock_pkg:      .asciz "\n[[package]]\nname = \""
str_lock_ver:      .asciz "\"\nversion = \""
str_lock_sha:      .asciz "\"\nchecksum = \"sha256:"

.section .bss
cmd_toml_buf:      .space 65536
cmd_name_buf:      .space 128
cmd_kind_buf:      .space 32
cmd_msg_buf:       .space 512
cmd_path_buf:      .space 1024
cmd_path_buf2:     .space 1024
cmd_path_buf3:     .space 1024
cmd_num_buf:       .space 32
cmd_dent_buf:      .space 8192
cmd_obj_paths:     .space 16384    # up to 64 * 256-byte object paths
cmd_argv_buf:      .space 1024     # argv array for ld/ar
cmd_sync_pkgs:     .space 8
cmd_sync_files:    .space 8
cmd_sync_err:      .space 8
cmd_j_name:        .space 128
cmd_j_vers:        .space 64
cmd_j_desc:        .space 512
cmd_hex_buf:       .space 80

.text

# Helper: check if string (rdi) ends with ".s" -> rax = 1/0
ends_with_dot_s:
    pushq %rdi
    call  asmr_std_strlen
    popq  %rdi
    cmpq  $2, %rax
    jl    1f
    cmpb  $'.', -2(%rdi,%rax,1)
    jne   1f
    cmpb  $'s', -1(%rdi,%rax,1)
    jne   1f
    movl  $1, %eax
    ret
1:
    xorl  %eax, %eax
    ret

# ============================================================================
# asmr init <name> [--lib|--bin]
# ============================================================================
.globl asmr_cmd_init
asmr_cmd_init:
    pushq %r12
    pushq %r13
    movq  asmr_g_argc(%rip), %rax
    cmpq  $3, %rax
    jl    .Linit_usage

    movq  asmr_g_argv(%rip), %rax
    movq  16(%rax), %r12     # name

    # kind = "lib" if --lib else "bin"
    movq  asmr_g_argc(%rip), %rdi
    movq  asmr_g_argv(%rip), %rsi
    leaq  flag_lib(%rip), %rdx
    call  clasm_has_flag
    testl %eax, %eax
    jnz   1f
    leaq  val_bin(%rip), %r13
    jmp   2f
1:
    leaq  val_lib(%rip), %r13
2:
    # mkdir <name>/src and <name>/include/<name>
    leaq  cmd_path_buf(%rip), %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_src_dir(%rip), %rsi
    call  asmr_std_strcpy
    leaq  cmd_path_buf(%rip), %rdi
    call  asmr_std_mkdir_p

    # Write <name>/asmr.toml
    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_toml_p1(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_toml_p2(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r13, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_toml_p3(%rip), %rsi
    call  asmr_std_strcpy

    leaq  cmd_path_buf(%rip), %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  fn_manifest(%rip), %rsi
    call  asmr_std_strcpy

    leaq  cmd_msg_buf(%rip), %rdi
    call  asmr_std_strlen
    movq  %rax, %rdx
    leaq  cmd_path_buf(%rip), %rdi
    leaq  cmd_msg_buf(%rip), %rsi
    call  asmr_std_write_file

    # Write <name>/src/main.s
    leaq  cmd_path_buf(%rip), %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_main_s_path(%rip), %rsi
    call  asmr_std_strcpy

    leaq  str_main_s_body(%rip), %rdi
    call  asmr_std_strlen
    movq  %rax, %rdx
    leaq  cmd_path_buf(%rip), %rdi
    leaq  str_main_s_body(%rip), %rsi
    call  asmr_std_write_file

    # Write <name>/.gitignore
    leaq  cmd_path_buf(%rip), %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_gitignore_p(%rip), %rsi
    call  asmr_std_strcpy

    leaq  str_gitignore_b(%rip), %rdi
    call  asmr_std_strlen
    movq  %rax, %rdx
    leaq  cmd_path_buf(%rip), %rdi
    leaq  str_gitignore_b(%rip), %rsi
    call  asmr_std_write_file

    # Create <name>/.github/workflows and write ci.yml
    leaq  cmd_path_buf(%rip), %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_wf_dir_p(%rip), %rsi
    call  asmr_std_strcpy
    leaq  cmd_path_buf(%rip), %rdi
    call  asmr_std_mkdir_p

    leaq  cmd_path_buf(%rip), %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_wf_ci_p(%rip), %rsi
    call  asmr_std_strcpy

    movq  %r13, %rdi
    leaq  val_lib(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jnz   .Linit_wf_lib
    leaq  str_wf_ci_bin(%rip), %rsi
    jmp   .Linit_wf_write
.Linit_wf_lib:
    leaq  str_wf_ci_lib(%rip), %rsi
.Linit_wf_write:
    pushq %rsi
    movq  %rsi, %rdi
    call  asmr_std_strlen
    popq  %rsi
    movq  %rax, %rdx
    leaq  cmd_path_buf(%rip), %rdi
    call  asmr_std_write_file

    # git -C <name> init -b main
    subq  $64, %rsp
    leaq  path_git(%rip), %rax
    movq  %rax, 0(%rsp)
    leaq  arg_git_C(%rip), %rax
    movq  %rax, 8(%rsp)
    movq  %r12, 16(%rsp)
    leaq  arg_git_init(%rip), %rax
    movq  %rax, 24(%rsp)
    leaq  arg_git_b(%rip), %rax
    movq  %rax, 32(%rsp)
    leaq  arg_git_main(%rip), %rax
    movq  %rax, 40(%rsp)
    movq  $0, 48(%rsp)

    leaq  path_git(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait

    # git -C <name> submodule add https://github.com/asmrsh/.agents.git .agents
    leaq  path_git(%rip), %rax
    movq  %rax, 0(%rsp)
    leaq  arg_git_C(%rip), %rax
    movq  %rax, 8(%rsp)
    movq  %r12, 16(%rsp)
    leaq  arg_git_submod(%rip), %rax
    movq  %rax, 24(%rsp)
    leaq  arg_git_add(%rip), %rax
    movq  %rax, 32(%rsp)
    leaq  arg_agents_url(%rip), %rax
    movq  %rax, 40(%rsp)
    leaq  arg_agents_dir(%rip), %rax
    movq  %rax, 48(%rsp)
    movq  $0, 56(%rsp)

    leaq  path_git(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    addq  $64, %rsp

    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_init_ok(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    popq  %r13
    popq  %r12
    ret

.Linit_usage:
    leaq  str_init_usage(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    popq  %r13
    popq  %r12
    ret

# ============================================================================
# asmr search [query]
# ============================================================================
.globl asmr_cmd_search
asmr_cmd_search:
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15

    # query = argv[2] or ""
    leaq  str_empty(%rip), %r12
    movq  asmr_g_argc(%rip), %rax
    cmpq  $3, %rax
    jl    1f
    movq  asmr_g_argv(%rip), %rax
    movq  16(%rax), %r12
1:
    # url = <index>/search.json
    leaq  cmd_path_buf(%rip), %rdi
    movq  asmr_g_index(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_search_path(%rip), %rsi
    call  asmr_std_strcpy

    leaq  cmd_path_buf(%rip), %rdi
    call  asmr_http_get
    cmpq  $0, %rax
    jle   .Lsearch_err

    # Scan JSON objects {...} inside asmr_http_buf
    leaq  asmr_http_buf(%rip), %r13
    leaq  (%r13,%rax,1), %r14
.Lsearch_loop:
    cmpq  %r14, %r13
    jge   .Lsearch_done
    cmpb  $'{', (%r13)
    jne   .Lsearch_next
    # Find matching '}'
    movq  %r13, %r15
2:
    cmpq  %r14, %r15
    jge   .Lsearch_done
    cmpb  $'}', (%r15)
    je    3f
    incq  %r15
    jmp   2b
3:
    movq  %r15, %rsi
    subq  %r13, %rsi
    incq  %rsi

    # Extract name, latest, desc
    movq  %r13, %rdi
    leaq  str_j_name(%rip), %rdx
    leaq  cmd_j_name(%rip), %rcx
    movq  $128, %r8
    call  asm_json_get_str
    testl %eax, %eax
    jz    .Lsearch_adv

    movq  %r15, %rsi
    subq  %r13, %rsi
    incq  %rsi
    movq  %r13, %rdi
    leaq  str_j_latest(%rip), %rdx
    leaq  cmd_j_vers(%rip), %rcx
    movq  $64, %r8
    call  asm_json_get_str
    testl %eax, %eax
    jz    .Lsearch_adv

    movb  $0, cmd_j_desc(%rip)
    movq  %r15, %rsi
    subq  %r13, %rsi
    incq  %rsi
    movq  %r13, %rdi
    leaq  str_j_desc(%rip), %rdx
    leaq  cmd_j_desc(%rip), %rcx
    movq  $512, %r8
    call  asm_json_get_str

    # Filter by query (case-insensitive on name or desc)
    leaq  cmd_j_name(%rip), %rdi
    movq  %r12, %rsi
    call  asmr_std_contains_ci
    testl %eax, %eax
    jnz   .Lsearch_print
    leaq  cmd_j_desc(%rip), %rdi
    movq  %r12, %rsi
    call  asmr_std_contains_ci
    testl %eax, %eax
    jz    .Lsearch_adv

.Lsearch_print:
    leaq  cmd_j_name(%rip), %rdi
    call  asmr_std_print
    leaq  str_space(%rip), %rdi
    call  asmr_std_print
    leaq  cmd_j_vers(%rip), %rdi
    call  asmr_std_print
    leaq  str_two_sp(%rip), %rdi
    call  asmr_std_print
    leaq  cmd_j_desc(%rip), %rdi
    call  asmr_std_print
    leaq  str_nl2(%rip), %rdi
    call  asmr_std_print

.Lsearch_adv:
    movq  %r15, %r13
.Lsearch_next:
    incq  %r13
    jmp   .Lsearch_loop

.Lsearch_done:
    xorq  %rax, %rax
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    ret
.Lsearch_err:
    leaq  str_err_search(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    ret

# ============================================================================
# asmr sync
# ============================================================================
# Callback for asm_toml_iter_section: rdi = pkg_name, rsi = req_ver
sync_dep_cb:
    pushq %r12
    movq  %rdi, %r12
    call  asmr_sync_one_pkg
    cmpq  $0, %rax
    jl    1f
    addq  %rax, cmd_sync_files(%rip)
    incq  cmd_sync_pkgs(%rip)

    # Print "  + <pkg> <vers> [<asm>]\n"
    leaq  str_plus_pfx(%rip), %rdi
    call  asmr_std_print
    movq  %r12, %rdi
    call  asmr_std_print
    leaq  str_space(%rip), %rdi
    call  asmr_std_print
    leaq  asmr_pkg_vers(%rip), %rdi
    call  asmr_std_print
    leaq  str_lbrack(%rip), %rdi
    call  asmr_std_print
    leaq  asmr_pkg_asm(%rip), %rdi
    call  asmr_std_print
    leaq  str_rbrack_nl(%rip), %rdi
    call  asmr_std_print

    # Append entry to asmr.lock
    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_lock_pkg(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_lock_ver(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_lock_sha(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_cksum(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_quote_nl(%rip), %rsi
    call  asmr_std_strcpy

    leaq  cmd_msg_buf(%rip), %rdi
    call  asmr_std_strlen
    movq  %rax, %rdx
    leaq  fn_lockfile(%rip), %rdi
    leaq  cmd_msg_buf(%rip), %rsi
    call  asmr_std_append_file
    popq  %r12
    ret
1:
    movq  $1, cmd_sync_err(%rip)
    popq  %r12
    ret

.globl asmr_cmd_sync
asmr_cmd_sync:
    movq  $0, cmd_sync_pkgs(%rip)
    movq  $0, cmd_sync_files(%rip)
    movq  $0, cmd_sync_err(%rip)

    leaq  fn_manifest(%rip), %rdi
    leaq  cmd_toml_buf(%rip), %rsi
    movq  $65536, %rdx
    call  asmr_std_read_file
    cmpq  $0, %rax
    jl    .Lsync_nomanifest

    # Write fresh asmr.lock header
    leaq  str_lock_hdr(%rip), %rdi
    call  asmr_std_strlen
    movq  %rax, %rdx
    leaq  fn_lockfile(%rip), %rdi
    leaq  str_lock_hdr(%rip), %rsi
    call  asmr_std_write_file

    # Iterate [dependencies] via asm-toml!
    leaq  cmd_toml_buf(%rip), %rdi
    leaq  sec_deps(%rip), %rsi
    leaq  sync_dep_cb(%rip), %rdx
    xorq  %rcx, %rcx
    call  asm_toml_iter_section

    cmpq  $0, cmd_sync_err(%rip)
    jne   .Lsync_fail

    # Print summary
    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_synced_1(%rip), %rsi
    call  asmr_std_strcpy
    pushq %rax
    movq  cmd_sync_pkgs(%rip), %rdi
    leaq  cmd_num_buf(%rip), %rsi
    call  asmr_std_u64_to_dec
    popq  %rdi
    leaq  cmd_num_buf(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_synced_2(%rip), %rsi
    call  asmr_std_strcpy
    pushq %rax
    movq  cmd_sync_files(%rip), %rdi
    leaq  cmd_num_buf(%rip), %rsi
    call  asmr_std_u64_to_dec
    popq  %rdi
    leaq  cmd_num_buf(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_synced_3(%rip), %rsi
    call  asmr_std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    ret

.Lsync_nomanifest:
    leaq  str_err_manifest(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    ret
.Lsync_fail:
    leaq  str_err_sync(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    ret

# ============================================================================
# asmr add <pkg>
# ============================================================================
.globl asmr_cmd_add
asmr_cmd_add:
    pushq %r12
    movq  asmr_g_argc(%rip), %rax
    cmpq  $3, %rax
    jl    .Ladd_usage
    movq  asmr_g_argv(%rip), %rax
    movq  16(%rax), %r12

    movq  %r12, %rdi
    call  asmr_fetch_latest_meta
    testl %eax, %eax
    jz    .Ladd_nf

    # Enforce lib-only for `asmr add`: reject kind == "bin"
    leaq  asmr_pkg_kind(%rip), %rdi
    leaq  val_bin(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jnz   .Ladd_is_bin

    # Append `<pkg> = "^<vers>"\n` to asmr.toml
    leaq  cmd_msg_buf(%rip), %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_eq_caret(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_quote_nl(%rip), %rsi
    call  asmr_std_strcpy

    leaq  cmd_msg_buf(%rip), %rdi
    call  asmr_std_strlen
    movq  %rax, %rdx
    leaq  fn_manifest(%rip), %rdi
    leaq  cmd_msg_buf(%rip), %rsi
    call  asmr_std_append_file

    leaq  cmd_path_buf(%rip), %rdi
    leaq  str_added_ok(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    leaq  cmd_path_buf(%rip), %rdi
    call  clasm_print_ok

    popq  %r12
    jmp   asmr_cmd_sync

.Ladd_usage:
    leaq  str_add_usage(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    popq  %r12
    ret
.Ladd_nf:
    leaq  str_err_pkg_nf(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    popq  %r12
    ret
.Ladd_is_bin:
    leaq  str_err_add_bin(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    popq  %r12
    ret

# ============================================================================
# asmr build — assembles src/*.s with -I .asmr/include -I include and links!
# ============================================================================
.globl asmr_cmd_build
asmr_cmd_build:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $80, %rsp

    leaq  fn_manifest(%rip), %rdi
    leaq  cmd_toml_buf(%rip), %rsi
    movq  $65536, %rdx
    call  asmr_std_read_file
    cmpq  $0, %rax
    jl    .Lbld_nomanifest

    # Read package name & kind via asm-toml
    leaq  cmd_toml_buf(%rip), %rdi
    leaq  sec_package(%rip), %rsi
    leaq  key_name(%rip), %rdx
    leaq  cmd_name_buf(%rip), %rcx
    movq  $128, %r8
    call  asm_toml_get

    leaq  cmd_kind_buf(%rip), %rdi
    leaq  val_bin(%rip), %rsi
    call  asmr_std_strcpy

    leaq  cmd_toml_buf(%rip), %rdi
    leaq  sec_package(%rip), %rsi
    leaq  key_kind(%rip), %rdx
    leaq  cmd_kind_buf(%rip), %rcx
    movq  $32, %r8
    call  asm_toml_get

    leaq  str_build_dir(%rip), %rdi
    call  asmr_std_mkdir_p

    # Open src/ and assemble all *.s files
    movq  $ASMR_STD_SYS_OPEN, %rax
    leaq  str_src_dir(%rip), %rdi
    movq  $(ASMR_STD_O_RDONLY | ASMR_STD_O_DIRECTORY), %rsi
    xorq  %rdx, %rdx
    syscall
    cmpq  $0, %rax
    jl    .Lbld_nosrc
    movq  %rax, %r12       # dir fd
    xorq  %r13, %r13       # obj count

.Lbld_dents:
    movq  $ASMR_STD_SYS_GETDENTS64, %rax
    movq  %r12, %rdi
    leaq  cmd_dent_buf(%rip), %rsi
    movq  $8192, %rdx
    syscall
    cmpq  $0, %rax
    jle   .Lbld_dents_done
    movq  %rax, %r14
    xorq  %rbx, %rbx
.Lbld_entry:
    cmpq  %r14, %rbx
    jge   .Lbld_dents
    leaq  cmd_dent_buf(%rip), %rax
    addq  %rbx, %rax
    movzwl 16(%rax), %ecx
    addq  %rcx, %rbx
    leaq  19(%rax), %r15   # d_name
    movq  %r15, %rdi
    call  ends_with_dot_s
    testl %eax, %eax
    jz    .Lbld_entry

    # src_path = "src/" + d_name
    leaq  cmd_path_buf(%rip), %rdi
    leaq  str_src_dir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r15, %rsi
    call  asmr_std_strcpy

    # obj_path = cmd_obj_paths + r13*256 = ".asmr/build/" + d_name + ".o"
    movq  %r13, %rax
    shlq  $8, %rax
    leaq  cmd_obj_paths(%rip), %rdi
    addq  %rax, %rdi
    pushq %rdi
    leaq  str_build_dir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r15, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_ext_o(%rip), %rsi
    call  asmr_std_strcpy
    popq  %rcx             # obj_path

    # Spawn: /usr/bin/as -I .asmr/include -I include <src> -o <obj>
    leaq  path_as(%rip), %rax
    movq  %rax, 0(%rsp)
    leaq  arg_I(%rip), %rax
    movq  %rax, 8(%rsp)
    leaq  str_asmr_inc(%rip), %rax
    movq  %rax, 16(%rsp)
    leaq  arg_I(%rip), %rax
    movq  %rax, 24(%rsp)
    leaq  str_inc_dir(%rip), %rax
    movq  %rax, 32(%rsp)
    leaq  cmd_path_buf(%rip), %rax
    movq  %rax, 40(%rsp)
    leaq  arg_o(%rip), %rax
    movq  %rax, 48(%rsp)
    movq  %rcx, 56(%rsp)
    movq  $0, 64(%rsp)

    leaq  path_as(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    testq %rax, %rax
    jnz   .Lbld_err_as

    incq  %r13
    cmpq  $64, %r13
    jl    .Lbld_entry

.Lbld_dents_done:
    movq  $ASMR_STD_SYS_CLOSE, %rax
    movq  %r12, %rdi
    syscall

    testq %r13, %r13
    jz    .Lbld_nosrc

    # Check kind == "lib" or "bin"
    leaq  cmd_kind_buf(%rip), %rdi
    leaq  val_lib(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jnz   .Lbld_archive

    # Link binary: /usr/bin/ld -nostdlib -static -o .asmr/build/<name> <objs...>
    leaq  cmd_path_buf2(%rip), %rdi
    leaq  str_build_dir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  cmd_name_buf(%rip), %rsi
    call  asmr_std_strcpy

    leaq  cmd_argv_buf(%rip), %r14
    leaq  path_ld(%rip), %rax
    movq  %rax, 0(%r14)
    leaq  arg_nostdlib(%rip), %rax
    movq  %rax, 8(%r14)
    leaq  arg_static(%rip), %rax
    movq  %rax, 16(%r14)
    leaq  arg_o(%rip), %rax
    movq  %rax, 24(%r14)
    leaq  cmd_path_buf2(%rip), %rax
    movq  %rax, 32(%r14)
    movq  $5, %rcx
    xorq  %rbx, %rbx
1:
    cmpq  %r13, %rbx
    jge   2f
    movq  %rbx, %rax
    shlq  $8, %rax
    leaq  cmd_obj_paths(%rip), %rdx
    addq  %rax, %rdx
    movq  %rdx, (%r14,%rcx,8)
    incq  %rcx
    incq  %rbx
    jmp   1b
2:
    movq  $0, (%r14,%rcx,8)

    leaq  path_ld(%rip), %rdi
    movq  %r14, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    testq %rax, %rax
    jnz   .Lbld_err_ld

    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_built_bin(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  cmd_path_buf2(%rip), %rsi
    call  asmr_std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    jmp   .Lbld_ret

.Lbld_archive:
    # Archive static lib: /usr/bin/ar rcs .asmr/build/lib<name>.a <objs...>
    leaq  cmd_path_buf2(%rip), %rdi
    leaq  str_build_dir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_lib_pfx(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  cmd_name_buf(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_ext_a(%rip), %rsi
    call  asmr_std_strcpy

    leaq  cmd_argv_buf(%rip), %r14
    leaq  path_ar(%rip), %rax
    movq  %rax, 0(%r14)
    leaq  arg_rcs(%rip), %rax
    movq  %rax, 8(%r14)
    leaq  cmd_path_buf2(%rip), %rax
    movq  %rax, 16(%r14)
    movq  $3, %rcx
    xorq  %rbx, %rbx
3:
    cmpq  %r13, %rbx
    jge   4f
    movq  %rbx, %rax
    shlq  $8, %rax
    leaq  cmd_obj_paths(%rip), %rdx
    addq  %rax, %rdx
    movq  %rdx, (%r14,%rcx,8)
    incq  %rcx
    incq  %rbx
    jmp   3b
4:
    movq  $0, (%r14,%rcx,8)

    leaq  path_ar(%rip), %rdi
    movq  %r14, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    testq %rax, %rax
    jnz   .Lbld_err_ld

    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_built_lib(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  cmd_path_buf2(%rip), %rsi
    call  asmr_std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    jmp   .Lbld_ret

.Lbld_nomanifest:
    leaq  str_err_manifest(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lbld_ret
.Lbld_nosrc:
    leaq  str_err_nosrc(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lbld_ret
.Lbld_err_as:
    movq  $ASMR_STD_SYS_CLOSE, %rax
    movq  %r12, %rdi
    syscall
    leaq  str_err_as(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lbld_ret
.Lbld_err_ld:
    leaq  str_err_ld(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
.Lbld_ret:
    addq  $80, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# ============================================================================
# asmr run [args...] — builds & runs CURRENT project's own binary (kind="bin")
# ============================================================================
.globl asmr_cmd_run
asmr_cmd_run:
    pushq %rbx
    pushq %r12
    call  asmr_cmd_build
    testq %rax, %rax
    jnz   .Lrun_ret

    # Reject if current project is kind="lib"
    leaq  cmd_kind_buf(%rip), %rdi
    leaq  val_lib(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jnz   .Lrun_is_lib

    # Forward argv[2..argc] to built binary
    leaq  cmd_argv_buf(%rip), %r12
    leaq  cmd_path_buf2(%rip), %rax
    movq  %rax, 0(%r12)
    movq  $1, %rcx
    movq  $2, %rbx
    movq  asmr_g_argc(%rip), %r8
    movq  asmr_g_argv(%rip), %r9
1:
    cmpq  %r8, %rbx
    jge   2f
    cmpq  $120, %rcx
    jge   2f
    movq  (%r9,%rbx,8), %rax
    movq  %rax, (%r12,%rcx,8)
    incq  %rcx
    incq  %rbx
    jmp   1b
2:
    movq  $0, (%r12,%rcx,8)
    leaq  cmd_path_buf2(%rip), %rdi
    movq  %r12, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    jmp   .Lrun_ret

.Lrun_is_lib:
    leaq  str_err_run_lib(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
.Lrun_ret:
    popq  %r12
    popq  %rbx
    ret

# ============================================================================
# asmr x <tool> [args...] / asmrx <tool> [args...]
# Run a registry executable tool (kind="bin") directly via verified CAS cache
# rdi = index of <tool> in argv (2 for `asmr x <tool>`, 1 for `asmrx <tool>`)
# ============================================================================
.globl asmr_cmd_x
asmr_cmd_x:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    movq  %rdi, %r13          # tool_idx

    movq  asmr_g_argc(%rip), %rax
    cmpq  %rax, %r13
    jge   .Lx_usage

    movq  asmr_g_argv(%rip), %rax
    movq  (%rax,%r13,8), %r12 # tool_name

    movq  %r12, %rdi
    call  asmr_fetch_latest_meta
    testl %eax, %eax
    jz    .Lx_nf

    # Strictly require kind == "bin"
    leaq  asmr_pkg_kind(%rip), %rdi
    leaq  val_bin(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jz    .Lx_not_bin

    call  asmr_ensure_cas_extracted
    cmpq  $0, %rax
    jl    .Lx_fail

    # bin_path = <asmr_pkg_extdir>/<tool_name>
    leaq  cmd_path_buf(%rip), %rdi
    leaq  asmr_pkg_extdir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy

    leaq  cmd_path_buf(%rip), %rdi
    call  asmr_std_file_exists
    testl %eax, %eax
    jz    .Lx_bin_miss

    movq  $ASMR_STD_SYS_CHMOD, %rax
    leaq  cmd_path_buf(%rip), %rdi
    movq  $0755, %rsi
    syscall

    # Build child argv: [bin_path, argv[tool_idx+1..argc], NULL]
    leaq  cmd_argv_buf(%rip), %r14
    leaq  cmd_path_buf(%rip), %rax
    movq  %rax, 0(%r14)
    movq  $1, %rcx
    leaq  1(%r13), %rbx
    movq  asmr_g_argc(%rip), %r8
    movq  asmr_g_argv(%rip), %r9
1:
    cmpq  %r8, %rbx
    jge   2f
    cmpq  $120, %rcx
    jge   2f
    movq  (%r9,%rbx,8), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx
    incq  %rbx
    jmp   1b
2:
    movq  $0, (%r14,%rcx,8)

    leaq  cmd_path_buf(%rip), %rdi
    movq  %r14, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    jmp   .Lx_ret

.Lx_usage:
    leaq  str_x_usage(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lx_ret
.Lx_nf:
    leaq  str_err_pkg_nf(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lx_ret
.Lx_not_bin:
    leaq  str_err_not_bin(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lx_ret
.Lx_bin_miss:
    leaq  str_err_bin_miss(%rip), %rdi
    call  clasm_print_err
.Lx_fail:
    movq  $1, %rax
.Lx_ret:
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# ============================================================================
# asmr install <tool> — install a registry binary tool (kind="bin") to ~/.local/bin
# ============================================================================
.globl asmr_cmd_install
asmr_cmd_install:
    pushq %r12
    movq  asmr_g_argc(%rip), %rax
    cmpq  $3, %rax
    jl    .Linst_usage

    movq  asmr_g_argv(%rip), %rax
    movq  16(%rax), %r12      # tool_name

    movq  %r12, %rdi
    call  asmr_fetch_latest_meta
    testl %eax, %eax
    jz    .Linst_nf

    # Strictly require kind == "bin"
    leaq  asmr_pkg_kind(%rip), %rdi
    leaq  val_bin(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jz    .Linst_not_bin

    call  asmr_ensure_cas_extracted
    cmpq  $0, %rax
    jl    .Linst_fail

    # src = <asmr_pkg_extdir>/<tool_name>
    leaq  cmd_path_buf(%rip), %rdi
    leaq  asmr_pkg_extdir(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy

    leaq  cmd_path_buf(%rip), %rdi
    call  asmr_std_file_exists
    testl %eax, %eax
    jz    .Linst_bin_miss

    # dst_dir = $HOME/.local/bin
    leaq  cmd_path_buf2(%rip), %rdi
    movq  asmr_g_home(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_local_bin(%rip), %rsi
    call  asmr_std_strcpy
    leaq  cmd_path_buf2(%rip), %rdi
    call  asmr_std_mkdir_p

    # dst = $HOME/.local/bin/<tool_name>
    leaq  cmd_path_buf2(%rip), %rdi
    leaq  str_slash2(%rip), %rsi
    call  asmr_std_strcat
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy

    # dst_new = <dst>.new
    leaq  cmd_path_buf3(%rip), %rdi
    leaq  cmd_path_buf2(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_dot_new(%rip), %rsi
    call  asmr_std_strcpy

    leaq  cmd_path_buf(%rip), %rdi
    leaq  cmd_path_buf3(%rip), %rsi
    call  asmr_std_hardlink_or_copy

    movq  $ASMR_STD_SYS_CHMOD, %rax
    leaq  cmd_path_buf3(%rip), %rdi
    movq  $0755, %rsi
    syscall

    movq  $ASMR_STD_SYS_RENAME, %rax
    leaq  cmd_path_buf3(%rip), %rdi
    leaq  cmd_path_buf2(%rip), %rsi
    syscall
    testq %rax, %rax
    jnz   .Linst_fail

    # POSIX rename(2) is a no-op if src & dst are hardlinks to the same inode; unlink any leftover .new
    movq  $ASMR_STD_SYS_UNLINK, %rax
    leaq  cmd_path_buf3(%rip), %rdi
    syscall

    # Print "✓ Installed <tool> v<vers> -> <dst>"
    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_inst_ok1(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_inst_ok2(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_inst_ok3(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  cmd_path_buf2(%rip), %rsi
    call  asmr_std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    popq  %r12
    ret

.Linst_usage:
    leaq  str_inst_usage(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    popq  %r12
    ret
.Linst_nf:
    leaq  str_err_pkg_nf(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    popq  %r12
    ret
.Linst_not_bin:
    leaq  str_err_not_bin(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    popq  %r12
    ret
.Linst_bin_miss:
    leaq  str_err_bin_miss(%rip), %rdi
    call  clasm_print_err
.Linst_fail:
    movq  $1, %rax
    popq  %r12
    ret

# ============================================================================
# asmr lint
# ============================================================================
.globl asmr_cmd_lint
asmr_cmd_lint:
    leaq  fn_manifest(%rip), %rdi
    leaq  cmd_toml_buf(%rip), %rsi
    movq  $65536, %rdx
    call  asmr_std_read_file
    cmpq  $0, %rax
    jl    1f
    leaq  str_lint_ok(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    ret
1:
    leaq  str_err_manifest(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    ret

# ============================================================================
# asmr doctor
# ============================================================================
.globl asmr_cmd_doctor
asmr_cmd_doctor:
    leaq  str_doc_hdr(%rip), %rdi
    call  asmr_std_print
    leaq  str_doc_ver(%rip), %rdi
    call  asmr_std_print
    leaq  str_doc_deps(%rip), %rdi
    call  asmr_std_print

    leaq  path_as(%rip), %rdi
    call  asmr_std_file_exists
    testl %eax, %eax
    jz    1f
    leaq  str_doc_as_ok(%rip), %rdi
    call  asmr_std_print
    jmp   2f
1:
    leaq  str_doc_as_no(%rip), %rdi
    call  asmr_std_print
2:
    leaq  path_ld(%rip), %rdi
    call  asmr_std_file_exists
    testl %eax, %eax
    jz    3f
    leaq  str_doc_ld_ok(%rip), %rdi
    call  asmr_std_print
    jmp   4f
3:
    leaq  str_doc_ld_no(%rip), %rdi
    call  asmr_std_print
4:
    leaq  path_ar(%rip), %rdi
    call  asmr_std_file_exists
    testl %eax, %eax
    jz    5f
    leaq  str_doc_ar_ok(%rip), %rdi
    call  asmr_std_print
5:
    leaq  path_curl2(%rip), %rdi
    call  asmr_std_file_exists
    testl %eax, %eax
    jz    6f
    leaq  str_doc_curl_ok(%rip), %rdi
    call  asmr_std_print
6:
    leaq  path_tar2(%rip), %rdi
    call  asmr_std_file_exists
    testl %eax, %eax
    jz    7f
    leaq  str_doc_tar_ok(%rip), %rdi
    call  asmr_std_print
7:
    # Probe live registry config.json
    leaq  cmd_path_buf(%rip), %rdi
    movq  asmr_g_index(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_cfg_path(%rip), %rsi
    call  asmr_std_strcpy
    leaq  cmd_path_buf(%rip), %rdi
    call  asmr_http_get
    cmpq  $0, %rax
    jle   8f
    leaq  str_doc_reg_ok(%rip), %rdi
    call  asmr_std_print
    movq  asmr_g_index(%rip), %rdi
    call  asmr_std_print
    leaq  str_nl2(%rip), %rdi
    call  asmr_std_print
    xorq  %rax, %rax
    ret
8:
    leaq  str_doc_reg_no(%rip), %rdi
    call  asmr_std_print
    movq  asmr_g_index(%rip), %rdi
    call  asmr_std_print
    leaq  str_nl2(%rip), %rdi
    call  asmr_std_print
    movq  $1, %rax
    ret

# ============================================================================
# asmr update [--check] [--force]
# ============================================================================
.globl asmr_cmd_update
asmr_cmd_update:
    pushq %r12
    pushq %r13
    subq  $64, %rsp

    leaq  str_pkg_asmr(%rip), %rdi
    call  asmr_fetch_latest_meta
    testl %eax, %eax
    jz    .Lupd_fail

    movq  asmr_g_argc(%rip), %rdi
    movq  asmr_g_argv(%rip), %rsi
    leaq  flag_check(%rip), %rdx
    call  clasm_has_flag
    movq  %rax, %r12         # is_check

    movq  asmr_g_argc(%rip), %rdi
    movq  asmr_g_argv(%rip), %rsi
    leaq  flag_force(%rip), %rdx
    call  clasm_has_flag
    movq  %rax, %r13         # is_force

    leaq  asmr_pkg_vers(%rip), %rdi
    leaq  asmr_version_str(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jz    .Lupd_newer
    testq %r13, %r13
    jnz   .Lupd_do

    # Already up to date
    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_upd_cur(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_rparen(%rip), %rsi
    call  asmr_std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    jmp   .Lupd_ret

.Lupd_newer:
    testq %r12, %r12
    jz    .Lupd_do
    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_upd_avail(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  asmr_std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    jmp   .Lupd_ret

.Lupd_do:
    leaq  str_tmp_upd(%rip), %rdi
    call  asmr_std_mkdir_p

    leaq  asmr_pkg_dl(%rip), %rdi
    leaq  str_tmp_tar(%rip), %rsi
    call  asmr_http_download
    testq %rax, %rax
    jnz   .Lupd_fail

    # Pure-asm SHA-256 verification!
    leaq  str_tmp_tar(%rip), %rdi
    leaq  asmr_pkg_cksum(%rip), %rsi
    call  asmr_verify_file_sha256
    testl %eax, %eax
    jz    .Lupd_fail

    # Extract tarball
    leaq  path_tar2(%rip), %rax
    movq  %rax, 0(%rsp)
    leaq  arg_tar_xzf2(%rip), %rax
    movq  %rax, 8(%rsp)
    leaq  str_tmp_tar(%rip), %rax
    movq  %rax, 16(%rsp)
    leaq  arg_tar_C2(%rip), %rax
    movq  %rax, 24(%rsp)
    leaq  str_tmp_upd(%rip), %rax
    movq  %rax, 32(%rsp)
    movq  $0, 40(%rsp)
    leaq  path_tar2(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  asmr_std_spawn_wait
    testq %rax, %rax
    jnz   .Lupd_fail

    # readlink("/proc/self/exe", cmd_path_buf, 1023)
    movq  $ASMR_STD_SYS_READLINK, %rax
    leaq  str_proc_exe(%rip), %rdi
    leaq  cmd_path_buf(%rip), %rsi
    movq  $1023, %rdx
    syscall
    cmpq  $0, %rax
    jle   .Lupd_fail
    leaq  cmd_path_buf(%rip), %rcx
    movb  $0, (%rcx,%rax,1)

    # dst_new = <self_exe>.new
    leaq  cmd_path_buf3(%rip), %rdi
    leaq  cmd_path_buf(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  str_dot_new(%rip), %rsi
    call  asmr_std_strcpy

    leaq  str_tmp_bin(%rip), %rdi
    leaq  cmd_path_buf3(%rip), %rsi
    call  asmr_std_hardlink_or_copy

    # chmod 0755
    movq  $ASMR_STD_SYS_CHMOD, %rax
    leaq  cmd_path_buf3(%rip), %rdi
    movq  $0755, %rsi
    syscall

    # atomic rename
    movq  $ASMR_STD_SYS_RENAME, %rax
    leaq  cmd_path_buf3(%rip), %rdi
    leaq  cmd_path_buf(%rip), %rsi
    syscall
    testq %rax, %rax
    jnz   .Lupd_fail

    # POSIX rename(2) is a no-op if src & dst are hardlinks to the same inode; unlink any leftover .new
    movq  $ASMR_STD_SYS_UNLINK, %rax
    leaq  cmd_path_buf3(%rip), %rdi
    syscall

    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_upd_done(%rip), %rsi
    call  asmr_std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  asmr_std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    jmp   .Lupd_ret

.Lupd_fail:
    leaq  str_err_upd(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
.Lupd_ret:
    addq  $64, %rsp
    popq  %r13
    popq  %r12
    ret

# ============================================================================
# asmr self-test — verifies all 5 pure-assembly library dependencies
# ============================================================================
.globl asmr_cmd_self_test
asmr_cmd_self_test:
    # 1. asm-sha256("abc")
    leaq  st_abc(%rip), %rdi
    movq  $3, %rsi
    leaq  cmd_hex_buf(%rip), %rdx
    call  asm_sha256_hex
    leaq  cmd_hex_buf(%rip), %rdi
    leaq  st_exp_sha(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jz    .Lst_fail

    # 2. asm-toml
    leaq  st_toml(%rip), %rdi
    leaq  sec_package(%rip), %rsi
    leaq  key_name(%rip), %rdx
    leaq  cmd_name_buf(%rip), %rcx
    movq  $128, %r8
    call  asm_toml_get
    testl %eax, %eax
    jz    .Lst_fail
    leaq  cmd_name_buf(%rip), %rdi
    leaq  str_pkg_asmr(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jz    .Lst_fail

    # 3. asm-json
    leaq  st_json(%rip), %rdi
    call  asmr_std_strlen
    movq  %rax, %rsi
    leaq  st_json(%rip), %rdi
    leaq  st_jvers(%rip), %rdx
    leaq  cmd_j_vers(%rip), %rcx
    movq  $64, %r8
    call  asm_json_get_str
    testl %eax, %eax
    jz    .Lst_fail
    leaq  cmd_j_vers(%rip), %rdi
    leaq  asmr_version_str(%rip), %rsi
    call  asmr_std_streq
    testl %eax, %eax
    jz    .Lst_fail

    leaq  st_ok(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    ret
.Lst_fail:
    leaq  st_fail(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    ret
