# asmr self-hosted native x86_64 routines (GNU Assembler, SysV AMD64 ABI)
# Powered by `asmr-std` and `clasm` fetched from the official `asmr-index` registry!

.include "asmr-std/hash.inc"
.include "asmr-std/hex.inc"
.include "clasm/args.inc"

.section .text

.globl asmr_fnv1a64
.type asmr_fnv1a64, @function
# uint64_t asmr_fnv1a64(const uint8_t *ptr, size_t len)
asmr_fnv1a64:
    asmr_std_fnv1a64_body
    ret
.size asmr_fnv1a64, .-asmr_fnv1a64

.globl asmr_hex_encode
.type asmr_hex_encode, @function
# void asmr_hex_encode(const uint8_t *src, size_t len, uint8_t *dst)
asmr_hex_encode:
    asmr_std_hex_encode_body
    ret
.size asmr_hex_encode, .-asmr_hex_encode

.globl asmr_cli_is_flag
.type asmr_cli_is_flag, @function
# uint32_t asmr_cli_is_flag(const char *arg)
asmr_cli_is_flag:
    clasm_is_flag_body
    ret
.size asmr_cli_is_flag, .-asmr_cli_is_flag

.globl asmr_cli_streq
.type asmr_cli_streq, @function
# uint32_t asmr_cli_streq(const char *a, const char *b)
asmr_cli_streq:
    clasm_streq_body
    ret
.size asmr_cli_streq, .-asmr_cli_streq

.globl asmr_cli_starts_with
.type asmr_cli_starts_with, @function
# uint32_t asmr_cli_starts_with(const char *s, const char *prefix)
asmr_cli_starts_with:
    clasm_starts_with_body
    ret
.size asmr_cli_starts_with, .-asmr_cli_starts_with

asmr_std_hex_rodata

.section .note.GNU-stack,"",@progbits
