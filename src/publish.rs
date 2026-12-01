use crate::cache::sha256_file;
use crate::index::{shard_path, DistInfo, IndexDep, IndexEntry};
use crate::linter::lint_project;
use crate::manifest::{DependencySpec, Manifest, DEFAULT_INDEX_REPO};
use anyhow::{bail, Context, Result};
use colored::Colorize;
use flate2::write::GzEncoder;
use flate2::Compression;
use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::process::Command;
use walkdir::WalkDir;

pub struct PublishOptions {
    pub dry_run: bool,
    pub allow_dirty: bool,
    pub index_repo: String,
}

impl Default for PublishOptions {
    fn default() -> Self {
        Self {
            dry_run: false,
            allow_dirty: false,
            index_repo: DEFAULT_INDEX_REPO.to_string(),
        }
    }
}

pub fn publish_project(project_root: &Path, opts: &PublishOptions) -> Result<()> {
    let manifest = Manifest::load(&project_root.join("asmr.toml"))?;
    let repo = manifest
        .package
        .repository
        .clone()
        .context("`package.repository` (e.g. \"owner/repo\") is required to publish")?;

    // 1. Namespace lint
    let violations = lint_project(project_root, &manifest)?;
    if !violations.is_empty() {
        for v in &violations {
            eprintln!(
                "  {} {}:{} — {} `{}` must start with {}",
                "✗".red().bold(),
                v.file.display(),
                v.line,
                v.kind,
                v.symbol.yellow(),
                v.expected_prefix.cyan()
            );
        }
        bail!(
            "Namespace lint failed with {} violation(s). Fix them before publishing.",
            violations.len()
        );
    }
    println!("  {} Namespace lint passed", "✓".green().bold());

    // 2. Git clean check
    if !opts.allow_dirty {
        let status = Command::new("git")
            .current_dir(project_root)
            .args(["status", "--porcelain"])
            .output()
            .context("Failed to run `git status`")?;
        if !status.stdout.is_empty() {
            bail!("Git working tree is dirty. Commit changes first or pass --allow-dirty.");
        }
    }

    // 3. Deterministic tarball packaging
    let dist_dir = project_root.join(".asmr/dist");
    fs::create_dir_all(&dist_dir)?;
    let tarball_name = format!("{}-{}.tar.gz", manifest.package.name, manifest.package.version);
    let tarball_path = dist_dir.join(&tarball_name);
    create_package_tarball(project_root, &manifest, &tarball_path)?;

    let sha256 = sha256_file(&tarball_path)?;
    let size = fs::metadata(&tarball_path)?.len();
    let tag = format!("v{}", manifest.package.version);
    let download_url = format!(
        "https://github.com/{repo}/releases/download/{tag}/{tarball_name}"
    );

    println!(
        "  {} Packaged {} ({} bytes, sha256: {}…)",
        "✓".green().bold(),
        tarball_name.bold(),
        size,
        &sha256[..12]
    );

    // 4. Construct Sparse Index NDJSON entry
    let mut deps = Vec::new();
    for (dep_name, spec) in &manifest.dependencies {
        match spec {
            DependencySpec::Simple(req) => deps.push(IndexDep {
                name: dep_name.clone(),
                req: req.clone(),
                optional: false,
            }),
            DependencySpec::Detailed(d) => {
                if let Some(req) = &d.version {
                    deps.push(IndexDep {
                        name: dep_name.clone(),
                        req: req.clone(),
                        optional: d.optional,
                    });
                } else {
                    bail!(
                        "Published packages cannot depend on non-registry path/git dependency \"{}\"",
                        dep_name
                    );
                }
            }
        }
    }

    let entry = IndexEntry {
        name: manifest.package.name.clone(),
        vers: manifest.package.version.clone(),
        yanked: false,
        repo: repo.clone(),
        prefix: manifest.effective_prefix(),
        target: manifest.target.clone(),
        deps,
        dist: DistInfo {
            url: download_url.clone(),
            sha256,
            size,
        },
        description: manifest.package.description.clone(),
        license: manifest.package.license.clone(),
    };

    let ndjson_line = serde_json::to_string(&entry)?;
    let shard = shard_path(&manifest.package.name);

    if opts.dry_run {
        println!("\n{} Dry run complete. Index record for `{}`:", "ℹ".cyan().bold(), shard);
        println!("{ndjson_line}");
        return Ok(());
    }

    // 5. Tag & push GitHub Release via `gh`
    let _ = Command::new("git")
        .current_dir(project_root)
        .args(["tag", "-f", &tag])
        .status();
    let push_status = Command::new("git")
        .current_dir(project_root)
        .args(["push", "origin", &tag])
        .status()
        .context("Failed to push git tag")?;
    if !push_status.success() {
        bail!("Failed to push git tag {tag} to origin");
    }

    let rel_status = Command::new("gh")
        .current_dir(project_root)
        .args([
            "release",
            "create",
            &tag,
            tarball_path.to_str().unwrap(),
            "--repo",
            &repo,
            "--title",
            &format!("{} {}", manifest.package.name, tag),
            "--notes",
            &format!(
                "Published `{}` `{}` via `asmr publish`.\n\n- SHA-256: `{}`",
                manifest.package.name, manifest.package.version, entry.dist.sha256
            ),
        ])
        .status()
        .context("Failed to run `gh release create`")?;
    if !rel_status.success() {
        bail!("`gh release create` failed for {repo}@{tag}");
    }
    println!("  {} Published GitHub Release {}", "✓".green().bold(), download_url);

    // 6. Submit PR to `asmr-index`
    submit_index_pr(&opts.index_repo, &shard, &ndjson_line, &manifest)?;
    println!(
        "  {} Submitted PR to {} ({})",
        "✓".green().bold(),
        opts.index_repo.cyan(),
        shard
    );

    Ok(())
}

