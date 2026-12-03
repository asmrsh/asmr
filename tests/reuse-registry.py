#!/usr/bin/env python3
"""Link each exported function and parse each exported macro from a staged index."""
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

script = Path(__file__).resolve().parents[1] / "scripts/asmr-reuse"
loader = importlib.machinery.SourceFileLoader("reuse", str(script))
spec = importlib.util.spec_from_loader(loader.name, loader)
reuse = importlib.util.module_from_spec(spec)
loader.exec_module(reuse)

index = Path(sys.argv[1]).resolve()
count = 0
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    os.environ["ASMR_INDEX"] = index.as_uri()
    os.environ["XDG_CACHE_HOME"] = str(root / "cache")
    os.chdir(root)
    source = root / "test.s"
    obj = root / "test.o"
    output = root / "test"
    catalog = reuse.Index()
    for shard in sorted((index / reuse.SCHEMA / "symbols").glob("*/*.json")):
        name = shard.stem
        for package, versions in json.loads(shard.read_bytes()).items():
            for version in versions:
                entry = f"{package}::{name}@{version}"
                try:
                    lock = reuse.Resolver(catalog, {}).plan([entry])
                    reuse.install(lock)
                    if any(f["kind"] == "inc" for f in lock["files"]):
                        source.write_text(f'.include "asmr-reuse/{package}/{name}.inc"\n')
                        subprocess.run(["as", "-I", ".asmr/include", "-o", obj, source], check=True)
                    else:
                        subprocess.run(["ld", "--fatal-warnings", "-e", name, "-u", name,
                                        "-o", output, reuse.LIB], check=True)
                        syms = subprocess.check_output(["nm", "-P", output], text=True)
                        assert any(row.startswith(name + " ") and row.split()[1] != "U"
                                   for row in syms.splitlines())
                except Exception as exc:
                    raise RuntimeError(entry) from exc
                count += 1
print(f"verified {count} published export/version pairs")
