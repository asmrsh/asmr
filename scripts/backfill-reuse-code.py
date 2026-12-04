#!/usr/bin/env python3
"""Generate function or macro search records for immutable sparse releases."""

import argparse
import importlib.machinery
import importlib.util
from pathlib import Path

from reuse_macro import exported_macro_source, macro_search_fields


loader = importlib.machinery.SourceFileLoader("reuse", str(Path(__file__).with_name("asmr-reuse")))
spec = importlib.util.spec_from_loader(loader.name, loader)
reuse = importlib.util.module_from_spec(spec)
loader.exec_module(reuse)


def macro_fingerprints(data, entry, symbol, requires):
    guard = "ASMR_REUSE_" + reuse.digest(entry.encode())[:24]
    source = exported_macro_source(data, symbol, guard, reuse.MACRO_EVENT, requires)
    fields = macro_search_fields(source, symbol, requires, reuse.macro_fingerprints)
    if not fields:
        raise reuse.Error(f"{entry}: unsupported macro fingerprint")
    return fields


def backfill(index, root, request, macros=False, macro_deps=False, private=False, function_section=False):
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
    size_files = files[:1] if function_section else files
    if (record.get("kind") != kind or not files
            or len(files) > (reuse.PRIVATE_OBJECT_COUNT if private or function_section else 1)
            or any(file["kind"] != artifact_kind for file in files)
            or sum(file["size"] for file in size_files) > limit):
        raise reuse.Error(f"{request}: unexpected {kind} artifact layout")
    # Several exports can share one published object. The graph still starts
    # at the requested symbol, which must be present in the verified object.
    if files[0]["name"] != name and not (
            (private or function_section) and files[0]["name"].startswith(f"{package}::")):
        raise reuse.Error(f"{request}: unexpected primary artifact name")
    if function_section and record["requires"]:
        raise reuse.Error(f"{request}: function section matching requires no declared dependencies")
    if macros and record["requires"] and not macro_deps:
        raise reuse.Error(f"{request}: macro has sparse dependencies")
    if macro_deps and not record["requires"]:
        raise reuse.Error(f"{request}: macro has no sparse dependencies")
    reuse.validate_sources({"registry": reuse.registry(), "versions": {package: selected}, "files": files})
    objects = []
    for file in size_files:
        with reuse.fetch(file).open("rb") as source:
            data = source.read(file["size"] + 1)
        if len(data) != file["size"] or reuse.digest(data) != file["sha256"]:
            raise reuse.Error(f"{request}: artifact changed while reading from cache")
        objects.append(data)
    if macros:
        fields = macro_fingerprints(data, entry, symbol, record["requires"])
    elif private:
        fingerprints = reuse.code_fingerprints(reuse.link_private_objects(objects), private=True)
        if not fingerprints or symbol not in fingerprints:
            raise reuse.Error(f"{request}: unsupported private function fingerprint")
        fields = {"private_code_sha256": fingerprints[symbol]}
    else:
        if function_section:
            code = (reuse.code_fingerprints(objects[0], public_only=True) or {}).get(symbol)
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
    if macros:
        directory = "macro-dep-records" if macro_deps else "macro-records"
    else:
        directory = "private-code-records" if private else "code-records"
    destination = root / directory / package / selected
    if private or function_section:
        destination /= symbol
    path = destination / f"{pointer}.json"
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
    parser.add_argument("--private-relocs", action="store_true", help="backfill functions with private support sections")
    parser.add_argument("--function-section", action="store_true",
                        help="backfill one independent function section within a shared object")
    parser.add_argument("exports", nargs="+", metavar="PACKAGE::SYMBOL@=VERSION")
    args = parser.parse_args()
    if args.macro_deps and not args.macros:
        parser.error("--macro-deps requires --macros")
    if args.private_relocs and args.macros:
        parser.error("--private-relocs requires a function export")
    if args.function_section and (args.macros or args.private_relocs):
        parser.error("--function-section selects its own function matching mode")
    index = reuse.Index()
    for request in dict.fromkeys(args.exports):
        try:
            backfill(index, args.out, request, args.macros, args.macro_deps,
                     args.private_relocs, args.function_section)
        except (reuse.Error, OSError, ValueError, KeyError) as error:
            parser.exit(1, f"{parser.prog}: {error}\n")


if __name__ == "__main__":
    main()
