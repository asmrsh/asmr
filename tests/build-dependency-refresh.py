#!/usr/bin/env python3
"""Exercise incremental builds with reproducible dependency archives."""
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile


asmr = Path(sys.argv[1]).resolve()


def export(index, name, version, files):
    archive = index / f"{name}-{version}.tar.gz"
    with tarfile.open(archive, "w:gz") as output:
        for path, data in files.items():
            member = tarfile.TarInfo(path)
            member.size = len(data)
            output.addfile(member, io.BytesIO(data))
    shard = index / name[:2] / name[2:4] / name
    shard.parent.mkdir(parents=True, exist_ok=True)
    with shard.open("a") as dest:
        dest.write(json.dumps({"name": name, "vers": version, "kind": "lib", "deps": {},
                               "dl": archive.as_uri(),
                               "cksum": hashlib.sha256(archive.read_bytes()).hexdigest()}) + "\n")


with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    index = root / "index"
    index.mkdir()
    env = os.environ | {"ASMR_INDEX": index.as_uri(), "HOME": str(root / "cache-user")}

    def verify(name, main, export_version, output_codes):
        project = root / name
        src = project / "src"
        src.mkdir(parents=True)
        (project / "asmr.toml").write_text(
            f'[package]\nname="app"\nversion="1.0.0"\n[dependencies]\n{name}="^1"\n')
        (src / "main.s").write_text(main)

        def run(*args):
            return subprocess.check_output([asmr, *args], cwd=project, env=env, text=True)

        def result():
            return subprocess.run([project / "build/app"], check=False).returncode

        binary = project / "build/app"
        obj = project / "build/obj/main.s.o"
        export_version("1.0.0", output_codes[0])
        run("sync")
        run("build", "--no-check")
        assert result() == output_codes[0]
        before = binary.stat().st_mtime_ns
        export_version("1.0.1", output_codes[1])
        run("upgrade", name)
        run("build", "--no-check")
        assert result() == output_codes[1], f"{name} remained stale after a dependency upgrade"
        assert binary.stat().st_mtime_ns > before
        stable = tuple(path.stat().st_mtime_ns for path in (binary, obj))
        run("sync")
        assert "Up to date" in run("build", "--no-check")
        assert tuple(path.stat().st_mtime_ns for path in (binary, obj)) == stable

    def header(version, value):
        export(index, "headers", version, {"include/headers/value.inc": f".equ STATUS, {value}\n".encode()})

    def static(version, value):
        obj = root / "value.o"
        archive = root / "libstatic.a"
        subprocess.run(["as", "-o", obj, "-"], input=f".globl value\nvalue:\nmovl ${value}, %eax\nret\n",
                       text=True, check=True)
        subprocess.run(["ar", "rcsD", archive, obj], check=True)
        export(index, "static", version, {"lib/libstatic.a": archive.read_bytes()})

    verify("headers", '.include "headers/value.inc"\n.globl _start\n_start:\n'
           'movl $STATUS, %edi\nmovl $60, %eax\nsyscall\n', header, (11, 12))
    verify("static", '.globl _start\n_start:\ncall value\nmovl %eax, %edi\nmovl $60, %eax\nsyscall\n',
           static, (21, 22))

print("Header-only and archive-only upgrades rebuilt and linked the new dependency. No-op sync reused the build.")

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    for kind, order in (("bin", ("z", "m", "a")), ("lib", ("m", "z", "a"))):
        project = root / kind
        source = project / "src"
        source.mkdir(parents=True)
        (project / "asmr.toml").write_text(f'[package]\nname="ordered"\nversion="1.0.0"\nkind="{kind}"\n')
        for name in order:
            start = ".globl _start\n_start:\n" if name == "a" and kind == "bin" else ""
            (source / f"{name}.s").write_text(f".text\n{start}.globl entry_{name}\nentry_{name}:\nret\n")
        subprocess.run([asmr, "build", "--no-check"], cwd=project, check=True, capture_output=True)
        if kind == "bin":
            symbols = subprocess.check_output(["nm", "-n", project / "build/ordered"], text=True)
            assert [line.split()[-1] for line in symbols.splitlines() if " entry_" in line] == [
                "entry_a", "entry_m", "entry_z",
            ], symbols
        else:
            members = subprocess.check_output(["ar", "t", project / "build/libordered.a"], text=True)
            assert members.splitlines() == ["a.s.o", "m.s.o", "z.s.o"], members

print("Native executables and static archives consume local objects in filename order.")
