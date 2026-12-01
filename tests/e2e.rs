use std::fs;
use std::process::Command;
use tempfile::TempDir;

fn asmr_bin() -> &'static str {
    env!("CARGO_BIN_EXE_asmr")
}

#[test]
fn self_test_runs_successfully() {
    let out = Command::new(asmr_bin())
        .arg("self-test")
        .output()
        .expect("failed to run asmr self-test");
    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert!(stdout.contains("asmr self-test passed"));
}

#[test]
fn end_to_end_init_sync_build_run_with_local_index() {
    let tmp = TempDir::new().unwrap();
    let cache_dir = tmp.path().join("cache");
    let lib_dir = tmp.path().join("demo-lib");
    let index_dir = tmp.path().join("index");
    let app_dir = tmp.path().join("demo-app");

    // 1. Create a small GAS header-only library and package it via `asmr publish --dry-run`
    fs::create_dir_all(lib_dir.join("include/demo-lib")).unwrap();
    fs::write(
        lib_dir.join("asmr.toml"),
        r#"[package]
name = "demo-lib"
version = "0.1.0"
kind = "lib"
include = "include"
repository = "LIghtJUNction/demo-lib"

[target]
arch = ["x86_64"]
abi = ["sysv"]
os = ["linux"]
assembler = ["gas"]
"#,
    )
    .unwrap();
    fs::write(
        lib_dir.join("include/demo-lib/exit.inc"),
        ".equ DEMO_LIB_SYS_EXIT, 60\n.equ DEMO_LIB_EXIT_OK, 0\n",
    )
    .unwrap();

    let pub_out = Command::new(asmr_bin())
        .current_dir(&lib_dir)
        .env("ASMR_CACHE_DIR", &cache_dir)
        .args(["publish", "--dry-run", "--allow-dirty"])
        .output()
        .unwrap();
    assert!(
        pub_out.status.success(),
        "publish --dry-run failed: {}",
        String::from_utf8_lossy(&pub_out.stderr)
    );

    let tarball = lib_dir.join(".asmr/dist/demo-lib-0.1.0.tar.gz");
    assert!(tarball.exists());

    // Extract the NDJSON line from publish --dry-run stdout and point dist.url to file://
    let pub_stdout = String::from_utf8_lossy(&pub_out.stdout);
    let ndjson_line = pub_stdout
        .lines()
        .find(|l| l.starts_with('{'))
        .expect("expected NDJSON line in dry-run output");
    let mut entry: serde_json::Value = serde_json::from_str(ndjson_line).unwrap();
    entry["dist"]["url"] = serde_json::Value::String(format!("file://{}", tarball.display()));

    // Write into local Sparse Index shard `de/mo/demo-lib`
    let shard_file = index_dir.join("de/mo/demo-lib");
    fs::create_dir_all(shard_file.parent().unwrap()).unwrap();
    fs::write(&shard_file, format!("{}\n", entry)).unwrap();

    // 2. Init a binary project, add demo-lib, sync, build, and run!
    fs::create_dir_all(&app_dir).unwrap();
    let index_url = format!("file://{}", index_dir.display());

    let init = Command::new(asmr_bin())
        .current_dir(&app_dir)
        .args(["init", "--bin", "--assembler", "gas", "--name", "demo-app"])
        .status()
        .unwrap();
    assert!(init.success());

    let add = Command::new(asmr_bin())
        .current_dir(&app_dir)
        .env("ASMR_CACHE_DIR", &cache_dir)
        .args(["--index", &index_url, "add", "demo-lib"])
        .status()
        .unwrap();
    assert!(add.success());

    assert!(app_dir.join("asmr.lock").exists());
    assert!(app_dir.join(".asmr/include/demo-lib/exit.inc").exists());

    fs::write(
        app_dir.join("src/main.s"),
        r#".include "demo-lib/exit.inc"
.section .text
.globl _start
_start:
    movq $DEMO_LIB_SYS_EXIT, %rax
    movq $DEMO_LIB_EXIT_OK, %rdi
    syscall
"#,
    )
    .unwrap();

    let run = Command::new(asmr_bin())
        .current_dir(&app_dir)
        .arg("run")
        .status()
        .unwrap();
    assert!(run.success());
}
