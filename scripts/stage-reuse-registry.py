#!/usr/bin/env python3
"""Build function-level artifacts for each ASMR library version in a local registry."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

from importlib.util import module_from_spec, spec_from_file_location

spec = spec_from_file_location("publisher", Path(__file__).with_name("publish-reuse.py"))
publisher = module_from_spec(spec)
spec.loader.exec_module(publisher)

def packages(index):
    entries = {}
    for path in sorted(index.glob("*/*/*")):
        if not path.is_file() or any(part.startswith(".") for part in path.relative_to(index).parts):
            continue
        try:
            records = [json.loads(line) for line in path.read_text().splitlines() if line.strip()]
        except (UnicodeError, ValueError):
            continue
        for row in records:
            if row.get("kind") == "lib" and not row.get("yanked"):
                entries.setdefault(row["name"], []).append(row["vers"])
    return entries

def git(repo, *args):
    return subprocess.check_output(["git", "-C", repo, *args])

def stage(repo, version, dest):
    tag = f"v{version}"
    paths = git(repo, "ls-tree", "-rz", "--name-only", tag, "--",
                "asmr.toml", "asmr.lock", "asmr.reuse.lock", "asmr.reuse.trust.toml",
                "api.inc", "include", "src").decode().split("\0")
    dest.mkdir(parents=True)
    for name in filter(None, paths):
        path = dest / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(git(repo, "show", f"{tag}:{name}"))
    return publisher.Package(dest)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("workspace", type=Path)
    parser.add_argument("registry", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--asmr", default="asmr", help="ASMR client for restoring per-export dependencies")
    parser.add_argument("--local", action="store_true", help="write file URLs for testing")
    args = parser.parse_args()
    out = args.out.resolve()
    versions = packages(args.registry.resolve())
    url = (out / "assets").as_uri() + "/{package}/{version}/{asset}" if args.local else (
        "https://github.com/asmrsh/{package}/releases/download/v{version}/{asset}"
    )
    with tempfile.TemporaryDirectory() as temporary:
        roots = {}
        for name, choices in versions.items():
            for v in choices:
                pkg = stage(args.workspace.resolve() / name, v, Path(temporary) / name / v)
                absent = pkg.deps.keys() - versions.keys()
                if absent:
                    print(f"{name}@{v}: no slices (unavailable historical dependencies: {', '.join(sorted(absent))})")
                    continue
                roots[name, v] = pkg
        versions = {name: [v for v in choices if (name, v) in roots]
                    for name, choices in versions.items()}
        for pkg in roots.values():
            locked = publisher.reuse.read_toml(pkg.root / "asmr.lock").get("pkg", {})
            sparse = (pkg.root / "asmr.reuse.lock").is_file()
            inc = pkg.root / ".asmr/include"
            inc.mkdir(parents=True)
            for name, choices in versions.items():
                if name == pkg.name or (sparse and name not in locked):
                    continue
                pinned = locked.get(name, {}).get("version")
                available = [v for v in choices if publisher.reuse.allows(v, pkg.rule(name))]
                if not available:
                    continue
                provider = roots[name, pinned if pinned in available else max(available, key=publisher.reuse.version)]
                path = provider.root / "include" / name
                if path.exists():
                    (inc / name).symlink_to(path, target_is_directory=True)
                for plain in (provider.root / "include").glob("*.inc"):
                    (inc / plain.name).symlink_to(plain)
            if sparse:
                subprocess.run([args.asmr, "reuse", "sync"], cwd=pkg.root, check=True)
            pkg.build()
        latest = {name: roots[name, max(choices, key=publisher.reuse.version)]
                  for name, choices in versions.items()}
        for (name, _), pkg in roots.items():
            publisher.emit(out, list((latest | {name: pkg}).values()), url, only=name)

if __name__ == "__main__":
    main()
