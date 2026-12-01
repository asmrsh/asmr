mod builder;
mod cache;
mod index;
mod linter;
mod lockfile;
mod manifest;
mod native;
mod publish;
mod resolver;
mod update;

use anyhow::{bail, Context, Result};
use clap::{Parser, Subcommand};
use colored::Colorize;
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::Instant;

use crate::builder::build_project;
use crate::cache::{cache_root, ensure_tarball_in_cas, link_tree, locate_package_root};
use crate::index::SparseIndexClient;
use crate::linter::lint_project;
use crate::manifest::{
    validate_pkg_name, BuildSpec, DependencySpec, DetailedDep, ExportsSpec, Manifest, PackageMeta,
    TargetSpec, DEFAULT_INDEX_REPO,
};
use crate::publish::{publish_project, PublishOptions};
use crate::resolver::{resolve_dependencies, ResolvedSource};

#[derive(Parser)]
#[command(
    name = "asmr",
    version,
    about = "Zero-server, uv-fast assembly package manager (GitHub Pages Sparse Index + Releases)"
)]
struct Cli {
    /// Override Sparse Index base URL (or set ASMR_INDEX_URL)
    #[arg(long, global = true)]
    index: Option<String>,

    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    /// Initialize a new asmr assembly project in the current directory
    Init {
        /// Package name (defaults to directory name)
        #[arg(long)]
        name: Option<String>,
        /// Create a binary project (default: library)
        #[arg(long)]
        bin: bool,
        /// Assembler dialect: gas, nasm, or fasm
        #[arg(long, default_value = "gas")]
        assembler: String,
    },
    /// Add a dependency to asmr.toml and sync immediately
    Add {
        /// Package name (optionally name@version_req)
        package: String,
        /// Git repository URL
        #[arg(long)]
        git: Option<String>,
        /// Git tag
        #[arg(long)]
        tag: Option<String>,
        /// Local filesystem path
        #[arg(long)]
        path: Option<String>,
        /// Skip running `asmr sync` after editing asmr.toml
        #[arg(long)]
        no_sync: bool,
    },
    /// Remove a dependency from asmr.toml
    Remove { package: String },
    /// Resolve dependencies, populate CAS cache, hardlink `.asmr/include/`, and write `asmr.lock`
    Sync,
    /// Assemble (and link for binaries) the current project
    Build,
    /// Build and execute a binary project
    Run,
    /// Build and execute project assembly tests (tests/main.s)
    Test,
    /// Search packages in the Sparse Index
    Search { query: String },
    /// Show package metadata and versions from the Sparse Index
    Info { package: String },
    /// Check exported symbols and macros against namespace prefix rules
    Lint,
    /// Check toolchain and registry readiness
    Doctor,
    /// Self-update asmr from the asmr-index package registry
    Update {
        /// Check for updates without modifying the binary
        #[arg(long)]
        check: bool,
        /// Reinstall even if already on the latest version
        #[arg(long)]
        force: bool,
    },
    /// Package, verify, release on GitHub, and submit a PR to asmr-index
    Publish {
        /// Validate and build tarball without pushing tags or opening a PR
        #[arg(long)]
        dry_run: bool,
        /// Allow publishing with uncommitted git changes
        #[arg(long)]
        allow_dirty: bool,
        /// Target index repository (owner/repo)
        #[arg(long, default_value = DEFAULT_INDEX_REPO)]
        index_repo: String,
    },
    /// Manage the global content-addressed cache
    Cache {
        #[command(subcommand)]
        action: CacheAction,
    },
    /// Verify self-hosted native assembly routines linked from asmr-std
    SelfTest,
}

#[derive(Subcommand)]
enum CacheAction {
    /// Print cache directory path
    Dir,
    /// Clear all cached packages and index metadata
    Clean,
}

fn main() {
    if let Err(err) = run() {
        eprintln!("{} {:#}", "error:".red().bold(), err);
        std::process::exit(1);
    }
}

