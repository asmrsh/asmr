#!/usr/bin/env python3
"""Build a deterministic ASMR distribution and its sparse-index record."""

import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import tarfile
import tempfile
import tomllib


class Error(Exception):
    pass


NAME = re.compile(r"[a-z][a-z0-9_-]{0,63}")
VERSION = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
REPOSITORY = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
TARGET_FIELDS = ("arch", "abi", "os", "assembler")
DEFAULT_TARGET = {"arch": ["x86_64"], "abi": ["sysv"], "os": ["linux"], "assembler": ["gas"]}
WASM_TARGETS = {"wasm32-unknown-unknown", "wasm32-wasip1"}
NATIVE_TARGETS = {"x86_64-linux", "aarch64-linux", "riscv64-linux", "aarch64-macos",
                  "x86_64-macos", "x86_64-windows", "aarch64-windows"}
EXCLUDED_SUFFIXES = {".o", ".a", ".wasm", ".pyc", ".pyo"}


def repository(value):
    if not isinstance(value, str):
        raise Error("package.repository must name a GitHub owner/repository")
    value = value.removeprefix("https://github.com/").rstrip("/").removesuffix(".git")
    if not REPOSITORY.fullmatch(value) or {".", ".."}.intersection(value.split("/")):
        raise Error("package.repository must name a GitHub owner/repository")
    return value.lower()


def targets(manifest):
    declared = manifest.get("target", {})
    if not isinstance(declared, dict):
        raise Error("target must be a table")
    result = {}
    for key in TARGET_FIELDS:
        value = declared.get(key, manifest["package"].get(key, DEFAULT_TARGET[key]))
        if isinstance(value, str):
            value = [value]
        if (not isinstance(value, list) or not value
                or any(not isinstance(item, str) or not item or item.strip() != item for item in value)
                or len(set(value)) != len(value)):
            raise Error(f"target.{key} must be a nonempty string or list of unique strings")
        result[key] = value
    return result


def source_path(value):
    if not isinstance(value, str) or not value or "\\" in value:
        raise Error("package.entry must be a relative source path")
    path = PurePosixPath(value)
    if (path.is_absolute() or ".." in path.parts or not path.parts
            or any(part.startswith(".") for part in path.parts)):
        raise Error("package.entry must stay inside the package source directories")
    return Path(path.as_posix())


def regular_file(path):
    if path.is_symlink() or not path.is_file():
        raise Error(f"distribution input must be a regular file: {path}")
    for parent in path.parents:
        if parent == Path("."):
            break
        if parent.is_symlink():
            raise Error(f"distribution input must not traverse a symbolic link: {path}")


def package_info(manifest):
    package = manifest.get("package")
    if not isinstance(package, dict):
        raise Error("asmr.toml requires a package table")
    name, version, kind = (package.get(field, "") for field in ("name", "version", "kind"))
    if not isinstance(name, str) or not NAME.fullmatch(name):
        raise Error("package.name must match [a-z][a-z0-9_-]{0,63}")
    if not isinstance(version, str) or not VERSION.fullmatch(version):
        raise Error("the registry requires a numeric package.version such as 0.1.0")
    if kind not in {"bin", "lib"}:
        raise Error('package.kind must be "bin" or "lib"')
    repo = repository(package.get("repository"))
    target = targets(manifest)
    release = manifest.get("release", {})
    if not isinstance(release, dict):
        raise Error("release must be a table")
    build_deps = manifest.get("dependencies", {})
    release_deps = release.get("dependencies", {})
    if not isinstance(build_deps, dict) or not isinstance(release_deps, dict):
        raise Error("dependency sections must be tables")
    if build_deps.keys() & release_deps.keys():
        raise Error("build and release dependencies must name distinct packages")
    deps = build_deps | release_deps
    if any(not NAME.fullmatch(key) or not isinstance(value, str) or not value
           for key, value in deps.items()):
        raise Error("published dependencies must use registry package names and version strings")
    wat = "wat" in target["assembler"]
    entry = package.get("entry", "")
    if wat:
        if any(key not in manifest.get("target", {}) and key not in package for key in TARGET_FIELDS):
            raise Error("WAT distributions require explicit arch, abi, os and assembler metadata")
        entry = source_path(entry)
        if entry.suffix != ".wat":
            raise Error("WAT distributions require an explicit package.entry ending in .wat")
        regular_file(entry)
        if "wasm32" not in target["arch"]:
            raise Error("WAT distributions must declare wasm32 in target.arch")
        if target["assembler"] == ["wat"] and (
                target["arch"] != ["wasm32"] or
                (target["os"], target["abi"]) not in [(["none"], ["none"]), (["wasi"], ["wasip1"]) ]):
            raise Error("WAT targets use wasm32 with os/abi none/none or wasi/wasip1")
    elif isinstance(entry, str) and entry.endswith(".wat"):
        raise Error("a .wat package.entry requires target.assembler = [\"wat\"]")
    return package, repo, target, deps, entry if wat else None


def selected_target(manifest, target, explicit, wat):
    build = manifest.get("build", {})
    if not isinstance(build, dict):
        raise Error("build must be a table")
    selected = explicit or os.environ.get("ASMR_TARGET") or build.get("target")
    if not selected:
        selected = ("wasm32-wasip1" if "wasi" in target["os"] or "wasip1" in target["abi"]
                    else "wasm32-unknown-unknown") if wat else "x86_64-linux"
    if not isinstance(selected, str) or selected not in WASM_TARGETS | NATIVE_TARGETS:
        raise Error("package --target requires a canonical ASMR target name")
    if wat != (selected in WASM_TARGETS):
        raise Error("the selected target does not match the distribution's source format")
    return selected


