use anyhow::{bail, Context, Result};
use semver::Version;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

pub const DEFAULT_INDEX_URL: &str = "https://lightjunction.github.io/asmr-index";
pub const DEFAULT_INDEX_REPO: &str = "LIghtJUNction/asmr-index";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Manifest {
    pub package: PackageMeta,
    pub target: TargetSpec,
    #[serde(default)]
    pub exports: ExportsSpec,
    #[serde(default)]
    pub build: BuildSpec,
    #[serde(default)]
    pub dependencies: BTreeMap<String, DependencySpec>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PackageMeta {
    pub name: String,
    pub version: String,
    #[serde(default = "default_kind")]
    pub kind: String, // "lib" | "bin"
    #[serde(default)]
    pub entry: Option<String>,
    #[serde(default = "default_include")]
    pub include: String,
    #[serde(default = "default_src")]
    pub src: String,
    #[serde(default)]
    pub archive: Option<String>,
    #[serde(default)]
    pub license: Option<String>,
    #[serde(default)]
    pub repository: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
}

fn default_kind() -> String {
    "lib".to_string()
}

fn default_include() -> String {
    "include".to_string()
}

fn default_src() -> String {
    "src".to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TargetSpec {
    pub arch: Vec<String>,
    #[serde(default = "default_abi")]
    pub abi: Vec<String>,
    #[serde(default = "default_os")]
    pub os: Vec<String>,
    pub assembler: Vec<String>,
}

fn default_abi() -> Vec<String> {
    vec!["sysv".to_string()]
}

fn default_os() -> Vec<String> {
    vec!["linux".to_string()]
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ExportsSpec {
    #[serde(default)]
    pub prefix: Option<String>,
    #[serde(default)]
    pub allow_unprefixed: bool,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct BuildSpec {
    #[serde(default)]
    pub flags: Vec<String>,
    #[serde(default)]
    pub linker: Option<String>,
    #[serde(default)]
    pub link_args: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(untagged)]
pub enum DependencySpec {
    Simple(String),
    Detailed(DetailedDep),
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct DetailedDep {
    #[serde(default)]
    pub version: Option<String>,
    #[serde(default)]
    pub git: Option<String>,
    #[serde(default)]
    pub tag: Option<String>,
    #[serde(default)]
    pub rev: Option<String>,
    #[serde(default)]
    pub branch: Option<String>,
    #[serde(default)]
    pub path: Option<String>,
    #[serde(default)]
    pub optional: bool,
}

impl Manifest {
    pub fn load(path: &Path) -> Result<Self> {
        let raw = fs::read_to_string(path)
            .with_context(|| format!("Failed to read manifest at {}", path.display()))?;
        let manifest: Self = toml::from_str(&raw)
            .with_context(|| format!("Failed to parse TOML in {}", path.display()))?;
        manifest.validate()?;
        Ok(manifest)
    }

    pub fn save(&self, path: &Path) -> Result<()> {
        let text = toml::to_string_pretty(self).context("Failed to serialize asmr.toml")?;
        fs::write(path, text)
            .with_context(|| format!("Failed to write manifest at {}", path.display()))?;
        Ok(())
    }

    pub fn effective_prefix(&self) -> String {
        self.exports
            .prefix
            .clone()
            .unwrap_or_else(|| self.package.name.replace('-', "_"))
    }

    pub fn validate(&self) -> Result<()> {
        validate_pkg_name(&self.package.name)?;
        Version::parse(&self.package.version)
            .with_context(|| format!("Invalid SemVer version: {}", self.package.version))?;
        if self.package.kind != "lib" && self.package.kind != "bin" {
            bail!(
                "package.kind must be \"lib\" or \"bin\", got \"{}\"",
                self.package.kind
            );
        }
        if self.target.arch.is_empty() {
            bail!("target.arch cannot be empty");
        }
        if self.target.assembler.is_empty() {
            bail!("target.assembler cannot be empty");
        }
        for asm in &self.target.assembler {
            if !matches!(asm.as_str(), "nasm" | "gas" | "fasm") {
                bail!(
                    "Unsupported assembler \"{}\" (expected nasm, gas, or fasm)",
                    asm
                );
            }
        }
        Ok(())
    }
}

pub fn validate_pkg_name(name: &str) -> Result<()> {
    if name.is_empty() || name.len() > 64 {
        bail!("Package name must be 1..=64 characters: \"{}\"", name);
    }
    let bytes = name.as_bytes();
    if !bytes[0].is_ascii_lowercase() {
        bail!("Package name must start with a lowercase ASCII letter: \"{}\"", name);
    }
    if !bytes
        .iter()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'-')
    {
        bail!(
            "Package name may only contain [a-z0-9-]: \"{}\"",
            name
        );
    }
    Ok(())
}

impl TargetSpec {
    /// Returns true if `self` (a dependency's supported targets) is compatible with `consumer`.
    pub fn is_compatible_with(&self, consumer: &TargetSpec) -> bool {
        let arch_ok = consumer.arch.iter().any(|a| self.arch.contains(a));
        let abi_ok = consumer.abi.is_empty()
            || self.abi.is_empty()
            || consumer.abi.iter().any(|a| self.abi.contains(a));
        let os_ok = consumer.os.is_empty()
            || self.os.is_empty()
            || consumer.os.iter().any(|o| self.os.contains(o));
        let asm_ok = consumer
            .assembler
            .iter()
            .any(|a| self.assembler.contains(a));
        arch_ok && abi_ok && os_ok && asm_ok
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn valid_and_invalid_names() {
        assert!(validate_pkg_name("sys-linux").is_ok());
        assert!(validate_pkg_name("a").is_ok());
        assert!(validate_pkg_name("fast-crc32").is_ok());
        assert!(validate_pkg_name("SysLinux").is_err());
        assert!(validate_pkg_name("123bad").is_err());
        assert!(validate_pkg_name("bad_name").is_err());
    }

    #[test]
    fn target_compatibility_check() {
        let consumer = TargetSpec {
            arch: vec!["x86_64".into()],
            abi: vec!["sysv".into()],
            os: vec!["linux".into()],
            assembler: vec!["gas".into()],
        };
        let matching = TargetSpec {
            arch: vec!["x86_64".into(), "aarch64".into()],
            abi: vec!["sysv".into()],
            os: vec!["linux".into()],
            assembler: vec!["gas".into()],
        };
        let wrong_asm = TargetSpec {
            assembler: vec!["nasm".into()],
            ..matching.clone()
        };
        assert!(matching.is_compatible_with(&consumer));
        assert!(!wrong_asm.is_compatible_with(&consumer));
    }
}
