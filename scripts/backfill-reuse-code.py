#!/usr/bin/env python3
"""Generate function or macro search records for immutable sparse releases."""

import argparse
import importlib.machinery
import importlib.util
from pathlib import Path

from reuse_macro import exported_macro_source


loader = importlib.machinery.SourceFileLoader("reuse", str(Path(__file__).with_name("asmr-reuse")))
spec = importlib.util.spec_from_loader(loader.name, loader)
reuse = importlib.util.module_from_spec(spec)
loader.exec_module(reuse)


def macro_fingerprints(data, entry, symbol, requires):
    guard = "ASMR_REUSE_" + reuse.digest(entry.encode())[:24]
    source = exported_macro_source(data, symbol, guard, reuse.MACRO_EVENT, requires)
    if source is None or (exact := reuse.macro_fingerprints(source).get(symbol)) is None:
        raise reuse.Error(f"{entry}: unsupported macro fingerprint")
    field = "macro_deps" if requires else "macro"
    fields = {f"{field}_sha256": exact}
    if positional := reuse.macro_fingerprints(source, ignore_param_names=True).get(symbol):
        fields[f"{field}_params_sha256"] = positional
    return fields


def backfill(index, root, request, macros=False, macro_deps=False):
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
    kind = "macro" if macros else "function"
    artifact_kind = "inc" if macros else "o"
    name = f"{package}/{symbol}" if macros else entry
    limit = reuse.METADATA_LIMIT if macros else reuse.CODE_OBJECT_LIMIT
    if (record.get("kind") != kind or len(files) != 1 or files[0]["kind"] != artifact_kind
            or files[0]["name"] != name or files[0]["size"] > limit):
        raise reuse.Error(f"{request}: expected one independently published {kind} artifact")
    if macros and record["requires"] and not macro_deps:
        raise reuse.Error(f"{request}: macro has sparse dependencies")
    if macro_deps and not record["requires"]:
        raise reuse.Error(f"{request}: macro has no sparse dependencies")
    reuse.validate_sources({"registry": reuse.registry(), "versions": {package: selected}, "files": files})
    with reuse.fetch(files[0]).open("rb") as source:
        data = source.read(limit + 1)
    if len(data) != files[0]["size"] or reuse.digest(data) != files[0]["sha256"]:
        raise reuse.Error(f"{request}: artifact changed while reading from cache")
    if macros:
        fields = macro_fingerprints(data, entry, symbol, record["requires"])
    else:
        code = reuse.export_code_fingerprint(data, record["requires"], symbol=symbol)
        if code is None:
            raise reuse.Error(f"{request}: unsupported standalone function fingerprint")
        fields = {"code_sha256": code}
    if any(field in record and record[field] != value for field, value in fields.items()):
        raise reuse.Error(f"{request}: fingerprint disagrees with the published record")
    if fields.keys() <= record.keys():
        print(f"{entry}@={selected}: already indexed in release metadata")
        return
    directory = "macro-dep-records" if macro_deps else "macro-records" if macros else "code-records"
    path = root / directory / package / selected / f"{pointer}.json"
    contents = reuse.encode({"artifact_sha256": files[0]["sha256"], **fields})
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
    parser.add_argument("--macros", action="store_true", help="backfill GAS macros")
    parser.add_argument("--macro-deps", action="store_true", help="backfill GAS macros with sparse dependencies")
    parser.add_argument("exports", nargs="+", metavar="PACKAGE::SYMBOL@=VERSION")
    args = parser.parse_args()
    if args.macro_deps and not args.macros:
        parser.error("--macro-deps requires --macros")
    index = reuse.Index()
    for request in dict.fromkeys(args.exports):
        try:
            backfill(index, args.out, request, args.macros, args.macro_deps)
        except (reuse.Error, OSError, ValueError, KeyError) as error:
            parser.exit(1, f"{parser.prog}: {error}\n")


if __name__ == "__main__":
    main()
