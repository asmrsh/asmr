#!/usr/bin/env python3
"""Publish a library built from locked per-export dependencies."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

asmr = Path(sys.argv[1]).resolve()
publisher = Path(__file__).resolve().parents[1] / "scripts/publish-reuse.py"

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    registry = root / "registry"
    env = os.environ | {"ASMR_INDEX": (registry / "index").as_uri(),
                        "XDG_CACHE_HOME": str(root / "cache")}

    def package(name, kind, code, header=""):
        project = root / name
        (project / "src").mkdir(parents=True)
        (project / "asmr.toml").write_text(
            f'[package]\nname="{name}"\nversion="1.0.0"\nkind="{kind}"\n'
        )
        (project / "src/main.s").write_text(code)
        if header:
            folder = project / "include" / name
            folder.mkdir(parents=True)
            (folder / "api.inc").write_text(header)
        return project

    def run(project, *args):
        return subprocess.check_output([asmr, *args], cwd=project, env=env, text=True, timeout=20)

    def publish(project, out=registry, check=True):
        return subprocess.run([sys.executable, publisher, "--out", out, project], env=env, text=True,
                              capture_output=True, check=check, timeout=20)

    provider = package("provider", "lib", """
.globl provider_value
provider_value:
    movl $40, %eax
    ret
""", """
.macro provider_add
    addl $2, %eax
.endm
""")
    publish(provider)
    middle = package("middle", "lib", """
.globl middle_value
middle_value:
    jmp provider_value
""", """
.include "asmr-reuse/provider/provider_add.inc"
.macro middle_add
    provider_add
.endm
""")
    run(middle, "reuse", "add", "provider::provider_value", "provider::provider_add")
    publish(middle)

    consumer = package("consumer", "bin", """
.include "asmr-reuse/middle/middle_add.inc"
.globl _start
_start:
    call middle_value
    middle_add
    xorl %edi, %edi
    cmpl $42, %eax
    setne %dil
    movl $60, %eax
    syscall
""")
    for symbol, provider_symbol in (("middle_value", "provider_value"), ("middle_add", "provider_add")):
        meta = json.loads(run(consumer, "reuse", "api", f"middle::{symbol}"))
        assert meta["requires"] == [[f"provider::{provider_symbol}", "=1.0.0"]], meta
    run(consumer, "reuse", "add", "middle::middle_value", "middle::middle_add")
    lock = json.loads((consumer / "asmr.reuse.lock").read_text())
    assert {f["name"] for f in lock["files"]} == {
        "middle::middle_value", "middle/middle_add", "provider::provider_value", "provider/provider_add",
    }
    run(consumer, "build", "--no-check")
    subprocess.run([consumer / "build/consumer"], check=True, timeout=3)

    approval = middle / "asmr.reuse.trust.toml"
    approval.write_text(f'registry = "{env["ASMR_INDEX"]}"\n[exports]\n')
    unapproved = publish(middle, root / "unapproved", check=False)
    assert unapproved.returncode and "sparse metadata is not approved" in unapproved.stderr
    approval.unlink()

    # Publishing uses verified build inputs instead of inferring ownership from a forged include.
    header = middle / ".asmr/include/asmr-reuse/provider/provider_add.inc"
    original = header.read_bytes()
    header.write_text(".error \"bad source\"\n")
    rejected = publish(middle, root / "rejected", check=False)
    assert rejected.returncode and "does not match asmr.reuse.lock" in rejected.stderr, rejected.stderr
    assert not (root / "rejected").exists()
    header.write_bytes(original)
    middle_lock = json.loads((middle / "asmr.reuse.lock").read_text())
    obj = next(f for f in middle_lock["files"] if f["kind"] == "o")
    archive = middle / ".asmr/lib/libasmr-reuse.a"
    subprocess.run(["ar", "d", archive, f"{obj['sha256']}.o"], check=True)
    missing_object = publish(middle, root / "missing", check=False)
    assert missing_object.returncode and "does not match asmr.reuse.lock" in missing_object.stderr

print("Sparse publication preserved pinned function and macro dependencies.")
