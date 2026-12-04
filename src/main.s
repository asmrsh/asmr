# src/main.s — ASMR entry point & CLI router (100% pure x86_64 GAS, zero libc)
# Powered by: std, clasm, sha256, toml, json
#! Build, test, and distribute assembly packages with a self-hosted toolchain.
#! Use `asmr docs` inside a project to generate its browsable source reference.

.include "std/syscall.inc"
.include "std/mem.inc"
.include "std/io.inc"
.include "clasm/args.inc"
.include "clasm/ansi.inc"
.include "include/asmr_ops.inc"

# Match argv[1] in %r12 and jump to the given handler on equality.
.macro match_cmd command, handler
    movq  %r12, %rdi
    leaq  cmd_s_\command\()(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_\handler
.endm

# Terminate with the command status in %rax.
.macro exit_status
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall
.endm

.section .rodata
.globl asmr_version_str
asmr_version_str:     .asciz "0.10.13"
.globl asmr_default_index
asmr_default_index:   .asciz "https://asmrsh.github.io/asmr-index"

str_default_index_slash: .asciz "https://asmrsh.github.io/asmr-index/"
env_index:            .asciz "ASMR_INDEX="
env_home:             .asciz "HOME="
default_home:         .asciz "/tmp"

str_ver_prefix:       .asciz "asmr "
str_ver_out:          .asciz " (x86_64-linux, pure x86_64 assembly, zero libc)\n"
str_help:
    .ascii " — zero-server, self-hosted assembly package manager (pure x86_64 asm)\n"
    .ascii "registry: https://asmrsh.github.io/asmr-index\n\n"
    .ascii "USAGE:\n"
    .ascii "  asmr <command> [args]\n"
    .ascii "  asmrx <tool> [args...]      Shortcut for `asmr x <tool> [args...]`\n\n"
    .ascii "COMMANDS:\n"
    .ascii "  init <name> [--lib|--bin]   Scaffold a new assembly package (bin app or lib)\n"
    .ascii "  search [query]              Search [bin] tools & [lib] libraries in index\n"
    .ascii "  add <lib>[@ver]             Add or bump a library (kind=lib) in asmr.toml\n"
    .ascii "  reuse <command> [args]     Find and install individual exports\n"
    .ascii "  sync [--upgrade]            Restore deps strictly from asmr.lock (or resolve)\n"
    .ascii "  upgrade [lib]               Upgrade deps within asmr.toml SemVer ranges\n"
    .ascii "  build [--target T] [--release] [--no-check] Incremental/cross build -> build/[T/]<name>\n"
    .ascii "  run [--target T] [args...]  Build & run current project's binary (uses QEMU for cross)\n"
    .ascii "  task [name] [args...]       List or run [tasks] defined in asmr.toml (or `asmr <task>`)\n"
    .ascii "  test                        Run project tests and report failures and totals\n"
    .ascii "  bench [--iters N] [target]  Benchmark benches/bench_*.s or target (µs + RDTSC)\n"
    .ascii "  x <tool> [args...]          Run a registry binary tool directly (like uvx; alias: exec)\n"
    .ascii "  install <tool>[@ver]        Install a registry binary tool (kind=bin) into ~/.local/bin\n"
    .ascii "  uninstall <tool> [...]      Uninstall installed binary tool(s) from ~/.local/bin\n"
    .ascii "  tree [--deps|--api]         Print dependency tree & live API register-contract map\n"
    .ascii "  dup [--min N] [--verbose] [dir...] Group duplicate blocks (verbose lists every match)\n"
    .ascii "  api [dir...]                Generate .inc interface header with register contracts\n"
    .ascii "  docs [-o DIR]               Generate a static reference from assembly source\n"
    .ascii "  lint                        Check symbol namespace prefix rules\n"
    .ascii "  yank [<pkg>@]<ver> [--undo] Yank (or unyank) a published version in asmr-index\n"
    .ascii "  doctor                      Inspect local toolchain & live registry\n"
    .ascii "  update [tool[@ver]|--all] [--version V] [--check] [--force] Update self, tool, or all\n"
    .ascii "  self-test                   Verify pure-asm stdlib, clasm, sha256, toml, json\n"
    .asciz "  --version | --help          Show version or help\n"

cmd_s_version1:       .asciz "--version"
cmd_s_version2:       .asciz "-V"
cmd_s_help1:          .asciz "--help"
cmd_s_help2:          .asciz "-h"
cmd_s_help3:          .asciz "help"
cmd_s_init:           .asciz "init"
cmd_s_search:         .asciz "search"
cmd_s_upgrade:        .asciz "upgrade"
cmd_s_add:            .asciz "add"
cmd_s_reuse:          .asciz "reuse"
cmd_s_sync:           .asciz "sync"
cmd_s_build:          .asciz "build"
cmd_s_run:            .asciz "run"
cmd_s_task:           .asciz "task"
cmd_s_test:           .asciz "test"
cmd_s_bench:          .asciz "bench"
cmd_s_x:              .asciz "x"
cmd_s_exec:           .asciz "exec"
cmd_s_install:        .asciz "install"
cmd_s_uninstall:      .asciz "uninstall"
cmd_s_remove:         .asciz "remove"
cmd_s_tree:           .asciz "tree"
cmd_s_dup:            .asciz "dup"
cmd_s_api:            .asciz "api"
cmd_s_docs:           .asciz "docs"
cmd_s_lint:           .asciz "lint"
cmd_s_yank:           .asciz "yank"
cmd_s_doctor:         .asciz "doctor"
cmd_s_update:         .asciz "update"
cmd_s_selftest:       .asciz "self-test"
str_asmrx_sfx:        .asciz "asmrx"
str_unknown_cmd:      .asciz "unknown command (run `asmr --help`)"

.section .bss
.globl asmr_g_argc
asmr_g_argc:          .space 8
.globl asmr_g_argv
asmr_g_argv:          .space 8
.globl asmr_g_envp
asmr_g_envp:          .space 8
.globl asmr_g_index
asmr_g_index:         .space 8
.globl asmr_g_home
asmr_g_home:          .space 8

.text
.globl _start
_start:
    clasm_parse_argc_argv
    movq  %rdi, asmr_g_argc(%rip)
    movq  %rsi, asmr_g_argv(%rip)
    movq  %rdx, asmr_g_envp(%rip)

    # Resolve ASMR_INDEX (env override or default)
    movq  %rdx, %rdi
    leaq  env_index(%rip), %rsi
    call  clasm_getenv
    testq %rax, %rax
    jz    1f
    movq  %rax, asmr_g_index(%rip)
    movq  %rax, %rdi
    test_str str_default_index_slash
    jz    2f
1:
    leaq  asmr_default_index(%rip), %rax
    movq  %rax, asmr_g_index(%rip)
2:

    # Resolve HOME
    movq  asmr_g_envp(%rip), %rdi
    leaq  env_home(%rip), %rsi
    call  clasm_getenv
    testq %rax, %rax
    jnz   2f
    leaq  default_home(%rip), %rax
2:
    movq  %rax, asmr_g_home(%rip)

    # Check if invoked as `asmrx` (like uvx) -> dispatch straight to asmr_cmd_x(arg_offset=1)
    movq  asmr_g_argv(%rip), %rax
    movq  0(%rax), %rdi
    leaq  str_asmrx_sfx(%rip), %rsi
    call  std_contains_ci
    testl %eax, %eax
    jz    3f
    movq  $1, %rdi
    call  asmr_cmd_x
    exit_status
3:
    # If argc < 2, show help
    movq  asmr_g_argc(%rip), %rax
    cmpq  $2, %rax
    jl    .Ldo_help

    # r12 = argv[1]
    movq  asmr_g_argv(%rip), %rax
    movq  8(%rax), %r12

    match_cmd version1, version
    match_cmd version2, version
    match_cmd help1, help
    match_cmd help2, help
    match_cmd help3, help
    .irp command, init, search, add, sync, upgrade, reuse, build, run, test, bench, x
        match_cmd \command, \command
    .endr
    match_cmd exec, x
    .irp command, install, uninstall
        match_cmd \command, \command
    .endr
    match_cmd remove, uninstall
    .irp command, tree, dup, api, docs, lint, yank, task, doctor, update, selftest
        match_cmd \command, \command
    .endr

    # Shorthand: check if argv[1] is a [tasks] entry in ./asmr.toml
    movq  %r12, %rdi
    call  asmr_try_run_task
    testq %rax, %rax
    jge   .Ldo_task_exit

    print_error str_unknown_cmd
    std_exit $1

.Ldo_task:
    call  asmr_cmd_task
.Ldo_task_exit:
    exit_status

.Ldo_version:
    print_str str_ver_prefix, asmr_version_str, str_ver_out
    std_exit $0

.Ldo_help:
    print_str str_ver_prefix, asmr_version_str, str_help
    std_exit $0

.Ldo_init:
    call  asmr_cmd_init
    exit_status

.Ldo_search:
    call  asmr_cmd_search
    exit_status

.Ldo_add:
    call  asmr_cmd_add
    exit_status

.Ldo_yank:
    call  asmr_cmd_yank
    exit_status

.Ldo_reuse:
    call  asmr_cmd_reuse
    exit_status

.Ldo_sync:
    call  asmr_cmd_sync
    testq %rax, %rax
    jnz   .Ldo_task_exit
    call  asmr_reuse_after_sync
    exit_status

.Ldo_upgrade:
    call  asmr_cmd_upgrade
    testq %rax, %rax
    jnz   .Ldo_task_exit
    call  asmr_reuse_after_sync
    exit_status

.Ldo_build:
    call  asmr_cmd_build
    exit_status

.Ldo_run:
    call  asmr_cmd_run
    exit_status

.Ldo_test:
    call  asmr_cmd_test
    exit_status

.Ldo_bench:
    call  asmr_cmd_bench
    exit_status

.Ldo_x:
    movq  $2, %rdi
    call  asmr_cmd_x
    exit_status

.Ldo_install:
    call  asmr_cmd_install
    exit_status

.Ldo_uninstall:
    call  asmr_cmd_uninstall
    exit_status

.Ldo_tree:
    call  asmr_cmd_tree
    exit_status

.Ldo_dup:
    call  asmr_cmd_dup
    exit_status

.Ldo_api:
    call  asmr_cmd_api
    exit_status

.Ldo_docs:
    call  asmr_cmd_docs
    std_exit $1

.Ldo_lint:
    call  asmr_cmd_lint
    exit_status

.Ldo_doctor:
    call  asmr_cmd_doctor
    exit_status

.Ldo_update:
    call  asmr_cmd_update
    exit_status

.Ldo_selftest:
    call  asmr_cmd_self_test
    exit_status
