# `asmr` Protocol & Ecosystem Specification (v1)

## 1. Manifest (`asmr.toml`)

`asmr.toml` describes the package, its source entry, supported targets and
dependencies. Registry releases use a numeric `major.minor.patch` version.

```toml
[package]
name = "fast-crc32"              # ^[a-z][a-z0-9_-]{0,63}$
version = "0.2.0"                # numeric X.Y.Z for registry releases
kind = "lib"                     # "lib" | "bin"
entry = "src/main.s"
include = "include"
src = "src"
license = "MIT"
repository = "owner/fast-crc32"

[target]
arch = ["x86_64"]                # native architecture or wasm32
abi = ["sysv"]                   # native ABI, none, or wasip1
os = ["linux"]                   # native OS, none, or wasi
assembler = ["gas"]              # gas | nasm | fasm | wat

[exports]
prefix = "fast_crc32"

[dependencies]
std = "^0.5"
```

Target fields may also appear under `[package]` as scalars or arrays. The value
under `[target]` takes precedence for each field. Use single-line arrays with
the native CLI parser. Registry metadata normalizes scalars into arrays.

### WebAssembly targets

WAT is the textual form of a WebAssembly module. A WAT package has a complete
`.wat` module as its source entry. The supported target combinations are:

| Build target | `arch` | `os` | `abi` | `assembler` |
| --- | --- | --- | --- | --- |
| `wasm32-unknown-unknown` | `["wasm32"]` | `["none"]` | `["none"]` | `["wat"]` |
| `wasm32-wasip1` | `["wasm32"]` | `["wasi"]` | `["wasip1"]` | `["wat"]` |

The first target assumes host-defined imports. The second uses the
`wasi_snapshot_preview1` host interface. Both produce WebAssembly core modules;
Component Model and WASIp2 output are outside this build path.

A source library that can be restored through the existing include projection
uses this layout:

```toml
[package]
name = "wat-add"
version = "0.1.0"
kind = "lib"
entry = "include/wat-add/module.wat"
repository = "owner/wat-add"

[target]
arch = ["wasm32"]
abi = ["none"]
os = ["none"]
assembler = ["wat"]
```

After `asmr add wat-add@0.1.0` and `asmr sync`, the source is available at
`.asmr/include/wat-add/module.wat`. A consumer may set that path as its own
entry and build it as a complete module. This restore does not link multiple
WAT modules together. The README contains the complete addition example and
the host invocation.

Published WAT packages require all four target fields and an explicit
`package.entry` ending in `.wat`. The entry must be a relative project
source path included as a regular file in the archive. A consumer cache path
under `.asmr/` is suitable for local builds, not for publishing a new source
package.

### Build target selection

`asmr build` and `asmr run` select the target using the first applicable value:

1. Command-line `--target TARGET`.
2. The `ASMR_TARGET` environment variable.
3. `target = "TARGET"` in `[build]`.
4. WAT-only assembler metadata: `wasm32-wasip1` if `os` is `wasi` or `abi`
   is `wasip1`; otherwise `wasm32-unknown-unknown`.
5. Native `x86_64-linux`.

Build and run accept `wasm32` as an alias for `wasm32-unknown-unknown`, and
`wasm32-wasi` as an alias for `wasm32-wasip1`. Use canonical names with
`asmr package --target`. Mixed source formats need an explicit target or a
`[build].target` default for build/run.

For a Wasm target, a `.wat` entry selects the module directly. Without one,
the source-directory search chooses `src/<canonical-target>/`, then
`src/wasm32/`, then `src/`; ASMR builds `main.wat` from the selected directory.
The resulting file is `build/<canonical-target>/<package.name>.wasm`.

WAT compilation invokes `wat2wasm` found through `PATH`, or the executable
named by `ASMR_WAT2WASM`. The compiler's normal validation remains enabled,
including when `--no-check` skips the native ASFF precheck. Each invocation
recompiles the module. The native object cache and native linker are not used.

A `kind = "bin"` module runs with `wasmtime run`, using `PATH` or
`ASMR_WASMTIME`. Arguments after `--` are passed to the guest unchanged.
A WASIp1 command exports `_start`. A library exports functions for a host to
call and is not run by `asmr run`.

### Native source layouts

Each supported architecture has its own assembly implementation. Native
source-directory selection prefers `src/<arch>-<os>/`, then `src/<arch>/`,
then `src/`. Logic may be repeated across those implementations. ASMR does
not translate asmx or portable `.pa` source into other instruction sets.

### Local build scripts

A project can opt into an executable build script for its native target. The
script runs in the project root and receives the arguments after `asmr build`.
When `asmr run`, `asmr test` or `asmr bench` builds first, ASMR calls the script
without arguments. To support `asmr run`, produce `build/<package.name>`.

```toml
[build]
script = "./scripts/build"
```

Run build commands only in projects whose code you trust. The script runs
with the caller's privileges and uses its own assembler and linker options.

## 2. Deterministic Lockfile (`asmr.lock`)

`asmr sync` pins resolved package versions, target metadata, download URLs and
SHA-256 digests. A WAT dependency uses the same whole-package archive and
include projection as other source packages.

## 3. Sparse Index (`asmr-index`)

The registry is hosted statically at
[asmrsh.github.io/asmr-index](https://asmrsh.github.io/asmr-index).

### Sharding rule

- Length 1: `1/<name>`
- Length 2: `2/<name>`
- Length 3: `3/<name[0]>/<name>`
- Length 4 or more: `<name[0:2]>/<name[2:4]>/<name>`

### File format

Package shards contain one JSON object per version, separated by newlines.
New versions are appended. Existing version metadata is immutable except for
its boolean `yanked` flag. For WAT, the `target` object uses the same four
array fields shown in the manifest table above.

### Packaging and publication

```sh
asmr package --target wasm32-unknown-unknown
```

`asmr package` requires Python 3.11+ and uses its standard library. It builds
the selected target, creates `dist/<name>-<version>.tar.gz`, and writes the
matching sparse record to `dist/<name>-<version>.json`. The archive ordering,
file metadata and gzip timestamp are normalized so unchanged staged file contents
and modes produce the same archive. The `--release` and `--no-check` options are forwarded to the
build; WAT uses the same compiler options for both profiles.

A WAT archive contains source and manifest files rather than the generated
`.wasm` or native `.a` files. Published dependency declarations are registry
package names with version strings. `[dependencies]` and
`[release.dependencies]` are combined for the release and must name distinct
packages.

Upload the unchanged archive to the GitHub release named `v<version>` in
`package.repository`. Then append the generated JSON line to the package's
registry shard and submit the change. These release and registry operations
are explicit steps outside `asmr package`.

The registry verifies repository permissions, release location, archive
SHA-256, manifest identity and dependencies. For WAT releases it also checks
normalized target consistency and the regular source entry. The package
search index projects `arch`, `abi`, `os` and `assembler`; its web explorer
can filter WAT packages and search their target metadata.

## 4. Native Namespace Prefix Rules

For native assembly libraries with prefix `P`:

- Headers are isolated under `.asmr/include/<pkg-name>/`.
- Global symbols declared with `global`, `.globl` or `public` use the
  `<P>_` or `__<P>_` prefix.
- Exported macros and constants use `<P>_` or `<UPPER(P)>_`.
- `asmr lint` checks native symbol-prefix rules.

WAT imports and exports are declared inside the module. The native GAS macro
and ELF symbol conventions do not define those interfaces. Existing sparse
`reuse` object and macro indexes remain specific to their native artifacts.
