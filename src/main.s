# src/main.s — asmr v0.3.0 entry point & CLI router (100% pure x86_64 GAS, zero libc)
# Powered by: asmr-std, clasm, asm-sha256, asm-toml, asm-json

.include "asmr-std/syscall.inc"
.include "asmr-std/mem.inc"
.include "asmr-std/io.inc"
.include "clasm/args.inc"
.include "clasm/ansi.inc"

.section .rodata
.globl asmr_version_str
asmr_version_str:     .asciz "0.3.0"
.globl asmr_default_index
asmr_default_index:   .asciz "https://asmrsh.github.io/asmr-index"

env_index:            .asciz "ASMR_INDEX="
env_home:             .asciz "HOME="
default_home:         .asciz "/tmp"

str_ver_out:          .asciz "asmr 0.3.0 (x86_64-linux, pure x86_64 assembly, zero libc)\n"
str_help:
    .ascii "asmr 0.3.0 — zero-server, self-hosted assembly package manager (pure x86_64 asm)\n"
    .ascii "registry: https://asmrsh.github.io/asmr-index\n\n"
    .ascii "USAGE:\n"
    .ascii "  asmr <command> [args]\n\n"
    .ascii "COMMANDS:\n"
    .ascii "  init <name> [--lib|--bin]   Scaffold a new assembly package\n"
    .ascii "  search [query]              Search packages in the sparse index\n"
    .ascii "  add <pkg> [version]         Add a dependency and sync\n"
    .ascii "  sync                        Fetch, SHA-256 verify, and hardlink dependencies\n"
    .ascii "  build                       Assemble & link project with auto -I .asmr/include\n"
    .ascii "  run                         Build and execute binary package\n"
    .ascii "  lint                        Check symbol namespace prefix rules\n"
    .ascii "  doctor                      Inspect local toolchain & live registry\n"
    .ascii "  update [--check] [--force]  Self-update asmr from asmr-index\n"
    .ascii "  self-test                   Verify pure-asm stdlib, clasm, sha256, toml, json\n"
    .asciz "  --version | --help          Show version or help\n"

cmd_s_version1:       .asciz "--version"
cmd_s_version2:       .asciz "-V"
cmd_s_help1:          .asciz "--help"
cmd_s_help2:          .asciz "-h"
cmd_s_help3:          .asciz "help"
cmd_s_init:           .asciz "init"
cmd_s_search:         .asciz "search"
cmd_s_add:            .asciz "add"
cmd_s_sync:           .asciz "sync"
cmd_s_build:          .asciz "build"
cmd_s_run:            .asciz "run"
cmd_s_lint:           .asciz "lint"
cmd_s_doctor:         .asciz "doctor"
cmd_s_update:         .asciz "update"
cmd_s_selftest:       .asciz "self-test"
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
    leaq  cmd_s_lint(%rip), %rsi
    call  clasm_streq
    testl %eax, %eax
    jnz   .Ldo_lint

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

    leaq  str_unknown_cmd(%rip), %rdi
    call  clasm_print_err
    asmr_std_exit $1

.Ldo_version:
    leaq  str_ver_out(%rip), %rdi
    call  asmr_std_print
    asmr_std_exit $0

.Ldo_help:
    leaq  str_help(%rip), %rdi
    call  asmr_std_print
    asmr_std_exit $0

.Ldo_init:
    call  asmr_cmd_init
    movq  %rax, %rdi
    movq  $ASMR_STD_SYS_EXIT, %rax
    syscall

.Ldo_search:
    call  asmr_cmd_search
    movq  %rax, %rdi
    movq  $ASMR_STD_SYS_EXIT, %rax
    syscall

.Ldo_add:
    call  asmr_cmd_add
    movq  %rax, %rdi
    movq  $ASMR_STD_SYS_EXIT, %rax
    syscall

.Ldo_sync:
    call  asmr_cmd_sync
    movq  %rax, %rdi
    movq  $ASMR_STD_SYS_EXIT, %rax
    syscall

.Ldo_build:
    call  asmr_cmd_build
    movq  %rax, %rdi
    movq  $ASMR_STD_SYS_EXIT, %rax
    syscall

.Ldo_run:
    call  asmr_cmd_run
    movq  %rax, %rdi
    movq  $ASMR_STD_SYS_EXIT, %rax
    syscall

.Ldo_lint:
    call  asmr_cmd_lint
    movq  %rax, %rdi
    movq  $ASMR_STD_SYS_EXIT, %rax
    syscall

.Ldo_doctor:
    call  asmr_cmd_doctor
    movq  %rax, %rdi
    movq  $ASMR_STD_SYS_EXIT, %rax
    syscall

.Ldo_update:
    call  asmr_cmd_update
    movq  %rax, %rdi
    movq  $ASMR_STD_SYS_EXIT, %rax
    syscall

.Ldo_selftest:
    call  asmr_cmd_self_test
    movq  %rax, %rdi
    movq  $ASMR_STD_SYS_EXIT, %rax
    syscall