fn run() -> Result<()> {
    // Use `clasm` assembly CLI primitives for lightweight arg inspection.
    let raw_args: Vec<String> = std::env::args().skip(1).collect();
    let _flag_count = raw_args.iter().filter(|a| native::cli_is_flag(a)).count();

    let cli = Cli::parse();
    let cwd = std::env::current_dir()?;

    match cli.command {
        Commands::Init {
            name,
            bin,
            assembler,
        } => cmd_init(&cwd, name, bin, &assembler),
        Commands::Add {
            package,
            git,
            tag,
            path,
            no_sync,
        } => cmd_add(&cwd, &package, git, tag, path, no_sync, cli.index),
        Commands::Remove { package } => cmd_remove(&cwd, &package),
        Commands::Sync => cmd_sync(&cwd, cli.index),
        Commands::Build => cmd_build(&cwd),
        Commands::Run => cmd_run(&cwd),
        Commands::Test => cmd_test(&cwd),
        Commands::Search { query } => cmd_search(&query, cli.index),
        Commands::Info { package } => cmd_info(&package, cli.index),
        Commands::Lint => cmd_lint(&cwd),
        Commands::Doctor => update::run_doctor(cli.index),
        Commands::Update { check, force } => update::self_update(cli.index, check, force),
        Commands::Publish {
            dry_run,
            allow_dirty,
            index_repo,
        } => publish_project(
            &cwd,
            &PublishOptions {
                dry_run,
                allow_dirty,
                index_repo,
            },
        ),
        Commands::Cache { action } => cmd_cache(action),
        Commands::SelfTest => cmd_self_test(),
    }
}

fn cmd_init(cwd: &Path, name: Option<String>, bin: bool, assembler: &str) -> Result<()> {
    let manifest_path = cwd.join("asmr.toml");
    if manifest_path.exists() {
        bail!("asmr.toml already exists in {}", cwd.display());
    }

    let pkg_name = name.unwrap_or_else(|| {
        cwd.file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("my-asm")
            .to_ascii_lowercase()
            .replace('_', "-")
    });
    validate_pkg_name(&pkg_name)?;
    let prefix = pkg_name.replace('-', "_");

    let kind = if bin { "bin" } else { "lib" };
    let manifest = Manifest {
        package: PackageMeta {
            name: pkg_name.clone(),
            version: "0.1.0".into(),
            kind: kind.into(),
            entry: if bin {
                Some(if assembler == "gas" {
                    "src/main.s".into()
                } else {
                    "src/main.asm".into()
                })
            } else {
                None
            },
            include: "include".into(),
            src: "src".into(),
            archive: None,
            license: Some("MIT".into()),
            repository: None,
            description: Some(format!("{pkg_name} assembly package")),
        },
        target: TargetSpec {
            arch: vec!["x86_64".into()],
            abi: vec!["sysv".into()],
            os: vec!["linux".into()],
            assembler: vec![assembler.into()],
        },
        exports: ExportsSpec {
            prefix: Some(prefix.clone()),
            allow_unprefixed: false,
        },
        build: BuildSpec::default(),
        dependencies: BTreeMap::new(),
    };
    manifest.validate()?;
    manifest.save(&manifest_path)?;

    fs::create_dir_all(cwd.join("src"))?;
    fs::create_dir_all(cwd.join("include"))?;

    if bin {
        if assembler == "gas" {
            fs::write(
                cwd.join("src/main.s"),
                ".section .text\n.globl _start\n_start:\n    movq $60, %rax\n    xorq %rdi, %rdi\n    syscall\n",
            )?;
        } else {
            fs::write(
                cwd.join("src/main.asm"),
                "section .text\nglobal _start\n_start:\n    mov rax, 60\n    xor rdi, rdi\n    syscall\n",
            )?;
        }
    } else {
        let inc_dir = cwd.join("include").join(&pkg_name);
        fs::create_dir_all(&inc_dir)?;
        let upper = prefix.to_ascii_uppercase();
        if assembler == "gas" {
            fs::write(
                inc_dir.join("core.inc"),
                format!("# {pkg_name} public header\n.equ {upper}_VERSION, 1\n"),
            )?;
        } else {
            fs::write(
                inc_dir.join("core.inc"),
                format!("; {pkg_name} public header\n%define {upper}_VERSION 1\n"),
            )?;
        }
    }

    println!(
        "{} Initialized {} `{}` ({})",
        "✓".green().bold(),
        kind,
        pkg_name.bold(),
        assembler.cyan()
    );
    Ok(())
}

fn cmd_add(
    cwd: &Path,
    package: &str,
    git: Option<String>,
    tag: Option<String>,
    path: Option<String>,
    no_sync: bool,
    index_url: Option<String>,
) -> Result<()> {
    let manifest_path = cwd.join("asmr.toml");
    let mut manifest = Manifest::load(&manifest_path)?;

    let (pkg_name, explicit_req) = match package.split_once('@') {
        Some((n, v)) => (n.to_string(), Some(v.to_string())),
        None => (package.to_string(), None),
    };
    validate_pkg_name(&pkg_name)?;

    let spec = if let Some(p) = path {
        DependencySpec::Detailed(DetailedDep {
            path: Some(p),
            ..Default::default()
        })
    } else if let Some(g) = git {
        DependencySpec::Detailed(DetailedDep {
            git: Some(g),
            tag,
            ..Default::default()
        })
    } else {
        let req = if let Some(r) = explicit_req {
            r
        } else {
            let client = SparseIndexClient::new(index_url.clone())?;
            let entries = client.fetch_package(&pkg_name)?;
            let latest = entries
                .iter()
                .filter(|e| !e.yanked && e.target.is_compatible_with(&manifest.target))
                .last()
                .or_else(|| entries.last())
                .context("No versions found for package")?;
            format!("^{}", latest.vers)
        };
        DependencySpec::Simple(req)
    };

    manifest.dependencies.insert(pkg_name.clone(), spec);
    manifest.save(&manifest_path)?;
    println!("{} Added `{}` to asmr.toml", "✓".green().bold(), pkg_name.bold());

    if !no_sync {
        cmd_sync(cwd, index_url)?;
    }
    Ok(())
}

