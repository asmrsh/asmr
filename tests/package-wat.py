#!/usr/bin/env python3
"""Verify WAT source distributions with an actual ASMR executable and WABT."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile


asmr = Path(sys.argv[1]).resolve()
helper = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else None
source = '(module (func (export "answer") (result i32) i32.const 42))\n'
manifest = '''[package]
name = "wat-math"
version = "0.1.0"
kind = "lib"
entry = "include/wat-math/module.wat"
arch = ["wasm32"]
os = ["none"]
abi = "none"
assembler = "wat"
repository = "https://github.com/asmrsh/wat-math"
description = "A standalone WebAssembly text module"

[dependencies]
'''


with tempfile.TemporaryDirectory(prefix="asmr-package-wat-") as directory:
    root = Path(directory)
    env = os.environ | {"HOME": str(root / "home"), "XDG_CACHE_HOME": str(root / "cache")}
    env.pop("ASMR_TARGET", None)
    project = root / "project"
    project.mkdir()
    include = project / "include/wat-math"
    include.mkdir(parents=True)
    (include / "module.wat").write_text(source)
    (include / "generated.wasm").write_bytes(b"not source")
    (project / "asmr.toml").write_text(manifest)
    (project / "README.md").write_text("# WAT math\n")
    for name in (".git", ".asmr", "build", "dist"):
        (project / name).mkdir()
        (project / name / "should-not-ship").write_text(name)

    def package(*args, expect=0):
        command = ([sys.executable, str(helper), str(asmr), "package"] if helper
                   else [str(asmr), "package"])
        result = subprocess.run(command + list(args), cwd=project, env=env, text=True, capture_output=True)
        assert (result.returncode == 0) == (expect == 0), result.stdout + result.stderr
        return result

    package()
    archive = project / "dist/wat-math-0.1.0.tar.gz"
    metadata = project / "dist/wat-math-0.1.0.json"
    before = archive.read_bytes()
    record = json.loads(metadata.read_text())
    assert record["cksum"] == hashlib.sha256(before).hexdigest()
    assert record["target"] == {"arch": ["wasm32"], "abi": ["none"], "os": ["none"], "assembler": ["wat"]}
    assert record["dl"] == "https://github.com/asmrsh/wat-math/releases/download/v0.1.0/wat-math-0.1.0.tar.gz"
    with tarfile.open(archive) as source_archive:
        names = source_archive.getnames()
        assert names == ["README.md", "asmr.toml", "include/wat-math/module.wat"], names
        assert all(member.uid == member.gid == member.mtime == 0 for member in source_archive)
        assert source_archive.extractfile("include/wat-math/module.wat").read().decode() == source
        consumer = root / "consumer"
        consumer.mkdir()
        for member in source_archive.getmembers():
            destination = consumer / member.name
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(source_archive.extractfile(member).read())
    os.utime(include / "module.wat", (1234567890, 1234567890))
    package()
    assert archive.read_bytes() == before, "source mtimes changed the distribution bytes"
    rebuilt = subprocess.run([asmr, "build"], cwd=consumer, env=env, text=True, capture_output=True)
    assert rebuilt.returncode == 0, rebuilt.stdout + rebuilt.stderr
    module = consumer / "build/wasm32-unknown-unknown/wat-math.wasm"
    assert module.read_bytes() == (project / "build/wasm32-unknown-unknown/wat-math.wasm").read_bytes()

    index = root / "index"
    shard = index / "wa/t-/wat-math"
    shard.parent.mkdir(parents=True)
    shard.write_text(json.dumps(record | {"dl": archive.as_uri()}) + "\n")
    registry_consumer = root / "registry-consumer"
    registry_consumer.mkdir()
    (registry_consumer / "asmr.toml").write_text(
        manifest.replace('name = "wat-math"', 'name = "registry-consumer"')
        .replace('entry = "include/wat-math/module.wat"',
                 'entry = ".asmr/include/wat-math/module.wat"'))
    registry_env = env | {"ASMR_INDEX": index.as_uri()}

    def registry_command(*args):
        result = subprocess.run([asmr, *args], cwd=registry_consumer, env=registry_env,
                                text=True, capture_output=True)
        assert result.returncode == 0, result.stdout + result.stderr
        return result

    registry_command("add", "wat-math")
    registry_command("sync")
    installed = registry_consumer / ".asmr/include/wat-math/module.wat"
    assert installed.read_text() == source
    lock = registry_consumer / "asmr.lock"
    locked = lock.read_bytes()
    assert b'wat-math' in locked and record["cksum"].encode() in locked
    shutil.rmtree(registry_consumer / ".asmr")
    registry_command("sync")
    assert lock.read_bytes() == locked, "restoring the source projection changed the lock"
    assert installed.read_text() == source
    registry_command("build")
    distributed_module = registry_consumer / "build/wasm32-unknown-unknown/registry-consumer.wasm"
    runtime = os.environ.get("ASMR_WASMTIME", "wasmtime")
    invoked = subprocess.run([runtime, "run", "--invoke", "answer", distributed_module],
                             env=registry_env, text=True, capture_output=True)
    assert invoked.returncode == 0 and invoked.stdout.strip() == "42", invoked.stdout + invoked.stderr

    for entry in ("../outside.wat", "/tmp/outside.wat", ".asmr/module.wat", "missing.wat"):
        (project / "asmr.toml").write_text(manifest.replace("include/wat-math/module.wat", entry))
        package(expect=1)
        assert archive.read_bytes() == before
    (project / "asmr.toml").write_text(manifest)
    (include / "module.wat").unlink()
    (root / "outside.wat").write_text(source)
    (include / "module.wat").symlink_to(root / "outside.wat")
    package(expect=1)
    (include / "module.wat").unlink()
    (include / "module.wat").write_text("(module (func (result i32)))\n")
    package(expect=1)
    assert archive.read_bytes() == before

    (include / "module.wat").write_text(source)
    (project / "asmr.toml").write_text(manifest.replace('assembler = "wat"', 'assembler = "gas"'))
    package(expect=1)
    (project / "asmr.toml").write_text(manifest.replace('version = "0.1.0"', 'version = "0.1.0-beta"'))
    package(expect=1)

print("WAT package is deterministic, rebuilds after extraction, restores through the registry and lock, "
      "exports answer() = 42, and rejects invalid inputs.")