def collect_sources(manifest, wat_entry):
    files = {"asmr.toml": Path("asmr.toml")}
    for name in ("LICENSE", "LICENSE.md", "LICENSE.txt", "COPYING", "README", "README.md",
                 "README_zh.md", "asmr.lock", "asmr.reuse.lock", "asmr.reuse.trust.toml", "api.inc"):
        if Path(name).exists() or Path(name).is_symlink():
            regular_file(Path(name))
            files[name] = Path(name)
    directories = [Path("src"), Path("include")]
    hook = manifest.get("build", {}).get("script")
    if hook:
        hook_path = source_path(hook)
        regular_file(hook_path)
        directories.append(hook_path.parent)
    for directory in directories:
        if not directory.exists():
            continue
        if directory == Path("."):
            raise Error("build.script must live in a source subdirectory")
        if directory.is_symlink():
            raise Error(f"distribution source directory must not be a symbolic link: {directory}")
        for path in sorted(directory.rglob("*")):
            if any(part.startswith(".") or part == "__pycache__" for part in path.parts):
                continue
            if path.is_symlink():
                raise Error(f"distribution input must not be a symbolic link: {path}")
            if path.is_file() and path.suffix not in EXCLUDED_SUFFIXES:
                regular_file(path)
                files[path.as_posix()] = path
    if wat_entry:
        files[wat_entry.as_posix()] = wat_entry
    return files


def write_archive(destination, files):
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=destination.parent, prefix=".asmr-package-", delete=False) as temporary:
        temporary_path = Path(temporary.name)
        try:
            with gzip.GzipFile(fileobj=temporary, filename="", mode="wb", mtime=0) as compressed:
                with tarfile.open(fileobj=compressed, mode="w", format=tarfile.PAX_FORMAT) as archive:
                    for name, path in sorted(files.items()):
                        regular_file(path)
                        info = tarfile.TarInfo(name)
                        info.size = path.stat().st_size
                        info.mode = 0o755 if path.stat().st_mode & 0o111 else 0o644
                        with path.open("rb") as stream:
                            archive.addfile(info, stream)
            temporary.flush()
            os.replace(temporary_path, destination)
        finally:
            temporary_path.unlink(missing_ok=True)


def package(asmr, options):
    regular_file(Path("asmr.toml"))
    manifest_text = Path("asmr.toml").read_text(encoding="utf-8")
    if len(manifest_text.encode()) > 65536:
        raise Error("asmr.toml exceeds the registry's 64 KiB manifest limit")
    manifest = tomllib.loads(manifest_text)
    info, repo, target, deps, wat_entry = package_info(manifest)
    selected = selected_target(manifest, target, options.target, wat_entry is not None)
    files = collect_sources(manifest, wat_entry)
    build_command = [asmr, "build", "--target", selected]
    if options.release:
        build_command.append("--release")
    if options.no_check:
        build_command.append("--no-check")
    subprocess.run(build_command, check=True)
    if Path("asmr.toml").read_text(encoding="utf-8") != manifest_text:
        raise Error("the build changed asmr.toml; package the updated manifest in a new invocation")
    output_dir = Path("build") if selected == "x86_64-linux" else Path("build") / selected
    if wat_entry:
        artifact = output_dir / f"{info['name']}.wasm"
        regular_file(artifact)
        with artifact.open("rb") as stream:
            if stream.read(8) != b"\0asm\1\0\0\0":
                raise Error("WAT build did not produce a WebAssembly core module")
    elif info["kind"] == "bin":
        filename = info["name"] + (".exe" if selected.endswith("-windows") else "")
        artifact = output_dir / filename
        regular_file(artifact)
        files[filename] = artifact
    else:
        artifact = output_dir / f"lib{info['name']}.a"
        if artifact.exists():
            regular_file(artifact)
            with artifact.open("rb") as stream:
                if stream.read(8) != b"!<arch>\n" or artifact.stat().st_size <= 8:
                    raise Error("compiled libraries require a nonempty standalone static archive")
            files[f"lib/{artifact.name}"] = artifact
        elif any(path.parent == Path("src") and path.suffix == ".s" for path in files.values()):
            raise Error(f"compiled library is missing: {artifact}")
    archive = Path("dist") / f"{info['name']}-{info['version']}.tar.gz"
    write_archive(archive, files)
    with archive.open("rb") as stream:
        checksum = hashlib.file_digest(stream, "sha256").hexdigest()
    record = {"name": info["name"], "vers": info["version"], "kind": info["kind"], "repo": repo,
              "deps": deps, "target": target, "cksum": checksum,
              "dl": f"https://github.com/{repo}/releases/download/v{info['version']}/{archive.name}"}
    if isinstance(info.get("description"), str):
        record["description"] = info["description"]
    metadata = archive.with_suffix("").with_suffix(".json")
    metadata.write_text(json.dumps(record, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8")
    print(f"Packaged {archive}\nRegistry record {metadata}\nSHA-256 {checksum}")


def main():
    parser = argparse.ArgumentParser(prog="asmr package", description=__doc__)
    parser.add_argument("--target", help="canonical ASMR build target")
    parser.add_argument("--release", action="store_true", help="use the release build profile")
    parser.add_argument("--no-check", action="store_true", help="skip the native ASFF pre-build check")
    if len(sys.argv) < 3 or sys.argv[2] != "package":
        raise Error("expected asmr package [--target TARGET] [--release] [--no-check]")
    package(sys.argv[1], parser.parse_args(sys.argv[3:]))


if __name__ == "__main__":
    try:
        main()
    except (Error, OSError, UnicodeError, tomllib.TOMLDecodeError, subprocess.CalledProcessError) as exc:
        print(f"asmr package: {exc}", file=sys.stderr)
        sys.exit(1)
