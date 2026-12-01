use crate::manifest::Manifest;
use anyhow::{bail, Context, Result};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use walkdir::WalkDir;

#[derive(Debug, Clone)]
pub struct BuildArtifact {
    pub path: PathBuf,
    pub kind: String,
    pub assembler: String,
}

/// Builds the current `asmr` project (assembling all sources with `-I .asmr/include` and `-I <include>`).
/// - For `kind = "lib"`: archives objects into `.asmr/build/lib<archive>.a` (or validates headers if header-only).
/// - For `kind = "bin"`: links objects with `ld` into `.asmr/build/<name>`.
pub fn build_project(project_root: &Path, manifest: &Manifest) -> Result<BuildArtifact> {
    let assembler = manifest
        .target
        .assembler
        .first()
        .cloned()
        .unwrap_or_else(|| "gas".to_string());

    let asmr_dir = project_root.join(".asmr");
    let dep_include_dir = asmr_dir.join("include");
    let build_dir = asmr_dir.join("build");
    let obj_dir = build_dir.join("obj");
    fs::create_dir_all(&dep_include_dir)?;
    fs::create_dir_all(&obj_dir)?;

    let local_include_dir = project_root.join(&manifest.package.include);

    // Write `.asmr/include.rsp` so external build tools / IDEs can consume include paths easily.
    let mut rsp = format!("-I {}\n", dep_include_dir.display());
    if local_include_dir.exists() {
        rsp.push_str(&format!("-I {}\n", local_include_dir.display()));
    }
    fs::write(asmr_dir.join("include.rsp"), rsp)?;

    let sources = collect_sources(project_root, manifest)?;
    let mut objects = Vec::new();

    for src in &sources {
        let stem = src
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("unit");
        let obj_path = obj_dir.join(format!("{stem}.o"));
        assemble_one(
            &assembler,
            src,
            &obj_path,
            &dep_include_dir,
            &local_include_dir,
            &manifest.build.flags,
        )?;
        objects.push(obj_path);
    }

    if manifest.package.kind == "bin" {
        if objects.is_empty() {
            bail!(
                "No assembly source files found in {} for binary \"{}\"",
                manifest.package.src,
                manifest.package.name
            );
        }
        let bin_path = build_dir.join(&manifest.package.name);
        let linker = manifest
            .build
            .linker
            .as_deref()
            .unwrap_or("ld");
        let mut cmd = Command::new(linker);
        cmd.arg("-o").arg(&bin_path);
        for obj in &objects {
            cmd.arg(obj);
        }
        for arg in &manifest.build.link_args {
            cmd.arg(arg);
        }
        let status = cmd
            .status()
            .with_context(|| format!("Failed to invoke linker `{linker}`"))?;
        if !status.success() {
            bail!("Linker `{linker}` failed with status {status}");
        }
        Ok(BuildArtifact {
            path: bin_path,
            kind: "bin".into(),
            assembler,
        })
    } else {
        let archive_name = manifest
            .package
            .archive
            .clone()
            .unwrap_or_else(|| manifest.effective_prefix());
        let lib_path = build_dir.join(format!("lib{archive_name}.a"));
        if !objects.is_empty() {
            let mut cmd = Command::new("ar");
            cmd.arg("rcs").arg(&lib_path);
            for obj in &objects {
                cmd.arg(obj);
            }
            let status = cmd.status().context("Failed to invoke `ar`")?;
            if !status.success() {
                bail!("`ar` failed with status {status}");
            }
        }
        Ok(BuildArtifact {
            path: lib_path,
            kind: "lib".into(),
            assembler,
        })
    }
}

fn collect_sources(project_root: &Path, manifest: &Manifest) -> Result<Vec<PathBuf>> {
    if let Some(entry) = &manifest.package.entry {
        let p = project_root.join(entry);
        if !p.exists() {
            bail!("Entry file not found: {}", p.display());
        }
        return Ok(vec![p]);
    }

    let src_dir = project_root.join(&manifest.package.src);
    if !src_dir.exists() {
        return Ok(Vec::new());
    }

    let mut files: Vec<PathBuf> = WalkDir::new(&src_dir)
        .into_iter()
        .filter_map(|e| e.ok())
        .filter(|e| e.file_type().is_file())
        .map(|e| e.into_path())
        .filter(|p| {
            matches!(
                p.extension()
                    .and_then(|e| e.to_str())
                    .map(|s| s.to_ascii_lowercase())
                    .as_deref(),
                Some("s" | "asm" | "nasm" | "fasm")
            )
        })
        .collect();
    files.sort();
    Ok(files)
}

fn assemble_one(
    assembler: &str,
    src: &Path,
    obj: &Path,
    dep_include: &Path,
    local_include: &Path,
    extra_flags: &[String],
) -> Result<()> {
    match assembler {
        "gas" => {
            let mut cmd = Command::new("as");
            cmd.arg("--64").arg("-I").arg(dep_include);
            if local_include.exists() {
                cmd.arg("-I").arg(local_include);
            }
            for f in extra_flags {
                cmd.arg(f);
            }
            cmd.arg("-o").arg(obj).arg(src);
            let status = cmd
                .status()
                .context("Failed to invoke GNU `as` (is binutils installed?)")?;
            if !status.success() {
                bail!("`as` failed on {}", src.display());
            }
        }
        "nasm" => {
            let mut cmd = Command::new("nasm");
            cmd.arg("-f")
                .arg("elf64")
                .arg("-I")
                .arg(format!("{}/", dep_include.display()));
            if local_include.exists() {
                cmd.arg("-I")
                    .arg(format!("{}/", local_include.display()));
            }
            for f in extra_flags {
                cmd.arg(f);
            }
            cmd.arg("-o").arg(obj).arg(src);
            let status = cmd
                .status()
                .context("Failed to invoke `nasm` (is nasm installed?)")?;
            if !status.success() {
                bail!("`nasm` failed on {}", src.display());
            }
        }
        "fasm" => {
            let mut cmd = Command::new("fasm");
            for f in extra_flags {
                cmd.arg(f);
            }
            cmd.arg(src).arg(obj);
            let status = cmd
                .status()
                .context("Failed to invoke `fasm` (is fasm installed?)")?;
            if !status.success() {
                bail!("`fasm` failed on {}", src.display());
            }
        }
        other => bail!("Unsupported assembler: {other}"),
    }
    Ok(())
}
