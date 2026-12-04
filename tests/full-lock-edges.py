#!/usr/bin/env python3
"""Exercise native package locks, offline restore, and dependency removal."""
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import tomllib

asmr = Path(sys.argv[1]).resolve()
packages = {"parent": {"child": "^1", "leaf": "^1"}, "child": {"leaf": "^1"}, "leaf": {"child": "^1"}}

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    index = root / "registry"
    for name, deps in packages.items():
        archive = root / f"{name}.tar.gz"
        manifest = f'[package]\nname = "{name}"\nversion = "1.0.0"\n[dependencies]\n'
        manifest += "".join(f'{dep} = "{value}"\n' for dep, value in deps.items()
                            if (name, dep) != ("parent", "leaf"))
        if name == "parent":
            manifest += '[release.dependencies]\nleaf = "^1"\n'
        with tarfile.open(archive, "w:gz") as dst:
            for path, contents in (
                ("asmr.toml", manifest),
                (f"include/{name}/{name}.inc", f".equ {name.upper()}_TEST, 1\n"),
                (f"lib/{name}.a", "!<arch>\n"),
                ("lib/shared.a", f"fixture from {name}\n"),
            ):
                data = contents.encode()
                info = tarfile.TarInfo(path)
                info.size = len(data)
                dst.addfile(info, io.BytesIO(data))
        shard = index / name[:2] / name[2:4] / name
        shard.parent.mkdir(parents=True)
        sha = hashlib.sha256(archive.read_bytes()).hexdigest()
        shard.write_text(json.dumps({"name": name, "vers": "1.0.0", "kind": "lib",
                                    "deps": deps, "dl": archive.as_uri(), "cksum": sha}) + "\n")

    def checkout(name):
        project = root / name
        project.mkdir()
        (project / "asmr.toml").write_text(
            '[package]\nname = "app"\nversion = "0.1.0"\n[dependencies]\nparent = "^1"\n'
        )
        return project

    def restore(project, source):
        env = os.environ | {"HOME": str(project / "home"), "ASMR_INDEX": source.as_uri()}
        subprocess.run([asmr, "sync"], cwd=project, env=env, check=True, timeout=15)
        assert {p.name for p in (project / ".asmr/include").iterdir()} == set(packages)
        lock = tomllib.loads((project / "asmr.lock").read_text())
        assert lock["asmr_lock_version"] == 2
        assert {name: entry["deps"] for name, entry in lock["pkg"].items()} == packages
        return lock

    first = checkout("first")
    locked = restore(first, index)
    offline = checkout("offline")
    shutil.copyfile(first / "asmr.lock", offline / "asmr.lock")
    restore(offline, root / "unavailable")

    legacy = checkout("legacy")
    old = []
    for name, entry in locked["pkg"].items():
        old += [f"[pkg.{name}]", *(f'{key} = "{entry[key]}"' for key in ("version", "dl", "cksum"))]
    (legacy / "asmr.lock").write_text("\n".join(old) + "\n")
    restore(legacy, root / "unavailable")

    env = os.environ | {"HOME": str(first / "home"), "ASMR_INDEX": (root / "unavailable").as_uri()}
    manifest = first / "asmr.toml"
    lockfile = first / "asmr.lock"
    lib = first / ".asmr/lib"
    include = first / ".asmr/include"
    parent_header = include / "parent/parent.inc"
    manual = lib / "manual.a"
    manual.write_text("local file\n")
    sparse = lib / "libasmr-reuse.a"
    sparse.write_text("sparse projection\n")

    def sync():
        subprocess.run([asmr, "sync"], cwd=first, env=env, check=True, timeout=15)
        return tomllib.loads(lockfile.read_text()).get("pkg", {})

    manifest.write_text(manifest.read_text().replace('parent = "^1"', 'leaf = "^1"'))
    assert set(sync()) == {"child", "leaf"}
    assert not parent_header.exists()
    assert not (lib / "parent.a").exists()
    assert (lib / "shared.a").read_text() == "fixture from child\n"

    leaf_header = include / "leaf/leaf.inc"
    leaf_header.unlink()
    leaf_header.write_text("local replacement\n")
    manifest.write_text(manifest.read_text().replace('leaf = "^1"', ""))
    assert sync() == {}
    assert leaf_header.read_text() == "local replacement\n"
    assert not (include / "child/child.inc").exists()
    assert {p.name for p in lib.iterdir()} == {manual.name, sparse.name}
    lock_mtime = lockfile.stat().st_mtime_ns
    assert sync() == {}
    assert lockfile.stat().st_mtime_ns == lock_mtime

print("Native locks restored offline, migrated legacy edges, and pruned removed packages.")
