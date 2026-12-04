#!/usr/bin/env python3
"""Check that bootstrap rejects an untrusted or corrupted export."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

source = Path(__file__).resolve().parents[1]
registry = "https://asmrsh.github.io/asmr-index"
digest = "0" * 64
name = f"reuse-{digest}.inc"
payload = b"corrupted export"

with tempfile.TemporaryDirectory() as directory:
    repo = Path(directory)
    for subdir in ("src", "include", "scripts", "build"):
        (repo / subdir).mkdir()
    shutil.copyfile(source / "scripts/bootstrap.sh", repo / "scripts/bootstrap.sh")
    (repo / "asmr.toml").write_text('[package]\nname="bootstrap-test"\n')
    (repo / "asmr.lock").write_text("asmr_lock_version = 2\n")
    helper = Path("include/asmr-reuse.py.inc")
    code = (source / helper).read_text()
    entry = 'if __name__ == "__main__":'
    assert code.count(entry) == 1
    (repo / helper).write_text(code.replace(entry, f"def get(url, limit):\n    return {payload!r}\n\n{entry}"))
    sentinel = repo / "build/asmr"
    sentinel.write_text("existing build state")
    env = os.environ | {"ASMR_INDEX": "https://invalid.example"}

    for package, expected in (
        ("other", "artifact source does not match seed@0.1.0"),
        ("seed", "transfer size or SHA-256 mismatch for seed/entry"),
    ):
        (repo / "asmr.reuse.lock").write_text(json.dumps({
            "schema": 1,
            "registry": registry,
            "roots": ["seed::entry"],
            "versions": {"seed": "0.1.0"},
            "files": [{
                "kind": "inc",
                "name": "seed/entry",
                "size": len(payload),
                "sha256": digest,
                "url": f"https://github.com/asmrsh/{package}/releases/download/v0.1.0/{name}",
            }],
        }))
        result = subprocess.run(
            ["bash", repo / "scripts/bootstrap.sh"], cwd=repo, capture_output=True, env=env, text=True
        )
        assert result.returncode and expected in result.stderr, result
        assert sentinel.read_text() == "existing build state"

print("Unverified bootstrap exports rejected; existing build preserved.")
