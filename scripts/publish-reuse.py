#!/usr/bin/env python3
"""Stage sparse ASMR releases from assembly packages and their build dependencies."""
import argparse
from collections import defaultdict
import gzip
from io import BytesIO
import importlib.machinery
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import tempfile
import tomllib
from urllib.parse import quote

from reuse_elf import Object
from reuse_macro import (TOKEN, exported_macro_source, inline_branch_wrapper, inline_syscall_wrapper,
                         macro_search_fields, macro_statements)

loader = importlib.machinery.SourceFileLoader("reuse", str(Path(__file__).with_name("asmr-reuse")))
spec = importlib.util.spec_from_loader(loader.name, loader)
reuse = importlib.util.module_from_spec(spec)
loader.exec_module(reuse)

MACRO_EVENT = reuse.MACRO_EVENT
CONTRACT = re.compile(r"^\s*\.extern\s+([.\w]+)\s*#\s*(in:.*?\|.*?ret:.*)$", re.M)
API_CONTRACT = r"in: [^\r\n|]+ \| clobber: [^\r\n|]+ \| ret: [^\r\n|]+"
SOURCE_CONTRACT = re.compile(rf"^[ \t]*([.\w]+):[ \t]*# asmr-api: ({API_CONTRACT})$", re.M)
TAIL_CONTRACT = re.compile(rf"^[ \t]*gas_tail[ \t]+([.\w]+)[ \t]*,[ \t]*[.\w]+[ \t]*# asmr-api: ({API_CONTRACT})$", re.M)
MACRO_CONTRACT = re.compile(rf"^[ \t]*# asmr-api: ({API_CONTRACT})\n(?=[ \t]*\.macro[ \t])", re.M)
HEADER_GUARD = re.compile(r"\A(?:[ \t]*(?:#[^\n]*)?\n)*[ \t]*\.ifndef[ \t]+([A-Za-z_]\w*)")
MACRO_OPCODE = re.compile(r"^[ \t]*(?:(?:[.\w$@\\]|\\\(\))+:[ \t]*)*([.\w]+)(?=[ \t#;]|$)")

def run(args, cwd):
    subprocess.run(args, cwd=cwd, check=True)


def gzip_bytes(data):
    buffer = BytesIO()
    with gzip.GzipFile(fileobj=buffer, mode="wb", mtime=0) as packed:
        packed.write(data)
    return buffer.getvalue()


