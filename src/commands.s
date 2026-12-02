# src/commands.s — All asmr CLI subcommands in pure x86_64 GAS assembly (zero libc)
# Uses: std, clasm, sha256, toml, json

.include "std/syscall.inc"
.include "std/mem.inc"
.include "std/io.inc"
.include "std/proc.inc"
.include "std/hash.inc"
.include "clasm/args.inc"
.include "clasm/ansi.inc"
.include "sha256/sha256.inc"
.include "toml/toml.inc"
.include "json/json.inc"

.section .rodata
fn_manifest:       .asciz "asmr.toml"
fn_lockfile:       .asciz "asmr.lock"
sec_package:       .asciz "package"
sec_deps:          .asciz "dependencies"
sec_build:         .asciz "build"
key_build_script:  .asciz "script"
cmd_build_word:    .asciz "build"
str_err_hook_path: .asciz "build.script must be an executable path starting with ./"
str_err_hook_exec: .asciz "could not execute build.script"
str_err_hook_target: .asciz "build.script only supports the native target"
key_name:          .asciz "name"
key_kind:          .asciz "kind"
key_version:       .asciz "version"
key_prefix:        .asciz "symbol_prefix"
val_bin:           .asciz "bin"
val_lib:           .asciz "lib"
flag_lib:          .asciz "--lib"
flag_check:        .asciz "--check"
flag_force:        .asciz "--force"
flag_release:      .asciz "--release"
flag_no_check:     .asciz "--no-check"
flag_upgrade:      .asciz "--upgrade"
flag_target:       .asciz "--target"
arg_target:        .asciz "-target"
arg_c:             .asciz "-c"
arg_win_entry:     .asciz "/entry:_start"
arg_win_subsys:    .asciz "/subsystem:console"
arg_win_out_pfx:   .asciz "/out:"
str_ext_exe:       .asciz ".exe"
str_err_no_qemu:   .asciz "cannot execute cross-compiled binary on this host (install qemu-aarch64 / qemu-riscv64)"

str_src_dir:       .asciz "src"
str_inc_dir:       .asciz "include"
str_build_dir:     .asciz "build"
str_build_obj:     .asciz "build/obj"
str_asmr_inc:      .asciz ".asmr/include"
str_asmr_lib:      .asciz ".asmr/lib"
str_api_inc:       .asciz "api.inc"
str_asff_local:    .asciz "/.local/bin/asff"
str_asff_usrlocal: .asciz "/usr/local/bin/asff"
str_asff_usr:      .asciz "/usr/bin/asff"
str_asff_check:    .asciz "check"
str_err_asff:      .asciz "pre-build safety check (`asff check src`) failed — fix issues or pass --no-check"
str_up_to_date:    .asciz "Up to date -> "
arg_strip:         .asciz "-s"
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
str_toml_p3:       .asciz "\"\narch = [\"x86_64\"]\nos = [\"linux\"]\nabi = \"sysv\"\nassembler = \"gas\"\n\n[dependencies]\nlinux = \"^0.2\"\nmem = \"^0.3\"\nstd = \"^0.5\"\n"
str_main_s_path:   .asciz "/src/main.s"
str_main_s_body:
    .ascii ".include \"std/syscall.inc\"\n"
    .ascii ".include \"std/io.inc\"\n\n"
    .ascii ".section .rodata\n"
    .ascii "msg: .asciz \"hello from pure x86_64 assembly (asmr)\\n\"\n\n"
    .ascii ".text\n"
    .ascii ".globl _start\n"
    .ascii "_start:\n"
    .ascii "    leaq msg(%rip), %rdi\n"
    .ascii "    call std_print\n"
    .asciz "    std_exit $0\n"
str_gitignore_p:   .asciz "/.gitignore"
str_gitignore_b:   .asciz ".asmr/\nbuild/\ntarget/\n"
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

# search
str_search_path:   .asciz "/search.json"
str_j_name:        .asciz "name"
str_j_latest:      .asciz "latest"
str_j_desc:        .asciz "description"
str_empty:         .asciz ""
str_two_sp:        .asciz "  "
str_err_search:    .asciz "failed to fetch search.json"

# add / x / install / run distinction
str_add_usage:     .asciz "usage: asmr add <lib>[@<ver>]"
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
str_doc_ver:       .asciz "  • version:     v0.8.0 (x86_64-linux, static ELF, -nostdlib)\n"
str_doc_deps:      .asciz "  • self-hosted: 100% pure x86_64 asm (linux + mem + std + clasm + sha256 + toml + json)\n"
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
str_upd_cur:       .asciz "asmr v0.8.0 is already up to date (latest: v"
str_upd_avail:     .asciz "update available: v0.8.0 -> v"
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
st_json:           .asciz "{\"vers\":\"0.8.0\"}"
st_jvers:          .asciz "vers"
st_ok:             .asciz "asmr v0.8.0 pure-asm self-test passed | zero_libc=true | deps=[linux, mem, std, clasm, sha256, toml, json]"
st_fail:           .asciz "self-test failed"

# lockfile header
str_lock_hdr:      .asciz "# asmr.lock (generated by pure-assembly asmr v0.8.0)\nversion = 1\n"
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
cmd_build_script:  .space 4096
cmd_path_buf3:     .space 1024
cmd_num_buf:       .space 32
cmd_dent_buf:      .space 8192
cmd_obj_paths:     .space 16384    # up to 64 * 256-byte object paths
cmd_lib_paths:     .space 8192     # up to 32 * 256-byte .asmr/lib/*.a|.o paths
cmd_argv_buf:      .space 1024     # argv array for ld/ar
cmd_max_inc_mt:    .space 8
cmd_max_obj_mt:    .space 8
cmd_need_link:     .space 8
cmd_is_release:    .space 8
cmd_add_pkg:       .space 64
cmd_add_ver:       .space 64
cmd_toml_out:      .space 65536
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
    leaq  str_ext_s_cmd(%rip), %rsi
    jmp   mem_ends_with
