use crate::cache::cache_root;
use crate::manifest::{TargetSpec, DEFAULT_INDEX_URL};
use anyhow::{anyhow, bail, Context, Result};
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::PathBuf;

#[allow(dead_code)]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IndexConfig {
    pub schema: u32,
    pub index_url: String,
    #[serde(default)]
    pub repo: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IndexEntry {
    pub name: String,
    pub vers: String,
    #[serde(default)]
    pub yanked: bool,
    pub repo: String,
    pub prefix: String,
    pub target: TargetSpec,
    #[serde(default)]
    pub deps: Vec<IndexDep>,
    pub dist: DistInfo,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub license: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IndexDep {
    pub name: String,
    pub req: String,
    #[serde(default)]
    pub optional: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DistInfo {
    pub url: String,
    pub sha256: String,
    #[serde(default)]
    pub size: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SearchIndex {
    pub generated_at: String,
    pub packages: Vec<SearchRecord>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SearchRecord {
    pub name: String,
    pub latest: String,
    #[serde(default)]
    pub description: String,
    pub repo: String,
    pub arch: Vec<String>,
    pub abi: Vec<String>,
    pub os: Vec<String>,
    pub assembler: Vec<String>,
    pub versions: Vec<String>,
}

/// Computes the deterministic crates.io-style shard path for a package name.
pub fn shard_path(name: &str) -> String {
    let lower = name.to_ascii_lowercase();
    match lower.len() {
        0 => String::new(),
        1 => format!("1/{lower}"),
        2 => format!("2/{lower}"),
        3 => format!("3/{}/{lower}", &lower[0..1]),
        _ => format!("{}/{}/{lower}", &lower[0..2], &lower[2..4]),
    }
}

pub struct SparseIndexClient {
    base_url: String,
    cache_dir: PathBuf,
}

impl SparseIndexClient {
    pub fn new(base_url: Option<String>) -> Result<Self> {
        let url = base_url
            .or_else(|| std::env::var("ASMR_INDEX_URL").ok())
            .unwrap_or_else(|| DEFAULT_INDEX_URL.to_string());
        let base_url = url.trim_end_matches('/').to_string();
        let cache_dir = cache_root()?.join("index");
        fs::create_dir_all(&cache_dir)?;
        Ok(Self {
            base_url,
            cache_dir,
        })
    }

    pub fn base_url(&self) -> &str {
        &self.base_url
    }

    /// Fetches all published versions of `pkg_name` from the Sparse Index (with ETag cache).
    pub fn fetch_package(&self, pkg_name: &str) -> Result<Vec<IndexEntry>> {
        let rel = shard_path(pkg_name);
        if self.base_url.starts_with("file://") {
            let local_root = self.base_url.trim_start_matches("file://");
            let file_path = PathBuf::from(local_root).join(&rel);
            let raw = fs::read_to_string(&file_path).with_context(|| {
                format!(
                    "Package \"{}\" not found in local index at {}",
                    pkg_name,
                    file_path.display()
                )
            })?;
            return parse_ndjson(&raw);
        }

        let url = format!("{}/{}", self.base_url, rel);
        let cache_file = self.cache_dir.join(&rel);
        let etag_file = cache_file.with_extension("etag");

        let mut req = ureq::get(&url).set("User-Agent", concat!("asmr/", env!("CARGO_PKG_VERSION")));
        if let Ok(etag) = fs::read_to_string(&etag_file) {
            let etag = etag.trim();
            if !etag.is_empty() && cache_file.exists() {
                req = req.set("If-None-Match", etag);
            }
        }

        let body = match req.call() {
            Ok(resp) if resp.status() == 304 => fs::read_to_string(&cache_file)
                .context("Failed to read cached index entry after HTTP 304")?,
            Ok(resp) => {
                let new_etag = resp.header("ETag").map(|s| s.to_string());
                let text = resp
                    .into_string()
                    .context("Failed to read Sparse Index response body")?;
                if let Some(parent) = cache_file.parent() {
                    let _ = fs::create_dir_all(parent);
                }
                let _ = fs::write(&cache_file, &text);
                if let Some(etag) = new_etag {
                    let _ = fs::write(&etag_file, etag);
                }
                text
            }
            Err(ureq::Error::Status(404, _)) => {
                bail!("Package \"{}\" not found in index {}", pkg_name, self.base_url);
            }
            Err(e) => {
                if cache_file.exists() {
                    fs::read_to_string(&cache_file)
                        .with_context(|| format!("Network error ({e}) and cache read failed"))?
                } else {
                    return Err(anyhow!("Failed to fetch {}: {}", url, e));
                }
            }
        };

        parse_ndjson(&body)
    }

    pub fn fetch_search_index(&self) -> Result<SearchIndex> {
        if self.base_url.starts_with("file://") {
            let local_root = self.base_url.trim_start_matches("file://");
            let path = PathBuf::from(local_root).join("search.json");
            let raw = fs::read_to_string(&path)?;
            return serde_json::from_str(&raw).context("Invalid search.json");
        }
        let url = format!("{}/search.json", self.base_url);
        let resp = ureq::get(&url)
            .set("User-Agent", concat!("asmr/", env!("CARGO_PKG_VERSION")))
            .call()
            .with_context(|| format!("Failed to fetch search index from {}", url))?;
        let text = resp.into_string()?;
        serde_json::from_str(&text).context("Failed to parse search.json")
    }
}

pub fn parse_ndjson(raw: &str) -> Result<Vec<IndexEntry>> {
    let mut entries = Vec::new();
    for (i, line) in raw.lines().enumerate() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let entry: IndexEntry = serde_json::from_str(trimmed)
            .with_context(|| format!("Invalid NDJSON entry at line {}", i + 1))?;
        entries.push(entry);
    }
    Ok(entries)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sharding_matches_spec() {
        assert_eq!(shard_path("a"), "1/a");
        assert_eq!(shard_path("io"), "2/io");
        assert_eq!(shard_path("crc"), "3/c/crc");
        assert_eq!(shard_path("sys-linux"), "sy/s-/sys-linux");
        assert_eq!(shard_path("asm-math"), "as/m-/asm-math");
    }

    #[test]
    fn ndjson_parses_multiple_versions() {
        let raw = r#"
{"name":"sys-linux","vers":"0.1.0","yanked":false,"repo":"LIghtJUNction/sys-linux","prefix":"sys_linux","target":{"arch":["x86_64"],"abi":["sysv"],"os":["linux"],"assembler":["gas"]},"deps":[],"dist":{"url":"https://example.com/a.tar.gz","sha256":"abc","size":100}}
{"name":"sys-linux","vers":"0.2.0","yanked":false,"repo":"LIghtJUNction/sys-linux","prefix":"sys_linux","target":{"arch":["x86_64"],"abi":["sysv"],"os":["linux"],"assembler":["gas"]},"deps":[],"dist":{"url":"https://example.com/b.tar.gz","sha256":"def","size":120}}
"#;
        let entries = parse_ndjson(raw).unwrap();
        assert_eq!(entries.len(), 2);
        assert_eq!(entries[0].vers, "0.1.0");
        assert_eq!(entries[1].vers, "0.2.0");
    }
}