class Package:
    def __init__(self, root):
        self.root = root
        manifest = tomllib.loads((root / "asmr.toml").read_text())
        self.info = manifest["package"]
        self.name = reuse.identity(self.info["name"])
        self.version = reuse.identity(self.info["version"])
        self.settings = manifest.get("reuse", {})
        self.macro_fingerprints = self.settings.get("macro_fingerprints", self.settings.get("code_fingerprints", False))
        self.inline_branches = self.settings.get("inline_branch_wrappers", False)
        if type(self.inline_branches) is not bool:
            raise reuse.Error(f"{self.name}: inline_branch_wrappers must be a boolean")
        self.inline_syscalls = self.settings.get("inline_syscall_wrappers", False)
        if type(self.inline_syscalls) is not bool:
            raise reuse.Error(f"{self.name}: inline_syscall_wrappers must be a boolean")
        self.inline_providers = {}
        if self.inline_branches:
            self.inline_providers["gas_je_any"] = "gas-macros"
        if self.inline_syscalls:
            self.inline_providers.update({f"linux_syscall{i}": "linux" for i in range(4)})
        self.inline_sources = {}
        self.bundle_member_counts = self.settings.get("bundle_member_counts", False)
        if type(self.bundle_member_counts) is not bool:
            raise reuse.Error(f"{self.name}: bundle_member_counts must be a boolean")
        self.bundle_single_exports = self.settings.get("bundle_single_exports", False)
        if type(self.bundle_single_exports) is not bool:
            raise reuse.Error(f"{self.name}: bundle_single_exports must be a boolean")
        self.deps = manifest.get("dependencies", {})
        self.prefix = reuse.package_export_prefix(manifest)
        self.headers = sorted((root / "include").rglob("*.inc"))
        self.macros = {}
        self.macro_contracts = {}
        self.header_guards = set()
        self.declarations = {}
        for header in self.headers:
            source = header.read_text()
            self.read_declarations(source)
            if guard := HEADER_GUARD.match(source):
                self.header_guards.add(guard[1])
            annotations = {match.end(): match[1] for match in MACRO_CONTRACT.finditer(source)}
            for match in MACRO_EVENT.finditer(source):
                if name := match[1]:
                    # Prefer the namespaced public include over compatibility copies.
                    self.macros[name] = match[0]
                    self.macro_contracts[name] = annotations.get(match.start())
                else:
                    self.macros.pop(match[2], None)
                    self.macro_contracts.pop(match[2], None)
        api = root / "api.inc"
        self.contracts = dict(CONTRACT.findall(api.read_text())) if api.is_file() else {}
        self.path = f"{self.name}/{self.version}"
        self.sparse_objects = defaultdict(list)
        self.sparse_macros = defaultdict(list)
        self.source_fingerprints = {}

    def read_declarations(self, source):
        for pattern in (SOURCE_CONTRACT, TAIL_CONTRACT):
            for symbol, contract in pattern.findall(source):
                if self.declarations.setdefault(symbol, contract) != contract:
                    raise reuse.Error(f"{self.name}::{symbol}: conflicting source API contracts")

    def load_sparse_dependencies(self):
        path = self.root / "asmr.reuse.lock"
        if not path.is_file():
            return
        lock = json.loads(path.read_bytes())
        reuse.validate_sources(lock)
        full_lock = self.root / "asmr.lock"
        if full_lock.is_file():
            reuse.check_versions(lock, tomllib.loads(full_lock.read_text()).get("pkg", {}))
        records = lock.get("records")
        if not isinstance(records, dict):
            raise reuse.Error(f"{self.name}: refresh asmr.reuse.lock with the current ASMR client")
        if any(reuse.parse_spec(entry) != (entry, "") or not isinstance(pointer, str)
               or not reuse.HASH.fullmatch(pointer) for entry, pointer in records.items()):
            raise reuse.Error(f"{self.name}: invalid sparse export metadata in asmr.reuse.lock")
        approved = reuse.approved_exports(self.root / reuse.TRUST)
        if approved is not None:
            reuse.check_approvals(lock, approved)
        for file in lock["files"]:
            name, digest = file["name"], file["sha256"]
            if file["kind"] == "inc":
                package, symbol = map(reuse.identity, name.split("/"))
                header = self.root / ".asmr/include/asmr-reuse" / package / f"{symbol}.inc"
                data = header.read_bytes() if header.is_file() else b""
                target = self.sparse_macros
            else:
                package = reuse.identity(name.split("::", 1)[0])
                archive = self.root / ".asmr/lib/libasmr-reuse.a"
                member = subprocess.run(["ar", "p", archive, f"{digest}.o"], capture_output=True)
                data = member.stdout if member.returncode == 0 else b""
                target = self.sparse_objects
            if len(data) != file["size"] or reuse.digest(data) != digest:
                raise reuse.Error(f"{self.name}: {name} does not match asmr.reuse.lock; run asmr sync")
            if file["kind"] == "inc":
                # Constants are resolved as equates, never as macro operators.
                symbols = (symbol,) if any(match[1] == symbol
                                          for match in MACRO_EVENT.finditer(data.decode())) else ()
            else:
                symbols = Object(data).exports
            selected = lock["versions"][package]
            for symbol in symbols:
                entry = f"{package}::{symbol}"
                if entry in records:
                    candidate = (entry, f"={selected}")
                    if candidate not in target[symbol]:
                        target[symbol].append(candidate)
                    if file["kind"] == "inc" and self.inline_providers.get(symbol) == package:
                        guard = "ASMR_REUSE_" + reuse.digest(entry.encode())[:24]
                        self.inline_sources[symbol] = exported_macro_source(data, symbol, guard, MACRO_EVENT)

    def wrapper_sources(self, macro_owners):
        sources = {}
        for symbol, provider in self.inline_providers.items():
            pinned = self.sparse_macros.get(symbol, ())
            if self.deps.keys() & (macro_owners.get(symbol, {}).keys() - {provider}):
                continue
            if not pinned and self.name == provider:
                sources[symbol] = self.macros.get(symbol, "").encode()
            elif len(pinned) == 1 and symbol not in self.macros:
                sources[symbol] = self.inline_sources.get(symbol)
        return sources

    def header_source(self, temp):
        source = temp / "headers.s"
        source.write_text(reuse.header_assembly(self.root / "include", self.headers))
        return source

    def assemble(self, temp, sources):
        if not sources:
            return None
        objects = []
        for i, source in enumerate(sources):
            obj = temp / f"input-{i}.o"
            run(["as", "--64", "-I", "include", "-I", ".asmr/include", source, "-o", obj], self.root)
            objects.append(obj)
        combined = temp / "combined.o"
        run(["ld", "-m", "elf_x86_64", "-r", "--unique", "-o", combined, *objects], self.root)
        return Object(combined.read_bytes())

    @staticmethod
    def absolutes(obj):
        if obj is None:
            return {}
        return {name.decode(): sym[4] for name, sym in zip(obj.symbol_names, obj.symbols)
                if sym[3] == 0xfff1 and name and not name.startswith(b".")}

    def build(self):
        self.load_sparse_dependencies()
        sources = sorted((self.root / "src").glob("*.s"))
        for source in sources:
            self.read_declarations(source.read_text())
        with tempfile.TemporaryDirectory() as directory:
            temp = Path(directory)
            header_only = not sources and self.headers
            if header_only:
                sources = [self.header_source(temp)]
            self.elf = self.assemble(temp, sources)
            if self.elf and self.settings.get("split_unwind_frames", False):
                self.elf.split_unwind_frames()
            if self.elf and self.settings.get("split_merge_constants", False):
                if self.elf.split_merge_constants() and self.settings.get("code_fingerprints"):
                    with (temp / "combined.o").open("rb") as source:
                        data = source.read(reuse.CODE_OBJECT_LIMIT + 1)
                    self.source_fingerprints = reuse.code_fingerprints(data, private=True) or {}
            self.public_constants = {}
            if self.settings.get("constant_prefixes") and self.headers:
                header_obj = self.elf if header_only else self.assemble(temp, [self.header_source(temp)])
                self.public_constants = self.absolutes(header_obj)
        self.exports = {}
        if self.elf:
            self.exports = {k: i for k, i in self.elf.exports.items() if
                            k.startswith(self.prefix) or k in self.settings.get("exports", [])}
        self.constants = self.absolutes(self.elf) | self.public_constants

    def constant_exports(self):
        prefixes = self.settings.get("constant_prefixes", [])
        if (not isinstance(prefixes, list)
                or any(not isinstance(prefix, str) or not re.fullmatch(r"[A-Z][A-Z0-9_]*", prefix)
                       for prefix in prefixes)):
            raise reuse.Error(f"{self.name}: [reuse].constant_prefixes requires uppercase identifier prefixes")
        return {name: value - (1 << 64) if value >= 1 << 63 else value
                for name, value in sorted(self.public_constants.items())
                if name.startswith(tuple(prefixes)) and name not in self.header_guards}

    def rule(self, package):
        rule = self.deps.get(package)
        if not rule:
            return ""
        return rule if rule.startswith(("^", "=")) else "^" + rule

    def assets(self, out, name, kind, data, url, compress):
        key = reuse.digest(data)
        asset = f"reuse-{key}.{kind}"
        file = out / "assets" / self.path / asset
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(data)
        record = {"kind": kind, "name": name, "sha256": key, "size": len(data),
                  "url": url.format(package=quote(self.name), version=self.version, asset=asset)}
        if compress:
            payload = gzip_bytes(data)
            compressed = {"url": record["url"] + ".gz", "size": len(payload), "sha256": reuse.digest(payload)}
            # A cold sparse header import also reads the descriptor. Keep the
            # explicit variant only when it saves bytes without HTTP compression.
            overhead = 0
            if kind == "inc":
                overhead = len(reuse.encode({**record, "gzip": compressed})) - len(reuse.encode(record))
            if len(payload) + overhead < len(data):
                file.with_name(asset + ".gz").write_bytes(payload)
                record["gzip"] = compressed
        return record

