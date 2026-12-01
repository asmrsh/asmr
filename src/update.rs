use crate::cache::ensure_tarball_in_cas;
use crate::index::SparseIndexClient;
use crate::native;
use anyhow::{anyhow, bail, Context, Result};
use colored::Colorize;
use semver::Version;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use walkdir::WalkDir;

/// Self-updates the `asmr` binary directly from `as/mr/asmr` in the `asmr-index` registry.
pub fn self_update(index_url: Option<String>, check_only: bool, force: bool) -> Result<()> {
    let current = Version::parse(env!("CARGO_PKG_VERSION"))?;
    let host_arch = std::env::consts::ARCH;
    let host_os = std::env::consts::OS;

    let client = SparseIndexClient::new(index_url)?;
    let entries = client
        .fetch_package("asmr")
        .context("Failed to query `asmr` package from asmr-index")?;

    let mut compatible: Vec<(Version, _)> = entries
        .into_iter()
        .filter(|e| !e.yanked)
        .filter(|e| {
            e.target.arch.iter().any(|a| a == host_arch)
                && e.target.os.iter().any(|o| o == host_os)
        })
        .filter_map(|e| Version::parse(&e.vers).ok().map(|v| (v, e)))
        .collect();
    compatible.sort_by(|a, b| b.0.cmp(&a.0));

    let (latest_ver, latest) = compatible.into_iter().next().ok_or_else(|| {
        anyhow!(
            "No published `asmr` release in {} supports {}-{}",
            client.base_url(),
            host_arch,
            host_os
        )
    })?;

    if latest_ver <= current && !force {
        println!(
            "{} asmr {} is already up to date (latest in registry: {})",
            "✓".green().bold(),
            format!("v{current}").cyan(),
            format!("v{latest_ver}").cyan()
        );
        return Ok(());
    }

    if check_only {
        println!(
            "{} Update available: {} -> {} ({})",
            "↑".yellow().bold(),
            format!("v{current}").dimmed(),
            format!("v{latest_ver}").green().bold(),
            latest.dist.url
        );
        return Ok(());
    }

    println!(
        "{} Downloading asmr {} from registry ({}…)",
        "↓".cyan().bold(),
        format!("v{latest_ver}").green().bold(),
        &latest.dist.sha256[..12]
    );

    let cas_dir = ensure_tarball_in_cas(&latest.dist.url, &latest.dist.sha256)?;
    let new_bin = find_asmr_binary(&cas_dir).ok_or_else(|| {
        anyhow!(
            "Downloaded release archive for asmr v{} does not contain an `asmr` executable",
            latest_ver
        )
    })?;

    let current_exe = std::env::current_exe().context("Unable to resolve current executable path")?;
    let parent = current_exe
        .parent()
        .context("Current executable has no parent directory")?;
    let staged = parent.join(format!(".asmr-update-{}.tmp", std::process::id()));

    fs::copy(&new_bin, &staged)
        .with_context(|| format!("Failed to stage updated binary at {}", staged.display()))?;

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&staged, fs::Permissions::from_mode(0o755))?;
    }

    fs::rename(&staged, &current_exe).with_context(|| {
        let _ = fs::remove_file(&staged);
        format!(
            "Failed to replace {} (check write permissions)",
            current_exe.display()
        )
    })?;

    println!(
        "{} Updated asmr {} -> {} ({})",
        "✓".green().bold(),
        format!("v{current}").dimmed(),
        format!("v{latest_ver}").green().bold(),
        current_exe.display()
    );
    Ok(())
}

fn find_asmr_binary(dir: &Path) -> Option<PathBuf> {
    for entry in WalkDir::new(dir).into_iter().filter_map(|e| e.ok()) {
        if entry.file_type().is_file() && entry.file_name() == "asmr" {
            return Some(entry.into_path());
        }
    }
    None
}

/// Checks local toolchain, self-hosted native assembly status, and registry connectivity.
pub fn run_doctor(index_url: Option<String>) -> Result<()> {
    println!("{}", "asmr doctor — Environment & Ecosystem Diagnostics".bold());
    println!(
        "  {} version:     v{} ({}-{})",
        "•".cyan(),
        env!("CARGO_PKG_VERSION"),
        std::env::consts::ARCH,
        std::env::consts::OS
    );
    println!(
        "  {} self-hosted: native_asm={} self_hosted={} (powered by asmr-std + clasm)",
        "•".cyan(),
        native::is_native_asm_enabled(),
        native::is_self_hosted()
    );

    let tools = [
        ("as", &["--version"][..], true),
        ("ld", &["--version"][..], true),
        ("ar", &["--version"][..], true),
        ("git", &["--version"][..], true),
        ("gh", &["--version"][..], false),
        ("nasm", &["-v"][..], false),
        ("fasm", &["-version"][..], false),
    ];

    let mut missing_required = false;
    for (tool, args, required) in tools {
        match Command::new(tool).args(args).output() {
            Ok(out) if out.status.success() => {
                let first = String::from_utf8_lossy(&out.stdout)
                    .lines()
                    .next()
                    .unwrap_or("ok")
                    .to_string();
                println!("  {} {:<5} {}", "✓".green().bold(), tool, first.dimmed());
            }
            _ => {
                if required {
                    missing_required = true;
                    println!("  {} {:<5} missing (required)", "✗".red().bold(), tool);
                } else {
                    println!("  {} {:<5} not installed (optional)", "-".yellow(), tool);
                }
            }
        }
    }

    let client = SparseIndexClient::new(index_url)?;
    match client.fetch_search_index() {
        Ok(idx) => {
            println!(
                "  {} registry:    {} ({} package(s) indexed)",
                "✓".green().bold(),
                client.base_url().cyan(),
                idx.packages.len()
            );
        }
        Err(e) => {
            println!(
                "  {} registry:    {} (unreachable: {})",
                "✗".red().bold(),
                client.base_url(),
                e
            );
        }
    }

    if missing_required {
        bail!("One or more required toolchain binaries are missing.");
    }
    Ok(())
}
