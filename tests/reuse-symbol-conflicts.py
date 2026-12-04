#!/usr/bin/env python3
"""Reject conflicting definitions without replacing a working sparse archive."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


asmr = Path(sys.argv[1]).resolve()
publisher = Path(__file__).resolve().parents[1] / "scripts" / "publish-reuse.py"

with tempfile.TemporaryDirectory(prefix="asmr-sparse-symbols-") as directory:
    root = Path(directory)
    registry = root / "registry"
    project = root / "consumer"
    project.mkdir()
    manifest = '[package]\nname="{name}"\nversion="1.0.0"\nkind="lib"\n'
    (project / "asmr.toml").write_text(manifest.format(name="consumer"))
    env = os.environ | {"ASMR_INDEX": (registry / "index").as_uri(),
                        "XDG_CACHE_HOME": str(root / "cache")}

    for name, value in (("first", 1), ("second", 2)):
        package = root / name
        (package / "src").mkdir(parents=True)
        (package / "asmr.toml").write_text(manifest.format(name=name))
        (package / "src/main.s").write_text(f""".text
.globl {name}_value, {name}_alias, shared_helper
{name}_value:
{name}_alias:
    movq ${value}, %rax
    ret
shared_helper:
    ret
""")
        subprocess.run([sys.executable, "-B", publisher, "--out", registry, package], check=True)

    def run(*args):
        return subprocess.run([asmr, *args], cwd=project, env=env, capture_output=True, text=True)

    added = run("reuse", "add", "first::first_value", "first::first_alias")
    assert added.returncode == 0, added.stderr
    lock = project / "asmr.reuse.lock"
    archive = project / ".asmr/lib/libasmr-reuse.a"
    marker = project / ".asmr/reuse-installed.json"
    assert len(json.loads(lock.read_bytes())["files"]) == 1
    snapshot = [path.read_bytes() for path in (lock, archive, marker)]

    failed = run("reuse", "add", "second::second_value")
    assert failed.returncode != 0 and "conflicting sparse symbol shared_helper" in failed.stderr, failed
    assert "first::" in failed.stderr and "second::" in failed.stderr, failed.stderr
    assert [path.read_bytes() for path in (lock, archive, marker)] == snapshot

    # A prior client's cache marker is upgraded only after checking the archive.
    marker.write_text(marker.read_text().split(" ", 1)[1])
    synced = run("sync")
    assert synced.returncode == 0, synced.stderr
    assert [path.read_bytes() for path in (lock, archive, marker)] == snapshot

print("Sparse archive conflicts and rollback verified.")