def code_search_fields(out, pkg, symbol, files, requires):
    if len(files) > reuse.PRIVATE_OBJECT_COUNT or sum(file["size"] for file in files) > reuse.CODE_OBJECT_LIMIT:
        return {}
    objects = [(out / "assets" / pkg.path / f"reuse-{file['sha256']}.o").read_bytes() for file in files]
    if len(objects) == 1:
        sha = reuse.export_code_fingerprint(objects[0], requires, symbol=symbol)
        if not sha and not requires:
            sha = (reuse.code_fingerprints(objects[0], public_only=True) or {}).get(symbol)
        if sha:
            return {"code_sha256": sha}
    fingerprints = reuse.code_fingerprints(reuse.link_private_objects(objects), private=True)
    if fingerprints and symbol in fingerprints:
        return {"private_code_sha256": fingerprints[symbol]}
    return {}


def write_export(out, pkg, symbol, files, required, constant, bundles, macro_source=None):
    required = sorted(set(required))
    record = {"files": files, "requires": required, **bundles}
    if constant is not None:
        record.update(kind="constant", value=str(constant))
    elif symbol in pkg.macros:
        record["kind"] = "macro"
        macro = pkg.macros[symbol]
        record["signature"] = macro.splitlines()[0].strip().removeprefix(".macro").strip()
        if contract := pkg.macro_contracts[symbol]:
            record["declared_contract"] = contract
        record.update(macro_search_fields(macro_source, symbol, required, reuse.macro_fingerprints))
    elif symbol in pkg.exports:
        section = pkg.elf.sections[pkg.exports[symbol]]
        record["kind"] = "function" if section[2] & 4 else "data"
        contract = pkg.declarations.get(symbol, pkg.contracts.get(symbol))
        if contract and contract.strip() != "in: none | clobber: none | ret: void":
            record["declared_contract"] = contract
        if pkg.settings.get("code_fingerprints") and record["kind"] == "function":
            record.update(code_search_fields(out, pkg, symbol, files, required))
    else:
        record["kind"] = "alias"
    meta = reuse.encode(record)
    key = reuse.digest(meta)
    base = out / "index" / reuse.SCHEMA
    target = base / "packages" / pkg.path / (key + ".json")
    reuse.atomic(target, meta)
    private = record.get("private_code_sha256")
    source = pkg.source_fingerprints.get(symbol)
    if private and source and source != private:
        search = base / "source-code-records" / pkg.path / symbol / (key + ".json")
        reuse.atomic(search, reuse.encode({"artifact_sha256": files[0]["sha256"],
                                           "source_private_code_sha256": source}))
    index = out / "index" / reuse.index_file(symbol)
    rows = json.loads(index.read_text()) if index.exists() else {}
    versions = rows.setdefault(pkg.name, {})
    versions[pkg.version] = key
    reuse.atomic(index, reuse.encode(rows))
    qualified = out / "index" / reuse.export_file(pkg.name, symbol)
    reuse.atomic(qualified, reuse.encode(versions))

