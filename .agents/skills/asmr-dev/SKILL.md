---
name: asmr-dev
description: Develop and verify zero-libc x86_64 GNU assembly in ASMR. Covers token-saving GAS macros, COMDAT libraries, the SysV ABI, and asff checks.
---

# `asmr-dev` — Safe x86_64 Assembly Development in `asmr`

## Core Tooling Commands

```sh
asmr sync                 # Restore deps strictly from asmr.lock (SHA-256 verified, hardlinked into .asmr/)
asmr upgrade [lib]        # Upgrade all (or one) dep within asmr.toml SemVer Caret ranges & update asmr.lock
asmr build [--release]    # Incremental zero-config build -> build/<name> or build/lib<name>.a (runs asff check src/)
asmr build --no-check     # Build while skipping pre-build `asff check src/`
asmr run [args...]        # Build and execute the current binary package (build/<name>)
asmr add <lib>[@ver]      # Add or update a library SemVer constraint in asmr.toml and sync (rejects kind="bin")
asmr api [dir...] > api.inc # Generate .inc interface header with register contracts (in / clobber / ret)
asmr dup [--min N]        # Scan assembly files for duplicate instruction blocks
asmr x <bin> [args...]    # Ephemerally execute a binary package (alias: asmrx)
asmr install <bin>        # Install a binary package to ~/.local/bin
asff check                # Run static safety verifier (S001-S012, A001, I001, N001, ...)
asff format               # Format assembly files to canonical 4-space style
```

Use `ASMR_ASFF=/path/to/asff asmr test` to select a checker that supports the
macros in the project without replacing the installed ASFF.

## Directory & SemVer Conventions (v0.4.0+)

- **Fixed layout**: `src/*.s` (auto-discovered), `include/` (project headers), `.asmr/include/` & `.asmr/lib/` (`asmr sync`), `build/obj/*.o`, `build/<name>` (`kind="bin"`), `build/lib<name>.a` (`kind="lib"`).
- **Fixed include search path**: `as -I include -I .asmr/include` — always `.include "linux/syscall.inc"`.
- **Incremental build**: rebuilds `src/<f>.s` when an object is missing or newer inputs are found. ASMR uses nanosecond timestamps and tracks projected dependencies as well as local source and headers.
- **Flat single-version SemVer**: Caret ranges (`^0.1` = `[0.1.0, 0.2.0)`, `^1.2` = `[1.2.0, 2.0.0)`). Empty range intersection fails hard — never link two versions of the same library into a flat symbol table.
- **API contracts**: Keep `api.inc` fresh via `asmr api > api.inc` so agents can read register contracts without reading full implementations.
  When macros or indirect control flow obscure inference, put the verified
  contract on the exported label, for example
  `foo: # asmr-api: in: rdi | clobber: rax | ret: rax`.
  For public macros, put the verified `# asmr-api:` contract directly above
  `.macro` so sparse upgrades can check register effects as well as parameters.

## Reuse a single function, macro or constant

Start with `asmr reuse search <term>` (ASMR 0.10.5 or newer). From ASMR 0.10.10,
use `--package <package>` to search one package. Omit the term to browse its
published exports. Each request reads one result page.
Use `--kind macro`, `--kind function` or `--kind constant` when the client and registry support it.
When available, use `--contracts --brief` to read contracts directly in the results.
Use `--costs` to compare available artifact sizes and direct dependency counts
in the result page before planning an import.
Use `asmr reuse match --macros local.inc` to check existing GAS macro definitions
against registry fingerprints before publishing another copy.
Add `--ignore-param-names` for positional calls when only GAS formal parameter
names differ. Check keyword arguments before changing the macro provider.
Use `asmr reuse match --functions local.o --extern-relocs` for function
sections that call named external symbols. Review each matched provider.
Use `asmr reuse match --workspace . --cross-project --skip-unassemblable`
to compare source units with library headers in the same batch. Inspect the
`skipped` array before drawing conclusions about coverage.
When supported, use `--external-only` to find published providers outside each
input package, including implementations with no second local copy.
Use `asmr reuse scan --workspace . --compact-includes --net-positive` to
find adjacent sparse imports covered exactly by an installed projection.
For header-only libraries, use `asmr reuse match --headers . --extern-relocs`
with a client that supports `--headers`. Run `asmr sync` first when the headers
require installed dependencies. Add `--symbol-ranges` to look for unsized
entries in shared sections and review the inferred boundaries before reuse.

From ASMR 0.10.11, `asmr reuse api 'package::symbol@=1.2.3'` looks up
one version directly. Omit the version to inspect the latest published API.
From ASMR 0.10.12, caret ranges use their version prefix and dependency
backtracking reads at most 32 candidates per page.