fn cmd_remove(cwd: &Path, package: &str) -> Result<()> {
    let manifest_path = cwd.join("asmr.toml");
    let mut manifest = Manifest::load(&manifest_path)?;
    if manifest.dependencies.remove(package).is_none() {
        bail!("Dependency `{package}` is not in asmr.toml");
    }
    manifest.save(&manifest_path)?;
    println!("{} Removed `{}` from asmr.toml", "✓".green().bold(), package.bold());
    Ok(())
}

fn cmd_sync(cwd: &Path, index_url: Option<String>) -> Result<()> {
    let t0 = Instant::now();
    let manifest = Manifest::load(&cwd.join("asmr.toml"))?;
    let client = SparseIndexClient::new(index_url)?;

    let (packages, mut lock) = resolve_dependencies(&manifest, cwd, &client)?;
    let include_root = cwd.join(".asmr/include");
    if include_root.exists() {
        fs::remove_dir_all(&include_root)?;
    }
    fs::create_dir_all(&include_root)?;

    let mut total_files = 0usize;
    for pkg in &packages {
        let pkg_root: PathBuf = match &pkg.source {
            ResolvedSource::Registry { url, sha256, .. } => {
                let cas = ensure_tarball_in_cas(url, sha256)?;
                locate_package_root(&cas)
            }
            ResolvedSource::Git { local_checkout, .. } => local_checkout.clone(),
            ResolvedSource::Path { abs_path, .. } => abs_path.clone(),
        };

        let src_inc = pkg_root.join("include");
        let dst_dir = if src_inc.join(&pkg.name).exists() {
            // Package already nests under include/<pkg-name>/
            let n = link_tree(&src_inc.join(&pkg.name), &include_root.join(&pkg.name))?;
            total_files += n;
            include_root.join(&pkg.name)
        } else if src_inc.exists() {
            let n = link_tree(&src_inc, &include_root.join(&pkg.name))?;
            total_files += n;
            include_root.join(&pkg.name)
        } else {
            include_root.join(&pkg.name)
        };

        let _ = dst_dir;
        println!(
            "  {} {} {} {}",
            "+".green().bold(),
            pkg.name.bold(),
            pkg.version.dimmed(),
            format!("[{}]", pkg.target.assembler.join(",")).cyan()
        );
    }

    lock.save(&cwd.join("asmr.lock"))?;
    let elapsed_ms = t0.elapsed().as_millis();
    println!(
        "{} Synced {} package(s) ({} file(s) hardlinked) in {}ms",
        "✓".green().bold(),
        packages.len(),
        total_files,
        elapsed_ms
    );
    Ok(())
}

fn cmd_build(cwd: &Path) -> Result<()> {
    let t0 = Instant::now();
    let manifest = Manifest::load(&cwd.join("asmr.toml"))?;
    let artifact = build_project(cwd, &manifest)?;
    println!(
        "{} Built {} `{}` ({}) -> {} in {}ms",
        "✓".green().bold(),
        artifact.kind,
        manifest.package.name.bold(),
        artifact.assembler.cyan(),
        artifact.path.display(),
        t0.elapsed().as_millis()
    );
    Ok(())
}

fn cmd_run(cwd: &Path) -> Result<()> {
    let manifest = Manifest::load(&cwd.join("asmr.toml"))?;
    if manifest.package.kind != "bin" {
        bail!("`asmr run` requires `package.kind = \"bin\"`");
    }
    let artifact = build_project(cwd, &manifest)?;
    let status = Command::new(&artifact.path)
        .status()
        .with_context(|| format!("Failed to execute {}", artifact.path.display()))?;
    if !status.success() {
        std::process::exit(status.code().unwrap_or(1));
    }
    Ok(())
}