def section_closure(start, edges):
    pending = [start]
    visited = {start}
    while pending:
        for unit in sorted(edges[pending.pop()] - visited):
            visited.add(unit)
            pending.append(unit)
    return [start] + sorted(visited - {start})


def bundle_payload(out, pkg, files, url):
    members = sorted(files)
    directory = out / "assets" / pkg.path
    data = b"".join((directory / f"reuse-{key}.{files[key]['kind']}").read_bytes() for key in members)
    payload = gzip_bytes(data)
    sha = reuse.digest(payload)
    asset = f"reuse-{sha}.pack.gz"
    bundle = {"sha256": sha, "size": len(payload), "members": members,
              "url": url.format(package=quote(pkg.name), version=pkg.version, asset=asset)}
    return directory / asset, payload, reuse.encode({"bundle": bundle})


def store_bundle(out, pkg, asset, payload, metadata):
    asset.write_bytes(payload)
    key = reuse.digest(metadata)
    reuse.atomic(out / "index" / reuse.SCHEMA / "packages" / pkg.path / f"{key}.json", metadata)
    return key


def write_bundle(out, pkg, exports, url):
    objects, references = {}, {}
    for symbol, files, _ in exports:
        for file in files:
            if file["kind"] == "o":
                key = file["sha256"]
                objects[key] = file
                references.setdefault(key, set()).add(symbol)
    if len(objects) < 2 or sum(f["size"] for f in objects.values()) > reuse.BUNDLE_LIMIT:
        return None, set(), 0

    asset, payload, metadata = bundle_payload(out, pkg, objects, url)
    anchor = min(objects, key=lambda key: (len(references[key]), key))
    symbols = references[anchor]
    pointer_cost = 80 + (len(f',"bundle_index_member_count":{len(objects)}') if pkg.bundle_member_counts else 0)
    if len(payload) + len(metadata) + pointer_cost * len(symbols) >= sum(reuse.transfer(f)["size"] for f in objects.values()):
        return None, set(), 0
    return store_bundle(out, pkg, asset, payload, metadata), symbols, len(objects)


