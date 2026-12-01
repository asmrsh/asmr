use std::env;
use std::path::{Path, PathBuf};
use std::process::Command;

fn main() {
    println!("cargo:rustc-check-cfg=cfg(asmr_native_asm)");
    println!("cargo:rustc-check-cfg=cfg(asmr_self_hosted)");
    println!("cargo:rerun-if-changed=src/asm/asmr_native.s");
    println!("cargo:rerun-if-changed=include/asmr/fast.inc");
    println!("cargo:rerun-if-changed=.asmr/build/libasmr_native.a");
    println!("cargo:rerun-if-changed=asmr.toml");

    let target_arch = env::var("CARGO_CFG_TARGET_ARCH").unwrap_or_default();
    let target_os = env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();

    if target_arch != "x86_64" || target_os != "linux" {
        return;
    }

    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let self_hosted_lib = manifest_dir.join(".asmr/build/libasmr_native.a");

    // Stage-1 self-hosted path: if `asmr build` has already assembled libasmr_native.a, link it directly.
    if self_hosted_lib.exists() {
        let lib_dir = self_hosted_lib.parent().unwrap();
        println!("cargo:rustc-link-search=native={}", lib_dir.display());
        println!("cargo:rustc-link-lib=static=asmr_native");
        println!("cargo:rustc-cfg=asmr_native_asm");
        println!("cargo:rustc-cfg=asmr_self_hosted");
        return;
    }

    // Stage-0 bootstrap path: if `.asmr/include/asmr-std` and `clasm` are synced, assemble directly;
    // otherwise fall back to pure Rust until Stage-1 (`asmr sync && asmr build`) runs.
    let dep_inc_dir = manifest_dir.join(".asmr/include");
    if !dep_inc_dir.join("asmr-std/hash.inc").exists()
        || !dep_inc_dir.join("clasm/args.inc").exists()
    {
        return;
    }

    let out_dir = PathBuf::from(env::var("OUT_DIR").unwrap());
    let obj_path = out_dir.join("asmr_native.o");
    let lib_path = out_dir.join("libasmr_native.a");
    let asm_src = manifest_dir.join("src/asm/asmr_native.s");

    if !asm_src.exists() {
        return;
    }

    let as_status = Command::new("as")
        .arg("--64")
        .arg("-I")
        .arg(&dep_inc_dir)
        .arg("-o")
        .arg(&obj_path)
        .arg(&asm_src)
        .status();

    let Ok(status) = as_status else {
        return;
    };
    if !status.success() {
        panic!("Stage-0 GNU `as` failed while assembling {}", asm_src.display());
    }

    let ar_status = Command::new("ar")
        .arg("rcs")
        .arg(&lib_path)
        .arg(&obj_path)
        .status()
        .expect("Failed to invoke `ar` for stage-0 bootstrap");

    if !ar_status.success() || !Path::new(&lib_path).exists() {
        panic!("Stage-0 `ar` failed while archiving {}", lib_path.display());
    }

    println!("cargo:rustc-link-search=native={}", out_dir.display());
    println!("cargo:rustc-link-lib=static=asmr_native");
    println!("cargo:rustc-cfg=asmr_native_asm");
}
