#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
const ASMR_BIN: &[u8] = include_bytes!("../bin/asmr-linux-x86_64");

#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
pub fn exec_asmr(argv0: &str) -> ! {
    use std::env;
    use std::fs::{self, OpenOptions};
    use std::io::Write;
    use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
    use std::os::unix::process::CommandExt;
    use std::path::PathBuf;
    use std::process::{self, Command};

    let cache_root = env::var_os("XDG_CACHE_HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .or_else(|| env::var_os("HOME").map(|h| PathBuf::from(h).join(".cache")))
        .unwrap_or_else(env::temp_dir);

    let bin_dir = cache_root.join("asmrsh").join("bin");
    let bin_name = format!(
        "asmr-{}-{}",
        env!("CARGO_PKG_VERSION"),
        ASMR_BIN.len()
    );
    let bin_path = bin_dir.join(&bin_name);

    let needs_write = match fs::metadata(&bin_path) {
        Ok(m) => m.len() != ASMR_BIN.len() as u64,
        Err(_) => true,
    };

    if needs_write {
        if let Err(e) = fs::create_dir_all(&bin_dir) {
            eprintln!("error: failed to create cache dir {}: {e}", bin_dir.display());
            process::exit(1);
        }
        let tmp_path = bin_dir.join(format!(".{bin_name}.tmp.{}", process::id()));
        let write_res = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .mode(0o755)
            .open(&tmp_path)
            .and_then(|mut f| {
                f.write_all(ASMR_BIN)?;
                f.sync_all()
            });
        if let Err(e) = write_res {
            let _ = fs::remove_file(&tmp_path);
            eprintln!("error: failed to write bundled asmr binary: {e}");
            process::exit(1);
        }
        let _ = fs::set_permissions(&tmp_path, fs::Permissions::from_mode(0o755));
        if let Err(e) = fs::rename(&tmp_path, &bin_path) {
            let _ = fs::remove_file(&tmp_path);
            if fs::metadata(&bin_path).map(|m| m.len()).unwrap_or(0) != ASMR_BIN.len() as u64 {
                eprintln!("error: failed to install bundled asmr binary: {e}");
                process::exit(1);
            }
        }
    }

    let err = Command::new(&bin_path)
        .arg0(argv0)
        .args(env::args_os().skip(1))
        .exec();

    eprintln!("error: failed to exec {}: {err}", bin_path.display());
    process::exit(1);
}

#[cfg(not(all(target_os = "linux", target_arch = "x86_64")))]
pub fn exec_asmr(_argv0: &str) -> ! {
    eprintln!("error: asmr only supports Linux x86_64");
    std::process::exit(1);
}