def write_group_bundles(out, pkg, exports, url, setting, kind):
    groups = pkg.settings.get(setting, [])
    if not isinstance(groups, list):
        raise reuse.Error(f"{pkg.name}: {setting} must list groups of exports")
    automatic = kind == "o" and pkg.bundle_single_exports
    if not groups and not automatic:
        return {}
    eligible = {symbol: files for symbol, files, _ in exports
                if files and all(file["kind"] == kind for file in files)}
    used, pointers = set(), {}
    minimum = 1 if kind == "o" else 2
    for group in groups:
        if (not isinstance(group, list) or len(group) < minimum
                or any(not isinstance(name, str) or name not in eligible for name in group)
                or len(set(group)) != len(group) or not used.isdisjoint(group)):
            raise reuse.Error(f"{pkg.name}: {setting} requires disjoint groups of at least {minimum} {kind} exports")
        used.update(group)
    candidates = [(group, False) for group in groups]
    if automatic:
        candidates.extend(([name], True) for name, files in eligible.items() if name not in used and len(files) > 1)
    for group, inferred in candidates:
        files = {file["sha256"]: file for name in group for file in eligible[name]}
        if len(files) < 2:
            continue
        if sum(f["size"] for f in files.values()) > reuse.BUNDLE_LIMIT:
            if inferred:
                continue
            raise reuse.Error(f"{pkg.name}: oversized artifacts in {setting}")
        asset, payload, metadata = bundle_payload(out, pkg, files, url)
        count = len(files) if pkg.bundle_member_counts or len(group) == 1 else None
        overhead = 0
        if inferred:
            reference = f',"object_bundle":"{"0" * 64}","object_bundle_member_count":{count}'
            overhead = len(metadata) + len(reference)
        if (len(metadata) <= reuse.METADATA_LIMIT
                and len(payload) + overhead < sum(reuse.transfer(f)["size"] for f in files.values())):
            pointer = store_bundle(out, pkg, asset, payload, metadata)
            pointers.update((name, (pointer, count)) for name in group)
    return pointers


def macro_providers(pkg, operator, owners):
    choices = dict(pkg.sparse_macros.get(operator, ()))
    for provider in owners.get(operator, {}).values():
        if provider is pkg or provider.name in pkg.deps:
            entry = f"{provider.name}::{operator}"
            choices.setdefault(entry, pkg.rule(provider.name))
    return choices


def check_macro_cycles(packages, owners, only):
    def first_call(pkg, name):
        for statement in macro_statements(pkg.macros[name]):
            code = statement.strip()
            if not code or re.fullmatch(r"[.\w$]+:", code):
                continue
            match = MACRO_OPCODE.match(code)
            if match is None:
                return None
            operator = match[1]
            if operator == name:
                return pkg, name
            choices = macro_providers(pkg, operator, owners)
            if choices:
                if len(choices) == 1:
                    entry, rule = next(iter(choices.items()))
                    package = entry.split("::", 1)[0]
                    provider = owners.get(operator, {}).get(package)
                    if provider and reuse.allows(provider.version, rule):
                        return provider, operator
                return None
            # Assembly directives can conditionally skip expansion or alter
            # macro definitions. Do not infer a call beyond one.
            if operator.startswith("."):
                return None
        return None

    finished = set()
    for pkg in packages:
        if only is not None and pkg.name != only:
            continue
        for symbol in sorted(pkg.macros):
            path = {}
            node = pkg, symbol
            while node is not None and node not in finished:
                if node in path:
                    cycle = list(path)[path[node]:] + [node]
                    names = " -> ".join(f"{provider.name}::{name}" for provider, name in cycle)
                    raise reuse.Error(f"unconditional GAS macro expansion cycle: {names}")
                path[node] = len(path)
                node = first_call(*node)
            finished.update(path)


