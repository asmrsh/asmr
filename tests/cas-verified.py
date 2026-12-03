#!/usr/bin/env python3
"""Check full-file verification, failed extraction recovery, and concurrent sync."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import hashlib
import io
import json
import os
import subprocess
import sys
import tarfile
import tempfile

asmr = Path(sys.argv[1]).resolve()

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    home = root / "home"
    index = root / "index"
    (index / "de/mo").mkdir(parents=True)
    archive = root / "demo.tar.gz"
    valid = b".equ DEMO_TEST, 1\n"

    def add_file(tar, name, data):
        info = tarfile.TarInfo(name)
        info.size = len(data)
        tar.addfile(info, io.BytesIO(data))

    with tarfile.open(archive, "w:gz", compresslevel=0) as tar:
        add_file(tar, "include/demo/demo.inc", valid)
        add_file(tar, "padding", b"\0" * (5 << 20))
    raw = archive.read_bytes()
    assert len(raw) > 4 << 20
    checksum = hashlib.sha256(raw).hexdigest()

    def install_record(digest):
        row = {"name": "demo", "vers": "1.0.0", "kind": "lib", "deps": {},
               "dl": archive.as_uri(), "cksum": digest}
        (index / "de/mo/demo").write_text(json.dumps(row) + "\n")

    env = os.environ | {"HOME": str(home), "ASMR_INDEX": index.as_uri()}
    first = root / "first"
    second = root / "second"
    manifest = '[package]\nname="app"\nversion="0.0.1"\n[dependencies]\ndemo="^1"\n'
    for project in (first, second):
        project.mkdir()
        (project / "asmr.toml").write_text(manifest)

    def sync(project):
        return subprocess.run([asmr, "sync"], cwd=project, env=env, capture_output=True, text=True)

    install_record(checksum)
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(sync, (first, second)))
    for result, project in zip(results, (first, second)):
        assert result.returncode == 0, result
        assert (project / ".asmr/include/demo/demo.inc").read_bytes() == valid

    # A digest of exactly the old read limit must never authorize a longer file.
    (second / "asmr.lock").unlink()
    prefix_digest = hashlib.sha256(raw[:4 << 20]).hexdigest()
    install_record(prefix_digest)
    denied = sync(second)
    assert denied.returncode and "SHA-256 mismatch" in denied.stdout + denied.stderr, denied
    assert not (home / ".cache/asmr/cas" / prefix_digest / "verified-v2").exists()

    # A byte-valid download whose extraction fails must be rejected on every retry.
    archive.write_bytes(b"inert test fixture with no tar structure")
    invalid = hashlib.sha256(archive.read_bytes()).hexdigest()
    install_record(invalid)
    for attempt in range(2):
        denied = sync(second)
        assert denied.returncode and "failed to extract package tarball" in denied.stdout + denied.stderr, denied
    cache = home / ".cache/asmr/cas" / invalid
    assert not (cache / "verified-v2").exists()
    assert not list(cache.glob("staging.*"))

print("verified full 5 MiB digest, concurrent restore, and failed-extraction retries")
