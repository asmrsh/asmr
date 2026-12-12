# `asmr`

<!-- readmeter:views -->
![README](https://github.com/LIghtJUNction/gh-readmeter/releases/download/portfolio-readmeters/repo-1479773035.gif)![README views (estimated)](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fapi.github.com%2Frepos%2FLIghtJUNction%2Fgh-readmeter%2Freleases%2Fassets%2F872067895&query=%24.download_count&label=README%20%E6%9F%A5%E7%9C%8B%E6%AC%A1%E6%95%B0%EF%BC%88%E4%BC%B0%E7%AE%97%EF%BC%89&style=flat-square&labelColor=24292f&color=087f70)
<!-- /readmeter:views -->

> **A source package manager for native assembly and WebAssembly text (WAT), backed by a static sparse registry.**

- **Native assembly core**: a Linux x86_64 static ELF CLI using raw syscalls and no libc. The `package`, `reuse` and `docs` commands also use Python 3.11+ standard-library helpers.
- **WAT builds**: compile `.wat` with WABT `wat2wasm`; run WASIp1 commands with Wasmtime. Both tools are installed separately.
- **Zero-server registry (`$0/mo`)**: [GitHub Pages Sparse Index](https://asmrsh.github.io/asmr-index/) + GitHub Releases CDN + GitHub Actions PR auto-merge bot
- **Self-hosted core**: `asmr` builds its x86_64 GAS sources, and the bootstrap compares stage hashes. The core uses locked exports from eight ASMR packages:
  - [`gas-macros`](https://github.com/asmrsh/gas-macros) — GAS macros for branches, constants and register saves
  - [`linux`](https://github.com/asmrsh/linux) — Linux syscall and file descriptor constants
  - [`mem`](https://github.com/asmrsh/mem) — memory operations and string conversion
  - [`std`](https://github.com/asmrsh/std) — file I/O, hardlinks and process spawning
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

Or bootstrap manually from pure assembly source (requires GNU binutils and Python 3.11+):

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

Set `ASMR_ASFF=/path/to/asff` to select a checker for native builds and tests.
This lets you verify new macro syntax with a workspace ASFF build.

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

## WebAssembly text packages

ASMR builds WebAssembly text (`.wat`) into WebAssembly core modules (`.wasm`).
The build path is implemented in the native assembly CLI and invokes
[WABT's `wat2wasm`](https://webassembly.github.io/wabt/doc/wat2wasm.1.html).
Install WABT separately; set `ASMR_WAT2WASM=/path/to/wat2wasm` to select a
specific executable. WAT builds run the compiler each time and use its normal
validation. They do not use the native object cache or a native linker.

### Build an exported function

Create the following two files in a new `wat-add` project directory.
Replace `your-github-owner/wat-add` with your repository before packaging it.

`asmr.toml`:

```toml
[package]
name = "wat-add"
version = "0.1.0"
kind = "lib"
entry = "include/wat-add/module.wat"
repository = "your-github-owner/wat-add"
description = "A WebAssembly module exporting integer addition"

[target]
arch = ["wasm32"]
abi = ["none"]
os = ["none"]
assembler = ["wat"]
```

`include/wat-add/module.wat`:

```wat
(module
  (func (export "add") (param $a i32) (param $b i32) (result i32)
    local.get $a
    local.get $b
    i32.add))
```

Build the module and call its export with
[Wasmtime](https://docs.wasmtime.dev/cli-options.html):

```sh
asmr build --target wasm32-unknown-unknown
wasmtime run --invoke add build/wasm32-unknown-unknown/wat-add.wasm 20 22
# Expected result: 42
```

A `kind = "lib"` module is loaded by a host that calls its exports. It is not
an executable command for `asmr run`. The example uses Wasmtime as that host;
a browser or another WebAssembly host can load the same module.

### Distribute and build a dependency's module

Keep a published module under `include/<package>/` so the existing whole-package
restore projects it into `.asmr/include/<package>/`. After publishing the
`wat-add` example to your configured registry, a consumer can use this manifest:

```toml
[package]
name = "wat-consumer"
version = "0.1.0"
kind = "lib"
entry = ".asmr/include/wat-add/module.wat"

[target]
arch = ["wasm32"]
abi = ["none"]
os = ["none"]
assembler = ["wat"]
```

```sh
asmr add wat-add@0.1.0
asmr sync
asmr build
wasmtime run --invoke add build/wasm32-unknown-unknown/wat-consumer.wasm 20 22
```

This builds the restored complete module as the consumer's entry. It does not
merge independent modules or provide a WAT include language. A module's imports
must be supplied by its host. To publish a new source package, use an entry
under your own source or include directory; the `.asmr/` cache entry
above is for a local consumer build.

### Run a WASIp1 command

A WASIp1 command uses `kind = "bin"`, exports `_start`, and can import
`wasi_snapshot_preview1` functions for input, output and other host operations.
For example:

```toml
[package]
name = "wat-hello"
version = "0.1.0"
kind = "bin"
entry = "src/main.wat"

[target]
arch = ["wasm32"]
abi = ["wasip1"]
os = ["wasi"]
assembler = ["wat"]
```

`src/main.wat`:

```wat
(module
  (import "wasi_snapshot_preview1" "fd_write"
    (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (data (i32.const 16) "hello from WAT\0a")
  (func (export "_start")
    (i32.store (i32.const 0) (i32.const 16))
    (i32.store (i32.const 4) (i32.const 15))
    (drop (call $fd_write
      (i32.const 1) (i32.const 0) (i32.const 1) (i32.const 8)))))
```

```sh
asmr run --target wasm32-wasip1
# hello from WAT
```

`asmr run` invokes `wasmtime run`; install Wasmtime separately or set
`ASMR_WASMTIME=/path/to/wasmtime`. Arguments after `--` are passed unchanged
to the guest. This support covers core modules and WASIp1. It does not build
Component Model binaries or provide WASIp2 interfaces.

## Prepare and publish a package

`asmr package` builds the selected target and prepares a deterministic archive
plus one sparse-index JSON record. It requires Python 3.11+ and uses the standard
library. For the `wat-add` source project above:

```sh
asmr package --target wasm32-unknown-unknown
# dist/wat-add-0.1.0.tar.gz
# dist/wat-add-0.1.0.json
```

The WAT archive contains the manifest and source files, including the explicit
`package.entry`. It excludes generated `.wasm`, native archives, build outputs
and local caches. The build still validates the entry before packaging.
`--release` is forwarded to the build; WAT currently uses the same compiler
options for both profiles. `--no-check` skips the native ASFF precheck and does
not disable WAT compiler validation.

Publishing has two further steps. First create the matching `v0.1.0` tag and
GitHub release in the manifest's repository, then upload the generated archive
without changing its bytes:

```sh
gh release upload v0.1.0 dist/wat-add-0.1.0.tar.gz --repo your-github-owner/wat-add
```

Next append the generated JSON line to the package's shard in your existing
registry checkout and submit that change. The shard for `wat-add` is
`wa/t-/wat-add`; preserve every existing version record. The JSON binds the
archive's exact SHA-256 to its repository, release tag and package metadata.
Release upload and registry submission are explicit steps; `asmr package`
prepares local artifacts.

Published WAT packages must declare all four target fields and an explicit
relative `.wat` entry. Use `wasm32` with `os = ["none"]`, `abi = ["none"]`
for a host-defined module, or `os = ["wasi"]`, `abi = ["wasip1"]` for WASIp1.
The registry verifies the declared target against the archived manifest and
requires the entry to be a regular file in the archive.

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
asmr uninstall asff lightjunction   # remove several tools in one invocation
```

---

## Use individual exports

`asmr reuse` supports exact function names, GAS macro names, and published aliases.
It requires Python 3.11+ and GNU binutils on x86-64 Linux.

```sh
asmr reuse find mem_strlen
asmr reuse search strlen
asmr reuse api mem::mem_strlen
asmr reuse plan mem::mem_strlen
asmr reuse add std::std_print mem::mem_strlen
asmr reuse add gas-macros::gas_nop5
asmr sync
asmr build
```

Sparse registry requests accept HTTP gzip when the server provides it. ASMR
checks metadata size and SHA-256 against the decoded bytes.

Use `asmr reuse match SHA256` or `asmr reuse match --file path/to/artifact`
to find the exports of an identical published sparse artifact. The command reads
one page of up to 32 matches. It uses the SHA-256 of the decoded artifact, so
pass the ELF object or include file itself, before gzip compression. Use
`--page` for additional matches. Add `--contracts` to include available API
contracts in the same response. Use `asmr reuse api --brief` when a contract
is absent or you need the matched version's dependencies.

Use `asmr reuse match --code local-function.o` to match an assembled x86-64
function by its code-section bytes. This mode accepts a relocatable object with
one exported function, no relocations, and no additional loaded data sections.
Symbol and section names can differ. Publishers enable this index for new
releases with `code_fingerprints = true` under `[reuse]`. Check the matched
function's calling contract before reusing it.

Registry maintainers can backfill a published function by running
`python3 scripts/backfill-reuse-code.py --out /path/to/asmr-index/reuse/v1 'mem::mem_streq@=0.3.1'`.
The script verifies the sparse object and writes a separate search record bound
to the existing release metadata and artifact hashes. The index generator
uses the record without changing the published export or any consumer lock.
Use `--function-section` when the target has an independent code section in
its primary object without relocations or declared dependencies. This mode
downloads only the primary object, even if the release lists support objects.
The search record is keyed by symbol as well as the immutable release record.

Use `asmr reuse match --functions module.o` to check multiple functions in one
object. This accepts objects assembled with
COMDAT function sections or compiled with `-ffunction-sections`. It also
accepts a sized local function that covers its section, or multiple strong
exports that name the same section entry. A shared executable section can
provide individual functions with explicit ELF function types and sizes,
such as GAS `.type` and `.size` directives. Their ranges must be unambiguous.
Add `--symbol-ranges` to look for matches in shared sections with unsized global
entries. It hashes from each eligible entry to the next global symbol, typed
local function, or section end. Review the inferred range and calling contract
before adopting a match.
ASMR skips functions with
relocations by default and queries each distinct eligible code hash once.
Results list the symbols for each match and omit ambiguous names.
Repeat `--functions` or `--macros` to search multiple files in one command.
The batch deduplicates fingerprints and groups matching symbols by input path.
For eight or more fingerprints, ASMR tries one small registry filter to skip
definite misses. Possible matches still read their exact result pages.
Large indexes split the filter by hash prefix. Clients fetch only shards
with at least eight requested hashes and query the other hashes directly.
When the filter is unavailable, the batch uses the result pages directly.
An explicit file or project list accepts up to 64 input units, 256 distinct
fingerprints and 4096 eligible definitions. When passing `--support`, use
one primary object.
For header-only libraries, run `asmr reuse match --headers PROJECT --extern-relocs`.
The command assembles the project's `include/` headers in a temporary
translation unit and uses the package's export prefix and explicit export list.
Repeat `--headers` to scan several projects. Restore any required headers with
`asmr sync` before scanning.
For x86-64 projects with assembly in `src/`, run
`asmr reuse match --sources PROJECT --symbol-ranges --extern-relocs`.
Repeat `--sources` to check projects together and group matches by source file.
The command assembles each top-level `src/*.s` in a temporary directory using
`include/` and `.asmr/include/`. It leaves build outputs and dependency locks
untouched and queries the index once per distinct fingerprint.
Add `--cross-project` to a `--sources` or `--headers` batch to query only
fingerprints seen in at least two distinct project directories. Groups with
no published match have an empty `results` list. This mode checks exact
eligible code fingerprints and reads only the corresponding index pages.
Use `asmr reuse match --workspace . --cross-project --skip-unassemblable` to
discover ASMR projects and compare source-defined functions and functions
from library headers together. Workspace scans deduplicate and filter across
the full workspace, then queue exact result pages in batches of up to 256
with at most eight concurrent requests.
Use `--external-only` with workspace, source or header matching to show
published providers outside each input package. It also finds external
providers for implementations that appear only once in the workspace.
Add `--skip-unassemblable` to continue when a source unit or a project's
header set fails to assemble. The JSON `skipped` array includes each failed
input and its assembler diagnostics.
Add `--extern-relocs` to include functions with PC32 or PLT32 relocations
to named external symbols. The fingerprint includes the code bytes and the
offset, relocation type, addend and symbol of every reference. Review the
selected providers and their calling contracts before adopting a match.
A strong, visible entry point in another independent code section in the
same object can supply the named reference. Its relocation matches by symbol name.
Add `--rodata` to include functions that take a RIP-relative `leaq` address
of local read-only data. The fingerprint includes the exact referenced
section bytes, its alignment, and the target offset. Combine it with
`--extern-relocs` for functions that also call named external symbols.
This mode recognizes an x86-64 PLT32 call to the function's own entry,
including when the local function has a different name.

Use `asmr reuse match --functions local.o --private-relocs` for functions
with private support sections. This fingerprints the entry offset, reachable
section bytes, storage and alignment, and x86-64 PC-relative relocations.
Use `--support helper.o` for each additional local object. Matching reads
only index result pages. Review the API and shared state before switching
callers to a published candidate.

Discovery checks result identities, pagination, and the requested name and kind.
Dependent macro results also check the shape of their dependency rules.
Use `asmr.reuse.trust.toml` to require approved release metadata during
resolution and installation.

Use `asmr reuse match --macros local.inc` to find published macros with the
same parameter declaration and source body under other names. It queries
one index page per distinct definition and skips ambiguous local names.
Run `asmr reuse match --workspace . --macro-templates --cross-project`
to check GAS definitions in `src/` and `include/` across ASMR projects.
Nested headers are grouped by their project. With `--cross-project`, only
fingerprints shared by at least two projects are sent to the registry.
Add `--ignore-param-names` to compare supported parameters by position. Use
this mode for positional calls. Parameter order, `:req`, `:vararg` and simple
defaults still matter. Use exact matching for macros invoked with keyword
arguments or defined with alternate syntax or repeated expansion.
Publishers opt new versions into this index with `macro_fingerprints = true`
under `[reuse]`. Also set `macro_fingerprints_with_constants = true` in a new
release to index supported macros whose injected constants appear only as
immediate operands. For example, a macro using `$LINUX_WRITE` can then match
an otherwise identical local macro using `$1`. This uses the exported default
value. Verify the expansion in the consumer if it overrides that value.
Use `asmr reuse match --macros local.inc --macro-deps` to search the
separate index for macros with sparse dependencies. Each match includes
`requires` with its direct exports and version constraints. This compares
the outer macro template. Verify the expansion against the dependencies
selected by `asmr reuse plan` before replacing local code.
Registry maintainers can use `scripts/backfill-reuse-code.py --macros` with
exact release pins to add standalone macros to the search index from verified
published headers. This keeps the release metadata and its hash intact.

Use normal GAS calls such as `call mem_strlen`. To use the downloaded macro, assemble
`.include "asmr-reuse/gas-macros/gas_nop5.inc"`, then `gas_nop5`.
Commit `asmr.reuse.lock` alongside any existing `asmr.lock`. It records the requested
exports, resolved package versions, and the hashes of the required objects.
For new releases, `publish-reuse.py --compress` offers an explicit gzip
variant of a header only if its savings cover the added registry metadata.
For a header with no gzip variant, ASMR accepts HTTP gzip when the server
offers it, then checks the size and digest of the decoded header. Download
estimates for these headers use their uncompressed size.
Packages can publish groups of GAS macros or constants that are commonly used
together. Under `[reuse]`, set `bundle_headers = [["macro_a", "macro_b"]]`
before publishing a new release. Each export still has its own artifact. ASMR
uses the gzip bundle only when every member is requested and the bundle is
smaller than the remaining individual downloads. Use
`bundle_objects = [["read_config", "write_config"]]` to offer the same
optimization for related function or data exports, including their local
support objects. Clients without grouped bundle support fetch the individual
files from the same lock.
An object group may contain just one export when its closure has multiple
objects. For example, `bundle_objects = [["find_substring"]]` bundles the
objects needed by that function. The client still checks that every bundled
object is needed and that the bundle saves bytes.
Set `bundle_single_exports = true` to infer these one-export bundles from
each export's own objects. The publisher keeps an inferred bundle only when
its payload and additional metadata together are smaller than the individual
transfers. Explicit groups still take precedence.

For a new release, set `bundle_member_counts = true` under `[reuse]` to add
the number of unique artifacts to each bundle reference. When the requested
artifacts are fewer than that number, ASMR skips the bundle metadata request.
The count changes the export metadata digest, so enable it with a new package
version. Older metadata and clients remain compatible.

`asmr sync` restores both dependency sets. Use `--prefer-locked` with
`asmr reuse add`, `plan` or `remove` to reuse unchanged export pins. ASMR verifies
cached metadata against the locked hashes and looks up new exports in the registry.
An ordinary resolution checks registry pointers again and reuses a metadata
record from the cache when its SHA-256 matches the selected pointer. A missing
or damaged cache entry is fetched again.
Sparse downloads can also reuse a header or archive member already installed
in the current project. ASMR verifies its exact bytes against the lock before
reconstructing the cache. It lists the installed archive once per operation
and checks each requested member in bounded chunks. The download preview
includes these local copies and does not repopulate the cache.
ASMR can fetch independent exact-version pointers in parallel for direct and
transitive imports, with at most eight requests in flight. This also applies
to new exports when `--prefer-locked` reuses existing pins.

`asmr reuse upgrade [package]` updates the
selected version within the declared constraints. Add `--dry-run` to review the
upgrade without downloading or installing implementations. When a selected
version changes, ASMR checks published register contracts, macro signatures,
constant values, and alias targets. A changed or unverifiable
contract blocks the upgrade before the lock or installed files are changed.
Add `--dry-run --json` to read the proposed versions and each API change's old
and new value. A preview requiring API review returns exit status 1 and still
writes the JSON report, with `review_required` set to true.
Use `--dry-run --brief` to emit compact JSON. It reports changed `in`,
`clobber` and `ret` values separately when both contracts use those fields.
Version changes are listed once per package in `updates`.
If a newer release lacks a requested export, the preview lists it under
`missing_exports` and returns exit status 1 even with `--allow-api-change`.
If an exact target supplied with `--to` cannot resolve because direct exports
are unavailable, ASMR lists all of them before installing. The JSON preview
includes the same list.
Macro register contracts are checked separately from parameter signatures,
including releases that omit a signature.
If a macro has no previous declared contract, automatic upgrading requires
identical implementation hashes and requirements.
A function can add its first register contract automatically when its
implementation hashes and requirements are unchanged.
Use `--allow-api-change` after reviewing those items. Exact pins stay exact.
When the registry publishes package release heads, an upgrade also reports
direct and indirect imports missing from a newer release within the requested
version range. It checks requirements of the proposed dependency closure.
Indirect misses list their callers and versions under `required_by`.
To update all direct imports from one package to a new exact pin, use
`asmr reuse upgrade mem --to 0.3.2`. The same compatibility checks apply.
To bring in an additional export during an exact upgrade, append `--add SYMBOL`
for each new direct import from that package. The upgrade checks the old APIs
and resolves the new imports together before installing anything. JSON previews
list the new direct imports in `added_exports`.
Use `asmr reuse upgrade package --with-deps --dry-run` to preview a coordinated
upgrade of the package and its currently locked dependency closure. Other
installed packages stay pinned. The solver respects every declared constraint,
including those from other consumers of a shared dependency.
Add `--prefer-locked` to a scoped upgrade to reuse verified metadata for
locked exports outside that scope. ASMR still consults the registry for the
upgraded packages and for any newly requested exports.
Specify a range with
`asmr reuse add 'mem::mem_strlen@^0.3'`. When an explicit constraint excludes the
current sparse pin, `add` or `plan` resolves that package again. Version changes
made by `add` receive the same API check. The selected version must meet the
other requests and any whole-package pin in
`asmr.lock`. Use `asmr reuse remove package::export` to drop a direct request.

Discovery matches the start of a symbol or a part after an underscore or period.
`asmr reuse search strlen` reads one page of up to 32 results. The returned
`next_page` lets you request a later page with `--page`.
Use `asmr reuse search strlen --package std` to search within one package.
Run `asmr reuse search --package std` to browse that package's exports.
Use `asmr reuse search --exact mem_strlen` when you know the complete export
name. This matches case and reads only the exact-name page, including when
combined with `--package` or `--kind`. The registry must provide exact search.
On registries that publish API kinds, use `asmr reuse search space --kind macro`
to read one page of macros. Combine `--kind` with `--package` to narrow the search
without fetching each result's API metadata.
Both forms fetch one package-specific result page.
Add `--contracts --brief` to see available register contracts, macro
signatures and constant values in the same page. Add `--costs` to see
estimated cold download bytes for an export's own artifacts and its direct
dependency count. The index can include bundle savings when every bundle
member is already part of that export. It still takes one search page.
Use `reuse plan --brief` for the full closure with bundling and cache hits.
To compare candidates, run `asmr reuse plan --compare package_a::export package_b::export`.
Each row previews adding one export to the current project. Rows include the
expected implementation download bytes after cache hits and bundling, or a
dependency conflict if resolution fails. They also report API changes that
need review. Candidates share metadata lookups and results follow input order.
Add `--standalone` to price each export and its transitive dependencies in an
empty project with an empty artifact cache. Project trust approvals still apply.
Use `reuse api` when the
registry omits a contract or you need the exact version and dependency details.
Pass several terms to search them in parallel with the same filters, for
example `asmr reuse search read write --package std --contracts --brief`.
Batch output is a JSON array in input order, with one page and its
`next_page` per distinct, case-insensitive term. Missing pages in a batch
are empty. A batch reads at most one search page per distinct term.
For large first-page batches, a registry presence filter can skip requests
for absent terms. Positive results still come from the search pages.
`asmr reuse api` reads an export's requirements, object sizes and available
GAS or register contracts. Pass several exports to inspect them in one command:

```sh
asmr reuse api --brief std::std_write_all linux::linux_syscall3
```

Batch results stay in input order. ASMR runs up to eight lookups concurrently
and shares one response for requests to the same metadata URL.
For large batches of exact or latest API requests, the pins presence filter
skips absent lookups. ASMR reads the pin and verifies the metadata for hits.
The brief view returns compact JSON with available contracts, include paths,
and direct dependencies. `download_bytes` counts that export's own compressed
or raw artifacts. Use `asmr reuse plan --brief std::std_write_all` for one JSON
line with resolved versions, unique artifacts by cache or transfer status, and
the expected download count and bytes for the full dependency closure. It
accounts for bundles and verified cache hits. Byte counts cover implementation
transfers only. The preview fetches metadata as needed without installing
artifacts or writing a lock. Already discovered exact-version dependencies
can fetch their pins and API records concurrently within a bounded window.
Use `asmr reuse api --locked --brief` to inspect
versions already pinned by the project. If their verified metadata is cached,
the lookup runs offline.
`asmr reuse search --brief` prints the same result page in compact JSON.

A lookup for the latest or an exact version reads
a compact pointer and one API record. A caret range jumps to its version prefix.
If resolving dependencies requires backtracking, ASMR reads older candidates in
pages of at most 32 versions. Older indexes still work.
The resolver traverses the required objects before downloading. Objects with
an identical SHA-256 share a machine-wide cache. A publisher can add a smaller gzip transfer variant with
`publish-reuse.py --compress`. ASMR verifies both the transfer and the exact
decoded object. With `--bundle` or `bundle = true` under `[reuse]`, the
publisher can offer one gzip transfer for a set of objects. ASMR uses it only when the closure contains
every member and it costs less than fetching the remaining objects separately.
For up to 12 bundle options that overlap on uncached objects, ASMR compares
combinations and takes the one with the fewest download bytes. Larger
overlapping groups use a greedy selection to bound planning time.
It verifies the bundle and each unpacked object against their SHA-256 digests.
Standalone object URLs remain in the lock for clients without bundle support.
A legacy release with no sparse index entry produces an explicit error for
that export. Use the existing package-level `asmr add` when you want the whole package.

`asmr reuse scan --staged` delegates exact template checks to the `gas-macro` CLI
on PATH. With a compatible `gas-macro`, `asmr reuse scan --workspace . --json`
scans the ASMR projects below the given directory in one read-only pass.
With a compatible scanner, headers are verified through same-project assembly
callers reached by direct or nested literal includes.
Use `--discover 10 --cross-project --unmatched` to find recurring instruction
sequences across projects that the current macro matches do not cover. Add
`--min-instructions 2 --vary-registers --vary-targets` when searching for short
templates with renamed registers or local labels.
Add `--vary-immediates` to group sequences that use different literal
immediates while keeping repeated values linked within each candidate.
Add `--diff` to include proposed source changes. Use `--staged --apply` in
the project when applying a reviewed rewrite.
With a compatible scanner, use
`asmr reuse scan --workspace . --apply --api-check --net-positive --encoding o200k_base`
to apply verified replacements across the workspace. This uses available
dependencies and skips files with existing Git edits.
Add `--source-only` to limit replacements to `src/` and `include/` while keeping
assembly callers elsewhere in the project in header verification.
Add `--compact-includes` to use an installed projection header when it covers
exactly the sparse includes being grouped.
Add `--rust-call-aliases` to abbreviate repeated calls to local Rust symbols
in generated assembly.
Add `--rust-declarations` to group repeated Rust function declarations into
verified local GAS macros.
Add `--shared-compiler-macros` to replace identical generated section and
unwind macro definitions with their verified, installed sparse includes.
Add `--data-runs` to pack consecutive integer data directives while keeping
their labels and alignment. Add `--repeat-data` to factor identical read-only
tables into local GAS macros while keeping each table at its original address.
Add `--cfi-runs` to group repeated stack unwind directives without moving them
across machine instructions.
Add `--asff-check` to run the project’s ASFF checker on the proposed units
before writing. The scanner uses `ASMR_ASFF` when set.
Add `--skip-failed` with `--apply` to apply independent changes that pass
verification and report candidates rejected by the checks.
Repeat `--only-rule NAME` with rule names from the scan report when applying
only selected kinds of replacements. For example, use `--strings --only-rule irp_asciz`
to apply only groups of matching string declarations.
Use `asmr reuse scan --workspace . --suggest-imports --json` with a compatible
scanner to list missing macro exports by project. These candidates come from
the scanner's bundled templates. Use `asmr reuse plan --brief` in the project
to check whether the pinned registry version has those exports and what they
would download. Scan again after installing the chosen exports.
Add `--check-registry` to check all suggested exports in the same command.
For projects with `asmr.reuse.trust.toml`, this checks the candidate's
approved dependency closure before marking it available. Unapproved direct
exports need no registry lookup. The check fetches metadata only.
The JSON report adds `registry_imports` with availability at each project's
pinned version and each macro's own transfer size. This reads export
metadata. Use `reuse plan --brief` for the full transitive download cost.
With a compatible scanner, each row also includes `estimated_rewrites` with
matched files, replacements, and estimated source savings in the scan's unit.
The estimate includes sparse include lines and excludes macro definition cost.
After a verified scan or apply, `used_sparse_exports` lists the direct sparse
macros selected by the replacements. Use it to narrow a trial import set and
run verification again with that set.
Use `--net-positive --encoding o200k_base` to keep only groups
that save tokens after accounting for the macro definitions shared across
the staged files. This option requires a compatible `gas-macro` build.
Add `--stack` to group register saves and restores if using ASFF
0.6.2 or later. Use `--staged --callers` with a compatible `gas-macro`
to verify staged headers through their tracked assembly callers. For one
staged header, use `--unit src/main.s` to select the caller explicitly.
Add `--strings` to group repeated labeled string declarations into GAS `.irp`
lists with a compatible `gas-macro` build.
Add `--tables` with a compatible `gas-macro` build to group `.quad` lists with a
shared symbol prefix and optional fixed values into native GAS `.irp` lists.
Add `--cases` with a compatible `gas-macro` build and an available
`gas_je_cases` macro to group ordered equality tests with different targets.
Add `--macro PACKAGE::MACRO` to use a linear macro already pinned in
`asmr.reuse.lock`, such as `--macro linux::linux_syscall3`. This flag needs a
`gas-macro` build with support for locked templates.
Add `--locked` with a compatible `gas-macro` build to discover linear macros
from installed locked exports without querying the registry.
Add `--installed-only` to restrict suggestions to headers available on the
project's include paths or listed in its sparse lock.
Add `--comments` with a compatible `gas-macro` to allow replacements that
carry a single ordinary inline instruction comment.
Add `--local` to reuse linear project macros defined in the source or in
project headers it already includes, including nested headers.
Add `--api-check` to compare the generated `asmr api` output before and
after a proposed rewrite. A mismatch blocks `--apply` before any edits
are written. Set `ASMR_API` to use a specific ASMR executable.
`asmr api --max-source-bytes` reports the per-file source limit. An oversized
file is reported as an error before any contracts are extracted from it.
Add `--args` to group sequential copies of SysV integer argument registers.
This needs a `gas-macro` build with `gas_save_args` support and the corresponding
macro in the project dependencies.
Add `--clear` with a compatible `gas-macro` build and `gas_clear_qwords` in
the project dependencies to group consecutive 64-bit zero stores to memory.
Add `--apply` to write verified substitutions to the working tree. Review
and stage the resulting changes before committing.

### Bootstrap trust

The source bootstrap restores the macros, constants and function objects pinned in
`asmr.reuse.lock`, including the exports they depend on. It uses the public
ASMR index and SHA-256 verification in a private cache shared by the build stages.
The two native rebuilds must match byte for byte before replacing the output binary.

### Dependency trust

During sparse installation ASMR checks the assembled archive's external
definitions. If distinct object files define the same symbol, ASMR reports
both artifacts and preserves the current archive and lockfile. Multiple
exports backed by the same verified object share one archive member.

For the public index, the package and version must match the GitHub release
path for whole archives and sparse artifacts. Native index
requests reject redirects. Sparse metadata and objects use the configured
registry origin, with an exception for GitHub's release CDN. Setting
`ASMR_INDEX` explicitly selects a registry you trust.

Whole-package restores hash the complete archive before extracting it. An
upgrade of a locked version preserves its dependency edges and rejects changes
to its URL or SHA-256. Sparse locks bind the registry URL, export metadata and
artifact hashes. A fresh resolution rejects changed metadata for an already
locked export of the same version. Older sparse locks still protect overlapping
artifacts. Commit and review both lockfiles. By default, first installs trust
the registry and its release owners.

To require approval even on the first sparse install, commit an
`asmr.reuse.trust.toml` file. Set `registry` to the exact registry URL and put
each reviewed export, version and metadata SHA-256 under `[exports]`. Include
transitive exports. `asmr reuse plan --json package::export` prints a candidate
lock without downloading implementations. Use its `versions` and `records`
fields to prepare the policy after verifying them through a trusted source.

```toml
registry = "https://asmrsh.github.io/asmr-index"

[exports."example::example_fn"]
"1.2.3" = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
```

With the policy present, ASMR queries only approved sparse versions. It rejects
a changed metadata pointer before fetching that record or following its
dependencies. `asmr sync` also checks the committed sparse lock against the
approval file and rebuilds the dependency closure from the approved metadata.
Verified cache records suffice. Missing or damaged records are fetched by
exact SHA-256, with no version lookup. A changed file or bundle list blocks
the restore before artifact downloads. Review both files as project source.
The approval file covers sparse exports. Whole packages use `asmr.lock`.

The public registry omits withdrawn releases from new resolution. Existing
locks can restore the pinned bytes as long as the release assets are available.

Whole-package locks record the dependency edges for each pinned version. A cold,
locked restore can follow those edges without contacting the registry. Restoring
an older lock reads dependencies from the verified archives and updates the lock.
Use `[release.dependencies]` for additional dependencies of the whole release,
such as a link library consumed by export in the source checkout. Whole-package
registry records list the union of `[dependencies]` and `[release.dependencies]`.
Each dependency name belongs in at most one of those tables.
For public GAS headers that use a whole-package include path, declare the
subset needed in the source checkout under `[reuse.includes]` and lock those
exports with `asmr reuse add`:

```toml
[reuse.includes]
"gas-macros/elf.inc" = [".gas_comdat"]
```

`asmr sync` projects the listed headers into that include path. A whole
package in `asmr.lock` supplies its own include files.
For a locked function or data export, the projection emits an `.extern`
declaration after verifying the symbol in the locked object. ASMR links that
object through its sparse archive.
An empty list keeps a legacy include path available when the source checkout
uses no exports from that particular header. Its package still needs an
entry in the dependency lock. A whole-package installation uses the original
header with all its exports.

When a checkout switches to sparse dependencies, `asmr sync` recognizes old
whole-package headers and `lib<package>.a` archives by their hardlinks to the
local verified package cache. It removes the retired package's projections
after verifying the sparse artifacts, including for direct calls that need
no compatibility header. A conflicting file with unverified ownership stops
the sync and stays in place.
The source bootstrap uses a fresh dependency directory.

### Publish sparse artifacts

Run `python3 scripts/publish-reuse.py --out build/reuse /path/to/lib /path/to/providers`
after syncing the library and its build dependencies. Pass a URL template with
`--url` for downloaded assets. ELF relocations and GAS macro references generate
dependency edges. Newly generated macro headers include their detected macro
dependencies automatically. Use `[reuse.requires]` in `asmr.toml` for
requirements invisible to those references, and `[reuse.aliases]` for explicit
alternate names.
Both `asmr api` and the sparse publisher read inline `# asmr-api:` contracts
on `gas_tail symbol, target` invocations.
For providers installed with `asmr reuse add`, the publisher reads their exact
versions from `asmr.reuse.lock` and verifies their installed artifacts. Pass
provider checkouts for dependencies resolved through whole packages.
Section groups and shared local data travel as linkable units. Inspect reported
group sizes during review.

Set `inline_branch_wrappers = true` under `[reuse]` to expand simple wrappers
around `gas-macros::gas_je_any` into standalone sparse headers. The publisher
checks the exact template from the lock or from the `gas-macros` source itself.
Supported wrappers supply literal immediates. Other calls keep their regular
sparse dependency. The source still uses the shared macro.

Set `inline_syscall_wrappers = true` to apply the same packaging strategy
to simple wrappers around the verified `linux_syscall0` through
`linux_syscall3` templates. Injected constants retain their override guards
in the sparse header. Fingerprints use the published defaults when
`macro_fingerprints_with_constants = true`.

Set `constant_prefixes = ["NAME_"]` under `[reuse]` to expose matching
GNU as absolute symbols from public headers. The publisher assembles the headers
to read their values and skips include guards and implementation-only constants. Each constant has a small `.inc` of its own. `asmr reuse api` reports
its exact value as decimal text and `asmr reuse add` installs the header at
`asmr-reuse/<package>/<name>.inc`.

Set `split_local_sections = true` under `[reuse]` to publish shared private
code and data sections as separate objects. An export lists only the private
objects it can reach through relocations. Multiple imported exports share the
same copy of each private object. Keep code and data in named GAS sections to
give the publisher boundaries to split.
Set `split_unwind_frames = true` to split supported GNU x86-64 `.eh_frame`
records by their referenced text section. The import retains the relevant
unwind information. Layouts the publisher cannot split stay together.
With `split_local_sections`, opt in to `split_merge_constants = true` to
share fixed-size mergeable read-only constants across sparse objects.
The publisher preserves the section's merge flags. It splits references only
when a symbol names an entry boundary and all supported addends stay within
that entry. Eligible pools store identical entries once and omit entries
without symbols. The original alignment is preserved.

With `code_fingerprints = true`, the publisher also fingerprints supported
functions with reachable private sections, including multi-object exports.
Private matching accepts up to 64 objects (1 MiB total), including supported
x86-64 GOT relocations, relocated data sections and fixed-size mergeable
constants. Their exact relocation kinds and constant entry sizes affect the hash.
When the two fingerprints differ after constant-pool compaction, the registry
indexes the assembled source fingerprint alongside the packaged fingerprint.
The extra lookup record stays outside the sparse import metadata.
Macro fingerprints also default to enabled for these packages. Set
`macro_fingerprints` explicitly to control them independently. Supported
wrappers with sparse dependencies carry their direct requirements in discovery results.
These fingerprints are generated during packaging. The backfill tool is
available for earlier releases.
The publisher rejects provable cycles through the first statically resolved
macro call, including calls across the packages being staged. Conditional
macro expansion and linkable function dependency cycles still use their
normal GAS and linker rules.

Registry maintainers can run `python3 scripts/stage-reuse-registry.py WORKSPACE INDEX OUT`
to stage artifacts from the published tags. Upload the generated objects to their
versioned release URLs, verify their SHA-256, and then publish the text records
under `reuse/v1`. Use `--local` to validate without a remote registry.
Run `python3 tests/reuse-registry.py OUT/index` against that local index to
resolve and install each export version, assemble its headers, or link its
external symbols. Alias exports are checked through their targets.

## Documentation

The [command and source reference](https://asmrsh.github.io/asmr/) is generated from the same help text, manifest and assembly sources as the CLI.

```sh
asmr docs                       # build/docs/index.html
asmrsh docs --output out/docs   # same command via the package alias
```

The docs command uses Python 3.11+ and its standard library. Open the generated `index.html` directly or serve its directory as a static site.

WAT modules include their complete source in the generated reference. The symbol and register-contract scanner
remains specific to native assembly; it does not provide complete WAT import/export
or WIT interface extraction.

Use `#!` for an overview in the package entry file or another assembly module. Put `##` immediately before a public symbol, macro or constant to document it. In assembly that uses `//` comments, use `//!` and `///`. Exported labels and declarations in public headers appear automatically.

```asm
## Return the input byte in `rax`.
.globl example_byte
example_byte: # asmr-api: in: rdi | clobber: rax | ret: rax
    movzbl %dil, %eax
    ret
```

The native API scanner counts register-list stack operations from
`gas_push` and `gas_pop` just like the corresponding instructions.
It treats the operands of the built-in equality branch macros as reads.
When inference from the instruction stream is incomplete, a verified
`# asmr-api:` comment on the exported label supplies the contract for
`asmr api`, `asmr tree` and sparse publication.
Put the same comment immediately above a public `.macro` to publish the macro's
inputs, clobbers and outputs. `asmr reuse api --brief` prints the declaration
alongside the macro signature.

To publish on GitHub Pages, add the [reusable docs workflow](https://github.com/asmrsh/docs-workflow).

---

## Cross-Compilation & Multi-Target Projects

Write the assembly for each target architecture in its own source directory.
Implementations may repeat the same logic. ASMR selects those sources and their
toolchain; the build workflow does not use asmx or portable `.pa` translation.

Build and run select their target in this order:

1. `--target TARGET` on the command line.
2. `ASMR_TARGET`.
3. `target = "TARGET"` under `[build]`.
4. WAT-only assembler metadata: WASIp1 when `os` is `wasi` or `abi` is
   `wasip1`, otherwise `wasm32-unknown-unknown`.
5. Native `x86_64-linux`.

The native CLI accepts scalar target metadata under `[package]` and single-line
arrays under `[target]`. A value in `[target]` takes precedence over the
corresponding package field. Mixed assembler metadata requires an explicit
build target or a `[build].target` default.

| Target family | Canonical targets | Build/run aliases |
| --- | --- | --- |
| Linux | `x86_64-linux`, `aarch64-linux`, `riscv64-linux` | `arm64` for `aarch64-linux` |
| macOS | `aarch64-macos`, `x86_64-macos` | `arm64-macos` for `aarch64-macos` |
| Windows | `x86_64-windows`, `aarch64-windows` | — |
| WebAssembly core | `wasm32-unknown-unknown` | `wasm32` |
| WASIp1 | `wasm32-wasip1` | `wasm32-wasi` |

Use canonical target names with `asmr package --target`.

For native targets, source directories are selected in the order
`src/<arch>-<os>/`, `src/<arch>/`, then `src/`. Include paths follow the same
target and architecture order under `include/` and `.asmr/include/`.
Cross builds write to `build/<arch>-<os>/`. Installed GNU cross-binutils are
used when available, with the existing Clang/LLD fallback. Linux AArch64 and
RISC-V programs run through their QEMU user-mode executables.

For WebAssembly, an explicit `package.entry` ending in `.wat` selects one
complete module relative to the project root. Without a WAT entry, ASMR selects
the first available source directory from `src/<canonical-target>/`,
`src/wasm32/`, and `src/`, then uses its `main.wat`. The output is always
`build/<canonical-target>/<package.name>.wasm`. Publishing requires an explicit
entry even when local builds use this directory convention.

```sh
asmr build --target aarch64-linux
asmr run --target riscv64-linux
asmr build --target wasm32-unknown-unknown
asmr run --target wasm32-wasip1
asmr doctor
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
