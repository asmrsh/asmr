//! Native x86_64 assembly routines managed and built by `asmr` itself.

#[cfg(asmr_native_asm)]
extern "C" {
    fn asmr_fnv1a64(ptr: *const u8, len: usize) -> u64;
    fn asmr_hex_encode(src: *const u8, len: usize, dst: *mut u8);
}

/// Returns true if the binary was linked against the `asmr`-assembled x86_64 native library.
pub fn is_native_asm_enabled() -> bool {
    cfg!(asmr_native_asm)
}

/// Returns true if the native library was assembled via Stage-1 self-hosting (`asmr build`).
pub fn is_self_hosted() -> bool {
    cfg!(asmr_self_hosted)
}

/// Fast 64-bit FNV-1a hash (backed by self-hosted x86_64 assembly on Linux x86_64).
pub fn fnv1a64(data: &[u8]) -> u64 {
    #[cfg(asmr_native_asm)]
    unsafe {
        asmr_fnv1a64(data.as_ptr(), data.len())
    }
    #[cfg(not(asmr_native_asm))]
    {
        let mut h: u64 = 0xcbf29ce484222325;
        for &b in data {
            h ^= b as u64;
            h = h.wrapping_mul(0x100000001b3);
        }
        h
    }
}

/// Fast lowercase hex encoding (backed by self-hosted x86_64 assembly on Linux x86_64).
pub fn hex_encode(bytes: &[u8]) -> String {
    #[cfg(asmr_native_asm)]
    {
        let mut out = vec![0u8; bytes.len() * 2];
        unsafe {
            asmr_hex_encode(bytes.as_ptr(), bytes.len(), out.as_mut_ptr());
        }
        // SAFETY: `asmr_hex_encode` writes only ASCII [0-9a-f].
        unsafe { String::from_utf8_unchecked(out) }
    }
    #[cfg(not(asmr_native_asm))]
    {
        const HEX: &[u8; 16] = b"0123456789abcdef";
        let mut out = String::with_capacity(bytes.len() * 2);
        for &b in bytes {
            out.push(HEX[(b >> 4) as usize] as char);
            out.push(HEX[(b & 0x0f) as usize] as char);
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn reference_fnv1a64(data: &[u8]) -> u64 {
        let mut h: u64 = 0xcbf29ce484222325;
        for &b in data {
            h ^= b as u64;
            h = h.wrapping_mul(0x100000001b3);
        }
        h
    }

    #[test]
    fn fnv1a64_matches_reference() {
        assert_eq!(fnv1a64(b""), 0xcbf29ce484222325);
        assert_eq!(fnv1a64(b"asmr"), reference_fnv1a64(b"asmr"));
        assert_eq!(fnv1a64(b"zero-server-sparse-index"), reference_fnv1a64(b"zero-server-sparse-index"));
    }

    #[test]
    fn hex_encode_matches_reference() {
        let input = [0x00, 0x0f, 0xa5, 0xde, 0xad, 0xbe, 0xef];
        assert_eq!(hex_encode(&input), "000fa5deadbeef");
    }
}
