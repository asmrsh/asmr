# src/main.s — asmr v0.3.0 entry point & CLI router (100% pure x86_64 GAS, zero libc)
# Powered by: std, clasm, sha256, toml, json
#! Build, test, and distribute assembly packages with a self-hosted toolchain.
#! Use `asmr docs` inside a project to generate its browsable source reference.

.include "std/syscall.inc"
.include "std/mem.inc"
.include "std/io.inc"
.include "clasm/args.inc"
.include "clasm/ansi.inc"

.section .rodata
.globl asmr_version_str
asmr_version_str:     .asciz "0.9.0"
.globl asmr_default_index
asmr_default_index:   .asciz "https://asmrsh.github.io/asmr-index"

env_index:            .asciz "ASMR_INDEX="
env_home:             .asciz "HOME="
default_home:         .asciz "/tmp"

str_ver_out:          .asciz "asmr 0.9.0 (x86_64-linux, pure x86_64 assembly, zero libc)\n"
str_help:
    .ascii "asmr 0.9.0 — zero-server, self-hosted assembly package manager (pure x86_64 asm)\n"
    .ascii "registry: https://asmrsh.github.io/asmr-index\n\n"
    .ascii "USAGE:\n"
    .ascii "  asmr <command> [args]\n"
    .ascii "  asmrx <tool> [args...]      Shortcut for `asmr x <tool> [args...]`\n\n"
    .ascii "COMMANDS:\n"
    .ascii "  init <name> [--lib|--bin]   Scaffold a new assembly package (bin app or lib)\n"
    .ascii "  search [query]              Search [bin] tools & [lib] libraries in index\n"
    .ascii "  add <lib>[@ver]             Add or bump a library (kind=lib) in asmr.toml\n"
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
    jnz   1f
    leaq  asmr_default_index(%rip), %rax
1:
    movq  %rax, asmr_g_index(%rip)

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
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall
3:
    # If argc < 2, show help
    movq  asmr_g_argc(%rip), %rax
    cmpq  $2, %rax
    jl    .Ldo_help

    # r12 = argv[1]
    movq  asmr_g_argv(%rip), %rax
    movq  8(%rax), %r12

    movq  %r12, %rdi
    leaq  cmd_s_version1(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_version

    movq  %r12, %rdi
    leaq  cmd_s_version2(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_version

    movq  %r12, %rdi
    leaq  cmd_s_help1(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_help

    movq  %r12, %rdi
    leaq  cmd_s_help2(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_help

    movq  %r12, %rdi
    leaq  cmd_s_help3(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_help

    movq  %r12, %rdi
    leaq  cmd_s_init(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_init

    movq  %r12, %rdi
    leaq  cmd_s_search(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_search

    movq  %r12, %rdi
    leaq  cmd_s_add(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_add

    movq  %r12, %rdi
    leaq  cmd_s_sync(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_sync

    movq  %r12, %rdi
    leaq  cmd_s_upgrade(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_upgrade

    movq  %r12, %rdi
    leaq  cmd_s_build(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_build

    movq  %r12, %rdi
    leaq  cmd_s_run(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_run

    movq  %r12, %rdi
    leaq  cmd_s_test(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_test

    movq  %r12, %rdi
    leaq  cmd_s_bench(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_bench

    movq  %r12, %rdi
    leaq  cmd_s_x(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_x

    movq  %r12, %rdi
    leaq  cmd_s_exec(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_x

    movq  %r12, %rdi
    leaq  cmd_s_install(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_install

    movq  %r12, %rdi
    leaq  cmd_s_uninstall(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_uninstall

    movq  %r12, %rdi
    leaq  cmd_s_remove(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_uninstall

    movq  %r12, %rdi
    leaq  cmd_s_tree(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_tree

    movq  %r12, %rdi
    leaq  cmd_s_dup(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_dup

    movq  %r12, %rdi
    leaq  cmd_s_api(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_api

    movq  %r12, %rdi
    leaq  cmd_s_docs(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_docs

    movq  %r12, %rdi
    leaq  cmd_s_lint(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_lint

    movq  %r12, %rdi
    leaq  cmd_s_yank(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_yank

    movq  %r12, %rdi
    leaq  cmd_s_task(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_task

    movq  %r12, %rdi
    leaq  cmd_s_doctor(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_doctor

    movq  %r12, %rdi
    leaq  cmd_s_update(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_update

    movq  %r12, %rdi
    leaq  cmd_s_selftest(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_selftest

    # Shorthand: check if argv[1] is a [tasks] entry in ./asmr.toml
    movq  %r12, %rdi
    call  asmr_try_run_task
    testq %rax, %rax
    jge   .Ldo_task_exit

    leaq  str_unknown_cmd(%rip), %rdi
    call  clasm_print_err
    std_exit $1

.Ldo_task:
    call  asmr_cmd_task
.Ldo_task_exit:
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_version:
    leaq  str_ver_out(%rip), %rdi
    call  std_print
    std_exit $0

.Ldo_help:
    leaq  str_help(%rip), %rdi
    call  std_print
    std_exit $0

.Ldo_init:
    call  asmr_cmd_init
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_search:
    call  asmr_cmd_search
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_add:
    call  asmr_cmd_add
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_yank:
    call  asmr_cmd_yank
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_sync:
    call  asmr_cmd_sync
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_upgrade:
    call  asmr_cmd_upgrade
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_build:
    call  asmr_cmd_build
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_run:
    call  asmr_cmd_run
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_test:
    call  asmr_cmd_test
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_bench:
    call  asmr_cmd_bench
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_x:
    movq  $2, %rdi
    call  asmr_cmd_x
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_install:
    call  asmr_cmd_install
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_uninstall:
    call  asmr_cmd_uninstall
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_tree:
    call  asmr_cmd_tree
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_dup:
    call  asmr_cmd_dup
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_api:
    call  asmr_cmd_api
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_docs:
    call  asmr_cmd_docs
    std_exit $1

.Ldo_lint:
    call  asmr_cmd_lint
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_doctor:
    call  asmr_cmd_doctor
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_update:
    call  asmr_cmd_update
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall

.Ldo_selftest:
    call  asmr_cmd_self_test
    movq  %rax, %rdi
    movq  $STD_SYS_EXIT, %rax
    syscall
