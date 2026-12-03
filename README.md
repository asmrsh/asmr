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

## Header-only libraries

Set `kind = "lib"` and put public GNU as headers in `include/<package>/`. A package can consist entirely of `.macro` definitions. `asmr build` checks the headers when there are no source objects to archive. Consumers use `asmr add <package>` and `.include` the header from their assembly.

## Tool Management (`install`, `update`, `uninstall`)

```sh
asmr install asff                   # install latest non-yanked binary tool to ~/.local/bin
asmr install asff@0.6.0             # install a specific version (or --version 0.6.0)
asmr update                         # self-update asmr to latest
asmr update --all                   # update all installed tools and asmr itself
asmr update asff                    # update a specific installed tool to latest
asmr update asff@0.6.0              # update/switch a tool to a specific version
asmr update @0.9.0                  # update/switch asmr itself to a specific version
asmr update --all --check           # check for available updates without installing
asmr uninstall asff                 # remove an installed tool from ~/.local/bin (alias: remove)
```

---

## Documentation

The [command and source reference](https://asmrsh.github.io/asmr/) is generated from the same help text, manifest and assembly sources as the CLI.

```sh
asmr docs                       # build/docs/index.html
asmrsh docs --output out/docs   # same command via the package alias
```

The docs command uses Python 3.11+ and its standard library. Open the generated `index.html` directly or serve its directory as a static site.

Use `#!` for an overview in the package entry file or another assembly module. Put `##` immediately before a public symbol, macro or constant to document it. In assembly that uses `//` comments, use `//!` and `///`. Exported labels and declarations in public headers appear automatically.

```asm
## Return the input byte in `rax`.
.globl example_byte
example_byte:
    movzbl %dil, %eax
    ret
```

To publish on GitHub Pages, add the [reusable docs workflow](https://github.com/asmrsh/docs-workflow).

---

## Cross-Compilation & Multi-Target Projects

`asmr build` and `asmr run` support `--target <target>` (or `ASMR_TARGET=<target>`):

- **Linux**: `x86_64-linux` (default), `aarch64-linux` (`arm64`), `riscv64-linux`
- **macOS**: `aarch64-macos` (`arm64-macos`), `x86_64-macos`
- **Windows**: `x86_64-windows`, `aarch64-windows`

**Automatic target layout & toolchain selection:**
- **Source resolution**: prefers `src/<arch>-<os>/` → `src/<arch>/` → `src/`.
- **Include search order**: `include/<arch>-<os>`, `include/<arch>`, `include`, `.asmr/include/<arch>-<os>`, `.asmr/include/<arch>`, `.asmr/include`.
- **Isolated outputs**: cross builds go to `build/<arch>-<os>/` (never clobbering native `build/`).
- **Toolchains**: automatically uses GNU cross-binutils (`<arch>-linux-gnu-as/ld`) when installed, falling back to `clang -target ...` + `ld.lld` / `lld-link`.
- **Run via QEMU**: `asmr run --target aarch64-linux` or `riscv64-linux` automatically executes the cross-compiled ELF with `qemu-aarch64` / `qemu-riscv64`.

```sh
asmr build --target aarch64-linux   # -> build/aarch64-linux/<name>
asmr run   --target riscv64-linux   # cross-build + run via qemu-riscv64
asmr doctor                         # inspect installed cross toolchains & QEMU
```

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