fn cmd_test(cwd: &Path) -> Result<()> {
    let mut manifest = Manifest::load(&cwd.join("asmr.toml"))?;
    let test_entry = if cwd.join("tests/main.s").exists() {
        "tests/main.s"
    } else if cwd.join("tests/main.asm").exists() {
        "tests/main.asm"
    } else {
        bail!("No test entrypoint found (expected tests/main.s or tests/main.asm)");
    };
    manifest.package.kind = "bin".into();
    manifest.package.name = format!("{}-test", manifest.package.name);
    manifest.package.entry = Some(test_entry.into());
    let artifact = build_project(cwd, &manifest)?;
    let status = Command::new(&artifact.path)
        .status()
        .with_context(|| format!("Failed to run test binary {}", artifact.path.display()))?;
    if !status.success() {
        bail!("Assembly test `{test_entry}` failed with exit code {:?}", status.code());
    }
    println!("{} Assembly test `{test_entry}` passed", "✓".green().bold());
    Ok(())
}

fn cmd_search(query: &str, index_url: Option<String>) -> Result<()> {
    let client = SparseIndexClient::new(index_url)?;
    let idx = client.fetch_search_index()?;
    let q = query.to_ascii_lowercase();
    let matches: Vec<_> = idx
        .packages
        .iter()
        .filter(|p| {
            p.name.to_ascii_lowercase().contains(&q)
                || p.description.to_ascii_lowercase().contains(&q)
        })
        .collect();

    if matches.is_empty() {
        println!("No packages matching \"{query}\".");
        return Ok(());
    }

    for p in matches {
        println!(
            "{} {}  {}  {}",
            p.name.green().bold(),
            p.latest.cyan(),
            format!("[{} | {}]", p.arch.join(","), p.assembler.join(",")).dimmed(),
            p.description
        );
    }
    Ok(())
}

fn cmd_info(package: &str, index_url: Option<String>) -> Result<()> {
    let client = SparseIndexClient::new(index_url)?;
    let entries = client.fetch_package(package)?;
    let latest = entries.last().context("Package has no published versions")?;

    println!("{} {}", latest.name.green().bold(), latest.vers.cyan());
    if let Some(desc) = &latest.description {
        println!("  description: {desc}");
    }
    println!("  repository:  https://github.com/{}", latest.repo);
    println!("  prefix:      {}_", latest.prefix);
    println!("  arch:        {}", latest.target.arch.join(", "));
    println!("  abi:         {}", latest.target.abi.join(", "));
    println!("  os:          {}", latest.target.os.join(", "));
    println!("  assembler:   {}", latest.target.assembler.join(", "));
    println!("  sha256:      {}", latest.dist.sha256);
    println!(
        "  versions:    {}",
        entries
            .iter()
            .map(|e| e.vers.as_str())
            .collect::<Vec<_>>()
            .join(", ")
    );
    Ok(())
}

fn cmd_lint(cwd: &Path) -> Result<()> {
    let manifest = Manifest::load(&cwd.join("asmr.toml"))?;
    let violations = lint_project(cwd, &manifest)?;
    if violations.is_empty() {
        println!(
            "{} Namespace lint passed (prefix `{}_`)",
            "✓".green().bold(),
            manifest.effective_prefix()
        );
        return Ok(());
    }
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
    bail!("Found {} namespace violation(s)", violations.len());
}

fn cmd_cache(action: CacheAction) -> Result<()> {
    let root = cache_root()?;
    match action {
        CacheAction::Dir => println!("{}", root.display()),
        CacheAction::Clean => {
            if root.exists() {
                fs::remove_dir_all(&root)?;
            }
            println!("{} Cleared cache at {}", "✓".green().bold(), root.display());
        }
    }
    Ok(())
}

fn cmd_self_test() -> Result<()> {
    let h = native::fnv1a64(b"asmr");
    let mut expected: u64 = 0xcbf29ce484222325;
    for &b in b"asmr" {
        expected ^= b as u64;
        expected = expected.wrapping_mul(0x100000001b3);
    }
    assert_eq!(h, expected);
    let hex = native::hex_encode(&[0xde, 0xad, 0xbe, 0xef]);
    assert_eq!(hex, "deadbeef");
    assert!(native::cli_is_flag("--check"));
    assert!(!native::cli_is_flag("sync"));
    assert!(native::cli_streq("update", "update"));
    assert!(native::cli_starts_with("--index=url", "--index"));
    println!(
        "{} asmr v{} self-test passed | native_asm={} | self_hosted={} | deps=[asmr-std, clasm] | fnv1a64(\"asmr\")=0x{:016x}",
        "✓".green().bold(),
        env!("CARGO_PKG_VERSION"),
        native::is_native_asm_enabled(),
        native::is_self_hosted(),
        h
    );
    Ok(())
}