Use `asmr reuse api <package>::<symbol>` for the calling contract or constant
value. Use `asmr reuse plan <package>::<symbol>` to see the dependency closure
and download size, then `asmr reuse add` to install the chosen export. Use normal
GAS calls and include macros or constants from
`asmr-reuse/<package>/<symbol>.inc`. Commit `asmr.reuse.lock` and restore it with
`asmr sync`. Use `asmr reuse scan --staged` for verified GAS templates.
When available, use `asmr reuse plan --compare pkg_a::symbol pkg_b::symbol`
to preview each candidate's full download cost and API changes independently.
Add `--standalone` to compare cold download costs for each transitive closure.
With a compatible `gas-macro` build, add `--locked` to discover templates from
installed sparse dependencies without querying the registry. Current source
also matches a single GAS `.irp` over a final `:vararg` parameter.
Preview dependency updates with `asmr reuse upgrade --dry-run`. Review any
reported API contract changes before applying the update.
Use `asmr reuse upgrade package --with-deps --dry-run` when a package update
requires changes in its existing transitive dependencies.
Add `--prefer-locked` to reuse verified records for packages outside the upgrade scope.

Use the macro's own include when it is generated with dependency includes.
This works for the COMDAT aliases in gas-macros 0.1.7, `PATCH_SLOT` in Patch
0.1.4, `HOTPLUG_LAZY_SLOT` in Hotplug 0.1.6, and `std_hex_rodata` in Std 0.5.4.
Verify a macro import by assembling an invocation.
For a public header that includes a whole-package path, declare the needed
exports under `[reuse.includes]` and the whole-release dependency under
`[release.dependencies]`. Check both a cold source sync and a whole-package
consumer before publishing.

Use the default index for public dependencies unless the project has an explicit
trusted registry. Commit and review changes to `asmr.lock` and
`asmr.reuse.lock`. A locked release must keep its source and digest. If its
metadata or bytes change in place, have the publisher issue a new version.
To approve a sparse dependency closure, use `asmr reuse plan --json` and
verify the records through a trusted source before adding their exact versions
and SHA-256 hashes to `asmr.reuse.trust.toml`.

## Prefer GNU as macros for repetition

