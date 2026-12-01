<div align="center">

<h1>⚡ asmr</h1>

<p><strong>Zero-server, <code>uv</code>-fast, self-hosted package manager for Assembly.</strong></p>
<p>GitHub Pages Sparse Index · GitHub Releases CDN · Hardlinked Global CAS · Powered by <code>asmr-std</code> + <code>clasm</code></p>

<p>
  <a href="https://lightjunction.github.io/asmr-index"><img src="https://img.shields.io/badge/registry-asmr--index-7c3aed?style=for-the-badge&logo=githubpages&logoColor=white" alt="Registry" /></a>
  <a href="https://github.com/LIghtJUNction/asmr-std"><img src="https://img.shields.io/badge/stdlib-asmr--std%20v0.1.0-0ea5e9?style=for-the-badge" alt="Standard Library" /></a>
  <a href="https://github.com/LIghtJUNction/clasm"><img src="https://img.shields.io/badge/cli%20framework-clasm%20v0.1.0-6366f1?style=for-the-badge" alt="clasm CLI Framework" /></a>
  <a href="https://github.com/LIghtJUNction/asmr/releases"><img src="https://img.shields.io/badge/release-v0.2.0-10b981?style=for-the-badge" alt="Release" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-f59e0b?style=for-the-badge" alt="MIT License" /></a>
  <a href="https://github.com/LIghtJUNction/asmr"><img src="https://img.shields.io/badge/server%20bill-%240%2Fmo-ec4899?style=for-the-badge" alt="Zero Server" /></a>
</p>

<p>
  <a href="#-quick-start">Quick Start</a> ·
  <a href="#-self-hosted-with-asmr-std">Self-Hosting</a> ·
  <a href="#-zero-server-architecture">Architecture</a> ·
  <a href="#-cli-reference">CLI Reference</a> ·
  <a href="docs/spec.md">Protocol Spec</a> ·
  <a href="https://lightjunction.github.io/asmr-index">Explore Packages ↗</a>
</p>

</div>

---

## ✨ Why `asmr`?

Assembly libraries are tiny, hardware-specific, and historically painful to share. **`asmr`** combines the best ideas from **Cargo Sparse Index**, **`uv`'s hardlink CAS cache**, and **Homebrew's PR-driven publishing** — with **$0 server cost**.

