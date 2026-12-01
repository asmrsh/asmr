# asmr self-hosted native x86_64 routines (GNU Assembler, SysV AMD64 ABI)
# Powered by `asmr-std` fetched from the official `asmr-index` registry!

.include "asmr-std/hash.inc"
.include "asmr-std/hex.inc"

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

asmr_std_hex_rodata

.section .note.GNU-stack,"",@progbits
