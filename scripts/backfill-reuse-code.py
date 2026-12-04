#!/usr/bin/env python3
"""Generate code search records for immutable sparse releases."""

import argparse
import importlib.machinery
import importlib.util
from pathlib import Path


loader = importlib.machinery.SourceFileLoader("reuse", str(Path(__file__).with_name("asmr-reuse")))
spec = importlib.util.spec_from_loader(loader.name, loader)
reuse = importlib.util.module_from_spec(spec)
loader.exec_module(reuse)


def backfill(index, root, request):
    entry, rule = reuse.parse_spec(request)
    package, symbol = entry.split("::")
    if reuse.exact_release(rule) is None:
        raise reuse.Error(f"{request}: supply an exact release")
    choice = next(index.candidates(package, symbol, rule, None), None)
    if choice is None:
        raise reuse.Error(f"no published export for {request}")
    selected, pointer = choice
    record = index.object(package, selected, pointer)
    files = record["files"]
    if (record.get("kind") != "function" or len(files) != 1 or files[0]["kind"] != "o"
            or files[0]["name"] != entry or files[0]["size"] > reuse.CODE_OBJECT_LIMIT):
        raise reuse.Error(f"{request}: expected one independently published function object")
    reuse.validate_sources({"registry": reuse.registry(), "versions": {package: selected}, "files": files})
    with reuse.fetch(files[0]).open("rb") as source:
        data = source.read(reuse.CODE_OBJECT_LIMIT + 1)
    if len(data) != files[0]["size"] or reuse.digest(data) != files[0]["sha256"]:
        raise reuse.Error(f"{request}: artifact changed while reading from cache")
    code = reuse.export_code_fingerprint(data, record["requires"], symbol=symbol)
    if code is None:
        raise reuse.Error(f"{request}: unsupported standalone function fingerprint")
    if "code_sha256" in record:
        if code != record["code_sha256"]:
            raise reuse.Error(f"{request}: fingerprint disagrees with the published record")
        print(f"{entry}@={selected}: already indexed in release metadata")
        return
    path = root / "code-records" / package / selected / f"{pointer}.json"
    contents = reuse.encode({"artifact_sha256": files[0]["sha256"], "code_sha256": code})
    if path.is_file():
        if path.stat().st_size != len(contents) or path.read_bytes() != contents:
            raise reuse.Error(f"{path}: conflicts with an existing code search record")
        print(path)
        return
    reuse.atomic(path, contents)
    print(path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, type=Path, help="registry reuse/v1 directory")
    parser.add_argument("exports", nargs="+", metavar="PACKAGE::SYMBOL@=VERSION")
    args = parser.parse_args()
    index = reuse.Index()
    for request in dict.fromkeys(args.exports):
        try:
            backfill(index, args.out, request)
        except (reuse.Error, OSError, ValueError, KeyError) as error:
            parser.exit(1, f"{parser.prog}: {error}\n")


if __name__ == "__main__":
    main()
