use crate::manifest::Manifest;
use anyhow::Result;
use std::fs;
use std::path::{Path, PathBuf};
use walkdir::WalkDir;

#[derive(Debug, Clone)]
pub struct LintViolation {
    pub file: PathBuf,
    pub line: usize,
    pub symbol: String,
    pub kind: &'static str,
    pub expected_prefix: String,
}

/// Scans `include/` and `src/` assembly files to verify that all exported global symbols,
/// macros, and constants follow the package's namespace prefix convention.
pub fn lint_project(project_root: &Path, manifest: &Manifest) -> Result<Vec<LintViolation>> {
    if manifest.exports.allow_unprefixed || manifest.package.kind == "bin" {
        return Ok(Vec::new());
    }

    let prefix_lower = format!("{}_", manifest.effective_prefix());
    let prefix_upper = format!("{}_", manifest.effective_prefix().to_ascii_uppercase());

    let mut violations = Vec::new();
    let dirs = [
        project_root.join(&manifest.package.include),
        project_root.join(&manifest.package.src),
    ];

    for dir in dirs {
        if !dir.exists() {
            continue;
        }
        for entry in WalkDir::new(&dir).into_iter().filter_map(|e| e.ok()) {
            if !entry.file_type().is_file() {
                continue;
            }
            let path = entry.path();
            if !is_asm_file(path) {
                continue;
            }
            let content = fs::read_to_string(path)?;
            for (idx, raw_line) in content.lines().enumerate() {
                let line_no = idx + 1;
                if let Some((kind, sym)) = extract_export(raw_line) {
                    let ok = sym.starts_with(&prefix_lower)
                        || sym.starts_with(&prefix_upper)
                        || sym.starts_with(&format!("__{prefix_lower}"));
                    if !ok {
                        violations.push(LintViolation {
                            file: path.to_path_buf(),
                            line: line_no,
                            symbol: sym,
                            kind,
                            expected_prefix: format!("{prefix_lower} or {prefix_upper}"),
                        });
                    }
                }
            }
        }
    }

    Ok(violations)
}

fn is_asm_file(path: &Path) -> bool {
    matches!(
        path.extension().and_then(|e| e.to_str()).map(|s| s.to_ascii_lowercase()).as_deref(),
        Some("s" | "asm" | "inc" | "mac" | "nasm" | "fasm")
    )
}

fn strip_comment(line: &str) -> &str {
    let mut s = line;
    if let Some(pos) = s.find(';') {
        s = &s[..pos];
    }
    if let Some(pos) = s.find('#') {
        s = &s[..pos];
    }
    if let Some(pos) = s.find("//") {
        s = &s[..pos];
    }
    s.trim()
}

fn extract_export(raw_line: &str) -> Option<(&'static str, String)> {
    let line = strip_comment(raw_line);
    if line.is_empty() {
        return None;
    }
    let mut parts = line.split_whitespace();
    let directive = parts.next()?;
    let lower = directive.to_ascii_lowercase();

    match lower.as_str() {
        // GNU as
        ".globl" | ".global" => {
            let sym = parts.next()?.trim_end_matches(',');
            Some(("global symbol", sym.to_string()))
        }
        ".macro" => {
            let sym = parts.next()?.trim_end_matches(',');
            Some(("macro", sym.to_string()))
        }
        ".equ" | ".set" => {
            let sym = parts.next()?.trim_end_matches(',');
            Some(("constant", sym.to_string()))
        }
        // NASM / FASM
        "global" | "public" => {
            let sym = parts.next()?.trim_end_matches(':').trim_end_matches(',');
            Some(("global symbol", sym.to_string()))
        }
        "%macro" | "macro" => {
            let sym = parts.next()?.trim_end_matches('{');
            Some(("macro", sym.to_string()))
        }
        "%define" | "%assign" | "%equ" => {
            let raw = parts.next()?;
            let sym = raw.split('(').next().unwrap_or(raw);
            Some(("macro/constant", sym.to_string()))
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_gas_and_nasm_exports() {
        assert_eq!(
            extract_export(".globl asmr_fnv1a64"),
            Some(("global symbol", "asmr_fnv1a64".into()))
        );
        assert_eq!(
            extract_export(".equ SYS_LINUX_EXIT, 60 # exit syscall"),
            Some(("constant", "SYS_LINUX_EXIT".into()))
        );
        assert_eq!(
            extract_export("%macro sys_linux_write 3"),
            Some(("macro", "sys_linux_write".into()))
        );
        assert_eq!(
            extract_export("global memcpy ; bad unprefixed"),
            Some(("global symbol", "memcpy".into()))
        );
        assert_eq!(extract_export("# .globl ignored"), None);
    }
}
