#!/usr/bin/env python3
"""Check that bootstrap refuses a mismatched seed before touching the build."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

bootstrap = Path(__file__).resolve().parents[1] / "scripts/bootstrap.sh"

with tempfile.TemporaryDirectory() as directory:
    repo = Path(directory)
    for subdir in ("src", "include", "scripts", "build"):
        (repo / subdir).mkdir()
    shutil.copyfile(bootstrap, repo / "scripts/bootstrap.sh")
    (repo / "asmr.toml").write_text('[package]\nname="bootstrap-test"\n')
    curl = repo / "scripts/curl"
    curl.write_text("#!/bin/sh\nprintf 'not the locked archive'\n")
    curl.chmod(0o755)
    env = os.environ | {"PATH": str(curl.parent) + os.pathsep + os.environ["PATH"]}
    lock = repo / "asmr.lock"
    def seed(url):
        lock.write_text(
            f'[pkg.seed]\nversion="0.1.0"\ndl="{url}"\ncksum="{"0" * 64}"\n'
        )

    seed("https://github.com/asmrsh/other/releases/download/v0.1.0/seed-0.1.0.tar.gz")
    result = subprocess.run(["bash", repo / "scripts/bootstrap.sh"], cwd=repo,
                            capture_output=True, env=env, text=True)
    assert result.returncode and "Bootstrap source does not match seed@0.1.0" in result.stderr, result
    seed("https://github.com/asmrsh/seed/releases/download/v0.1.0/seed-0.1.0.tar.gz")
    sentinel = repo / "build/keep"
    sentinel.write_text("existing build state")
    result = subprocess.run(
        ["bash", repo / "scripts/bootstrap.sh"], cwd=repo, capture_output=True, env=env, text=True
    )
    assert result.returncode != 0, result.stdout
    assert "Bootstrap SHA-256 mismatch for seed" in result.stderr, result.stderr
    assert sentinel.read_text() == "existing build state"

print("Unverified bootstrap seed rejected; existing build state preserved.")
