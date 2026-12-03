---
name: asmr-publish
description: Package, verify, release, and index a package (`lib` or `bin`) into the zero-server `asmrsh/asmr-index` registry.
---

# `asmr-publish` — Publish a Package to `asmr-index`

## Pre-flight Checklist

1. Run `asff check` and `asff format --check` — must pass with **0 errors**.
2. Verify `asmr.toml` has accurate `name`, `version`, `kind` (`"lib"` or `"bin"`), `symbol_prefix` (for libs), and `repository`.
3. For `kind = "bin"`, verify `asmr build` produces a working zero-libc static ELF binary.

## Publish function and macro artifacts

For a sparse-capable library release, generate assets with ASMR's
`scripts/publish-reuse.py` after syncing its build dependencies. Publish its
versioned object assets, verify their SHA-256, then register the resulting JSON
under `asmr-index/reuse/v1`. The ordinary package release still supplies the
full library. See ASMR's README for publisher arguments and declarations for
hidden requirements or explicit aliases.
Use `--bundle` or `[reuse]` with `bundle = true` to offer one compressed
transfer when callers need all the bundled objects. Keep the standalone
objects for partial imports.

## Release Steps

1. Commit and tag `v<version>` on `main` and push:
   ```sh
   git tag -f v0.1.0 && git push origin v0.1.0
   ```
2. Build the library before packaging. For a library with `src/*.s`, stage
   `build/lib<name>.a` at `lib/lib<name>.a` in the archive root. Use a regular
   static archive. Header-only libraries only need their public headers.
   Build the deterministic tarball (excluding `.git`, `.asmr`, `target`) and compute SHA-256:
   ```sh
   tar -czf /tmp/<name>-<version>.tar.gz --exclude=.git --exclude=.asmr --exclude=target .
   sha256sum /tmp/<name>-<version>.tar.gz
   ```
3. Create GitHub Release with `gh release create v<version> /tmp/<name>-<version>.tar.gz` (plus `<name>-linux-x86_64` for `kind = "bin"`).
4. For compiled libraries, test a fresh whole-package import and link against
   the static archive delivered by the release before making the version
   selectable in the index.
5. Append the NDJSON line to `asmrsh/asmr-index` at its crates.io shard path:
   - 1 char: `1/<name>`
   - 2 chars: `2/<name>`
   - 3 chars: `3/<first>/<name>`
   - 4+ chars: `<name[0:2]>/<name[2:4]>/<name>`
6. Run `python3 scripts/build_search_index.py` in `asmr-index`, commit, and push (or open a PR).