| Feature | How `asmr` does it |
| --- | --- |
| **Zero-Server Registry** | Static sharded NDJSON on [**GitHub Pages**](https://lightjunction.github.io/asmr-index) behind Fastly CDN + `ETag` caching |
| **Unlimited Package Hosting** | Tarballs live on authors' own **GitHub Releases**, verified by SHA-256 on every download |
| **`uv`-Speed Local Sync** | Extracted once into `~/.cache/asmr/cas/<sha256>/`, then **hardlinked** into `.asmr/include/` in ~1ms |
| **First-Class Hardware Targets** | Resolver filters dependencies by `arch`, `abi`, `os`, and `assembler` (`gas` / `nasm` / `fasm`) |
| **Zero Symbol Collisions** | Built-in namespace linter (`asmr lint`) enforces `<pkg_prefix>_` on all exported symbols & macros |
| **True Self-Hosting** | `asmr` itself depends on [`asmr-std`](https://github.com/LIghtJUNction/asmr-std) from `asmr-index`, assembled & linked by `asmr` |

---

## 🔁 Self-Hosted with `asmr-std` & `clasm`

`asmr` is **dogfooded end-to-end** and **published as a package in `asmr-index` itself**:
- Its native x86_64 routines ([`src/asm/asmr_native.s`](src/asm/asmr_native.s)) are built on **`asmr-std`** (FNV-1a hashing & hex encoding) and **`clasm`** (the reusable assembly CLI framework for argument/flag parsing) — both fetched directly from `asmr-index`!
- Running **`asmr update`** queries `as/mr/asmr` in `asmr-index`, verifies the SHA-256 release tarball, and atomically self-updates `asmr` in place.

```toml
# asmr.toml (this repository!)
[package]
name = "asmr"
version = "0.2.0"
kind = "lib"
src = "src/asm"
archive = "asmr_native"

[target]
arch = ["x86_64"]
abi = ["sysv"]
os = ["linux"]
assembler = ["gas"]

[dependencies]
asmr-std = "^0.1"
clasm = "^0.1"
```

Run the 2-stage self-hosting bootstrap yourself:

```bash
bash scripts/bootstrap.sh
# Stage 0 -> cargo build --release
# Stage 1 -> asmr sync (pulls asmr-std from GitHub Pages)
#         -> asmr lint && asmr build (assembles libasmr_native.a)
#         -> cargo build --release (links .asmr/build/libasmr_native.a)
#         -> asmr self-test
```

---

## 🏗️ Zero-Server Architecture

```mermaid
flowchart LR
  CLI["⚡ asmr CLI"] -->|HTTP GET + ETag| Pages["📄 asmr-index (GitHub Pages / Fastly CDN)"]
  CLI -->|Download + SHA-256| Releases["📦 Author GitHub Releases (.tar.gz)"]
  CLI -->|Hardlink ~1ms| Local[".asmr/include/<pkg>/"]
  CLI -->|asmr publish -> PR| Actions["🤖 GitHub Actions Bot"]
  Actions -->|Verify Owner + SHA-256 + Auto-Merge| Pages
```

### Ecosystem Repositories

| Repository | Role | URL |
| --- | --- | --- |
| **`LIghtJUNction/asmr`** | Self-hosted CLI, resolver, CAS cache, linter, builder & self-updater | [github.com/LIghtJUNction/asmr](https://github.com/LIghtJUNction/asmr) |
| **`LIghtJUNction/asmr-index`** | Sparse Index (sharded NDJSON), PR bot, `install.sh` & Web Explorer | [lightjunction.github.io/asmr-index](https://lightjunction.github.io/asmr-index) |
| **`LIghtJUNction/asmr-std`** | Official x86_64 Linux GAS standard library (`hash`, `hex`, `syscall`) | [github.com/LIghtJUNction/asmr-std](https://github.com/LIghtJUNction/asmr-std) |
| **`LIghtJUNction/clasm`** | General-purpose assembly CLI framework (`args`, `ansi`) used by `asmr` | [github.com/LIghtJUNction/clasm](https://github.com/LIghtJUNction/clasm) |

---

## 🚀 Quick Start

### 1. Install (One-Line Installer from `asmr-index`)

```bash
curl -fsSL https://lightjunction.github.io/asmr-index/install.sh | sh
```

Update anytime directly from the registry:

```bash
asmr update
```

### 2. Create a Project & Add `asmr-std`

```bash
mkdir hello-asm && cd hello-asm
asmr init --bin --assembler gas
asmr add asmr-std
```

Edit `src/main.s`:

```gas
.include "asmr-std/syscall.inc"

.section .rodata
msg: .ascii "Hello from asmr + asmr-std!\n"
.equ msg_len, . - msg

.section .text
.globl _start
_start:
    asmr_std_write $ASMR_STD_STDOUT, msg, $msg_len
    asmr_std_exit $0
```

Build and run in one command:

```bash
asmr run
# Hello from asmr + asmr-std!
```

---

## 🧰 CLI Reference

| Command | Description |
| --- | --- |
| `asmr init [--bin] [--assembler gas\|nasm\|fasm]` | Scaffold a new assembly library or binary with `asmr.toml` |
| `asmr add <pkg>[@<req>] \| --git <url> \| --path <dir>` | Add a dependency and sync immediately |
| `asmr remove <pkg>` | Remove a dependency from `asmr.toml` |
| `asmr sync` | Resolve target-compatible versions, verify SHA-256, hardlink `.asmr/include/`, write `asmr.lock` |
| `asmr build` | Assemble with automatic `-I .asmr/include` (`ar` for libs, `ld` for bins) |
| `asmr run` | Build and execute a `kind = "bin"` assembly project |
| `asmr test` | Build and execute project assembly tests (`tests/main.s`) |
| `asmr doctor` | Inspect local toolchain (`as`, `ld`, `ar`, `nasm`, `fasm`) and registry status |
| `asmr update [--check] [--force]` | Self-update `asmr` directly from `as/mr/asmr` in `asmr-index` |
| `asmr search <query>` | Search the static `asmr-index` registry |
| `asmr info <pkg>` | Inspect package metadata, targets, SHA-256, and versions |
| `asmr lint` | Enforce `<prefix>_` namespace rules on exported symbols & macros |
| `asmr publish [--dry-run]` | Lint, package `.tar.gz`, publish GitHub Release, and open an `asmr-index` PR |
| `asmr cache [dir\|clean]` | Inspect or purge `~/.cache/asmr` |
| `asmr self-test` | Verify the self-hosted `asmr-std` x86_64 assembly routines linked into `asmr` |

---

## 📄 License

MIT © [LIghtJUNction](https://github.com/LIghtJUNction)
