use crate::index::{IndexEntry, SparseIndexClient};
use crate::lockfile::{LockedPackage, Lockfile};
use crate::manifest::{DependencySpec, Manifest, TargetSpec};
use anyhow::{anyhow, bail, Context, Result};
use semver::{Version, VersionReq};
use std::collections::{BTreeMap, HashSet, VecDeque};
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug, Clone)]
pub enum ResolvedSource {
    Registry {
        index_url: String,
        url: String,
        sha256: String,
    },
    Git {
        url: String,
        tag: Option<String>,
        rev: String,
        local_checkout: PathBuf,
    },
    Path {
        abs_path: PathBuf,
        rel_display: String,
    },
}

#[derive(Debug, Clone)]
pub struct ResolvedPackage {
    pub name: String,
    pub version: String,
    pub source: ResolvedSource,
    pub target: TargetSpec,
    pub dependencies: Vec<String>,
}

/// Target-aware dependency resolver (SemVer + arch/abi/os/assembler filtering).
pub fn resolve_dependencies(
    manifest: &Manifest,
    project_root: &Path,
    index: &SparseIndexClient,
) -> Result<(Vec<ResolvedPackage>, Lockfile)> {
    let consumer_target = &manifest.target;
    let mut resolved: BTreeMap<String, ResolvedPackage> = BTreeMap::new();
    let mut queue: VecDeque<(String, DependencySpec)> = VecDeque::new();
    let mut visiting: HashSet<String> = HashSet::new();

    for (name, spec) in &manifest.dependencies {
        queue.push_back((name.clone(), spec.clone()));
    }

    while let Some((dep_name, spec)) = queue.pop_front() {
        if resolved.contains_key(&dep_name) {
            continue;
        }
        if !visiting.insert(dep_name.clone()) {
            continue;
        }

        let pkg = match spec {
            DependencySpec::Simple(req_str) => {
                resolve_from_registry(&dep_name, &req_str, consumer_target, index)?
            }
            DependencySpec::Detailed(det) => {
                if let Some(rel_path) = det.path {
                    resolve_from_path(&dep_name, &rel_path, project_root, consumer_target)?
                } else if let Some(git_url) = det.git {
                    resolve_from_git(
                        &dep_name,
                        &git_url,
                        det.tag.as_deref(),
                        det.rev.as_deref(),
                        det.branch.as_deref(),
                        consumer_target,
                    )?
                } else {
                    let req_str = det.version.unwrap_or_else(|| "*".to_string());
                    resolve_from_registry(&dep_name, &req_str, consumer_target, index)?
                }
            }
        };

        // Enqueue transitive registry dependencies.
        if let ResolvedSource::Registry { .. } = &pkg.source {
            let entries = index.fetch_package(&dep_name)?;
            if let Some(entry) = entries.iter().find(|e| e.vers == pkg.version) {
                for sub in &entry.deps {
                    if !sub.optional && !resolved.contains_key(&sub.name) {
                        queue.push_back((sub.name.clone(), DependencySpec::Simple(sub.req.clone())));
                    }
                }
            }
        }

        resolved.insert(dep_name, pkg);
    }

    let packages: Vec<ResolvedPackage> = resolved.into_values().collect();
    let mut lock = Lockfile::default();
    for p in &packages {
        let (source_str, url, sha256) = match &p.source {
            ResolvedSource::Registry {
                index_url,
                url,
                sha256,
            } => (
                format!("registry+{index_url}"),
                Some(url.clone()),
                Some(sha256.clone()),
            ),
            ResolvedSource::Git { url, tag, rev, .. } => {
                let s = if let Some(t) = tag {
                    format!("git+{url}?tag={t}#{rev}")
                } else {
                    format!("git+{url}#{rev}")
                };
                (s, None, None)
            }
            ResolvedSource::Path { rel_display, .. } => (format!("path+{rel_display}"), None, None),
        };

        lock.packages.push(LockedPackage {
            name: p.name.clone(),
            version: p.version.clone(),
            source: source_str,
            url,
            sha256,
            arch: p.target.arch.clone(),
            abi: p.target.abi.clone(),
            os: p.target.os.clone(),
            assembler: p.target.assembler.clone(),
            dependencies: p.dependencies.clone(),
        });
    }

    Ok((packages, lock))
}

fn resolve_from_registry(
    name: &str,
    req_str: &str,
    consumer_target: &TargetSpec,
    index: &SparseIndexClient,
) -> Result<ResolvedPackage> {
    let req = VersionReq::parse(req_str)
        .with_context(|| format!("Invalid version requirement \"{req_str}\" for {name}"))?;
    let entries = index.fetch_package(name)?;

    let best = select_best_entry(&entries, &req, consumer_target).ok_or_else(|| {
        anyhow!(
            "No compatible version of \"{}\" matches requirement \"{}\" for target (arch={:?}, abi={:?}, os={:?}, assembler={:?})",
            name,
            req_str,
            consumer_target.arch,
            consumer_target.abi,
            consumer_target.os,
            consumer_target.assembler
        )
    })?;

    Ok(ResolvedPackage {
        name: best.name.clone(),
        version: best.vers.clone(),
        source: ResolvedSource::Registry {
            index_url: index.base_url().to_string(),
            url: best.dist.url.clone(),
            sha256: best.dist.sha256.clone(),
        },
        target: best.target.clone(),
        dependencies: best
            .deps
            .iter()
            .filter(|d| !d.optional)
            .map(|d| format!("{} {}", d.name, d.req))
            .collect(),
    })
}

