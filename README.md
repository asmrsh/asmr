# `asmr`

> **Zero-server, self-hosted assembly package manager — written in 100% pure x86_64 assembly (zero Rust, zero C, zero libc).**

- **34 KB static ELF binary** (`ld -nostdlib -static`, instant startup, raw Linux syscalls)
- **Zero-server registry (`$0/mo`)**: [GitHub Pages Sparse Index](https://asmrsh.github.io/asmr-index/) + GitHub Releases CDN + GitHub Actions PR auto-merge bot
- **Bit-for-bit self-hosted**: `asmr` builds itself from pure x86_64 GAS assembly (`Stage 1 SHA-256 == Stage 2 SHA-256`) using 5 modular pure-assembly libraries from `asmr-index`:
  - [`std`](https://github.com/asmrsh/std) — raw syscalls, memory/string utils, file I/O, hardlinks, process spawning
  - [`clasm`](https://github.com/asmrsh/clasm) — general-purpose x86_64 assembly CLI framework (`argc`/`argv`/`envp`, flags, ANSI)
  - [`sha256`](https://github.com/asmrsh/sha256) — native FIPS 180-4 SHA-256 in pure x86_64 assembly
  - [`toml`](https://github.com/asmrsh/toml) — pure x86_64 assembly TOML parser
  - [`json`](https://github.com/asmrsh/json) — pure x86_64 assembly JSON & NDJSON scanner
- **Global CAS + hardlinks**: packages are verified with native `sha256`, cached in `~/.cache/asmr/cas/<sha256>`, and hardlinked into `.asmr/include/` via `link(2)`

---

## Install

**Shell script:**

```sh
curl -fsSL https://asmrsh.github.io/asmr-index/install.sh | sh
```

**PyPI / Cargo / npm** (installs `asmr` and `asmrx` on Linux x86_64):

```sh
# PyPI (pip / uv)
pip install asmrsh
# or: uv tool install asmrsh

# Cargo (crates.io)
cargo install asmrsh

# npm
npm install -g asmrsh
```

**Arch Linux (AUR):**

```sh
# Prebuilt binary (https://aur.archlinux.org/packages/asmr-bin)
yay -S asmr-bin      # or: paru -S asmr-bin

# Build from pure assembly source — 3-stage self-hosting bootstrap (https://aur.archlinux.org/packages/asmr-git)
yay -S asmr-git      # or: paru -S asmr-git
```

Or bootstrap manually from pure assembly source (only requires GNU `as`, `ld`, `curl`, `tar`):

```sh
git clone https://github.com/asmrsh/asmr
cd asmr
./scripts/bootstrap.sh
```

---

## Quick Start

```sh
asmr init hello-asm
cd hello-asm
asmr sync      # fetches deps from asmrsh.github.io/asmr-index, verifies SHA-256 in pure asm, hardlinks
asmr run       # assembles with -I .asmr/include, links -nostdlib -static, executes
```

```toml
# asmr.toml
[package]
name = "hello-asm"
version = "0.1.0"
kind = "bin"
arch = ["x86_64"]
os = ["linux"]
abi = "sysv"
assembler = "gas"

[dependencies]
std = "^0.2"
clasm = "^0.2"
```

---

## Commands

| Command | Description |
| --- | --- |
| `asmr init <name> [--lib\|--bin]` | Scaffold a new pure-assembly package (`bin` executable or `lib` library) |
| `asmr search [query]` | Search `[bin]` tools and `[lib]` libraries in the live sparse index |
| `asmr add <lib>` | Add a library (`kind = "lib"`) to `asmr.toml` `[dependencies]` and sync |
| `asmr sync` | Fetch shards, verify SHA-256 with `sha256`, hardlink into `.asmr/include/` |
| `asmr build` | Assemble `src/*.s` with `-I .asmr/include` and link (`-nostdlib -static`) or archive (`ar`) |
| `asmr run [args...]` | Build and run the **current project's** binary (`kind = "bin"`) |
| `asmr x <tool> [args...]` | Run a **registry binary tool** (`kind = "bin"`) directly without installing (like `uvx`; alias: `exec`, symlink: `asmrx`) |
| `asmr install <tool>` | Verify and install a **registry binary tool** (`kind = "bin"`) into `~/.local/bin/<tool>` |
| `asmr lint` | Check symbol namespace prefix rules |
| `asmr doctor` | Verify local toolchain and live registry |
| `asmr update [--check\|--force]` | Self-update `asmr` from `asmr-index` with SHA-256 verification & atomic rename |
| `asmr self-test` | Verify all 5 pure-assembly library dependencies end-to-end |

---

## Ecosystem (`github.com/asmrsh`)

- **Registry UI**: https://asmrsh.github.io/asmr-index/
- **Index Repo**: https://github.com/asmrsh/asmr-index
- **Standard Library**: https://github.com/asmrsh/std
- **CLI Framework**: https://github.com/asmrsh/clasm
- **Crypto / Parsers**: [`sha256`](https://github.com/asmrsh/sha256) · [`toml`](https://github.com/asmrsh/toml) · [`json`](https://github.com/asmrsh/json)
- **Tools**: [`amber`](https://github.com/asmrsh/amber) — single-slot terminal hibernation capsule (CRIU-backed, AUR: `yay -S amber-term`)

## License

MIT