- Reuse the registry package [`gas-macros`](https://github.com/asmrsh/gas-macros) before defining another shared macro.
  - `gas-macros/elf.inc` provides `.gas_comdat symbol` and `.gas_rodata_comdat symbol`. Keep `.globl` and the entry label visible for source tools.
  - `gas-macros/equ.inc` provides `gas_equ PREFIX_, "NAME, value", ...` and `gas_enum PREFIX_, first, NAME, ...`. Keep ABI values explicit when grouping obscures them.
  - `gas-macros/nop.inc` provides `gas_nop5` and `gas_nop8` for exact 5- and 8-byte padding.
  - From 0.1.6, `gas-macros/branch.inc` provides `gas_je_any width, value, target, immediates...` for comparing one register against several immediates in order. The verified scanner detects this pattern automatically.
  - From 0.1.9, `gas-macros/branch.inc` also provides `gas_je_space_tab`, `gas_je_json_space` and `gas_skip_space_tab`. These helpers preserve the distinction between horizontal space and JSON line separators.
  - From 0.1.5, `gas-macros/mmap.inc` provides `gas_mmap_rw length` for a private anonymous read/write mapping on Linux x86-64. Use an operand independent of `%rax` and `%rdi`, and handle the raw kernel result in `%rax`.
  - `gas-macros/stack.inc` provides `gas_push` and `gas_pop` for register lists. ASFF 0.6.2 or newer checks both macros. Use `asmr reuse scan --staged --stack` with ASMR 0.10.13 and the `gas-macro` CLI from gas-macros 0.1.8. Use `--apply` after reviewing the verified matches.
  - Gas-macros 0.1.10 publishes `gas_save_args` for copying incoming SysV arguments to named registers. Use `--args` to check consecutive argument moves. The draft `gas_pass_args` copies in the other direction. Confirm the export at the project's registry pin before importing it.
- Check existing package APIs too. `linux/syscall.inc` has `linux_syscall0` through `linux_syscall3`, `std/syscall.inc` has `std_write` and `std_exit`, and `clasm/args.inc` has `clasm_parse_argc_argv`.
- When `gas_clear_qwords` is installed, use `asmr reuse scan --staged --clear` with a compatible `gas-macro` to group consecutive qword zero stores while preserving registers, flags and store order.
- Extract repeated setup, dispatch and declarations into named GAS `.macro` definitions. Use `.irp` for short lists of identical expansions. Keep ordinary instructions, distinct control flow and register effects readable at the call site. Use GAS syntax directly.
- Group related public symbols in comma-separated `.globl` declarations when the local `asmr api` and ASFF support symbol lists. Keep each entry label and its contract visible.
- Use `asmr reuse scan --workspace . --globals --only-rule globl_list --api-check --asff-check --net-positive --encoding o200k_base` to preview verified COMDAT declaration groups. Add `--apply` to apply the selected batch.
- Compare gzip ratios of similar-sized assembly modules after excluding comments and normalizing whitespace. Use low ratios to prioritize repeat-pattern discovery and judge each rewrite by measured source token savings.
- Count tokens before and after with the agent's tokenizer. Include imports, calls and the shared macro definitions once in the measured context. Keep the extraction if it saves tokens and a reader can infer its purpose from the name and arguments.
- For a mechanical rewrite, assemble both versions and compare code, data, relocations and public symbols. Run `asff check`, `asff format --check` and the project's build/tests. When changing a public header, compare its generated API as well.
- Verify staged headers with `asmr reuse scan --staged --callers --api-check` on compatible builds. For one header and an explicit caller, use `gas-macro scan include/shared.inc --verify --unit src/main.s`.
- To find missing templates across projects, use `asmr reuse scan --workspace . --installed-only --discover 10 --cross-project --unmatched --encoding o200k_base` with a compatible client and scanner.
- Prefer `asmr reuse scan --workspace . --source-only --apply --api-check --asff-check --net-positive --encoding o200k_base` for batch replacement with a compatible scanner. This limits edits to `src/` and `include/`, verifies affected assembly units and APIs, and skips files with existing Git edits.
- Use `--only-rule NAME` to batch-apply selected rules from the scan report. Keep the feature flags needed for optional rules.
- Add `--skip-failed` with `--apply` to keep independently verified rewrites when a candidate is rejected. Check the reported rejections.
- Use `--suggest-imports --check-registry` to compare each missing macro's `estimated_rewrites` and availability at the project pin. Use `asmr reuse plan --compare` to compare individual dependency closures and `--brief` to price a selected set together. Verify savings against the installed headers before applying.
- Use `used_sparse_exports` in the verified JSON report to narrow a trial import set, then verify replacements with that set.

## Non-Negotiable Safety Rules (Verified by `asff`)

1. **Balanced stack & callee-saved registers (`S001`, `S002`, `S003`)**:
   - Every `pushq` / `subq $N, %rsp` must be balanced before `ret` on ALL control-flow paths.
   - Save and restore `%rbx`, `%rbp`, `%r12`, `%r13`, `%r14`, `%r15` in strict LIFO order.
   - Never clobber callee-saved subregisters (`%ebx`, `%bl`, `%r12d`, `%r15b`, etc.) without saving the full 64-bit register.
2. **Never `ret` from `_start` (`S004`)**:
   - `_start` has no return address on the stack; always terminate with `LINUX_EXIT` (`60`) or `LINUX_EXIT_GROUP` (`231`).
3. **`syscall` clobbers `%rcx` and `%r11` (`S005`)**:
   - Never read `%rcx` or `%r11` after `syscall` without reloading them first (including implicit `%rcx` reads in `rep`/`loop`).
4. **Immediate `$` prefix (`S006`)**:
   - Always write `$0`, `$1`, `$LINUX_WRITE` — bare `movq 1, %rax` dereferences memory address `0x1` and segfaults.
5. **Prepare `%rdx` before `div`/`idiv` (`S007`)**:
   - Always `xorq %rdx, %rdx` (unsigned) or `cqto` (signed) before `divq`/`idivq`.
6. **W^X & Privileged Instructions (`S008`, `S009`)**:
   - Never create writable+executable sections (`"awx"`). Never emit `int $0x80`, `hlt`, `cli`, `sti`.
7. **No implicit function fallthrough (`S010`)**:
   - End every function cleanly with `ret`, `jmp`, or `syscall` exit.
8. **Assembler verification (`A001`)**:
   - All `.s` and `.inc` files must assemble cleanly with `as --fatal-warnings -I .asmr/include -o /dev/null`.

## Inline Escape Hatch

Only when a deliberate low-level construct triggers a false positive, annotate that single line with `# asff: allow` and explain why.

## Instant Project Orientation (`asmr tree`)
Before reading source files in an `asmr` project, run:
- `asmr tree` — view package metadata, locked dependencies, `.include` paths, and every local `src/*.s` function's live register contract (`in / clobber / ret`).
- `asmr tree --api` — expand every dependency's exported functions & register contracts too (works for both header-only `.inc` libs and compiled `.a` static libs).
- `asmr tree --deps` — compact dependency tree only.