def emit(out, packages, url, only=None, compress=False, bundle=False):
    owners = {}
    macro_owners = {}
    for pkg in packages:
        for name in pkg.exports:
            if name in owners:
                raise reuse.Error(f"duplicate export {name}: {owners[name].name} and {pkg.name}")
            owners[name] = pkg
        for name in pkg.macros:
            macro_owners.setdefault(name, {})[pkg.name] = pkg
    check_macro_cycles(packages, macro_owners, only)
    for pkg in packages:
        if only is not None and pkg.name != only:
            continue
        def dependency(name):
            provider = owners.get(name)
            pinned = pkg.sparse_objects.get(name, [])
            if pinned:
                if len(pinned) != 1 or (provider and pinned[0][0] != f"{provider.name}::{name}"):
                    raise reuse.Error(f"{pkg.name}: ambiguous sparse provider for {name}")
                return pinned[0]
            if not provider:
                raise reuse.Error(f"{pkg.name}: unresolved strong symbol {name}")
            return f"{provider.name}::{name}", pkg.rule(provider.name)
        def declared(symbol):
            return [reuse.parse_spec(x) for x in pkg.settings.get("requires", {}).get(symbol, [])]
        records = []
        if pkg.elf:
            init = []
            split_locals = pkg.settings.get("split_local_sections", False)
            units = list(pkg.elf.partition(split_locals))
            # Names for hidden relocations must match across all files of the package.
            namespace = reuse.digest(pkg.path.encode())[:24]
            edges, promoted = (pkg.elf.local_units(units, namespace) if split_locals else
                               ([set() for _ in units], {}))
            exports_by_section = defaultdict(list)
            for name, section in pkg.exports.items():
                exports_by_section[section].append(name)
            exports_by_unit = [sorted(name for section in alloc for name in exports_by_section[section])
                               for alloc in units]
            for alloc, exports in zip(units, exports_by_unit):
                initializes = any(pkg.elf.names[s].startswith((b".init_array", b".fini_array",
                                                                 b".preinit_array")) for s in alloc)
                if initializes and not exports:
                    raise reuse.Error(f"{pkg.name}: initialization needs an explicit export anchor")
                if initializes:
                    init.append(exports[0])
            artifacts = {}
            for i, exports in enumerate(exports_by_unit):
                if not exports:
                    continue
                files = []
                need = [(f"{pkg.name}::{name}", "") for name in init if name not in exports]
                for section in section_closure(i, edges):
                    if section not in artifacts:
                        section_exports = exports_by_unit[section]
                        obj, strong, weak = pkg.elf.extract(units[section], promoted)
                        artifact_name = section_exports[0] if section_exports else f".support.{section}"
                        file = pkg.assets(out, f"{pkg.name}::{artifact_name}", "o", obj, url, compress)
                        deps = [dependency(name) for name in strong if name not in section_exports]
                        deps += [dependency(name) for name in weak if name in owners or name in pkg.sparse_objects]
                        artifacts[section] = file, deps
                    file, deps = artifacts[section]
                    files.append(file)
                    need.extend(deps)
                for name in exports:
                    records.append((name, files, need + declared(name)))
        macro_sources = {}
        wrapper_sources = pkg.wrapper_sources(macro_owners)
        branch_provider = wrapper_sources.pop("gas_je_any", None)
        for name, macro in sorted(pkg.macros.items()):
            if branch_provider:
                macro = inline_branch_wrapper(macro, branch_provider)
            if wrapper_sources:
                macro = inline_syscall_wrapper(macro, wrapper_sources, pkg.constants)
            needed = []
            headers = set()
            # Include tokens in parameter defaults as well as executable statements.
            tokens = set(TOKEN.findall(macro.partition("\n")[0].partition("#")[0]))
            for statement in macro_statements(macro):
                tokens.update(TOKEN.findall(statement))
                match = MACRO_OPCODE.match(statement)
                if match is None:
                    continue
                operator = match[1]
                if operator != name and (operator in macro_owners or operator in pkg.sparse_macros):
                    choices = macro_providers(pkg, operator, macro_owners)
                    if len(choices) != 1:
                        raise reuse.Error(f"{pkg.name}::{name}: ambiguous macro {operator}")
                    entry, rule = next(iter(choices.items()))
                    needed.append((entry, rule))
                    headers.add(entry.replace("::", "/") + ".inc")
            needed.extend(dependency(token) for token in tokens & (owners.keys() | pkg.sparse_objects.keys()))
            # GAS absolute equates are known after assembly, including included constants.
            values = {key: value for key, value in sorted(pkg.constants.items()) if key in tokens}
            equates = "".join(f".ifndef {key}\n.equ {key}, {value}\n.endif\n" for key, value in values.items())
            guard = "ASMR_REUSE_" + reuse.digest(f"{pkg.name}::{name}".encode())[:24]
            includes = "".join(f'.include "asmr-reuse/{path}"\n' for path in sorted(headers))
            data = f".ifndef {guard}\n.equ {guard}, 1\n{equates}{includes}{macro}\n.endif\n".encode()
            required = needed + declared(name)
            if pkg.macro_fingerprints and len(data) <= reuse.METADATA_LIMIT:
                macro_sources[name] = exported_macro_source(
                    data, name, guard, MACRO_EVENT, required,
                    normalize_constants=pkg.settings.get("macro_fingerprints_with_constants") is True,
                )
            file = pkg.assets(out, f"{pkg.name}/{name}", "inc", data, url, compress)
            records.append((name, [file], required))
        constants = pkg.constant_exports()
        names = pkg.exports.keys() | pkg.macros.keys()
        for name, value in constants.items():
            if name in names or name in pkg.settings.get("aliases", {}):
                raise reuse.Error(f"{pkg.name}: constant {name} conflicts with another export")
            text = f".ifndef {name}\n.equ {name}, {value}\n.endif\n"
            file = pkg.assets(out, f"{pkg.name}/{name}", "inc", text.encode(), url, compress)
            records.append((name, [file], declared(name)))
        for alias, target in sorted(pkg.settings.get("aliases", {}).items()):
            if target not in names and target not in constants:
                raise reuse.Error(f"{pkg.name}: alias {alias} references unknown export {target}")
            records.append((alias, [], [(f"{pkg.name}::{target}", "")]))
        key, symbols, member_count = (write_bundle(out, pkg, records, url)
                                      if bundle or pkg.settings.get("bundle") else (None, set(), 0))
        groups = {
            "header_bundle": write_group_bundles(out, pkg, records, url, "bundle_headers", "inc"),
            "object_bundle": write_group_bundles(out, pkg, records, url, "bundle_objects", "o"),
        }
        for name, files, requires in records:
            references = {field: entries[name] for field, entries in groups.items() if name in entries}
            if name in symbols:
                references["bundle_index"] = key, member_count if pkg.bundle_member_counts else None
            pointers = {field: pointer for field, (pointer, _) in references.items()}
            pointers.update((f"{field}_member_count", count) for field, (_, count) in references.items()
                            if count is not None)
            write_export(out, pkg, name, files, requires, constants.get(name), pointers, macro_sources.get(name))
        print(f"{pkg.name}@{pkg.version}: {len(records)} exports")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--url", help="URL template with {package}, {version}, {asset}")
    parser.add_argument("--compress", action="store_true", help="also publish smaller gzip variants")
    parser.add_argument("--bundle", action="store_true", help="publish a gzip bundle when all objects are requested")
    parser.add_argument("--only", help="emit only this package using the others as providers")
    parser.add_argument("packages", nargs="+", type=Path)
    args = parser.parse_args()
    out = args.out.resolve()
    packages = [Package(p.resolve()) for p in args.packages]
    for pkg in packages:
        pkg.build()
    emit(out, packages, args.url or (out / "assets").as_uri() + "/{package}/{version}/{asset}",
         args.only, args.compress, args.bundle)

if __name__ == "__main__":
    main()
