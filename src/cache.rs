use crate::native;
use anyhow::{bail, Context, Result};
use flate2::read::GzDecoder;
use sha2::{Digest, Sha256};
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use tar::Archive;
use walkdir::WalkDir;

pub fn cache_root() -> Result<PathBuf> {
    if let Ok(custom) = std::env::var("ASMR_CACHE_DIR") {
        let p = PathBuf::from(custom);
        fs::create_dir_all(&p)?;
        return Ok(p);
    }
    let base = dirs::cache_dir()
        .or_else(|| dirs::home_dir().map(|h| h.join(".cache")))
        .context("Unable to determine cache directory")?;
    let root = base.join("asmr");
    fs::create_dir_all(&root)?;
    Ok(root)
}

pub fn sha256_bytes(data: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(data);
    let digest = hasher.finalize();
    native::hex_encode(&digest)
}

pub fn sha256_file(path: &Path) -> Result<String> {
    let data = fs::read(path)
        .with_context(|| format!("Failed to read file for SHA-256: {}", path.display()))?;
    Ok(sha256_bytes(&data))
}

/// Ensures a release tarball is downloaded, SHA-256 verified, and extracted into the global CAS.
/// Returns the CAS directory path (`~/.cache/asmr/cas/<sha256>`).
pub fn ensure_tarball_in_cas(url: &str, expected_sha256: &str) -> Result<PathBuf> {
    let cas_dir = cache_root()?.join("cas").join(expected_sha256);
    let marker = cas_dir.join(".asmr-ok");
    if marker.exists() {
        return Ok(cas_dir);
    }

    let bytes = if url.starts_with("file://") {
        let local = url.trim_start_matches("file://");
        fs::read(local).with_context(|| format!("Failed to read local tarball {}", local))?
    } else {
        let resp = ureq::get(url)
            .set("User-Agent", concat!("asmr/", env!("CARGO_PKG_VERSION")))
            .call()
            .with_context(|| format!("Failed to download package tarball from {}", url))?;
        let mut buf = Vec::new();
        resp.into_reader()
            .read_to_end(&mut buf)
            .context("Failed to read tarball response body")?;
        buf
    };

    let actual = sha256_bytes(&bytes);
    if actual != expected_sha256 {
        bail!(
            "SHA-256 mismatch for {}!\n  expected: {}\n  actual:   {}",
            url,
            expected_sha256,
            actual
        );
    }

    let tmp_dir = cache_root()?
        .join("cas")
        .join(format!(".tmp-{}-{}", expected_sha256, std::process::id()));
    if tmp_dir.exists() {
        let _ = fs::remove_dir_all(&tmp_dir);
    }
    fs::create_dir_all(&tmp_dir)?;

    let gz = GzDecoder::new(&bytes[..]);
    let mut archive = Archive::new(gz);
    archive
        .unpack(&tmp_dir)
        .with_context(|| format!("Failed to unpack tarball from {}", url))?;

    fs::write(tmp_dir.join(".asmr-ok"), "ok")?;

    if cas_dir.exists() {
        let _ = fs::remove_dir_all(&tmp_dir);
    } else {
        fs::rename(&tmp_dir, &cas_dir)?;
    }

    Ok(cas_dir)
}

/// Hardlinks (falling back to copy across filesystems) all files from `src_dir` into `dst_dir`.
pub fn link_tree(src_dir: &Path, dst_dir: &Path) -> Result<usize> {
    if dst_dir.exists() {
        fs::remove_dir_all(dst_dir)?;
    }
    fs::create_dir_all(dst_dir)?;
    let mut count = 0usize;

    for entry in WalkDir::new(src_dir).into_iter().filter_map(|e| e.ok()) {
        let path = entry.path();
        let rel = path.strip_prefix(src_dir)?;
        if rel.as_os_str().is_empty() {
            continue;
        }
        let target = dst_dir.join(rel);
        if entry.file_type().is_dir() {
            fs::create_dir_all(&target)?;
        } else if entry.file_type().is_file() {
            if let Some(parent) = target.parent() {
                fs::create_dir_all(parent)?;
            }
            if fs::hard_link(path, &target).is_err() {
                fs::copy(path, &target)?;
            }
            count += 1;
        }
    }
    Ok(count)
}

/// Locates the `include/` directory inside an extracted package directory.
/// Supports both top-level `include/` and a single nested tarball root `<pkg>-<ver>/include/`.
pub fn locate_package_root(extracted_dir: &Path) -> PathBuf {
    if extracted_dir.join("asmr.toml").exists() || extracted_dir.join("include").exists() {
        return extracted_dir.to_path_buf();
    }
    if let Ok(entries) = fs::read_dir(extracted_dir) {
        let dirs: Vec<PathBuf> = entries
            .filter_map(|e| e.ok())
            .map(|e| e.path())
            .filter(|p| p.is_dir())
            .collect();
        if dirs.len() == 1 {
            return dirs[0].clone();
        }
    }
    extracted_dir.to_path_buf()
}