pub fn select_best_entry<'a>(
    entries: &'a [IndexEntry],
    req: &VersionReq,
    consumer_target: &TargetSpec,
) -> Option<&'a IndexEntry> {
    let mut candidates: Vec<(Version, &IndexEntry)> = entries
        .iter()
        .filter(|e| !e.yanked)
        .filter(|e| e.target.is_compatible_with(consumer_target))
        .filter_map(|e| {
            let v = Version::parse(&e.vers).ok()?;
            if req.matches(&v) {
                Some((v, e))
            } else {
                None
            }
        })
        .collect();
    candidates.sort_by(|a, b| b.0.cmp(&a.0));
    candidates.first().map(|(_, e)| *e)
}

fn resolve_from_path(
    expected_name: &str,
    rel_path: &str,
    project_root: &Path,
    consumer_target: &TargetSpec,
) -> Result<ResolvedPackage> {
    let abs_path = project_root
        .join(rel_path)
        .canonicalize()
        .with_context(|| format!("Path dependency \"{}\" not found: {}", expected_name, rel_path))?;
    let dep_manifest = Manifest::load(&abs_path.join("asmr.toml"))?;
    if !dep_manifest.target.is_compatible_with(consumer_target) {
        bail!(
            "Local dependency \"{}\" at {} is not compatible with project target",
            expected_name,
            rel_path
        );
    }
    Ok(ResolvedPackage {
        name: dep_manifest.package.name,
        version: dep_manifest.package.version,
        source: ResolvedSource::Path {
            abs_path,
            rel_display: rel_path.to_string(),
        },
        target: dep_manifest.target,
        dependencies: Vec::new(),
    })
}

fn resolve_from_git(
    expected_name: &str,
    git_url: &str,
    tag: Option<&str>,
    rev: Option<&str>,
    branch: Option<&str>,
    consumer_target: &TargetSpec,
) -> Result<ResolvedPackage> {
    let git_cache = crate::cache::cache_root()?.join("git");
    std::fs::create_dir_all(&git_cache)?;
    let key = crate::cache::sha256_bytes(
        format!(
            "{}|{}|{}|{}",
            git_url,
            tag.unwrap_or(""),
            rev.unwrap_or(""),
            branch.unwrap_or("")
        )
        .as_bytes(),
    );
    let checkout_dir = git_cache.join(&key[..16]);

    if !checkout_dir.exists() {
        let mut cmd = Command::new("git");
        cmd.arg("clone").arg("--depth").arg("1");
        if let Some(t) = tag {
            cmd.arg("--branch").arg(t);
        } else if let Some(b) = branch {
            cmd.arg("--branch").arg(b);
        }
        cmd.arg(git_url).arg(&checkout_dir);
        let status = cmd.status().context("Failed to execute `git clone`")?;
        if !status.success() {
            bail!("`git clone` failed for {}", git_url);
        }
        if let Some(r) = rev {
            let status = Command::new("git")
                .current_dir(&checkout_dir)
                .args(["checkout", r])
                .status()?;
            if !status.success() {
                bail!("`git checkout {}` failed for {}", r, git_url);
            }
        }
    }

    let head = Command::new("git")
        .current_dir(&checkout_dir)
        .args(["rev-parse", "HEAD"])
        .output()?;
    let resolved_rev = String::from_utf8_lossy(&head.stdout).trim().to_string();

    let dep_manifest = Manifest::load(&checkout_dir.join("asmr.toml"))?;
    if !dep_manifest.target.is_compatible_with(consumer_target) {
        bail!(
            "Git dependency \"{}\" ({}) is incompatible with project target",
            expected_name,
            git_url
        );
    }

    Ok(ResolvedPackage {
        name: dep_manifest.package.name,
        version: dep_manifest.package.version,
        source: ResolvedSource::Git {
            url: git_url.to_string(),
            tag: tag.map(|s| s.to_string()),
            rev: resolved_rev,
            local_checkout: checkout_dir,
        },
        target: dep_manifest.target,
        dependencies: Vec::new(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::index::DistInfo;

    fn sample_entry(vers: &str, asm: &str, yanked: bool) -> IndexEntry {
        IndexEntry {
            name: "sys-linux".into(),
            vers: vers.into(),
            yanked,
            repo: "LIghtJUNction/sys-linux".into(),
            prefix: "sys_linux".into(),
            target: TargetSpec {
                arch: vec!["x86_64".into()],
                abi: vec!["sysv".into()],
                os: vec!["linux".into()],
                assembler: vec![asm.into()],
            },
            deps: vec![],
            dist: DistInfo {
                url: "https://example.com/pkg.tar.gz".into(),
                sha256: "deadbeef".into(),
                size: 42,
            },
            description: None,
            license: None,
        }
    }

    #[test]
    fn resolver_filters_by_assembler_and_yanked() {
        let entries = vec![
            sample_entry("0.1.0", "gas", false),
            sample_entry("0.2.0", "gas", true),  // yanked
            sample_entry("0.3.0", "nasm", false), // wrong assembler
        ];
        let consumer = TargetSpec {
            arch: vec!["x86_64".into()],
            abi: vec!["sysv".into()],
            os: vec!["linux".into()],
            assembler: vec!["gas".into()],
        };
        let req = VersionReq::parse("^0.1").unwrap();
        let best = select_best_entry(&entries, &req, &consumer).unwrap();
        assert_eq!(best.vers, "0.1.0");
    }
}
