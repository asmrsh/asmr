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


def probes(catalog, lock, entry):
    pending = [entry]
    visited = set()
    headers = set()
    symbols = set()
    while pending:
        entry = pending.pop()
        if entry in visited:
            continue
        visited.add(entry)
        package, name = entry.split("::")
        version = lock["versions"][package]
        record = catalog.object(package, version, lock["records"][entry])
        files = record["files"]
        if not files:
            pending.extend(target for target, _ in record["requires"])
            continue
        headers.update(f["name"] for f in files if f["kind"] == "inc")
        if any(f["kind"] == "o" for f in files):
            symbols.add(name)
    if not headers and not symbols:
        raise ValueError("export resolved without a header or object")
    return sorted(headers), sorted(symbols)


index = Path(sys.argv[1]).resolve()
shards = sorted((index / reuse.SCHEMA / "symbols").glob("*/*.json"))
if not shards:
    raise SystemExit(f"no sparse symbol shards in {index}")
count = 0
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root / "asmr.toml").write_text('[package]\nname="registry-check"\nversion="0.0.0"\n')
    os.environ["ASMR_INDEX"] = index.as_uri()
    os.environ["XDG_CACHE_HOME"] = str(root / "cache")
    os.chdir(root)
    source = root / "test.s"
    obj = root / "test.o"
    output = root / "test"
    catalog = reuse.Index()
    for shard in shards:
        name = shard.stem
        for package, versions in json.loads(shard.read_bytes()).items():
            for version in versions:
                entry = f"{package}::{name}"
                exact = f"{entry}@={version}"
                try:
                    lock = reuse.Resolver(catalog, {}).plan([exact])
                    reuse.install(lock, {})
                    headers, symbols = probes(catalog, lock, entry)
                    if headers:
                        source.write_text("".join(f'.include "asmr-reuse/{header}.inc"\n' for header in headers))
                        subprocess.run(["as", "--fatal-warnings", "-I", ".asmr/include", "-o", obj, source], check=True)
                    for symbol in symbols:
                        subprocess.run(["ld", "--fatal-warnings", "-e", symbol, "-u", symbol,
                                        "-o", output, reuse.LIB], check=True)
                        syms = subprocess.check_output(["nm", "-P", output], text=True)
                        if not any(row.startswith(symbol + " ") and row.split()[1] != "U" for row in syms.splitlines()):
                            raise ValueError(f"link output does not define {symbol}")
                except Exception as exc:
                    raise RuntimeError(exact) from exc
                count += 1
if not count:
    raise SystemExit(f"no sparse export versions in {index}")
print(f"verified {count} published export/version pairs")