pub fn create_package_tarball(
    project_root: &Path,
    manifest: &Manifest,
    out_path: &Path,
) -> Result<()> {
    let file = File::create(out_path)?;
    let enc = GzEncoder::new(file, Compression::default());
    let mut tar = tar::Builder::new(enc);

    let root_prefix = format!("{}-{}", manifest.package.name, manifest.package.version);
    let mut files_to_pack: Vec<PathBuf> = Vec::new();

    for top in ["asmr.toml", "README.md", "LICENSE"] {
        let p = project_root.join(top);
        if p.exists() {
            files_to_pack.push(p);
        }
    }

    for dir_name in [&manifest.package.include, &manifest.package.src] {
        let dir = project_root.join(dir_name);
        if dir.exists() {
            for entry in WalkDir::new(&dir).into_iter().filter_map(|e| e.ok()) {
                if entry.file_type().is_file() {
                    files_to_pack.push(entry.into_path());
                }
            }
        }
    }

    files_to_pack.sort();
    files_to_pack.dedup();

    for path in files_to_pack {
        let rel = path.strip_prefix(project_root)?;
        let archive_path = Path::new(&root_prefix).join(rel);
        tar.append_path_with_name(&path, &archive_path)?;
    }

    let enc = tar.into_inner()?;
    enc.finish()?;
    Ok(())
}

fn submit_index_pr(
    index_repo: &str,
    shard: &str,
    ndjson_line: &str,
    manifest: &Manifest,
) -> Result<()> {
    let work_dir = std::env::temp_dir().join(format!("asmr-index-pr-{}", std::process::id()));
    if work_dir.exists() {
        let _ = fs::remove_dir_all(&work_dir);
    }

    let clone = Command::new("gh")
        .args(["repo", "clone", index_repo, work_dir.to_str().unwrap(), "--", "--depth", "1"])
        .status()
        .context("Failed to clone asmr-index via `gh`")?;
    if !clone.success() {
        bail!("Failed to clone index repository {}", index_repo);
    }

    let branch = format!("publish/{}-{}", manifest.package.name, manifest.package.version);
    let _ = Command::new("git")
        .current_dir(&work_dir)
        .args(["checkout", "-b", &branch])
        .status()?;

    let shard_file = work_dir.join(shard);
    if let Some(parent) = shard_file.parent() {
        fs::create_dir_all(parent)?;
    }

    let mut content = if shard_file.exists() {
        fs::read_to_string(&shard_file)?
    } else {
        String::new()
    };
    if !content.is_empty() && !content.ends_with('\n') {
        content.push('\n');
    }
    content.push_str(ndjson_line);
    content.push('\n');
    fs::write(&shard_file, content)?;

    let commit_msg = format!(
        "publish: {} {}",
        manifest.package.name, manifest.package.version
    );
    let _ = Command::new("git")
        .current_dir(&work_dir)
        .args(["add", shard])
        .status()?;
    let _ = Command::new("git")
        .current_dir(&work_dir)
        .args(["commit", "-m", &commit_msg])
        .status()?;
    let _ = Command::new("git")
        .current_dir(&work_dir)
        .args(["push", "-u", "origin", &branch])
        .status()?;

    let pr = Command::new("gh")
        .current_dir(&work_dir)
        .args([
            "pr",
            "create",
            "--repo",
            index_repo,
            "--title",
            &commit_msg,
            "--body",
            &format!(
                "Automated publish PR created by `asmr publish` for `{}` `{}`.",
                manifest.package.name, manifest.package.version
            ),
        ])
        .status()?;

    let _ = fs::remove_dir_all(&work_dir);

    if !pr.success() {
        bail!("`gh pr create` failed for {}", index_repo);
    }
    Ok(())
}