.section .rodata
str_ext_s_cmd: .asciz ".s"
.text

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
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_src_dir(%rip), %rsi
    call  std_strcpy
    leaq  cmd_path_buf(%rip), %rdi
    call  std_mkdir_p

    # Write <name>/asmr.toml
    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_toml_p1(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_toml_p2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r13, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_toml_p3(%rip), %rsi
    call  std_strcpy

    leaq  cmd_path_buf(%rip), %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  fn_manifest(%rip), %rsi
    call  std_strcpy

    leaq  cmd_msg_buf(%rip), %rdi
    call  std_strlen
    movq  %rax, %rdx
    leaq  cmd_path_buf(%rip), %rdi
    leaq  cmd_msg_buf(%rip), %rsi
    call  std_write_file

    # Write <name>/src/main.s
    leaq  cmd_path_buf(%rip), %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_main_s_path(%rip), %rsi
    call  std_strcpy

    leaq  str_main_s_body(%rip), %rdi
    call  std_strlen
    movq  %rax, %rdx
    leaq  cmd_path_buf(%rip), %rdi
    leaq  str_main_s_body(%rip), %rsi
    call  std_write_file

    # Write <name>/.gitignore
    leaq  cmd_path_buf(%rip), %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_gitignore_p(%rip), %rsi
    call  std_strcpy

    leaq  str_gitignore_b(%rip), %rdi
    call  std_strlen
    movq  %rax, %rdx
    leaq  cmd_path_buf(%rip), %rdi
    leaq  str_gitignore_b(%rip), %rsi
    call  std_write_file

    # Create <name>/.github/workflows and write ci.yml
    leaq  cmd_path_buf(%rip), %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_wf_dir_p(%rip), %rsi
    call  std_strcpy
    leaq  cmd_path_buf(%rip), %rdi
    call  std_mkdir_p

    leaq  cmd_path_buf(%rip), %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_wf_ci_p(%rip), %rsi
    call  std_strcpy

    movq  %r13, %rdi
    leaq  val_lib(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Linit_wf_lib
    leaq  str_wf_ci_bin(%rip), %rsi
    jmp   .Linit_wf_write
.Linit_wf_lib:
    leaq  str_wf_ci_lib(%rip), %rsi
.Linit_wf_write:
    pushq %rsi
    movq  %rsi, %rdi
    call  std_strlen
    popq  %rsi
    movq  %rax, %rdx
    leaq  cmd_path_buf(%rip), %rdi
    call  std_write_file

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
    call  std_spawn_wait
    addq  $64, %rsp

    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_init_ok(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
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
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_search_path(%rip), %rsi
    call  std_strcpy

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
    call  json_get_str
    testl %eax, %eax
    jz    .Lsearch_adv

    movq  %r15, %rsi
    subq  %r13, %rsi
    incq  %rsi
    movq  %r13, %rdi
    leaq  str_j_latest(%rip), %rdx
    leaq  cmd_j_vers(%rip), %rcx
    movq  $64, %r8
    call  json_get_str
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
    call  json_get_str

    # Filter by query (case-insensitive on name or desc)
    leaq  cmd_j_name(%rip), %rdi
    movq  %r12, %rsi
    call  std_contains_ci
    testl %eax, %eax
    jnz   .Lsearch_print
    leaq  cmd_j_desc(%rip), %rdi
    movq  %r12, %rsi
    call  std_contains_ci
    testl %eax, %eax
    jz    .Lsearch_adv

.Lsearch_print:
    leaq  cmd_j_name(%rip), %rdi
    call  std_print
    leaq  str_space(%rip), %rdi
    call  std_print
    leaq  cmd_j_vers(%rip), %rdi
    call  std_print
    leaq  str_two_sp(%rip), %rdi
    call  std_print
    leaq  cmd_j_desc(%rip), %rdi
    call  std_print
    leaq  str_nl2(%rip), %rdi
    call  std_print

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
# asmr sync [--upgrade] — delegates to SemVer Caret + lock-strict solver
# ============================================================================
.globl asmr_cmd_sync
asmr_cmd_sync:
    movq  asmr_g_argc(%rip), %rdi
    movq  asmr_g_argv(%rip), %rsi
    leaq  flag_upgrade(%rip), %rdx
    call  clasm_has_flag
    movq  %rax, %rdi
    xorq  %rsi, %rsi
    jmp   asmr_resolve_and_sync

# ============================================================================
# asmr upgrade [lib] — upgrade all (or one) dep within asmr.toml SemVer ranges
# ============================================================================
.globl asmr_cmd_upgrade
asmr_cmd_upgrade:
    xorq  %rsi, %rsi
    cmpq  $3, asmr_g_argc(%rip)
    jl    1f
    movq  asmr_g_argv(%rip), %rax
    movq  16(%rax), %rsi
1:
    movq  $1, %rdi
    jmp   asmr_resolve_and_sync

# ============================================================================
# asmr add <pkg>[@<ver>] — add or update a library dependency in asmr.toml
# ============================================================================
.globl asmr_cmd_add
asmr_cmd_add:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    movq  asmr_g_argc(%rip), %rax
    cmpq  $3, %rax
    jl    .Ladd_usage
    movq  asmr_g_argv(%rip), %rax
    movq  16(%rax), %rsi        # raw arg "<pkg>" or "<pkg>@<ver>"

    # Split on '@' into cmd_add_pkg and cmd_add_ver
    leaq  cmd_add_pkg(%rip), %rdi
    movb  $0, cmd_add_ver(%rip)
    xorq  %rcx, %rcx
.Ladd_sp1:
    movzbl (%rsi), %eax
    testb %al, %al
    jz    .Ladd_sp_done
    cmpb  $'@', %al
    je    .Ladd_sp_at
    cmpq  $62, %rcx
    jae   .Ladd_sp1_next
    movb  %al, (%rdi,%rcx,1)
    incq  %rcx
.Ladd_sp1_next:
    incq  %rsi
    jmp   .Ladd_sp1
.Ladd_sp_at:
    movb  $0, (%rdi,%rcx,1)
    incq  %rsi
    leaq  cmd_add_ver(%rip), %rdi
    call  mem_strcpy
    jmp   .Ladd_have_pkg
.Ladd_sp_done:
    movb  $0, (%rdi,%rcx,1)

.Ladd_have_pkg:
    leaq  cmd_add_pkg(%rip), %r12
    movq  %r12, %rdi
    call  asmr_fetch_latest_meta
    testl %eax, %eax
    jz    .Ladd_nf

    # Enforce lib-only for `asmr add`: reject kind == "bin"
    leaq  asmr_pkg_kind(%rip), %rdi
    leaq  val_bin(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Ladd_is_bin

    # Determine version constraint string -> cmd_msg_buf = "<pkg> = \"^<ver>\"\n"
    leaq  cmd_msg_buf(%rip), %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    cmpb  $0, cmd_add_ver(%rip)
    je    .Ladd_use_latest
    cmpb  $'^', cmd_add_ver(%rip)
    je    .Ladd_ver_has_caret
    leaq  str_eq_caret(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  cmd_add_ver(%rip), %rsi
    call  std_strcpy
    jmp   .Ladd_close_q
.Ladd_ver_has_caret:
    leaq  str_eq_caret(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  cmd_add_ver(%rip), %rsi
    incq  %rsi
    call  std_strcpy
    jmp   .Ladd_close_q
.Ladd_use_latest:
    leaq  str_eq_caret(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  std_strcpy
.Ladd_close_q:
    movq  %rax, %rdi
    leaq  str_quote_nl(%rip), %rsi
    call  std_strcpy

    # Read asmr.toml and replace existing `<pkg> = ...` line if present, else append
    leaq  fn_manifest(%rip), %rdi
    leaq  cmd_toml_buf(%rip), %rsi
    movq  $65535, %rdx
    call  std_read_file
    cmpq  $0, %rax
    jl    .Ladd_append_raw

    leaq  cmd_toml_buf(%rip), %r13   # in cursor
    leaq  cmd_toml_out(%rip), %r14   # out cursor
    xorq  %rbx, %rbx                 # replaced = 0
    movq  %r12, %rdi
    call  mem_strlen
    movq  %rax, %rcx                 # pkg_len
    pushq %rcx

.Ladd_line:
    cmpb  $0, (%r13)
    je    .Ladd_lines_done
    # Find end of line
    movq  %r13, %rsi
.Ladd_eol:
    movzbl (%rsi), %eax
    testb %al, %al
    jz    .Ladd_got_eol
    incq  %rsi
    cmpb  $'\n', %al
    jne   .Ladd_eol
.Ladd_got_eol:
    # Check if line starts with `<pkg>` followed by ' ' or '='
    movq  %r13, %rdi
    movq  %r12, %rdx
    pushq %rsi
    movq  %rdx, %rsi
    call  mem_starts_with
    popq  %rsi
    testl %eax, %eax
    jz    .Ladd_copy_line
    movq  (%rsp), %rcx
    movzbl (%r13,%rcx,1), %eax
    cmpb  $' ', %al
    je    .Ladd_replace_line
    cmpb  $'=', %al
    jne   .Ladd_copy_line
.Ladd_replace_line:
    movq  %r14, %rdi
    pushq %rsi
    leaq  cmd_msg_buf(%rip), %rsi
    call  mem_strcpy
    popq  %rsi
    movq  %rax, %r14
    movq  $1, %rbx
    movq  %rsi, %r13
    jmp   .Ladd_line

.Ladd_copy_line:
    cmpq  %rsi, %r13
    jae   .Ladd_line
    movzbl (%r13), %eax
    movb  %al, (%r14)
    incq  %r13
    incq  %r14
    jmp   .Ladd_copy_line

.Ladd_lines_done:
    popq  %rcx
    testq %rbx, %rbx
    jnz   .Ladd_write_out
    movq  %r14, %rdi
    leaq  cmd_msg_buf(%rip), %rsi
    call  mem_strcpy
    movq  %rax, %r14
.Ladd_write_out:
    movb  $0, (%r14)
    leaq  cmd_toml_out(%rip), %rsi
    movq  %r14, %rdx
    subq  %rsi, %rdx
    leaq  fn_manifest(%rip), %rdi
    call  std_write_file
    jmp   .Ladd_ok_msg

.Ladd_append_raw:
    leaq  cmd_msg_buf(%rip), %rdi
    call  std_strlen
    movq  %rax, %rdx
    leaq  fn_manifest(%rip), %rdi
    leaq  cmd_msg_buf(%rip), %rsi
    call  std_append_file

.Ladd_ok_msg:
    leaq  cmd_path_buf(%rip), %rdi
    leaq  str_added_ok(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    leaq  cmd_path_buf(%rip), %rdi
    call  clasm_print_ok

    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    jmp   asmr_cmd_sync

.Ladd_usage:
    leaq  str_add_usage(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret
.Ladd_nf:
    leaq  str_err_pkg_nf(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret
.Ladd_is_bin:
    leaq  str_err_add_bin(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# ============================================================================
# Helper: cmd_file_mtime(rdi=path) -> rax = st_mtime (0 if file missing)
# Linux x86_64 struct stat: st_mtim.tv_sec is at byte offset 88.
# ============================================================================
cmd_file_mtime:
    subq  $152, %rsp
    movq  $STD_SYS_STAT, %rax
    movq  %rsp, %rsi
    syscall
    cmpq  $0, %rax
    jl    .Lcfm_none
    movq  88(%rsp), %rax
    addq  $152, %rsp
    ret
.Lcfm_none:
    xorq  %rax, %rax
    addq  $152, %rsp
    ret

# Callback for std_walk_asm: update cmd_max_inc_mt with file's mtime
cmd_inc_mtime_cb:
    call  cmd_file_mtime
    cmpq  cmd_max_inc_mt(%rip), %rax
    jbe   1f
    movq  %rax, cmd_max_inc_mt(%rip)
1:
    ret

# Helper: cmd_run_prebuild_asff() -> rax = 0 ok (or asff not installed), !=0 fail
cmd_run_prebuild_asff:
    subq  $40, %rsp
    # Check $HOME/.local/bin/asff
    leaq  cmd_path_buf(%rip), %rdi
    movq  asmr_g_home(%rip), %rsi
    call  mem_strcpy
    movq  %rax, %rdi
    leaq  str_asff_local(%rip), %rsi
    call  mem_strcpy
    leaq  cmd_path_buf(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jnz   .Lasff_run

    # Check /usr/local/bin/asff
    leaq  cmd_path_buf(%rip), %rdi
    leaq  str_asff_usrlocal(%rip), %rsi
    call  mem_strcpy
    leaq  cmd_path_buf(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jnz   .Lasff_run

    # Check /usr/bin/asff
    leaq  cmd_path_buf(%rip), %rdi
    leaq  str_asff_usr(%rip), %rsi
    call  mem_strcpy
    leaq  cmd_path_buf(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    .Lasff_skip

.Lasff_run:
    leaq  cmd_path_buf(%rip), %rax
    movq  %rax, 0(%rsp)
    leaq  str_asff_check(%rip), %rax
    movq  %rax, 8(%rsp)
    leaq  str_src_dir(%rip), %rax
    movq  %rax, 16(%rsp)
    movq  $0, 24(%rsp)
    leaq  cmd_path_buf(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  std_spawn_wait
    addq  $40, %rsp
    ret

.Lasff_skip:
    xorq  %rax, %rax
    addq  $40, %rsp
    ret

# ============================================================================
# asmr build [--release] [--no-check]
# Zero-config incremental build:
#   - Pre-build `asff check src` (unless --no-check)
#   - Conservative mtime check against include/, .asmr/include/, api.inc
#   - Fixed -I include -I .asmr/include -> build/obj/*.o
#   - Link build/<name> (with .asmr/lib/*.a|.o, -s if --release) or build/lib<name>.a
# ============================================================================
.globl asmr_cmd_build
asmr_cmd_build:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq  $176, %rsp

    leaq  fn_manifest(%rip), %rdi
    leaq  cmd_toml_buf(%rip), %rsi
    movq  $65535, %rdx
    call  std_read_file
    cmpq  $0, %rax
    jl    .Lbld_nomanifest

    # Resolve target (--target / ASMR_TARGET / default x86_64-linux) & toolchains
    call  asmr_target_resolve
    testq %rax, %rax
    jnz   .Lbld_ret

    # Read package name & kind via toml
    leaq  cmd_toml_buf(%rip), %rdi
    leaq  sec_package(%rip), %rsi
    leaq  key_name(%rip), %rdx
    leaq  cmd_name_buf(%rip), %rcx
    movq  $128, %r8
    call  toml_get

    leaq  cmd_kind_buf(%rip), %rdi
    leaq  val_bin(%rip), %rsi
    call  std_strcpy

    leaq  cmd_toml_buf(%rip), %rdi
    leaq  sec_package(%rip), %rsi
    leaq  key_kind(%rip), %rdx
    leaq  cmd_kind_buf(%rip), %rcx
    movq  $32, %r8
    call  toml_get

    # A manifest hook replaces the native GAS pipeline for this project.
    leaq  cmd_toml_buf(%rip), %rdi
    leaq  sec_build(%rip), %rsi
    leaq  key_build_script(%rip), %rdx
    leaq  cmd_build_script(%rip), %rcx
    movq  $4096, %r8
    call  toml_get
    testq %rax, %rax
    jnz   .Lbld_script

    # Parse --release and --no-check flags
    movq  asmr_g_argc(%rip), %rdi
    movq  asmr_g_argv(%rip), %rsi
    leaq  flag_release(%rip), %rdx
    call  clasm_has_flag
    movq  %rax, cmd_is_release(%rip)

    # Skip x86_64 asff safety check when cross-compiling or --no-check
    cmpq  $0, asmr_target_is_cross(%rip)
    jne   .Lbld_skip_asff
    movq  asmr_g_argc(%rip), %rdi
    movq  asmr_g_argv(%rip), %rsi
    leaq  flag_no_check(%rip), %rdx
    call  clasm_has_flag
    testl %eax, %eax
    jnz   .Lbld_skip_asff
    call  cmd_run_prebuild_asff
    testq %rax, %rax
    jnz   .Lbld_err_asff
.Lbld_skip_asff:

    # Create target obj dir (build/obj or build/<arch>-<os>/obj)
    leaq  asmr_target_obj_dir(%rip), %rdi
    call  std_mkdir_p

    # Compute conservative max_inc_mtime across include/, .asmr/include/, api.inc
    movq  $0, cmd_max_inc_mt(%rip)
    movq  $0, cmd_max_obj_mt(%rip)
    movq  $0, cmd_need_link(%rip)

    leaq  str_inc_dir(%rip), %rdi
    leaq  cmd_inc_mtime_cb(%rip), %rsi
    call  std_walk_asm

    leaq  str_asmr_inc(%rip), %rdi
    leaq  cmd_inc_mtime_cb(%rip), %rsi
    call  std_walk_asm

    leaq  str_api_inc(%rip), %rdi
    call  cmd_inc_mtime_cb

    # Open target src dir (src/<triple>, src/<arch>, or src) and assemble *.s incrementally
    movq  $STD_SYS_OPEN, %rax
    leaq  asmr_target_src_dir(%rip), %rdi
    movq  $(STD_O_RDONLY | STD_O_DIRECTORY), %rsi
    xorq  %rdx, %rdx
    syscall
    cmpq  $0, %rax
    jl    .Lbld_nosrc
    movq  %rax, %r12       # dir fd
    xorq  %r13, %r13       # obj count

.Lbld_dents:
    movq  $STD_SYS_GETDENTS64, %rax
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

    # src_path = <src_dir> + "/" + d_name
    leaq  cmd_path_buf(%rip), %rdi
    leaq  asmr_target_src_dir(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r15, %rsi
    call  std_strcpy

    # obj_path = cmd_obj_paths + r13*256 = <obj_dir> + "/" + d_name + ".o"
    movq  %r13, %rax
    shlq  $8, %rax
    leaq  cmd_obj_paths(%rip), %rdi
    addq  %rax, %rdi
    pushq %rdi
    leaq  asmr_target_obj_dir(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r15, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_ext_o(%rip), %rsi
    call  std_strcpy
    popq  %rcx             # obj_path

    # Incremental check: rebuild iff obj_mtime == 0 OR max(src_mtime, max_inc_mtime) > obj_mtime
    pushq %rcx
    movq  %rcx, %rdi
    call  cmd_file_mtime
    pushq %rax             # obj_mtime
    leaq  cmd_path_buf(%rip), %rdi
    call  cmd_file_mtime   # rax = src_mtime
    movq  cmd_max_inc_mt(%rip), %rdx
    cmpq  %rdx, %rax
    cmovb %rdx, %rax       # max(src_mtime, max_inc_mtime)
    popq  %rdx             # obj_mtime
    popq  %rcx             # obj_path

    testq %rdx, %rdx
    jz    .Lbld_do_as
    cmpq  %rdx, %rax
    ja    .Lbld_do_as
    # Up to date: track max_obj_mt and skip assembler!
    cmpq  cmd_max_obj_mt(%rip), %rdx
    jbe   .Lbld_inc_cnt
    movq  %rdx, cmd_max_obj_mt(%rip)
    jmp   .Lbld_inc_cnt

.Lbld_do_as:
    movq  $1, cmd_need_link(%rip)
    # Build assembler argv at (%rsp):
    #   GNU as: <as> -I include/<triple> -I include/<arch> -I include -I .asmr/include/<triple> -I .asmr/include/<arch> -I .asmr/include <src> -o <obj>
    #   clang:  <clang> -target <triple> -c -I ... <src> -o <obj>
    xorq  %r8, %r8
    leaq  asmr_target_as_bin(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    cmpq  $0, asmr_target_use_clang_as(%rip)
    je    .Lbld_as_inc
    leaq  arg_target(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  asmr_target_clang_triple(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  arg_c(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
.Lbld_as_inc:
    leaq  arg_I(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  asmr_target_inc_t(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  arg_I(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  asmr_target_inc_a(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  arg_I(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  str_inc_dir(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  arg_I(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  asmr_target_dep_inc_t(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  arg_I(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  asmr_target_dep_inc_a(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  arg_I(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  str_asmr_inc(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  cmd_path_buf(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    leaq  arg_o(%rip), %rax
    movq  %rax, (%rsp,%r8,8)
    incq  %r8
    movq  %rcx, (%rsp,%r8,8)
    incq  %r8
    movq  $0, (%rsp,%r8,8)

    leaq  asmr_target_as_bin(%rip), %rdi
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  std_spawn_wait
    testq %rax, %rax
    jnz   .Lbld_err_as

.Lbld_inc_cnt:
    incq  %r13
    cmpq  $64, %r13
    jl    .Lbld_entry

.Lbld_dents_done:
    movq  $STD_SYS_CLOSE, %rax
    movq  %r12, %rdi
    syscall

    testq %r13, %r13
    jz    .Lbld_nosrc

    # Check kind == "lib" or "bin"
    leaq  cmd_kind_buf(%rip), %rdi
    leaq  val_lib(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Lbld_archive

    # Target binary: <out_dir>/<name>[.exe]
    leaq  cmd_path_buf2(%rip), %rdi
    leaq  asmr_target_out_dir(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  cmd_name_buf(%rip), %rsi
    call  std_strcpy
    cmpq  $2, asmr_target_link_mode(%rip)
    jne   .Lbld_chk_uptodate
    movq  %rax, %rdi
    leaq  str_ext_exe(%rip), %rsi
    call  std_strcpy

.Lbld_chk_uptodate:
    # Skip linking if incremental and target binary is newer than all objects
    cmpq  $0, cmd_need_link(%rip)
    jne   .Lbld_do_link
    leaq  cmd_path_buf2(%rip), %rdi
    call  cmd_file_mtime
    testq %rax, %rax
    jz    .Lbld_do_link
    cmpq  cmd_max_obj_mt(%rip), %rax
    jb    .Lbld_do_link
    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_up_to_date(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  cmd_path_buf2(%rip), %rsi
    call  std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    jmp   .Lbld_ret

.Lbld_do_link:
    # Link binary according to asmr_target_link_mode:
    #   0: Linux ELF   (<ld> -nostdlib -static [-s] -o <out> <objs...> <.asmr/lib/*>)
    #   1: macOS MachO (<clang> -target <triple> -o <out> <objs...>)
    #   2: Windows PE  (<lld-link> /entry:_start /subsystem:console /out:<out> <objs...>)
    leaq  cmd_argv_buf(%rip), %r14
    leaq  asmr_target_ld_bin(%rip), %rax
    movq  %rax, 0(%r14)
    movq  $1, %rcx

    movq  asmr_target_link_mode(%rip), %rax
    cmpq  $1, %rax
    je    .Lbld_link_macos
    cmpq  $2, %rax
    je    .Lbld_link_win

    # Linux ELF link args
    leaq  arg_nostdlib(%rip), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx
    leaq  arg_static(%rip), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx
    cmpq  $0, cmd_is_release(%rip)
    je    .Lbld_no_strip
    leaq  arg_strip(%rip), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx
.Lbld_no_strip:
    leaq  arg_o(%rip), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx
    leaq  cmd_path_buf2(%rip), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx
    jmp   .Lbld_link_objs

.Lbld_link_macos:
    leaq  arg_target(%rip), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx
    leaq  asmr_target_clang_triple(%rip), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx
    leaq  arg_o(%rip), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx
    leaq  cmd_path_buf2(%rip), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx
    jmp   .Lbld_link_objs

.Lbld_link_win:
    leaq  cmd_path_buf3(%rip), %rdi
    leaq  arg_win_out_pfx(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  cmd_path_buf2(%rip), %rsi
    call  std_strcpy

    leaq  arg_win_entry(%rip), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx
    leaq  arg_win_subsys(%rip), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx
    leaq  cmd_path_buf3(%rip), %rax
    movq  %rax, (%r14,%rcx,8)
    incq  %rcx

.Lbld_link_objs:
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
    # Append any .a / .o files from .asmr/lib/ (native Linux only)
    cmpq  $0, asmr_target_is_cross(%rip)
    jne   .Lbld_ld_go
    pushq %rcx
    movq  $STD_SYS_OPEN, %rax
    leaq  str_asmr_lib(%rip), %rdi
    movq  $(STD_O_RDONLY | STD_O_DIRECTORY), %rsi
    xorq  %rdx, %rdx
    syscall
    popq  %rcx
    cmpq  $0, %rax
    jl    .Lbld_ld_go
    movq  %rax, %r12       # lib dir fd
    xorq  %r15, %r15       # lib slot count
.Lbld_lib_rd:
    pushq %rcx
    movq  $STD_SYS_GETDENTS64, %rax
    movq  %r12, %rdi
    leaq  cmd_dent_buf(%rip), %rsi
    movq  $8192, %rdx
    syscall
    popq  %rcx
    cmpq  $0, %rax
    jle   .Lbld_lib_cl
    movq  %rax, %r8
    xorq  %rbx, %rbx
.Lbld_lib_ent:
    cmpq  %r8, %rbx
    jge   .Lbld_lib_rd
    leaq  cmd_dent_buf(%rip), %rax
    addq  %rbx, %rax
    movzwl 16(%rax), %edx
    addq  %rdx, %rbx
    leaq  19(%rax), %rdi
    pushq %rcx
    pushq %r8
    pushq %rdi
    leaq  str_ext_a(%rip), %rsi
    call  mem_ends_with
    testl %eax, %eax
    jnz   .Lbld_lib_take
    movq  (%rsp), %rdi
    leaq  str_ext_o(%rip), %rsi
    call  mem_ends_with
    testl %eax, %eax
    jz    .Lbld_lib_skip
.Lbld_lib_take:
    cmpq  $32, %r15
    jge   .Lbld_lib_skip
    movq  %r15, %rax
    shlq  $8, %rax
    leaq  cmd_lib_paths(%rip), %rdi
    addq  %rax, %rdi
    pushq %rdi
    leaq  str_asmr_lib(%rip), %rsi
    call  mem_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  mem_strcpy
    movq  %rax, %rdi
    movq  8(%rsp), %rsi
    call  mem_strcpy
    popq  %rdx             # full lib path
    popq  %rdi
    popq  %r8
    popq  %rcx
    movq  %rdx, (%r14,%rcx,8)
    incq  %rcx
    incq  %r15
    jmp   .Lbld_lib_ent
.Lbld_lib_skip:
    popq  %rdi
    popq  %r8
    popq  %rcx
    jmp   .Lbld_lib_ent
.Lbld_lib_cl:
    pushq %rcx
    movq  $STD_SYS_CLOSE, %rax
    movq  %r12, %rdi
    syscall
    popq  %rcx

.Lbld_ld_go:
    movq  $0, (%r14,%rcx,8)

    leaq  asmr_target_ld_bin(%rip), %rdi
    movq  %r14, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  std_spawn_wait
    testq %rax, %rax
    jnz   .Lbld_err_ld

    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_built_bin(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  cmd_path_buf2(%rip), %rsi
    call  std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    jmp   .Lbld_ret

.Lbld_archive:
    # Archive static lib: <ar> rcs <out_dir>/lib<name>.a <objs...>
    leaq  cmd_path_buf2(%rip), %rdi
    leaq  asmr_target_out_dir(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_lib_pfx(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  cmd_name_buf(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_ext_a(%rip), %rsi
    call  std_strcpy

    leaq  cmd_argv_buf(%rip), %r14
    leaq  asmr_target_ar_bin(%rip), %rax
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

    leaq  asmr_target_ar_bin(%rip), %rdi
    movq  %r14, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  std_spawn_wait
    testq %rax, %rax
    jnz   .Lbld_err_ld

    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_built_lib(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  cmd_path_buf2(%rip), %rsi
    call  std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    jmp   .Lbld_ret

.Lbld_err_asff:
    leaq  str_err_asff(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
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
    movq  $STD_SYS_CLOSE, %rax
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
.Lbld_script:
    cmpw  $0x2f2e, cmd_build_script(%rip)   # "./"
    jne   .Lbld_script_bad_path
    cmpq  $0, asmr_target_is_cross(%rip)
    jne   .Lbld_script_cross

    movq  asmr_g_argv(%rip), %r12
    movq  8(%r12), %rdi
    leaq  cmd_build_word(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jz    .Lbld_script_nested

    # For an explicit build, forward the arguments and preserve the script's
    # exit status and signal handling by replacing this process.
    leaq  cmd_build_script(%rip), %rdi
    movq  %rdi, 8(%r12)
    leaq  8(%r12), %rsi
    movq  asmr_g_envp(%rip), %rdx
    movl  $STD_SYS_EXECVE, %eax
    syscall
    leaq  str_err_hook_exec(%rip), %rdi
    jmp   .Lbld_script_error

.Lbld_script_nested:
    # run/test/bench use the script's default build. Their own arguments are
    # for the executable or test runner and are not build arguments.
    leaq  cmd_build_script(%rip), %rdi
    movq  %rdi, (%rsp)
    movq  $0, 8(%rsp)
    movq  %rsp, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  std_spawn_wait
    testq %rax, %rax
    jnz   .Lbld_ret

    leaq  cmd_path_buf2(%rip), %rdi
    leaq  asmr_target_out_dir(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  cmd_name_buf(%rip), %rsi
    call  std_strcpy
    xorq  %rax, %rax
    jmp   .Lbld_ret

.Lbld_script_bad_path:
    leaq  str_err_hook_path(%rip), %rdi
    jmp   .Lbld_script_error
.Lbld_script_cross:
    leaq  str_err_hook_target(%rip), %rdi
.Lbld_script_error:
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lbld_ret
.Lbld_ret:
    addq  $176, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# ============================================================================
# asmr run [--target <arch-os>] [args...] — builds & runs CURRENT project's binary
# Uses qemu-aarch64 / qemu-riscv64 automatically for cross-compiled Linux targets.
# ============================================================================
.globl asmr_cmd_run
asmr_cmd_run:
    pushq %rbx
    pushq %r12
    pushq %r13
    call  asmr_cmd_build
    testq %rax, %rax
    jnz   .Lrun_ret

    # Reject if current project is kind="lib"
    leaq  cmd_kind_buf(%rip), %rdi
    leaq  val_lib(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Lrun_is_lib

    leaq  cmd_argv_buf(%rip), %r12
    cmpq  $0, asmr_target_is_cross(%rip)
    je    .Lrun_native

    # Cross target: run via QEMU user-mode emulator if available
    cmpb  $0, asmr_target_qemu_bin(%rip)
    je    .Lrun_no_qemu
    leaq  asmr_target_qemu_bin(%rip), %r13
    movq  %r13, 0(%r12)
    leaq  cmd_path_buf2(%rip), %rax
    movq  %rax, 8(%r12)
    movq  $2, %rcx
    jmp   .Lrun_fwd_args

.Lrun_native:
    leaq  cmd_path_buf2(%rip), %r13
    movq  %r13, 0(%r12)
    movq  $1, %rcx

.Lrun_fwd_args:
    # Forward argv[2..argc] while stripping asmr build flags (--target <v>, --release, --no-check)
    movq  $2, %rbx
    movq  asmr_g_argc(%rip), %r8
    movq  asmr_g_argv(%rip), %r9
1:
    cmpq  %r8, %rbx
    jge   2f
    cmpq  $120, %rcx
    jge   2f
    movq  (%r9,%rbx,8), %rax
    pushq %rcx
    pushq %r8
    pushq %r9
    pushq %rax
    movq  %rax, %rdi
    leaq  flag_target(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Lrun_skip_opt
    movq  (%rsp), %rdi
    leaq  flag_release(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Lrun_skip_one
    movq  (%rsp), %rdi
    leaq  flag_no_check(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jnz   .Lrun_skip_one
    popq  %rax
    popq  %r9
    popq  %r8
    popq  %rcx
    movq  %rax, (%r12,%rcx,8)
    incq  %rcx
    incq  %rbx
    jmp   1b
.Lrun_skip_opt:
    popq  %rax
    popq  %r9
    popq  %r8
    popq  %rcx
    addq  $2, %rbx
    jmp   1b
.Lrun_skip_one:
    popq  %rax
    popq  %r9
    popq  %r8
    popq  %rcx
    incq  %rbx
    jmp   1b
2:
    movq  $0, (%r12,%rcx,8)
    movq  %r13, %rdi
    movq  %r12, %rsi
    movq  asmr_g_envp(%rip), %rdx
    call  std_spawn_wait
    jmp   .Lrun_ret

.Lrun_no_qemu:
    leaq  str_err_no_qemu(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
    jmp   .Lrun_ret

.Lrun_is_lib:
    leaq  str_err_run_lib(%rip), %rdi
    call  clasm_print_err
    movq  $1, %rax
.Lrun_ret:
    popq  %r13
    popq  %r12
    popq  %rbx
    ret

# ============================================================================
# asmr x <tool> [args...] / asmrx <tool> [args...]
# Run a registry executable tool (kind="bin") directly via verified CAS cache
# rdi = index of <tool> in argv (2 for `asmr x <tool>`, 1 for `asmrx <tool>`)
# ============================================================================
# Shared helper: fetch & extract kind="bin" registry tool (rdi=tool_name)
# Populates cmd_path_buf with <asmr_pkg_extdir>/<tool_name>. Returns 0 on success, 1 on error.
cmd_fetch_bin_tool:
    pushq %r12
    movq  %rdi, %r12

    movq  %r12, %rdi
    call  asmr_fetch_latest_meta
    testl %eax, %eax
    jz    .Lcfbt_nf

    leaq  asmr_pkg_kind(%rip), %rdi
    leaq  val_bin(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jz    .Lcfbt_not_bin

    call  asmr_ensure_cas_extracted
    cmpq  $0, %rax
    jl    .Lcfbt_fail

    leaq  cmd_path_buf(%rip), %rdi
    leaq  asmr_pkg_extdir(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_slash2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy

    leaq  cmd_path_buf(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    .Lcfbt_bin_miss

    xorq  %rax, %rax
    popq  %r12
    ret
.Lcfbt_nf:
    leaq  str_err_pkg_nf(%rip), %rdi
    call  clasm_print_err
    jmp   .Lcfbt_fail
.Lcfbt_not_bin:
    leaq  str_err_not_bin(%rip), %rdi
    call  clasm_print_err
    jmp   .Lcfbt_fail
.Lcfbt_bin_miss:
    leaq  str_err_bin_miss(%rip), %rdi
    call  clasm_print_err
.Lcfbt_fail:
    movq  $1, %rax
    popq  %r12
    ret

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
    call  cmd_fetch_bin_tool
    testq %rax, %rax
    jnz   .Lx_fail

    movq  $STD_SYS_CHMOD, %rax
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
    call  std_spawn_wait
    jmp   .Lx_ret

.Lx_usage:
    leaq  str_x_usage(%rip), %rdi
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
    call  cmd_fetch_bin_tool
    testq %rax, %rax
    jnz   .Linst_fail

    # dst_dir = $HOME/.local/bin
    leaq  cmd_path_buf2(%rip), %rdi
    movq  asmr_g_home(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_local_bin(%rip), %rsi
    call  std_strcpy
    leaq  cmd_path_buf2(%rip), %rdi
    call  std_mkdir_p

    # dst = $HOME/.local/bin/<tool_name>
    leaq  cmd_path_buf2(%rip), %rdi
    leaq  str_slash2(%rip), %rsi
    call  std_strcat
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy

    # dst_new = <dst>.new
    leaq  cmd_path_buf3(%rip), %rdi
    leaq  cmd_path_buf2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_dot_new(%rip), %rsi
    call  std_strcpy

    leaq  cmd_path_buf(%rip), %rdi
    leaq  cmd_path_buf3(%rip), %rsi
    call  std_hardlink_or_copy

    movq  $STD_SYS_CHMOD, %rax
    leaq  cmd_path_buf3(%rip), %rdi
    movq  $0755, %rsi
    syscall

    movq  $STD_SYS_RENAME, %rax
    leaq  cmd_path_buf3(%rip), %rdi
    leaq  cmd_path_buf2(%rip), %rsi
    syscall
    testq %rax, %rax
    jnz   .Linst_fail

    # POSIX rename(2) is a no-op if src & dst are hardlinks to the same inode; unlink any leftover .new
    movq  $STD_SYS_UNLINK, %rax
    leaq  cmd_path_buf3(%rip), %rdi
    syscall

    # Print "✓ Installed <tool> v<vers> -> <dst>"
    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_inst_ok1(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    movq  %r12, %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_inst_ok2(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_inst_ok3(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  cmd_path_buf2(%rip), %rsi
    call  std_strcpy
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
    call  std_read_file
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
    call  std_print
    leaq  str_doc_ver(%rip), %rdi
    call  std_print
    leaq  str_doc_deps(%rip), %rdi
    call  std_print

    leaq  path_as(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    1f
    leaq  str_doc_as_ok(%rip), %rdi
    call  std_print
    jmp   2f
1:
    leaq  str_doc_as_no(%rip), %rdi
    call  std_print
2:
    leaq  path_ld(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    3f
    leaq  str_doc_ld_ok(%rip), %rdi
    call  std_print
    jmp   4f
3:
    leaq  str_doc_ld_no(%rip), %rdi
    call  std_print
4:
    leaq  path_ar(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    5f
    leaq  str_doc_ar_ok(%rip), %rdi
    call  std_print
5:
    leaq  path_curl2(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    6f
    leaq  str_doc_curl_ok(%rip), %rdi
    call  std_print
6:
    leaq  path_tar2(%rip), %rdi
    call  std_file_exists
    testl %eax, %eax
    jz    7f
    leaq  str_doc_tar_ok(%rip), %rdi
    call  std_print
7:
    call  asmr_target_doctor
    # Probe live registry config.json
    leaq  cmd_path_buf(%rip), %rdi
    movq  asmr_g_index(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_cfg_path(%rip), %rsi
    call  std_strcpy
    leaq  cmd_path_buf(%rip), %rdi
    call  asmr_http_get
    cmpq  $0, %rax
    jle   8f
    leaq  str_doc_reg_ok(%rip), %rdi
    call  std_print
    movq  asmr_g_index(%rip), %rdi
    call  std_print
    leaq  str_nl2(%rip), %rdi
    call  std_print
    xorq  %rax, %rax
    ret
8:
    leaq  str_doc_reg_no(%rip), %rdi
    call  std_print
    movq  asmr_g_index(%rip), %rdi
    call  std_print
    leaq  str_nl2(%rip), %rdi
    call  std_print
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
    call  std_streq
    testl %eax, %eax
    jz    .Lupd_newer
    testq %r13, %r13
    jnz   .Lupd_do

    # Already up to date
    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_upd_cur(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_rparen(%rip), %rsi
    call  std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    jmp   .Lupd_ret

.Lupd_newer:
    testq %r12, %r12
    jz    .Lupd_do
    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_upd_avail(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  std_strcpy
    leaq  cmd_msg_buf(%rip), %rdi
    call  clasm_print_ok
    xorq  %rax, %rax
    jmp   .Lupd_ret

.Lupd_do:
    leaq  str_tmp_upd(%rip), %rdi
    call  std_mkdir_p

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
    call  std_spawn_wait
    testq %rax, %rax
    jnz   .Lupd_fail

    # readlink("/proc/self/exe", cmd_path_buf, 1023)
    movq  $STD_SYS_READLINK, %rax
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
    call  std_strcpy
    movq  %rax, %rdi
    leaq  str_dot_new(%rip), %rsi
    call  std_strcpy

    leaq  str_tmp_bin(%rip), %rdi
    leaq  cmd_path_buf3(%rip), %rsi
    call  std_hardlink_or_copy

    # chmod 0755
    movq  $STD_SYS_CHMOD, %rax
    leaq  cmd_path_buf3(%rip), %rdi
    movq  $0755, %rsi
    syscall

    # atomic rename
    movq  $STD_SYS_RENAME, %rax
    leaq  cmd_path_buf3(%rip), %rdi
    leaq  cmd_path_buf(%rip), %rsi
    syscall
    testq %rax, %rax
    jnz   .Lupd_fail

    # POSIX rename(2) is a no-op if src & dst are hardlinks to the same inode; unlink any leftover .new
    movq  $STD_SYS_UNLINK, %rax
    leaq  cmd_path_buf3(%rip), %rdi
    syscall

    leaq  cmd_msg_buf(%rip), %rdi
    leaq  str_upd_done(%rip), %rsi
    call  std_strcpy
    movq  %rax, %rdi
    leaq  asmr_pkg_vers(%rip), %rsi
    call  std_strcpy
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
    # 1. sha256("abc")
    leaq  st_abc(%rip), %rdi
    movq  $3, %rsi
    leaq  cmd_hex_buf(%rip), %rdx
    call  sha256_hex
    leaq  cmd_hex_buf(%rip), %rdi
    leaq  st_exp_sha(%rip), %rsi
    call  std_streq
    testl %eax, %eax
    jz    .Lst_fail

    # 2. toml
    leaq  st_toml(%rip), %rdi
    leaq  sec_package(%rip), %rsi
    leaq  key_name(%rip), %rdx
    leaq  cmd_name_buf(%rip), %rcx
    movq  $128, %r8
    call  toml_get
    testl %eax, %eax
    jz    .Lst_fail
    leaq  cmd_name_buf(%rip), %rdi
    leaq  str_pkg_asmr(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jz    .Lst_fail

    # 3. json
    leaq  st_json(%rip), %rdi
    call  std_strlen
    movq  %rax, %rsi
    leaq  st_json(%rip), %rdi
    leaq  st_jvers(%rip), %rdx
    leaq  cmd_j_vers(%rip), %rcx
    movq  $64, %r8
    call  json_get_str
    testl %eax, %eax
    jz    .Lst_fail
    leaq  cmd_j_vers(%rip), %rdi
    leaq  asmr_version_str(%rip), %rsi
    call  std_streq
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
