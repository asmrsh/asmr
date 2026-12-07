#!/usr/bin/env python3
"""Resolve, lock and fetch individual ASMR exports."""
import argparse
from bisect import bisect_left
from collections import Counter
from collections.abc import Iterator
from concurrent.futures import Future, ThreadPoolExecutor
import contextlib
from dataclasses import asdict, dataclass
import fcntl
import gzip
import hashlib
from io import BytesIO
from itertools import islice
import json
import os
from pathlib import Path
import re
from ssl import SSLEOFError
import stat
from struct import Struct
import subprocess
import sys
import tempfile
from threading import Lock
from time import sleep
import tomllib
import zlib
from urllib.error import HTTPError, URLError
from urllib.parse import urljoin, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener, url2pathname

DEFAULT = "https://asmrsh.github.io/asmr-index"
SCHEMA = "reuse/v1"
LOCK = Path("asmr.reuse.lock")
TRUST = Path("asmr.reuse.trust.toml")
FULL_LOCK = Path("asmr.lock")
STATE = Path(".asmr")
LIB = STATE / "lib/libasmr-reuse.a"
INC = STATE / "include/asmr-reuse"
INCLUDE_ALIASES = INC / ".aliases"
IDENT = re.compile(r"[A-Za-z0-9_.-]+")
HASH = re.compile(r"[0-9a-f]{64}")
ARCHIVE_SYMBOL = re.compile(
    rb"libasmr-reuse\.a\[([0-9a-f]{64})\.o\]: (.+) [A-Za-z?] [0-9a-fA-F]+ [0-9a-fA-F]*"
)
ARCHIVE_OFFSET = re.compile(rb"([a-f0-9]{64})\.o 0x([a-fA-F0-9]+)\n")
INSTALL_SCHEMA = "3"
BUNDLE_LIMIT = 4 << 20
EXACT_BUNDLE_LIMIT = 12
METADATA_LIMIT = 1 << 20
PIN_PREFETCH_WORKERS = 7
MATCH_FILTER_LIMIT = 8 << 10
MATCH_FILTER_SHARDED = b"ASMRSHARD1"
MATCH_FILTER_MIN_BATCH = 8
MATCH_FILTER_MIN_SHARD = 2
MATCH_LOOKUP_BATCH = 256
GROUP_BUNDLES = (
    ("header_bundle", "header_bundles", "inc"),
    ("object_bundle", "object_bundles", "o"),
)

class Error(Exception):
    pass

class Missing(Error):
    pass

class MissingExport(Error):
    pass

class Conflict(Error):
    pass

def approved_exports(path=TRUST):
    if not path.exists():
        return None
    policy = read_toml(path)
    if policy.get("registry") != registry():
        raise Error("sparse dependency approval belongs to a different ASMR registry")
    exports = policy.get("exports", {})
    if not isinstance(exports, dict):
        raise Error("invalid sparse dependency approval")
    for entry, releases in exports.items():
        if parse_spec(entry) != (entry, "") or not isinstance(releases, dict):
            raise Error(f"invalid approval for {entry}")
        for release, pointer in releases.items():
            version(release)
            if not isinstance(pointer, str) or not HASH.fullmatch(pointer):
                raise Error(f"invalid approved metadata SHA-256 for {entry}@{release}")
    return exports

def digest(data):
    return hashlib.sha256(data).hexdigest()

ELF_HEADER = Struct("<16sHHIQQQIHHHHHH")
ELF_SECTION = Struct("<IIQQQQIIQQ")
ELF_SYMBOL = Struct("<IBBHQQ")
ELF_RELA = Struct("<QQq")
CODE_OBJECT_LIMIT = 1 << 20
PRIVATE_OBJECT_COUNT = 64
PRIVATE_RELOC_WIDTHS = {1: 8, 2: 4, 4: 4, 9: 4, 41: 4, 42: 4}
PRIVATE_GOT_RELOCS = {9, 41, 42}
MACRO_EVENT = re.compile(
    r"^[ \t]*\.macro[ \t]+([\w.]+)(?=[ \t\n])[^\n]*\n.*?^[ \t]*\.endm\b[^\n]*"
    r"|^[ \t]*\.purgem[ \t]+([\w.]+)", re.M | re.S
)
MACRO_PARAM = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)(:req|:vararg|=[.$%A-Za-z0-9_+-]*)?")
MACRO_PARAM_REF = re.compile(r"\\([A-Za-z_][A-Za-z0-9_]*)")


def positional_macro_template(parameters, body):
    # Repeated expansion and alternate syntax can rebind or reinterpret names.
    if (";" in body or "\\\\" in body
            or re.search(r"^[ \t]*\.(?:irp|irpc|rept|purgem)\b", body, re.M)):
        return None
    slots = {}
    modifiers = []
    declarations = re.split(r"[ \t,]+", parameters) if parameters else ()
    for declaration in declarations:
        match = MACRO_PARAM.fullmatch(declaration)
        if match is None or match[1] in slots:
            return None
        slots[match[1]] = len(slots)
        modifiers.append(match[2] or "")
    parts = []
    start = 0
    for match in MACRO_PARAM_REF.finditer(body):
        if match[1] in slots:
            parts.extend((body[start:match.start()], slots[match[1]]))
            start = match.end()
    parts.append(body[start:])
    return digest(b"asmr/gas-macro-positional/v1\0" + encode([modifiers, parts]))


def macro_template(match, ignore_param_names=False):
    declaration = match[0]
    signature = declaration[match.end(1) - match.start():]
    parameters, _, body = signature.partition("\n")
    if re.search(r"^[ \t]*\.macro\b", body, re.M):
        return None
    parameters = parameters.strip()
    if ignore_param_names:
        return positional_macro_template(parameters, body)
    return digest(b"asmr/gas-macro/v1\0" + (parameters + "\n" + body).encode())


def macro_fingerprints(data, ignore_param_names=False):
    if len(data) > METADATA_LIMIT or b"\0" in data:
        raise Error("expected a GAS source file within the macro size limit")
    found = {}
    ambiguous = set()
    source = data.decode().replace("\r\n", "\n")
    if ignore_param_names and re.search(r"(?:^|;)[ \t]*\.(?:altmacro|noaltmacro)\b", source, re.M):
        return {}
    for match in MACRO_EVENT.finditer(source):
        name = match[1]
        if name is None:
            continue
        if name in found:
            ambiguous.add(name)
        found[name] = macro_template(match, ignore_param_names)
        if len(found) > 256:
            raise Error("macro matching scans at most 256 definitions per file")
    return {name: sha for name, sha in found.items() if sha is not None and name not in ambiguous}


def read_code_relocations(data, sections, relocations, symtab):
    entries = []
    for section_id in relocations:
        _, kind, _, _, offset, size, link, _, _, stride = sections[section_id]
        if (kind != 4 or link != symtab or stride != ELF_RELA.size or size % stride
                or offset < ELF_HEADER.size or offset + size > len(data)):
            return None
        entries.extend(ELF_RELA.iter_unpack(memoryview(data)[offset:offset + size]))
    return sorted(entries)


def code_relocations(relocations, symbols, strings, code, external, read_only, caller, entry_points,
                     start=0, caller_entry=None):
    entries = []
    for offset, info, addend in relocations:
        at = offset - start
        index, operation = info >> 32, info & 0xffffffff
        # PC32 and PLT32 occupy four bytes and carry explicit addends.
        if operation not in (2, 4) or at + 4 > len(code) or index >= len(symbols):
            return None
        name, kind, visibility, section, value, extent = symbols[index]
        if section in read_only:
            alignment, size, checksum = read_only[section]
            # Only RIP-relative LEA forms with a trailing disp32 are supported.
            target = value + addend + 4
            instruction = code[at - 3:at] if at >= 3 else b""
            if (operation != 2 or visibility or kind not in (0, 1, 3)
                    or not 0 <= target < size or len(instruction) != 3
                    or instruction[0] & 0xf8 != 0x48 or instruction[1] != 0x8d
                    or instruction[2] & 0xc7 != 0x05):
                return None
            entries.append((at, operation, target, section, alignment, checksum))
            continue
        if not external or kind not in (0x10, 0x12) or visibility:
            return None
        if section:
            # A full module may define this named dependency in another
            # independent function section. Sparse extraction makes it undefined.
            entry = (name, kind, visibility, value, extent)
            if entry_points.get(section) != entry and not (section == caller and caller_entry == entry):
                return None
            if section == caller:
                # Keep a symbolic self-call distinct from a call to another export.
                if (operation != 4 or addend != -4 or not at
                        or code[at - 1] != 0xe8 or code[at:at + 4] != bytes(4)):
                    return None
                entries.append((at, operation, addend, "self-call"))
                continue
        elif value or extent:
            return None
        end = strings.find(b"\0", name)
        if end <= name:
            return None
        entries.append((at, operation, addend, kind, strings[name:end].hex()))
    entries.sort()
    if any(right[0] < left[0] + 4 for left, right in zip(entries, entries[1:])):
        return None
    local_sections = {}
    normalized = []
    for entry in entries:
        if len(entry) == 6:
            at, operation, target, section, alignment, checksum = entry
            slot = local_sections.setdefault(section, len(local_sections))
            normalized.append((at, operation, target, "rodata", slot, alignment, checksum))
        else:
            normalized.append(entry)
    return (normalized, bool(local_sections))


def private_code_fingerprint(data, sections, relocated, symtab, symbols, strings, root, start):
    """Hash the reachable ELF sections in relocation encounter order."""
    nodes = [root]
    slots = {root: 0}
    graph = []
    for section_id in nodes:
        _, kind, flags, _, offset, size, _, _, alignment, entry_size = sections[section_id]
        mergeable = bool(flags & 0x10)
        executable = bool(flags & 4)
        # Keep section storage, mutability, alignment and exact bytes, ignoring COMDAT packaging.
        if (kind not in (1, 8) or flags & ~0x217 or not flags & 2 or not size
                or (mergeable and (kind != 1 or flags & 5 or not entry_size or size % entry_size))
                or (kind == 8 and flags & 5 != 1)
                or (kind == 1 and (offset < ELF_HEADER.size or offset + size > len(data)))):
            return None
        raw = data[offset:offset + size] if kind == 1 else b""
        relocs = {}
        for rel_id in relocated.get(section_id, ()):
            _, rel_kind, _, _, pos, length, link, _, _, stride = sections[rel_id]
            if (kind != 1 or mergeable or rel_kind != 4 or link != symtab
                    or stride != ELF_RELA.size or length % stride
                    or pos < ELF_HEADER.size or pos + length > len(data)):
                return None
            for at, info, addend in ELF_RELA.iter_unpack(memoryview(data)[pos:pos + length]):
                target_id, operation = info >> 32, info & 0xffffffff
                width = PRIVATE_RELOC_WIDTHS.get(operation)
                if (width is None or not int(executable) <= at <= size - width
                        or (not executable and operation not in (1, 2))
                        or (operation in PRIVATE_GOT_RELOCS and addend != -4)
                        or raw[at:at + width] != bytes(width) or at in relocs or target_id >= len(symbols)):
                    return None
                relocs[at] = (target_id, operation, addend)
        references = []
        end = 0
        for at, (target_id, operation, addend) in sorted(relocs.items()):
            if at < end:
                return None
            end = at + PRIVATE_RELOC_WIDTHS[operation]
            name, binding, visibility, target, value, extent = symbols[target_id]
            name_end = strings.find(b"\0", name)
            if name_end < name or target >= len(sections):
                return None
            label = strings[name:name_end]
            private = binding in (0, 1, 2, 3) and visibility == 0 or (
                binding in (0x10, 0x11, 0x12) and visibility == 2 and label.startswith(b"__asmr_private_")
            )
            if target and (private or target == root and value == start and binding in (0x10, 0x12)
                           and visibility == 0 and operation == 4 and addend == -4 and raw[at - 1] == 0xe8):
                displacement = value + addend
                # PC32 operands can have an immediate after the displacement.
                # Retain the exact addend, allowing up to four trailing bytes.
                bias = 8 if operation == 2 else 0 if operation == 1 else 4
                target_offset = displacement if operation == 1 else displacement + 4
                if displacement < -bias or target_offset >= sections[target][5]:
                    return None
                if target not in slots:
                    if len(nodes) >= 128:
                        return None
                    nodes.append(target)
                    slots[target] = len(nodes) - 1
                references.append((at, operation, displacement, slots[target]))
            elif binding in (0x10, 0x12) and visibility == 0 and label and (target or not (value or extent)):
                references.append((at, operation, addend, label.hex(), binding))
            else:
                return None
        node = (kind, flags & ~0x200, alignment, size, digest(raw), references)
        graph.append((*node, entry_size) if mergeable else node)
    if len(graph) > 1:
        return digest(b"asmr/x86_64/code-private/v1\0" + encode([start, graph]))
    return None


def code_fingerprints(data, standalone=False, external=False, read_only=False, private=False, sized=False,
                      symbol_ranges=False, public_only=False):
    """Hash independent functions, optionally including sized entries in shared sections."""
    if not ELF_HEADER.size <= len(data) <= CODE_OBJECT_LIMIT:
        return None
    header = ELF_HEADER.unpack_from(data)
    if header[0][:7] != b"\x7fELF\x02\x01\x01" or header[1:3] != (1, 62):
        return None
    start, entry_size, count, name_section = header[6], header[11], header[12], header[13]
    if (start < ELF_HEADER.size or entry_size != ELF_SECTION.size
            or name_section >= count or start + entry_size * count > len(data)):
        return None
    _, kind, _, _, names_offset, names_size, *_ = ELF_SECTION.unpack_from(
        data, start + name_section * entry_size
    )
    if kind != 3 or names_offset + names_size > len(data):
        return None
    names = data[names_offset:names_offset + names_size]
    sections = [ELF_SECTION.unpack_from(data, start + i * entry_size) for i in range(count)]
    relocated = {}
    candidates = {}
    constant_sections = {}
    symtab = None
    for index, section in enumerate(sections):
        name, kind, flags, _, offset, size, link, info, _, stride = section
        if not size:
            continue
        if kind in (4, 9):  # SHT_RELA, SHT_REL
            if standalone and not (external or read_only):
                return {}
            relocated.setdefault(info, []).append(index)
        if kind == 7 and flags == 2 and names.startswith(b".note.gnu.property\0", name):
            # Some GNU as builds attach this processor-property note by default.
            continue
        if flags & 2:  # SHF_ALLOC
            if kind == 1 and flags & 7 == 6:  # read/execute PROGBITS
                if offset < ELF_HEADER.size or offset + size > len(data):
                    return None
                candidates[index] = offset, size
            elif read_only and kind == 1 and flags in (2, 0x202):
                if offset < ELF_HEADER.size or offset + size > len(data):
                    return None
                constant_sections[index] = (section[8], size, digest(data[offset:offset + size]))
            elif standalone:
                return {}
        if kind == 2:  # SHT_SYMTAB
            if (symtab is not None or stride != ELF_SYMBOL.size or size % stride or link >= count
                    or offset < ELF_HEADER.size or offset + size > len(data)):
                return None
            symtab = index, offset, size, link
    if symtab is None or (standalone and len(candidates) != 1):
        return {}
    if standalone and any(index in relocated for index in constant_sections):
        return {}
    constant_sections = {index: value for index, value in constant_sections.items() if index not in relocated}
    symtab_index, sym_offset, sym_size, string_section = symtab
    _, kind, _, _, offset, size, *_ = sections[string_section]
    if kind != 3 or offset + size > len(data):
        return None
    strings = data[offset:offset + size]
    exports = {}
    local_functions = {}
    symbols = list(ELF_SYMBOL.iter_unpack(memoryview(data)[sym_offset:sym_offset + sym_size]))
    for name, info, visibility, section_id, value, extent in symbols:
        if section_id not in candidates:
            continue
        entry = (name, info, visibility, value, extent)
        if info >> 4:
            if private and visibility == 2 and strings.startswith(b"__asmr_private_", name):
                continue
            exports.setdefault(section_id, []).append(entry)
        elif not (standalone or public_only) and info == 2:
            local_functions.setdefault(section_id, []).append(entry)
    entry_points = {}
    for index, public in exports.items():
        if len(public) != 1:
            continue
        name, info, visibility, value, extent = public[0]
        if info in (0x10, 0x12) and visibility == 0 and value == 0 and extent in (0, candidates[index][1]):
            entry_points[index] = public[0]
    matches = {index: [entry[0]] for index, entry in entry_points.items()}
    if private:
        # The entry may follow private code in the same executable section.
        entry_points = {index: public[0] for index, public in exports.items()
                        if len(public) == 1 and public[0][1] in (0x10, 0x12) and not public[0][2]
                        and public[0][3] < candidates[index][1]
                        and public[0][3] + public[0][4] <= candidates[index][1]}
        matches = {index: [entry[0]] for index, entry in entry_points.items()}
    elif not standalone:
        for index, (_, size) in candidates.items():
            if index in matches:
                continue
            public = exports.get(index, ())
            if len(public) > 1 and all(info in (0x10, 0x12) and not visibility and value == 0
                                       and extent in (0, size) for _, info, visibility, value, extent in public):
                matches[index] = [entry[0] for entry in public]
            elif not public and (local := local_functions.get(index)):
                if all(not visibility and value == 0 and extent == size
                       for _, _, visibility, value, extent in local):
                    matches[index] = [entry[0] for entry in local]
    windows = {(index, 0, candidates[index][1]): names for index, names in matches.items()}
    sized_entries = {}
    if sized and not (standalone or private):
        for index, (_, size) in candidates.items():
            if index in matches:
                continue
            entries = sorted([*exports.get(index, ()), *local_functions.get(index, ())], key=lambda item: item[3])
            previous_end = -1
            for position, entry in enumerate(entries):
                name, info, visibility, value, extent = entry
                limit = entries[position + 1][3] if position + 1 < len(entries) else size
                # Only strong, visible exports can start a guessed range.
                allowed = info in (2, 0x12)
                if symbol_ranges and not extent and info in (0x10, 0x12) and not visibility:
                    extent = limit - value
                    allowed = True
                end = value + extent
                if (allowed and not visibility and extent > 0 and value >= previous_end
                        and end <= min(limit, size)):
                    key = (index, value, extent)
                    windows[key] = [name]
                    sized_entries[key] = entry
                previous_end = max(previous_end, value + max(1, extent))
    symbol_names = {}
    occurrences = Counter()
    for names_in_section in windows.values():
        for name in names_in_section:
            end = strings.find(b"\0", name)
            if end <= name:
                return None
            symbol = strings[name:end].decode("utf-8", errors="replace")
            symbol_names[name] = symbol
            occurrences[symbol] += 1
    result = {}
    relocation_cache = {}
    for window, symbol_offsets in windows.items():
        index, begin, size = window
        offset, section_size = candidates[index]
        payload = data[offset + begin:offset + begin + size]
        if private:
            if index not in relocated:
                continue
            fingerprint = private_code_fingerprint(data, sections, relocated, symtab_index, symbols, strings,
                                                   index, entry_points[index][3])
            if fingerprint is None:
                continue
        else:
            if index not in relocation_cache:
                relocation_cache[index] = read_code_relocations(data, sections, relocated.get(index, ()), symtab_index)
            all_relocations = relocation_cache[index]
            if all_relocations is None:
                continue
            relocs = all_relocations
            if window in sized_entries:
                left = bisect_left(all_relocations, (begin,))
                right = bisect_left(all_relocations, (begin + size,))
                # A relocation originating outside the function must not write into it.
                nearby = bisect_left(all_relocations, (begin - 15,), 0, left)
                if any(at + (4 if (info & 0xffffffff) in (2, 4) else 16) > begin
                       for at, info, _ in all_relocations[nearby:left]):
                    continue
                if all_relocations and all_relocations[-1][0] >= section_size:
                    continue
                relocs = all_relocations[left:right]
            if bool(relocs) != bool(external or read_only):
                continue
            if not relocs:
                fingerprint = digest(b"asmr/x86_64/code/v1\0" + payload)
            else:
                relocation_data = code_relocations(relocs, symbols, strings, payload, external, constant_sections,
                                                   index, entry_points, begin, sized_entries.get(window))
                if relocation_data is None:
                    continue
                relocs, uses_constants = relocation_data
                if read_only != uses_constants:
                    continue
                domain = b"asmr/x86_64/code-rodata/v1\0" if uses_constants else b"asmr/x86_64/code-external/v1\0"
                fingerprint = digest(domain + encode([digest(payload), relocs]))
        for name in symbol_offsets:
            symbol = symbol_names[name]
            if occurrences[symbol] == 1:
                result[symbol] = fingerprint
    return result


def code_fingerprint(data, external=False, read_only=False, *, symbol=None):
    fingerprints = code_fingerprints(data, standalone=True, external=external, read_only=read_only)
    if symbol is not None:
        return fingerprints.get(symbol) if fingerprints else None
    return next(iter(fingerprints.values())) if fingerprints else None


def link_private_objects(objects):
    if len(objects) == 1:
        return objects[0]
    if len(objects) > PRIVATE_OBJECT_COUNT or sum(map(len, objects)) > CODE_OBJECT_LIMIT:
        raise Error(f"private matching accepts up to {PRIVATE_OBJECT_COUNT} objects totaling at most 1 MiB")
    for data in objects:
        if len(data) < ELF_HEADER.size or code_fingerprints(data) is None:
            raise Error("expected x86-64 relocatable objects for private matching")
    with tempfile.TemporaryDirectory() as directory:
        folder = Path(directory)
        inputs = []
        for index, data in enumerate(objects):
            path = folder / f"{index}.o"
            path.write_bytes(data)
            inputs.append(path)
        output = folder / "combined.o"
        result = subprocess.run(["ld", "-m", "elf_x86_64", "-r", "--unique", "-o", output, *inputs],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if result.returncode:
            raise Error("could not combine the private support objects")
        with output.open("rb") as stream:
            return stream.read(CODE_OBJECT_LIMIT + 1)


def export_code_fingerprint(data, required, *, symbol=None):
    return ((None if required else code_fingerprint(data, symbol=symbol))
            or code_fingerprint(data, external=True, symbol=symbol)
            or code_fingerprint(data, external=True, read_only=True, symbol=symbol))


def encode(data):
    return (json.dumps(data, sort_keys=True, separators=(",", ":")) + "\n").encode()

def identity(value):
    if not IDENT.fullmatch(value) or value in (".", ".."):
        raise Error(f"invalid identifier {value!r}")
    return value

def parse_spec(spec):
    entry, _, constraint = spec.partition("@")
    parts = entry.split("::")
    if len(parts) != 2:
        raise Error(f"expected package::export, got {entry!r}")
    if constraint:
        version(constraint.removeprefix("^").removeprefix("="))
    return "::".join(map(identity, parts)), constraint

def version(value):
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", value):
        raise Error(f"unsupported version {value!r}")
    parts = tuple(map(int, value.split(".")))
    return parts + (0,) * (3 - len(parts))

def exact_release(rule):
    if rule.startswith("="):
        return rule[1:]
    if not rule.startswith("^") and rule.count(".") == 2:
        return rule
    return None

def caret_prefix(rule, start):
    significant = next((i for i, n in enumerate(start) if n), 2)
    return start[:min(significant, rule.count(".")) + 1]


def allows(value, rule):
    if not rule or rule == "*":
        return True
    if rule.startswith("="):
        return version(value) == version(rule[1:])
    if not rule.startswith("^") and rule.count(".") == 2:
        return version(value) == version(rule)
    start = version(rule.removeprefix("^"))
    actual = version(value)
    prefix = caret_prefix(rule, start)
    return actual >= start and actual[:len(prefix)] == prefix

def read_toml(path):
    return tomllib.loads(path.read_text()) if path.exists() else {}

def atomic(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as file:
        temp = Path(file.name)
        try:
            file.write(data)
            file.close()
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)

def index_file(symbol):
    key = digest(identity(symbol).encode())
    return f"{SCHEMA}/symbols/{key[:2]}/{symbol}.json"

def export_file(package, symbol):
    key = digest(f"{identity(package)}::{identity(symbol)}".encode())
    return f"{SCHEMA}/exports/{key[:2]}/{key}.json"


def pin_key(package, symbol, exact):
    canonical = "latest" if exact == "latest" else ".".join(map(str, version(exact)))
    return digest(f"{identity(package)}::{identity(symbol)}@{canonical}".encode())


def origin(url):
    parts = urlsplit(url)
    if parts.username is not None or parts.password is not None:
        raise Error(f"credentials are not permitted in source URLs: {parts.hostname}")
    return parts.scheme, parts.hostname, parts.port

class RegistryRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        source, destination = origin(req.full_url), origin(newurl)
        release_cdn = (source == ("https", "github.com", None) and
                       destination in {("https", "release-assets.githubusercontent.com", None),
                                       ("https", "objects.githubusercontent.com", None)})
        if source != destination and not release_cdn:
            raise Error(f"cross-origin registry redirect rejected: {destination[1]}")
        return super().redirect_request(req, fp, code, msg, headers, newurl)

OPENER = build_opener(RegistryRedirect())

def get(url, limit, *, metadata=False, allow_http_gzip=False):
    scheme = urlsplit(url).scheme
    if scheme not in ("https", "http", "file"):
        raise Error(f"unsupported URL {url}")
    if scheme == "file" and urlsplit(registry()).scheme != "file":
        raise Error("registry cannot reference a local file")
    negotiate = (metadata or allow_http_gzip) and scheme != "file"
    response_kind = "metadata" if metadata else "implementation"
    request = Request(url, headers={"Accept-Encoding": "gzip"}) if negotiate else url
    try:
        with OPENER.open(request, timeout=25) as response:
            encoding = response.headers.get("Content-Encoding", "identity").strip().lower() if negotiate else "identity"
            if encoding == "gzip":
                # Bound the wire body too, allowing gzip overhead for incompressible input.
                wire_limit = limit + (limit >> 8) + 1024
                packed = response.read(wire_limit + 1)
                if len(packed) > wire_limit:
                    raise Error(f"compressed response exceeds {wire_limit} bytes: {url}")
                try:
                    with gzip.GzipFile(fileobj=BytesIO(packed)) as stream:
                        data = stream.read(limit + 1)
                except (OSError, EOFError, zlib.error) as exc:
                    raise Error(f"invalid gzip {response_kind} response: {url}") from exc
            elif encoding == "identity":
                data = response.read(limit + 1)
            else:
                raise Error(f"unsupported {response_kind} content encoding: {encoding}")
    except HTTPError as exc:
        if exc.code == 404:
            raise Missing(f"missing {url}") from exc
        raise
    except FileNotFoundError as exc:
        raise Missing(f"missing {url}") from exc
    except URLError as exc:
        if isinstance(exc.reason, FileNotFoundError):
            raise Missing(f"missing {url}") from exc
        raise
    if len(data) > limit:
        raise Error(f"response exceeds {limit} bytes: {url}")
    return data

def registry():
    index = os.environ.get("ASMR_INDEX", DEFAULT).rstrip("/")
    return Path(index).resolve().as_uri() if "://" not in index else index

def cache_root():
    return Path(os.getenv("XDG_CACHE_HOME", Path.home() / ".cache")) / "asmr/reuse/sha256"

def cache_path(key):
    if not HASH.fullmatch(key):
        raise Error("invalid SHA-256")
    return cache_root() / key[:2] / key

def cached(key, size):
    return checked_copy(cache_path(key), key, size)


def open_cache_entry(path):
    source = open(path, "rb", opener=lambda name, flags: os.open(name, flags | os.O_NOFOLLOW | os.O_NONBLOCK))
    try:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode):
            raise OSError(f"cache entry is not a regular file: {path}")
        return source, info.st_size
    except BaseException:
        source.close()
        raise


def checked_copy(path, key, size, output=None):
    # Open a single regular file and hash the exact bytes passed to the caller.
    try:
        source, length = open_cache_entry(path)
    except OSError:
        return False
    with source:
        return length == size and checked_stream(source, key, size, output) and not source.read(1)


def checked_stream(source, key, size, output=None):
    checksum = hashlib.sha256()
    remaining = size
    while remaining:
        data = source.read(min(remaining, 1 << 20))
        if not data:
            return False
        checksum.update(data)
        if output is not None:
            output.write(data)
        remaining -= len(data)
    return checksum.hexdigest() == key


def stage_artifact(file, destination):
    destination.parent.mkdir(parents=True, exist_ok=True)
    key = file["sha256"]
    with destination.open("wb") as output:
        if not checked_copy(cache_path(key), key, file["size"], output):
            raise Error(f"cached artifact changed during installation: {file['name']}")

def metadata_cache_path(key):
    return cache_root().parent / "metadata" / key[:2] / key


def discovery_page(data, page, label):
    result = json.loads(data)
    rows = result.get("results") if isinstance(result, dict) else None
    following = result.get("next_page") if isinstance(result, dict) else None
    if (not isinstance(rows, list) or len(rows) > 32 or "next_page" not in result
            or (following is not None and (type(following) is not int or following != page + 1))):
        raise Error(f"invalid {label} page")
    for row in rows:
        if (not isinstance(row, dict) or not isinstance(row.get("export"), str)
                or not isinstance(row.get("version"), str) or "@" in row["export"]):
            raise Error(f"invalid {label} result")
        parse_spec(row["export"])
        version(row["version"])
        if ("kind" in row and row["kind"] not in ("alias", "constant", "data", "function", "macro", "inc", "o")
                or any(field in row and not isinstance(row[field], str)
                       for field in ("declared_contract", "signature", "value"))):
            raise Error(f"invalid {label} result")
        if "cost" in row:
            cost = row["cost"]
            if (not isinstance(cost, list) or len(cost) != 2
                    or any(type(value) is not int or value < 0 for value in cost)):
                raise Error(f"invalid {label} result cost")
    return rows, following


def discovery_fields(row, contracts, include_kind):
    fields = ("export", "version")
    if include_kind:
        fields += ("kind",)
    if contracts:
        fields += ("declared_contract", "signature", "value")
    return {field: row[field] for field in fields if field in row}


def discovery_requirements(row):
    requires = row.get("requires")
    if not isinstance(requires, list) or not requires:
        raise Error("invalid dependent macro match requirements")
    for item in requires:
        if (not isinstance(item, list) or len(item) != 2
                or not all(isinstance(value, str) for value in item) or "@" in item[0]):
            raise Error("invalid dependent macro match requirements")
        parse_spec(item[0])
        allows("0", item[1])  # Validate the rule syntax, regardless of whether it matches.
    return requires


class Index:
    def __init__(self, prefer_locked=False, read=get):
        self.prefer_locked = prefer_locked
        self.read = read
        self.base = registry() + "/"
        self.entries = {}
        self.exports = {}
        self.qualified = None
        self.pins = {}
        self.pin_jobs = {}
        self.metadata_jobs = {}
        self.metadata_guard = Lock()
        self.pin_index = None
        self.history_index = None
        self.history_pages = {}
        self.release_head_index = None

    def fetch(self, path, limit):
        return self.read(urljoin(self.base, path), limit, metadata=True)

    def find(self, symbol):
        if symbol not in self.entries:
            self.entries[symbol] = json.loads(self.fetch(index_file(symbol), 4 << 20))
        return self.entries[symbol]

    def fetch_pin(self, key):
        return self.fetch(f"{SCHEMA}/pins/{key[:2]}/{key}.json", 32 << 10)

    @staticmethod
    def pin_rows(data, wanted):
        rows = json.loads(data)
        if (not isinstance(rows, dict) or not rows
                or any(not isinstance(pointer, str) or not HASH.fullmatch(pointer) for pointer in rows.values())
                or (len(rows) != 1 if wanted is None else any(version(v) != wanted for v in rows))):
            raise Error("invalid exact-version index entry")
        return rows

    def prepare_pin(self, package, exact, key, fixed, previous):
        rows = self.pin_rows(self.fetch_pin(key), version(exact))
        if len(rows) == 1:
            selected, pointer = next(iter(rows.items()))
            unchanged = previous is None or previous[0] != selected or previous[1] == pointer
            if (not fixed or selected == fixed) and unchanged:
                # Save metadata errors for object(), separate from missing pins.
                self.metadata_job((package, selected, pointer))
        return rows

    def pinned_versions(self, package, symbol, exact):
        # Normalize numeric spellings just like allows(), including short exact rules.
        latest = exact == "latest"
        wanted = None if latest else version(exact)
        key = pin_key(package, symbol, exact)
        if key in self.pins:
            return self.pins[key]
        try:
            job = self.pin_jobs.pop(key, None)
            if job is None:
                rows = self.pin_rows(self.fetch_pin(key), wanted)
            else:
                rows = job.result()
        except Missing:
            if self.pin_index is None:
                try:
                    schema = self.fetch(f"{SCHEMA}/pins/index.json", 256)
                except Missing:
                    self.pin_index = False
                else:
                    if json.loads(schema) != {"schema": 1}:
                        raise Error("unsupported exact-version index schema")
                    self.pin_index = True
            if not self.pin_index:
                return None
            self.pins[key] = {}
        else:
            self.pin_index = True
            self.pins[key] = rows
        return self.pins[key]

    def versions(self, package, symbol, exact=None):
        key = (package, symbol)
        if key in self.exports:
            return self.exports[key]
        if exact is not None and self.pin_index is not False:
            pinned = self.pinned_versions(package, symbol, exact)
            if pinned is not None:
                return pinned
        if self.qualified is not False:
            try:
                data = self.fetch(export_file(package, symbol), 4 << 20)
            except Missing:
                if self.qualified is None:
                    try:
                        schema = self.fetch(f"{SCHEMA}/exports/index.json", 256)
                    except Missing:
                        self.qualified = False
                    else:
                        if json.loads(schema) != {"schema": 1}:
                            raise Error("unsupported qualified export index schema")
                        self.qualified = True
                if self.qualified:
                    self.exports[key] = {}
                    return self.exports[key]
            else:
                self.exports[key] = json.loads(data)
                return self.exports[key]
        try:
            self.exports[key] = self.find(symbol).get(package, {})
        except Missing:
            self.exports[key] = {}
        return self.exports[key]

    def history_page(self, path, page):
        if (path, page) not in self.history_pages:
            data = json.loads(self.fetch(f"{path}/{page}.json", 32 << 10))
            rows = data.get("versions") if isinstance(data, dict) else None
            following = data.get("next_page") if isinstance(data, dict) else None
            if (not isinstance(rows, dict) or not 1 <= len(rows) <= 32
                    or any(not isinstance(key, str) or not HASH.fullmatch(key) for key in rows.values())
                    or (following is not None and (type(following) is not int or following != page + 1))):
                raise Error("invalid version history page")
            self.history_pages[path, page] = rows, following
        return self.history_pages[path, page]

    def history(self, package, symbol, prefix, floor):
        if self.history_index is False:
            return None
        tag = ".".join(map(str, prefix)) if prefix else "*"
        key = digest(f"{identity(package)}::{identity(symbol)}@{tag}".encode())
        path = f"{SCHEMA}/history/{key[:2]}/{key}"
        try:
            first = self.history_page(path, 1)
        except Missing:
            if self.history_index is None:
                try:
                    schema = self.fetch(f"{SCHEMA}/history/index.json", 256)
                except Missing:
                    self.history_index = False
                else:
                    if json.loads(schema) != {"schema": 1}:
                        raise Error("unsupported version history index schema")
                    self.history_index = True
            return iter(()) if self.history_index else None
        self.history_index = True

        def stream():
            rows, following = first
            previous = None
            while True:
                for name, pointer in rows.items():
                    current = version(name)
                    if current[:len(prefix)] != prefix or (previous is not None and current > previous):
                        raise Error("version outside its ordered history")
                    previous = current
                    if floor is not None and current < floor:
                        return
                    yield name, pointer
                if following is None:
                    return
                rows, following = self.history_page(path, following)

        return stream()

    def candidates(self, package, symbol, rule, fixed):
        exact = fixed or exact_release(rule)
        primary = None
        if exact is None:
            floor = version(rule.removeprefix("^")) if rule and rule != "*" else None
            prefix = caret_prefix(rule, floor) if floor is not None else ()
            if not prefix and self.pin_index is not False:
                latest = self.pinned_versions(package, symbol, "latest")
                if latest == {}:
                    return
                if latest is not None:
                    primary, pointer = next(iter(latest.items()))
                    yield primary, pointer
            history = self.history(package, symbol, prefix, floor)
            if history is not None:
                for name, pointer in history:
                    if name != primary:
                        yield name, pointer
                return
        available = self.versions(package, symbol, exact)
        for name in sorted(available, key=version, reverse=True):
            if name != primary and (not fixed or name == fixed) and allows(name, rule):
                yield name, available[name]

    def release_head(self, package, prefix):
        if self.release_head_index is False:
            return None
        scope = ".".join(map(str, prefix)) if prefix else "*"
        key = digest(f"{identity(package)}@{scope}".encode())
        path = f"{SCHEMA}/release-heads"
        try:
            row = json.loads(self.fetch(f"{path}/{key[:2]}/{key}.json", 256))
        except Missing:
            if self.release_head_index is None:
                try:
                    schema = json.loads(self.fetch(f"{path}/index.json", 256))
                except Missing:
                    self.release_head_index = False
                else:
                    if schema != {"schema": 1}:
                        raise Error("unsupported release head index schema")
                    self.release_head_index = True
            return None
        selected = row.get("version") if isinstance(row, dict) else None
        if not isinstance(selected, str) or version(selected)[:len(prefix)] != prefix:
            raise Error(f"invalid release head for {package}")
        self.release_head_index = True
        return selected

    def search(self, terms, page, package=None, kind=None, contracts=False, *, exact=False, costs=False):
        if page < 1:
            raise Error("search page must be positive")
        if not terms and package is None:
            raise Error("provide a search term or --package")
        if exact and not terms:
            raise Error("exact API search requires a symbol name")
        batched = len(terms) > 1
        terms = list(dict.fromkeys(identity(term) if exact else identity(term).lower() for term in terms)) or [""]
        if package is not None:
            identity(package)
        base = f"{SCHEMA}/search"
        if exact:
            base += "/exact"
        directory = base if kind is None else f"{base}/kinds/{kind}"
        empty = {"results": [], "next_page": None}
        keys = {term: digest((term if package is None else f"{package}::{term}").encode()) for term in terms}
        if page == 1:
            candidates, filtered = self.match_presence(directory, tuple(keys.values()))
            kept = set(candidates)
            pending = [term for term in terms if keys[term] in kept]
        else:
            pending, filtered = terms, False

        def lookup(term):
            key = keys[term]
            path = f"{directory}/{key[:2]}/{key}/{page}.json"
            try:
                rows, following = discovery_page(self.fetch(path, 32 << 10), page, "API search")
            except Missing:
                if kind is None and not exact and not batched:
                    raise
                return None
            for row in rows:
                owner, symbol = row["export"].split("::", 1)
                name = symbol.lower()
                matches = symbol == term if exact else name.startswith(term) or f"_{term}" in name or f".{term}" in name
                if ((package is not None and owner != package) or (kind is not None and row.get("kind") != kind)
                        or not matches):
                    raise Error("API search result is outside the requested scope")
            results = []
            for row in rows:
                result = discovery_fields(row, contracts, contracts)
                if costs and "cost" in row:
                    result["download_bytes"], result["direct_dependencies"] = row["cost"]
                results.append(result)
            return {"results": results, "next_page": following}

        if len(pending) > 1:
            with ThreadPoolExecutor(max_workers=8) as pool:
                pages = dict(zip(pending, pool.map(lookup, pending), strict=True))
        else:
            pages = {term: lookup(term) for term in pending}
        if not filtered and (exact or kind is not None) and all(result is None for result in pages.values()):
            schema_path = base if exact else f"{base}/kinds"
            feature = "exact API search" if exact else "API search by kind"
            try:
                schema = json.loads(self.fetch(f"{schema_path}/index.json", 256))
            except Missing as error:
                raise Error(f"this registry does not provide {feature}") from error
            if schema != {"schema": 1}:
                raise Error(f"unsupported {feature} index schema")
        if not batched:
            return pages[terms[0]] or empty
        return [{"term": term, **(pages.get(term) or empty)} for term in terms]

    def match_presence(self, directory, candidates):
        def optional_filter(path):
            try:
                return self.fetch(path, MATCH_FILTER_LIMIT + 32)
            except (Error, OSError):
                return b""  # Exact pages remain authoritative.

        def filter_group(group, payload, offset):
            checksum, bits = payload[:32], payload[32:]
            size = len(bits)
            if (not 256 <= size <= MATCH_FILTER_LIMIT or size & (size - 1)
                    or hashlib.sha256(bits).digest() != checksum):
                return group, False
            mask = size * 8 - 1

            def possibly_present(sha):
                positions = (int(sha[i:i + 4], 16) & mask for i in range(offset, offset + 16, 4))
                return all(bits[bit >> 3] & (1 << (bit & 7)) for bit in positions)

            return tuple(sha for sha in group if possibly_present(sha)), True

        if len(candidates) < MATCH_FILTER_MIN_BATCH:
            return candidates, False
        payload = optional_filter(f"{directory}/presence-v1.bin")
        if (len(payload) != len(MATCH_FILTER_SHARDED) + 1
                or not payload.startswith(MATCH_FILTER_SHARDED) or not 1 <= payload[-1] <= 4):
            return filter_group(candidates, payload, 0)

        width = payload[-1]
        groups = {}
        for sha in candidates:
            groups.setdefault(sha[:width], []).append(sha)
        # Reuse the shard for multiple keys. Singletons cost one exact request either way.
        dense = [(prefix, group) for prefix, group in groups.items() if len(group) >= MATCH_FILTER_MIN_SHARD]
        kept = set(candidates)

        def read_shard(item):
            prefix, group = item
            data = optional_filter(f"{directory}/presence-shards-v1/{prefix}.bin")
            matches, _ = filter_group(group, data, width)
            return set(group).difference(matches)

        if len(dense) > 1:
            with ThreadPoolExecutor(max_workers=8) as pool:
                for absent in pool.map(read_shard, dense):
                    kept.difference_update(absent)
        elif dense:
            kept.difference_update(read_shard(dense[0]))
        return tuple(sha for sha in candidates if sha in kept), True

    def match_artifacts(self, shas, page, index_name="artifacts", *, contracts=False):
        if page < 1:
            raise Error("artifact match page must be positive")
        if not all(HASH.fullmatch(sha) for sha in shas):
            raise Error("expected a lowercase SHA-256 artifact digest")
        directory = f"{SCHEMA}/{index_name}"
        kind = "function" if index_name == "code" else "macro" if index_name.startswith("macro") else None
        dependent = index_name.startswith("macro-deps")
        candidates, filtered = self.match_presence(directory, tuple(dict.fromkeys(shas)))

        def lookup(sha):
            path = f"{directory}/{sha[:2]}/{sha}/{page}.json"
            try:
                rows, following = discovery_page(self.fetch(path, 32 << 10), page, "artifact match")
            except Missing:
                return None
            results = []
            for row in rows:
                if kind and row.get("kind") != kind:
                    raise Error("artifact match result is outside the requested scope")
                entry = discovery_fields(row, contracts, True)
                if dependent:
                    entry["requires"] = discovery_requirements(row)
                results.append(entry)
            return {"results": results, "next_page": following}

        if len(candidates) > 1:
            results = {}
            with ThreadPoolExecutor(max_workers=8) as pool:
                pending = iter(candidates)
                while batch := tuple(islice(pending, MATCH_LOOKUP_BATCH)):
                    results.update(zip(batch, pool.map(lookup, batch), strict=True))
        else:
            results = {sha: lookup(sha) for sha in candidates}
        if not filtered and results and all(result is None for result in results.values()):
            try:
                schema = json.loads(self.fetch(f"{directory}/index.json", 256))
            except Missing as error:
                feature = {"code": "machine-code", "macros": "macro-template",
                           "macro-params": "positional macro-template",
                           "macro-deps": "dependent macro-template",
                           "macro-deps-params": "positional dependent macro-template"}.get(index_name, "artifact")
                raise Error(f"this registry does not provide {feature} matching") from error
            if schema != {"schema": 1}:
                raise Error("unsupported artifact match index schema")
        return {sha: results.get(sha) or {"results": [], "next_page": None} for sha in shas}

    def match_artifact(self, sha, page, index_name="artifacts", *, contracts=False):
        return self.match_artifacts((sha,), page, index_name, contracts=contracts)[sha]

    def api(self, spec, lock=None):
        entry, rule = parse_spec(spec)
        package, symbol = entry.split("::")
        if lock is None:
            chosen = next(self.candidates(package, symbol, rule, None), None)
            if chosen is None:
                raise MissingExport(f"no published API for {spec}")
            selected, pointer = chosen
        else:
            selected = lock["versions"].get(package)
            pointer = lock.get("records", {}).get(entry)
            if pointer is None or selected is None:
                raise Error(f"{entry} has no API record in asmr.reuse.lock")
            if not allows(selected, rule):
                raise Error(f"{entry} is locked at {selected}, which does not satisfy {rule}")
        record = self.object(package, selected, pointer)
        files = record["files"]
        kind = ("macro" if files[0]["kind"] == "inc" else "object") if files else "alias"
        return record | {"export": entry, "version": selected, "kind": record.get("kind", kind)}

    def load_object(self, package, selected, key):
        path = f"{SCHEMA}/packages/{identity(package)}/{identity(selected)}/{key}.json"
        if not HASH.fullmatch(key):
            raise Error("invalid object metadata hash")
        cached_path = metadata_cache_path(key)
        # The selected pointer authenticates the exact bytes, regardless of their source.
        with contextlib.suppress(OSError):
            source, size = open_cache_entry(cached_path)
            with source:
                if size <= METADATA_LIMIT:
                    data = source.read(size + 1)
                    if len(data) == size and digest(data) == key:
                        return json.loads(data)
        data = self.fetch(path, METADATA_LIMIT)
        if digest(data) != key:
            raise Error(f"metadata SHA-256 mismatch for {package}@{selected}")
        record = json.loads(data)
        with contextlib.suppress(OSError):
            atomic(cached_path, data)
        return record

    def metadata_job(self, cache_key):
        with self.metadata_guard:
            job = self.metadata_jobs.get(cache_key)
            if job is not None:
                return job
            job = self.metadata_jobs[cache_key] = Future()
        try:
            job.set_result(self.load_object(*cache_key))
        except BaseException as error:
            job.set_exception(error)
        return job

    def object(self, package, selected, key):
        return self.metadata_job((package, selected, key)).result()


def api_records(specs, lock, *, allow_missing=False):
    distinct = list(dict.fromkeys(specs))
    if not distinct:
        return []

    def lookup(index, spec):
        try:
            return index.api(spec, lock)
        except MissingExport:
            if not allow_missing:
                raise
            return None

    if len(distinct) == 1:
        return [lookup(Index(), distinct[0])] * len(specs)

    absent = set()
    if lock is None:
        keys = {}
        for spec in distinct:
            entry, rule = parse_spec(spec)
            selected = exact_release(rule) if rule else "latest"
            if selected is not None:
                keys[spec] = pin_key(*entry.split("::"), selected)
        candidates = tuple(dict.fromkeys(keys.values()))
        possible, _ = Index().match_presence(f"{SCHEMA}/pins", candidates)
        missing = set(candidates).difference(possible)
        absent = {spec for spec, key in keys.items() if key in missing}

    # Each query resolves independently. Share responses, including misses,
    # so overlapping queries make at most one request for each metadata URL.
    responses = {}
    guard = Lock()

    def read(url, limit, *, metadata):
        key = url, limit, metadata
        with guard:
            response = responses.get(key)
            owner = response is None
            if owner:
                response = responses[key] = Future()
        if owner:
            try:
                response.set_result(get(url, limit, metadata=metadata))
            except BaseException as error:
                response.set_exception(error)
        return response.result()

    def one(spec):
        if spec in absent:
            if allow_missing:
                return None
            raise MissingExport(f"no published API for {spec}")
        return lookup(Index(read=read), spec)

    with ThreadPoolExecutor(max_workers=8) as pool:
        records = dict(zip(distinct, pool.map(one, distinct), strict=True))
    return [records[spec] for spec in specs]


def external_match_groups(locations, found, owners):
    providers = {row["export"].split("::", 1)[0] for row in found["results"]}
    groups = {}
    for path, symbols in locations.items():
        owner = owners[path]
        groups.setdefault(owner if owner in providers else None, {})[path] = symbols
    for owner, files in groups.items():
        results = [row for row in found["results"] if row["export"].split("::", 1)[0] != owner]
        if results or found["next_page"] is not None:
            yield files, found | {"results": results}


def named_matches(inputs, page, index_name, *, contracts=False, projects=None, workspace=False, owners=None):
    by_hash = {}
    checked = 0
    for path, fingerprints in inputs:
        checked += len(fingerprints)
        for name, key in sorted(fingerprints.items()):
            by_hash.setdefault(key, {}).setdefault(str(path), []).append(name)
    if projects is not None:
        by_hash = {key: locations for key, locations in by_hash.items()
                   if len({projects[path] for path in locations}) > 1}
    if not workspace and len(inputs) > 1 and (len(by_hash) > MATCH_LOOKUP_BATCH or checked > 4096):
        raise Error("batch matching accepts up to 256 fingerprints and 4096 definitions")
    matches = Index().match_artifacts(tuple(by_hash), page, index_name, contracts=contracts)
    hits = []
    for key, found in matches.items():
        if not found["results"] and projects is None and owners is None:
            continue
        locations = by_hash[key]
        groups = ((locations, found),) if owners is None else external_match_groups(locations, found, owners)
        for files, page_result in groups:
            if len(inputs) == 1:
                hits.append({"symbols": next(iter(files.values())), **page_result})
            else:
                hits.append({"files": [{"path": path, "symbols": names} for path, names in files.items()],
                             **page_result})
    return {"checked": checked, "matches": hits}


def match_input(path, limit):
    if not path.is_file():
        raise Error(f"expected a regular file: {path}")
    with path.open("rb") as stream:
        return stream.read(limit + 1)


def package_export_prefix(manifest):
    package = manifest["package"]
    return package.get("symbol_prefix", manifest.get("exports", {}).get("prefix", package["name"]))


def header_assembly(include, headers):
    names = [path.relative_to(include).as_posix() for path in headers]
    for name in names:
        if any(char in name for char in '"\\\n\r'):
            raise Error("unsupported path in GAS header list")
    return "".join(f'.include "{name}"\n' for name in names)


def match_assembly(root, source, obj, opts, skipped, *, project=False):
    result = subprocess.run(["as", "--64", "--fatal-warnings", "-I", "include", "-I", ".asmr/include",
                             "-o", obj, source], cwd=root,
                            stderr=subprocess.PIPE if skipped is not None else None)
    if result.returncode:
        if skipped is not None:
            # The generated header unit is temporary. Report its project's path instead.
            label = root if project else source
            error = result.stderr[:4096].decode("utf-8", errors="replace")
            if project:
                error = error.replace(str(source), str(root / "include"))
            skipped.append({"path": str(label), "error": error.strip() or "assembly failed"})
            return None
        raise Error(f"{source}: assembly failed")
    return match_function_input(match_input(obj, CODE_OBJECT_LIMIT), opts)


def match_header_project(path, opts, skipped):
    root = path.resolve()
    manifest = read_toml(root / "asmr.toml")
    include = root / "include"
    headers = sorted(include.rglob("*.inc"))
    if not manifest.get("package", {}).get("name") or not headers:
        raise Error(f"{path}: expected an ASMR project with headers under include/")
    with tempfile.TemporaryDirectory(prefix="asmr-match-headers-") as directory:
        source = Path(directory) / "headers.s"
        source.write_text(header_assembly(include, headers))
        found = match_assembly(root, source, source.with_suffix(".o"), opts, skipped, project=True)
    if found is None:
        return None
    prefix = package_export_prefix(manifest)
    explicit = set(manifest.get("reuse", {}).get("exports", []))
    return {name: key for name, key in found.items() if name.startswith(prefix) or name in explicit}


def source_project_units(projects):
    units = {}
    for path in projects:
        root = path.resolve()
        manifest = read_toml(root / "asmr.toml")
        sources = sorted(source for source in (root / "src").glob("*.s") if source.is_file())
        if not manifest.get("package", {}).get("name") or not sources:
            raise Error(f"{path}: expected an ASMR project with .s files under src/")
        units.update((source, root) for source in sources)
    return units


def match_source_units(units, opts, skipped):
    with tempfile.TemporaryDirectory(prefix="asmr-match-sources-") as directory:
        obj = Path(directory) / "unit.o"
        return [(source, found) for source, root in units.items()
                if (found := match_assembly(root, source, obj, opts, skipped)) is not None]


def workspace_projects(path):
    root = path.resolve()
    if not root.is_dir():
        raise Error(f"{path}: expected a workspace directory")
    ignored = {"build", "dist", "node_modules", "target", "vendor", "__pycache__"}
    for directory, dirs, files in os.walk(root):
        if "asmr.toml" not in files:
            dirs[:] = sorted(name for name in dirs if not name.startswith(".") and name not in ignored)
            continue
        dirs.clear()
        project = Path(directory)
        yield project, read_toml(project / "asmr.toml").get("package", {})


def match_workspace(path, opts, skipped):
    source_projects = []
    header_projects = []
    for project, package in workspace_projects(path):
        if any(source.is_file() for source in (project / "src").glob("*.s")):
            source_projects.append(project)
        if package.get("kind") != "bin" and any(
                header.is_file() for header in (project / "include").rglob("*.inc")):
            header_projects.append(project)
    units = source_project_units(source_projects)
    if not units and not header_projects:
        raise Error(f"{path}: no ASMR sources or headers found")
    inputs = match_source_units(units, opts, skipped)
    inputs.extend((project, found) for project in header_projects
                  if (found := match_header_project(project, opts, skipped)) is not None)
    return inputs


def match_workspace_macros(path, ignore_param_names):
    inputs = []
    projects = {}
    for project, package in workspace_projects(path):
        if not package.get("name"):
            continue
        for directory in (project / "src", project / "include"):
            for source in sorted(directory.rglob("*")):
                if source.suffix not in (".s", ".inc") or source.is_symlink() or not source.is_file():
                    continue
                fingerprints = macro_fingerprints(match_input(source, METADATA_LIMIT), ignore_param_names)
                inputs.append((source, fingerprints))
                projects[str(source)] = project
    if not inputs:
        raise Error(f"{path}: no ASMR sources or headers found")
    return inputs, projects


def match_function_input(data, opts):
    if opts.private_relocs:
        objects = [data]
        remaining = CODE_OBJECT_LIMIT - len(data)
        for path in opts.support:
            if remaining <= 0:
                raise Error(f"oversized private support object: {path}")
            support = match_input(path, remaining)
            objects.append(support)
            remaining -= len(support)
        fingerprints = code_fingerprints(link_private_objects(objects), private=True)
    else:
        fingerprints = code_fingerprints(data, sized=True, symbol_ranges=opts.symbol_ranges)
    if fingerprints is None:
        raise Error("expected a valid x86-64 relocatable object within the code size limit")
    if opts.extern_relocs:
        external = code_fingerprints(data, external=True, sized=True, symbol_ranges=opts.symbol_ranges)
        if external is None:
            raise Error("invalid symbol in external-relocation match input")
        fingerprints.update(external)
    if opts.rodata:
        constants = code_fingerprints(data, external=opts.extern_relocs, read_only=True, sized=True,
                                      symbol_ranges=opts.symbol_ranges)
        if constants is None:
            raise Error("invalid read-only-data match input")
        fingerprints.update(constants)
    return fingerprints


def prepend(requests, pending=None):
    for request in reversed(requests):
        pending = (request, pending)
    return pending


@dataclass
class Alternatives:
    entry: str
    package: str
    choices: Iterator[tuple[str, str]]
    pending: tuple | None
    checkpoint: int


class Resolver:
    def __init__(self, index, pinned, old=None, approved=None, *, locked_pins_only=False, restore=False):
        self.index = index
        self.pinned = pinned
        self.old = old
        self.approved = approved
        self.locked_pins_only = locked_pins_only
        self.restore = restore

    def locked_pointer(self, entry, package, fixed):
        if (self.index.prefer_locked and fixed and self.old
                and (not self.locked_pins_only or package in self.pinned)
                and self.old["versions"].get(package) == fixed):
            pointer = self.old.get("records", {}).get(entry)
            if pointer is not None and (self.approved is None
                                        or self.approved.get(entry, {}).get(fixed) == pointer):
                return pointer
        return None

    def candidates(self, entry, package, symbol, rule, fixed):
        if self.restore:
            pointer = self.old["records"].get(entry)
            if fixed is None or pointer is None:
                raise Error(f"approved sparse lock is missing a required export: {entry}")
            yield fixed, pointer
            return
        if (pointer := self.locked_pointer(entry, package, fixed)) is not None:
            yield fixed, pointer
            return
        if self.approved is None:
            yield from self.index.candidates(package, symbol, rule, fixed)
            return
        releases = self.approved.get(entry, {})
        for release in sorted(releases, key=version, reverse=True):
            if (fixed and fixed != release) or not allows(release, rule):
                continue
            for selected, pointer in self.index.candidates(package, symbol, rule, release):
                if pointer != releases[release]:
                    raise Error(f"registry changed approved sparse metadata: {entry}@{selected}")
                yield selected, pointer

    def prefetch_pins(self, pool, pending, versions, seen):
        if pool is None or self.index.pin_index is not True:
            return
        slots = PIN_PREFETCH_WORKERS - len(self.index.pin_jobs)
        if slots < 2:
            return
        keys = {}
        # Inspect a bounded window of already discovered requests.
        for _ in range(PIN_PREFETCH_WORKERS * 2):
            if pending is None:
                break
            (entry, rule, _), pending = pending
            package, symbol = entry.split("::")
            fixed = versions.get(package, self.pinned.get(package))
            if entry in seen or (fixed and not allows(fixed, rule)):
                continue
            if self.locked_pointer(entry, package, fixed) is not None:
                continue
            exact = fixed or exact_release(rule)
            if exact and (package, symbol) not in self.index.exports:
                key = pin_key(package, symbol, exact)
                if key not in self.index.pins and key not in self.index.pin_jobs:
                    prior = self.old.get("records", {}).get(entry) if self.old else None
                    previous = (self.old["versions"].get(package), prior) if prior else None
                    keys[key] = (package, exact, key, fixed, previous)
                    if len(keys) == slots:
                        break
        if len(keys) >= 2:
            self.index.pin_jobs.update((key, pool.submit(self.index.prepare_pin, *args)) for key, args in keys.items())

    def visit(self, pending, pool=None):
        versions, files, seen = {}, {}, {}
        bundle_indices, grouped = {}, {}
        alternatives, undo = [], []
        problem = None

        def remember(mapping, key, value):
            previous = mapping.get(key)
            if previous != value:
                undo.append((mapping, key, previous))
                mapping[key] = value

        while pending is not None or problem is not None:
            if problem is not None:
                if not alternatives:
                    raise problem
                branch = alternatives[-1]
                while len(undo) > branch.checkpoint:
                    mapping, key, value = undo.pop()
                    if value is None:
                        del mapping[key]
                    else:
                        mapping[key] = value
                choice = next(branch.choices, None)
                if choice is None:
                    alternatives.pop()
                    continue
                entry, package = branch.entry, branch.package
                pending = branch.pending
                problem = None
            else:
                (entry, rule, via), pending = pending
                package, symbol = entry.split("::")
                fixed = versions.get(package, self.pinned.get(package))
                if fixed and not allows(fixed, rule):
                    problem = Conflict(f"{via} requires {entry}@{rule}; {package} already selected at {fixed}")
                    continue
                if entry in seen:
                    continue
                choices = self.candidates(entry, package, symbol, rule, fixed)
                choice = next(choices, None)
                if choice is None:
                    if self.approved is not None:
                        problem = Conflict(f"{via}: no approved and published sparse release for {entry}@{fixed or rule or '*'}")
                        continue
                    problem = Conflict(f"{via}: no independently published object for {entry}@{fixed or rule or '*'}")
                    continue
                if not fixed:
                    alternatives.append(Alternatives(entry, package, choices, pending, len(undo)))

            selected, pointer = choice
            # Integrity errors are fatal. Only dependency conflicts can try another version.
            if self.old and self.old["versions"].get(package) == selected:
                previous = self.old.get("records", {}).get(entry)
                if previous is not None and pointer != previous:
                    raise Error(f"registry changed locked sparse metadata: {entry}@{selected}")
            meta = self.index.object(package, selected, pointer)
            if "bundle_index" in meta:
                key = (package, selected)
                reference = bundle_reference(meta, "bundle_index", entry)
                if bundle_indices.get(key, reference) != reference:
                    raise Error(f"conflicting bundle indexes for {package}@{selected}")
                remember(bundle_indices, key, reference)
            for field, _, kind in GROUP_BUNDLES:
                if field not in meta:
                    continue
                pointer_to_bundle, member_count = bundle_reference(meta, field, entry)
                key = (kind, package, selected, pointer_to_bundle)
                references, previous_count = grouped.get(key, (0, member_count))
                if member_count != previous_count:
                    raise Error(f"conflicting {field} member counts for {package}@{selected}")
                remember(grouped, key, (references + 1, member_count))
            try:
                for file in meta["files"]:
                    key = (file["kind"], file["name"] if file["kind"] == "inc" else file["sha256"])
                    previous = files.get(key)
                    if previous and previous["sha256"] != file["sha256"]:
                        raise Conflict(f"conflicting include file {file['name']}")
                    remember(files, key, file)
            except Conflict as exc:
                problem = exc
                continue
            remember(versions, package, selected)
            remember(seen, entry, pointer)
            required = [(target, constraint, f"{entry}@{selected}") for target, constraint in meta["requires"]]
            pending = prepend(required, pending)
            self.prefetch_pins(pool, pending, versions, seen)
        return versions, files, bundle_indices, grouped, seen

    def visit_roots(self, requests):
        roots = [(entry, rule, "project") for entry, rule in requests]
        pending = prepend(roots)
        if self.approved is not None or self.index.base.startswith("file:"):
            return self.visit(pending)
        fixed_roots = []
        for entry, rule in requests[:4]:
            package, symbol = entry.split("::")
            fixed = self.pinned.get(package) or exact_release(rule)
            if not fixed or not allows(fixed, rule):
                break
            if self.locked_pointer(entry, package, fixed) is not None:
                continue
            fixed_roots.append((package, symbol, fixed))
        if len(fixed_roots) >= 4:
            self.index.pinned_versions(*fixed_roots[0])
        if self.index.pin_index is False:
            return self.visit(pending)
        # Reserve one request for the resolver, including dependencies of these roots.
        with ThreadPoolExecutor(max_workers=PIN_PREFETCH_WORKERS) as pool:
            try:
                self.prefetch_pins(pool, pending, {}, {})
                return self.visit(pending, pool)
            finally:
                for job in self.index.pin_jobs.values():
                    job.cancel()
                self.index.pin_jobs.clear()

    def plan(self, roots):
        versions, files, bundle_indices, grouped, records = self.visit_roots([parse_spec(s) for s in roots])
        lock = {"schema": 1, "registry": registry(), "roots": sorted(set(roots)),
                "versions": versions, "records": dict(sorted(records.items())),
                "files": [files[k] for k in sorted(files)]}
        groups = {}
        for file in lock["files"]:
            kind = file["kind"]
            package = file["name"].split("::" if kind == "o" else "/", 1)[0]
            groups.setdefault((kind, package), set()).add(file["sha256"])
        indices = {"bundles": ("o", [(package, selected, pointer, member_count)
                                     for (package, selected), (pointer, member_count) in bundle_indices.items()])}
        for _, field, kind in GROUP_BUNDLES:
            indices[field] = kind, [(*key[1:], member_count) for key, (references, member_count) in grouped.items()
                                    if key[0] == kind and (references > 1 or member_count is not None)]
        for field, (kind, candidates) in indices.items():
            bundles = []
            for package, selected, pointer, member_count in sorted(candidates):
                members = groups.get((kind, package), set())
                if len(members) < (member_count or 2):
                    continue
                bundle = self.index.object(package, selected, pointer)["bundle"]
                bundled = bundle_members(bundle)
                if member_count is not None and member_count != len(bundled):
                    raise Error(f"bundle member count mismatch for {package}@{selected}")
                if set(bundled) <= members:
                    bundles.append({**bundle, "package": package})
            if bundles:
                lock[field] = bundles
        validate_sources(lock)
        return lock

def check_unchanged_releases(old, new):
    unchanged = {k for k, v in old["versions"].items() if v == new["versions"].get(k)}
    # Locks created before records were stored still pin overlapping artifact bytes.
    def artifacts(lock):
        return {(file["kind"], file["name"]): (file["sha256"], file["size"]) for file in lock["files"]}

    earlier = artifacts(old)
    for key, fingerprint in artifacts(new).items():
        kind, name = key
        package = name.split("::" if kind == "o" else "/", 1)[0]
        if package in unchanged and earlier.get(key, fingerprint) != fingerprint:
            raise Error(f"registry changed locked sparse artifact: {name}@{new['versions'][package]}")


def api_field(record, field):
    value = record.get(field)
    return value if isinstance(value, str) and value.strip() else None


def api_contract(record):
    kind = record.get("kind")
    fields = {"function": "declared_contract", "macro": "signature", "constant": "value"}
    if kind in fields:
        field = fields[kind]
        return kind, field, api_field(record, field)
    if kind == "alias":
        targets = tuple(sorted(entry for entry, _ in record["requires"]))
        return kind, "targets", targets
    return kind, "contract", None


def api_brief(record):
    summary = {field: record[field] for field in ("export", "version", "kind")}
    kind, field, value = api_contract(record)
    if kind in ("function", "macro", "constant") and value is not None:
        summary[field] = value
    if kind == "macro" and (contract := api_field(record, "declared_contract")) is not None:
        summary["declared_contract"] = contract
    files = record["files"]
    headers = [f"asmr-reuse/{file['name']}.inc" for file in files if file["kind"] == "inc"]
    if headers:
        summary["includes"] = headers
    if record["requires"]:
        summary["requires"] = record["requires"]
    if files:
        summary["download_bytes"] = sum(transfer(file)["size"] for file in files)
    return summary


def api_implementation(record):
    return (sorted((f["kind"], f["name"], f["sha256"]) for f in record["files"]), sorted(record["requires"]))


@dataclass(frozen=True)
class ApiChange:
    export: str
    from_version: str
    to_version: str
    reason: str
    field: str | None = None
    before: str | tuple | None = None
    after: str | tuple | None = None

    def register_changes(self):
        if self.field != "declared_contract" or not isinstance(self.before, str) or not isinstance(self.after, str):
            return {}
        layout = r"in: ([^|\r\n]+) \| clobber: ([^|\r\n]+) \| ret: ([^|\r\n]+)"
        before, after = re.fullmatch(layout, self.before), re.fullmatch(layout, self.after)
        if before is None or after is None:
            return {}
        return {field: (old, new) for field, old, new in zip(("in", "clobber", "ret"), before.groups(), after.groups())
                if old != new}

    def brief(self):
        summary = {"export": self.export, "reason": self.reason}
        if self.field is None:
            return summary
        summary["field"] = self.field
        if register_changes := self.register_changes():
            summary["register_changes"] = register_changes
        else:
            summary.update(before=self.before, after=self.after)
        return summary

    def describe(self):
        label = f"{self.export} ({self.from_version} → {self.to_version})"
        if self.field == "kind":
            return f"{label}: kind {self.before} → {self.after}"
        if self.field is None:
            return f"{label}: {self.reason}"
        if register_changes := self.register_changes():
            details = "\n".join(f"    {field}: {before} → {after}"
                                for field, (before, after) in register_changes.items())
            return f"{label}: {self.field} {self.reason}\n{details}"
        before = "(missing)" if self.before is None else self.before
        after = "(missing)" if self.after is None else self.after
        return f"{label}: {self.field} {self.reason}\n    before: {before}\n    after:  {after}"


def api_upgrade_changes(index, old, new):
    previous_records = old.get("records")
    changes = []
    for entry, pointer in sorted(new["records"].items()):
        package = entry.split("::", 1)[0]
        before = old["versions"].get(package)
        after = new["versions"][package]
        if before is None or before == after:
            continue
        def record(reason, field=None, old_value=None, new_value=None):
            changes.append(ApiChange(entry, before, after, reason, field, old_value, new_value))

        if previous_records is None:
            record("previous lock has no API metadata hash")
            continue
        previous = previous_records.get(entry)
        if previous is None:
            continue
        if previous == pointer:
            continue
        try:
            old_record = index.object(package, before, previous)
        except Missing:
            record("previous API metadata is unavailable")
            continue
        new_record = index.object(package, after, pointer)
        old_kind, field, old_value = api_contract(old_record)
        new_kind, _, new_value = api_contract(new_record)
        if old_kind and new_kind and old_kind != new_kind:
            record("changed", "kind", old_kind, new_kind)
        elif old_kind == new_kind and old_value is not None and new_value is not None:
            if old_value != new_value:
                record("changed", field, old_value, new_value)
        else:
            # A first function declaration describes the same implementation only
            # when the code and its requirements are identical.
            first_function_contract = old_kind == new_kind == "function" and old_value is None
            if (old_value is not None or (new_value is not None and not first_function_contract)
                    or old_kind != new_kind or api_implementation(old_record) != api_implementation(new_record)):
                record("compatibility cannot be verified from its published contract")
        if old_kind == new_kind == "macro":
            previous_contract = api_field(old_record, "declared_contract")
            current_contract = api_field(new_record, "declared_contract")
            if previous_contract is not None and previous_contract != current_contract:
                record("changed", "declared_contract", previous_contract, current_contract)
            elif (previous_contract is None and old_value is not None and new_value is not None
                  and api_implementation(old_record) != api_implementation(new_record)):
                record("compatibility cannot be verified without the previous macro contract")
    return changes


def upgrade_scope(index, lock, target):
    records = lock.get("records")
    if records is None:
        raise Error("--with-deps requires a sparse lock with metadata hashes")
    prefix = f"{target}::"
    pending = [entry for entry in records if entry.startswith(prefix)]
    if not pending:
        raise Error(f"{target} has no locked sparse dependency")
    visited = set()
    packages = set()
    while pending:
        entry = pending.pop()
        if entry in visited:
            continue
        visited.add(entry)
        package, _ = entry.split("::", 1)
        if entry not in records or package not in lock["versions"]:
            raise Error(f"{entry} has no dependency record in asmr.reuse.lock")
        meta = index.object(package, lock["versions"][package], records[entry])
        packages.add(package)
        pending.extend(dependency for dependency, _ in meta["requires"])
    return packages


def removed_exports(index, new, pinned):
    requested = {}
    callers = {}

    def require(entry, rule, caller=None):
        package, symbol = entry.split("::")
        if package not in pinned:
            requested.setdefault(package, set()).add((symbol, rule))
            if caller is not None:
                callers.setdefault(entry, set()).add(caller)

    for root in new["roots"]:
        require(*parse_spec(root))
    for entry, pointer in new["records"].items():
        package = entry.split("::", 1)[0]
        selected = new["versions"][package]
        record = index.object(package, selected, pointer)
        for dependency, rule in record["requires"]:
            require(dependency, rule, f"{entry}@{selected}")

    missing = []
    for package, exports in sorted(requested.items()):
        rules = [rule for _, rule in exports]
        if any(exact_release(rule) is not None for rule in rules):
            continue
        prefix = max((caret_prefix(rule, version(rule.removeprefix("^")))
                      for rule in rules if rule and rule != "*"), default=(), key=len)
        head = index.release_head(package, prefix)
        if (head is None or version(head) <= version(new["versions"][package])
                or not all(allows(head, rule) for rule in rules)):
            continue
        lost = [f"{package}::{symbol}" for symbol in sorted({symbol for symbol, _ in exports})
                if index.pinned_versions(package, symbol, head) == {}]
        if lost:
            row = {"package": package, "version": head, "exports": lost}
            if required_by := {entry: sorted(callers[entry]) for entry in lost if entry in callers}:
                row["required_by"] = required_by
            missing.append(row)
    return missing


def upgrade_preview(updates, changes, missing, allow_api_change, *, brief=False, added_exports=()):
    review_required = bool(changes) and not allow_api_change
    report = {
        "updates": updates, "api_changes": [change.brief() if brief else asdict(change) for change in changes],
        "missing_exports": missing, "review_required": review_required,
    }
    if added_exports:
        report["added_exports"] = added_exports
    sys.stdout.buffer.write(encode(report))
    if review_required or missing:
        raise SystemExit(1)


def missing_exports_report(missing):
    lines = []
    for row in missing:
        lines.append(f"{row['package']}@{row['version']} has no published sparse exports for "
                     + ", ".join(row["exports"]))
        for entry, callers in row.get("required_by", {}).items():
            lines.append(f"  {entry} is required by " + ", ".join(callers))
    return "\n  ".join(lines)


def check_versions(lock, full):
    for name, selected in lock["versions"].items():
        installed = full.get(name, {}).get("version")
        if installed and installed != selected:
            raise Error(f"{name}: asmr.lock uses {installed}, asmr.reuse.lock uses {selected}")

def check_approvals(lock, approved):
    validate_sources(lock)
    records = lock.get("records")
    if not isinstance(records, dict):
        raise Error("sparse dependency approval requires a lock with export metadata hashes")
    covered = set()
    for entry, pointer in records.items():
        package = entry.split("::", 1)[0]
        selected = lock["versions"][package]
        if approved.get(entry, {}).get(selected) != pointer:
            raise Error(f"sparse metadata is not approved: {entry}@{selected}")
        covered.add(package)
    if covered != lock["versions"].keys() or any(parse_spec(root)[0] not in records for root in lock["roots"]):
        raise Error("sparse lock is missing approved export records")
    # The approved digests authenticate export records, not the derived lock
    # lists. Rebuild those lists using only the exact approved metadata records.
    restored = Resolver(Index(), lock["versions"], lock, approved, restore=True).plan(lock["roots"])
    grouped = (field for _, field, _ in GROUP_BUNDLES)
    for field in ("versions", "records", "files", "bundles", *grouped):
        if lock.get(field) != restored.get(field):
            raise Error(f"sparse lock {field} do not match the approved dependency closure")

def validate_transfer(base, package, selected, artifact, filename):
    if (type(artifact["size"]) is not int or artifact["size"] < 0
            or not HASH.fullmatch(artifact["sha256"])):
        raise Error(f"invalid artifact size or digest: {filename}")
    url = artifact["url"]
    if base == DEFAULT:
        expected = f"https://github.com/asmrsh/{package}/releases/download/v{selected}/{filename}"
        if url != expected:
            raise Error(f"artifact source does not match {package}@{selected}")
    elif origin(url) != origin(base):
        raise Error(f"artifact source is outside the configured registry: {filename}")
    elif origin(base)[0] == "file":
        path = Path(url2pathname(urlsplit(url).path)).resolve()
        base_path = Path(url2pathname(urlsplit(base).path)).resolve()
        if not path.is_relative_to(base_path) and not path.is_relative_to(base_path.parent / "assets"):
            raise Error(f"artifact source is outside the local registry: {filename}")


def bundle_reference(record, field, entry):
    pointer = record[field]
    if not isinstance(pointer, str) or not HASH.fullmatch(pointer):
        raise Error(f"invalid {field} hash for {entry}")
    count_field = f"{field}_member_count"
    count = record.get(count_field)
    if count_field in record and (type(count) is not int or count < 2):
        raise Error(f"invalid {count_field} for {entry}")
    return pointer, count


def bundle_members(bundle):
    members = bundle.get("members") if isinstance(bundle, dict) else None
    if (not isinstance(members, list) or len(members) < 2
            or any(not isinstance(key, str) or not HASH.fullmatch(key) for key in members)
            or len(set(members)) != len(members)):
        raise Error("invalid sparse bundle membership")
    return members


def validate_sources(lock):
    base = registry()
    if lock.get("registry", base) != base:
        raise Error("dependency lock belongs to a different ASMR registry")
    sizes = {}
    for file in lock["files"]:
        kind = file["kind"]
        if kind not in ("o", "inc") or not HASH.fullmatch(file["sha256"]):
            raise Error("invalid sparse artifact identity")
        package = identity(file["name"].split("::" if kind == "o" else "/", 1)[0])
        selected = identity(lock["versions"][package])
        variants = [(file, "")]
        if "gzip" in file:
            variants.append((file["gzip"], ".gz"))
        for artifact, extension in variants:
            validate_transfer(base, package, selected, artifact, f"reuse-{file['sha256']}.{kind}{extension}")
        sizes[kind, package, file["sha256"]] = file["size"]
    fields = [("bundles", "o")] + [(field, kind) for _, field, kind in GROUP_BUNDLES]
    for field, kind in fields:
        packages, used, transfers = set(), set(), set()
        for bundle in lock.get(field, []):
            package = identity(bundle["package"])
            selected = identity(lock["versions"][package])
            members = bundle_members(bundle)
            keys = {(kind, package, key) for key in members}
            transfer_key = package, bundle["sha256"]
            if (not keys <= sizes.keys() or transfer_key in transfers
                    or (field == "header_bundles" and not keys.isdisjoint(used))
                    or (field == "bundles" and package in packages)):
                raise Error(f"invalid bundle membership for {package}@{selected}")
            validate_transfer(base, package, selected, bundle, f"reuse-{bundle['sha256']}.pack.gz")
            if bundle["size"] > BUNDLE_LIMIT or sum(sizes[key] for key in keys) > BUNDLE_LIMIT:
                raise Error(f"bundle exceeds the size limit for {package}@{selected}")
            used.update(keys)
            packages.add(package)
            transfers.add(transfer_key)

def transfer(file):
    return file.get("gzip", file)


def include_destination(file):
    package, macro = file["name"].split("/")
    return INC / identity(package) / (identity(macro) + ".inc")


def restore_archive_member(archive, key, size, restore):
    if not restore:
        return checked_stream(archive, key, size)

    path = cache_path(key)
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as output:
        temporary = Path(output.name)
        try:
            if not checked_stream(archive, key, size, output):
                return False
            output.close()
            temporary.replace(path)
            return True
        finally:
            temporary.unlink(missing_ok=True)


def installed_archive_members(expected, restore):
    recovered = set()
    if not expected:
        return recovered

    try:
        archive, length = open_cache_entry(LIB)
    except OSError:
        return recovered
    with archive:
        # Only read the generated regular archive. A thin archive can refer
        # to arbitrary paths outside this project.
        if archive.read(8) != b"!<arch>\n":
            return recovered
        fd = archive.fileno()
        with subprocess.Popen(["ar", "tO", f"/proc/self/fd/{fd}"], stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, pass_fds=(fd,)) as listing:
            for line in listing.stdout:
                match = ARCHIVE_OFFSET.fullmatch(line)
                if match is None:
                    continue
                key, offset = match[1].decode(), int(match[2], 16)
                if key not in expected or key in recovered:
                    continue
                size = expected[key]
                if offset < 68 or size > length - offset:
                    continue
                # GNU ar uses a 60-byte member header before the body.
                archive.seek(offset - 12)
                field = archive.read(12)
                if field[-2:] != b"`\n" or not field[:-2].rstrip().isdigit() or int(field[:-2]) != size:
                    continue
                if restore_archive_member(archive, key, size, restore):
                    recovered.add(key)
    return recovered


def missing_artifacts(artifacts, restore):
    missing = {key for key, file in artifacts.items() if not cached(key, file["size"])}
    archive_objects = {}
    for key in sorted(missing):
        file = artifacts[key]
        size = file["size"]
        if file["kind"] == "o":
            archive_objects[key] = size
            continue
        with BytesIO() as output:
            if checked_copy(include_destination(file), key, size, output if restore else None):
                if restore:
                    atomic(cache_path(key), output.getvalue())
                missing.remove(key)
    missing.difference_update(installed_archive_members(archive_objects, restore))
    return missing


def choose_transfers(lock, artifacts, *, restore=False, cold=False):
    missing = set(artifacts) if cold else missing_artifacts(artifacts, restore)
    sizes = {key: transfer(artifacts[key])["size"] for key in missing}
    candidates = list(lock.get("bundles", []))
    for _, field, _ in GROUP_BUNDLES:
        candidates.extend(lock.get(field, []))

    def saved(bundle, covered):
        return sum(sizes[key] for key in covered) - bundle["size"]

    options = [(bundle, missing.intersection(bundle["members"])) for bundle in candidates]
    options = sorted(((bundle, keys) for bundle, keys in options if saved(bundle, keys) > 0),
                     key=lambda option: -saved(*option))
    # Only bundles sharing an uncached member compete with one another.
    by_member = {}
    for i, (_, keys) in enumerate(options):
        for key in keys:
            by_member.setdefault(key, []).append(i)
    pending = set(range(len(options)))
    bundles = []
    individual = set(missing)
    for i in range(len(options)):
        if i not in pending:
            continue
        pending.remove(i)
        component, seen_keys = [i], set()
        for j in component:
            for key in options[j][1] - seen_keys:
                peers = pending.intersection(by_member[key])
                component.extend(peers)
                pending.difference_update(peers)
            seen_keys.update(options[j][1])

        ordered = [options[j] for j in sorted(component)]
        if len(ordered) <= EXACT_BUNDLE_LIMIT:
            # A bundle with no marginal savings cannot gain value as more
            # members become covered. Try both choices for the other bundles.
            def best(start, remaining):
                best_gain, best_choices = 0, ()
                for index in range(start, len(ordered)):
                    bundle, keys = ordered[index]
                    covered = keys & remaining
                    gain = saved(bundle, covered)
                    if gain > 0:
                        rest, choices = best(index + 1, remaining - covered)
                        if gain + rest > best_gain:
                            best_gain, best_choices = gain + rest, (index, *choices)
                return best_gain, best_choices

            _, choices = best(0, seen_keys)
            for j in choices:
                bundle, keys = ordered[j]
                bundles.append(bundle)
                individual.difference_update(keys)
        else:
            # Keep transfer planning bounded for large overlapping groups.
            for bundle, keys in ordered:
                covered = individual & keys
                if saved(bundle, covered) > 0:
                    bundles.append(bundle)
                    individual.difference_update(covered)
    return missing, individual, bundles


def describe(lock, *, brief=False, cold=False):
    artifacts = {f["sha256"]: f for f in lock["files"]}
    missing, individual, bundles = choose_transfers(lock, artifacts, cold=cold)
    size = sum(transfer(artifacts[key])["size"] for key in individual) + sum(b["size"] for b in bundles)
    if brief:
        return {
            "versions": lock["versions"],
            "objects": {
                "cached": len(artifacts) - len(missing),
                "individual": len(individual),
                "bundled": len(missing) - len(individual),
            },
            "downloads": len(individual) + len(bundles),
            "bundles": len(bundles),
            "download_bytes": size,
        }
    for file in lock["files"]:
        key = file["sha256"]
        status = "fetch" if key in individual else ("bundled" if key in missing else "cached")
        print(f"{status:6} {transfer(file)['size']:8} {file['name']}")
    for bundle in bundles:
        print(f"bundle {bundle['size']:8} {bundle['package']}")
    print(f"{len(missing)} objects, {size} implementation bytes to download")


def download(wire, name, *, allow_http_gzip=False):
    transient = (TimeoutError, ConnectionError, SSLEOFError)
    for attempt in range(3):
        try:
            data = get(wire["url"], wire["size"], allow_http_gzip=allow_http_gzip)
            break
        except (URLError, *transient) as exc:
            cause = exc.reason if isinstance(exc, URLError) else exc
            if attempt == 2 or not isinstance(cause, transient):
                raise
            sleep(2 ** attempt)
    if len(data) != wire["size"] or digest(data) != wire["sha256"]:
        raise Error(f"transfer size or SHA-256 mismatch for {name}")
    return data


def fetch(file):
    key, size = file["sha256"], file["size"]
    path = cache_path(key)
    if not cached(key, size):
        data = download(transfer(file), file["name"], allow_http_gzip=file["kind"] == "inc" and "gzip" not in file)
        if "gzip" in file:
            with gzip.GzipFile(fileobj=BytesIO(data)) as packed:
                data = packed.read(size + 1)
        if len(data) != size or digest(data) != key:
            raise Error(f"implementation size or SHA-256 mismatch for {file['name']}")
        atomic(path, data)
    return path

def fetch_bundle(bundle, artifacts):
    label = f"{bundle['package']} bundle"
    data = download(bundle, label)
    unpacked = []
    with gzip.GzipFile(fileobj=BytesIO(data)) as packed:
        for key in bundle["members"]:
            size = artifacts[key]["size"]
            member = packed.read(size)
            if len(member) != size or digest(member) != key:
                raise Error(f"implementation size or SHA-256 mismatch in {label}")
            unpacked.append((key, member))
        if packed.read(1):
            raise Error(f"unexpected trailing implementation bytes in {label}")
    for key, member in unpacked:
        if not cached(key, len(member)):
            atomic(cache_path(key), member)


def regular_inode(path):
    try:
        info = path.lstat()
    except (FileNotFoundError, NotADirectoryError):
        return None
    if stat.S_ISREG(info.st_mode) and info.st_nlink > 1:
        return info.st_dev, info.st_ino
    return None


def legacy_projections(collisions, full):
    # An updated checkout can already have the new lock, so the native solver
    # no longer knows which whole-package files it projected. Recognize only
    # hardlinks to its local verified cache.
    if not collisions:
        return {}
    cas = Path.home() / ".cache/asmr/cas"
    active = {pkg.get("cksum") for pkg in full.values()}
    pending = {path: regular_inode(path) for path in collisions}

    def unmanaged(path):
        kind = "archive" if path.parent == LIB.parent else "include"
        return Error(f"cannot replace unmanaged {kind}: {path}")

    for path, inode in pending.items():
        if STATE.is_symlink() or path.parent.is_symlink() or inode is None:
            raise unmanaged(path)
    obsolete = {}
    for entry in cas.iterdir() if cas.is_dir() else ():
        if not pending:
            break
        if not HASH.fullmatch(entry.name) or entry.name in active or entry.is_symlink():
            continue
        tree = entry / "verified-v2"
        if tree.is_symlink() or (tree / "include").is_symlink():
            continue
        owners = set()
        for path, inode in list(pending.items()):
            source = tree / path.relative_to(STATE)
            if not source.parent.is_symlink() and regular_inode(source) == inode:
                owners.add(collisions[path])
                del pending[path]
        if not owners:
            continue
        directories = [(tree / "include" / name, INC.parent / name) for name in sorted(owners)]
        directories.append((tree / "lib", LIB.parent))
        for source_dir, dest_dir in directories:
            if source_dir.is_symlink() or dest_dir.is_symlink() or not source_dir.is_dir():
                continue
            for source in source_dir.iterdir():
                dest = dest_dir / source.name
                inode = regular_inode(source)
                if dest != LIB and inode and regular_inode(dest) == inode:
                    obsolete[dest] = inode
    if pending:
        raise unmanaged(next(iter(pending)))
    # Keep the matching include or archive as proof of ownership until the
    # other links from the same package are gone, so sync can be retried.
    return dict(sorted(obsolete.items(), key=lambda item: item[0] in collisions))


def unproject_legacy(obsolete):
    for path, inode in obsolete.items():
        if path.parent.is_symlink() or regular_inode(path) != inode:
            raise Error(f"legacy projection changed during sync: {path}")
        path.unlink()


def dependency_projections(lock, full):
    specs = read_toml(Path("asmr.toml")).get("reuse", {}).get("includes", {})
    if not isinstance(specs, dict):
        raise Error("[reuse.includes] must be a table")
    if specs or INCLUDE_ALIASES.exists() or INCLUDE_ALIASES.is_symlink():
        for directory in (STATE, INC.parent, INC, INCLUDE_ALIASES):
            if directory.is_symlink():
                raise Error(f"cannot project includes through a symlink: {directory}")
    available = {f["name"] for f in lock["files"] if f["kind"] == "inc"}
    object_packages = {f["name"].split("::", 1)[0] for f in lock["files"] if f["kind"] == "o"}
    aliases = {}
    externs = {}
    collisions = {}
    for package in sorted(object_packages.difference(full)):
        path = LIB.parent / f"lib{identity(package)}.a"
        if path != LIB and (path.exists() or path.is_symlink()):
            collisions[path] = package
    for path, exports in specs.items():
        parts = path.split("/")
        if len(parts) != 2 or not parts[1].endswith(".inc"):
            raise Error(f"expected package/header.inc in [reuse.includes]: {path}")
        package = identity(parts[0])
        identity(parts[1].removesuffix(".inc"))
        if not isinstance(exports, list) or any(not isinstance(e, str) for e in exports):
            raise Error(f"{path}: expected a list of sparse exports from {package}")
        symbols = dict.fromkeys(identity(e) for e in exports)
        if package in full:
            continue
        if package not in lock["versions"]:
            raise Error(f"{path}: include provider {package} is not in asmr.reuse.lock")
        lines = []
        for symbol in symbols:
            if f"{package}/{symbol}" in available:
                lines.append(f'.include "asmr-reuse/{package}/{symbol}.inc"\n')
            elif (package in object_packages and f"{package}::{symbol}" in lock.get("records", {})
                  and re.fullmatch(r"[.A-Za-z_][.A-Za-z_0-9]*", symbol)):
                externs.setdefault(package, set()).add(symbol)
                lines.append(f".extern {symbol}\n")
            else:
                raise Error(f"{path}: missing locked export: {package}::{symbol}")
        destination = STATE / "include" / path
        target = os.path.relpath(INCLUDE_ALIASES / path, destination.parent)
        if (destination.parent.is_symlink() or (INCLUDE_ALIASES / package).is_symlink()
                or (destination.is_symlink() and os.readlink(destination) != target)):
            raise Error(f"cannot replace unmanaged include: {destination}")
        if destination.exists() and not destination.is_symlink():
            collisions[destination] = package
        aliases[path] = "".join(lines).encode()
    return aliases, externs, legacy_projections(collisions, full)


def verify_include_externs(lock, externs, object_paths=None):
    for package, symbols in externs.items():
        objects = [(cache_path(f["sha256"]) if object_paths is None else object_paths[f["sha256"]])
                   for f in lock["files"]
                   if f["kind"] == "o" and f["name"].split("::", 1)[0] == package]
        missing = set(symbols)
        for start in range(0, len(objects), 128):
            defined = subprocess.check_output(
                ["nm", "-j", "--extern-only", "--defined-only", "--", *objects[start:start + 128]], text=True
            ).splitlines()
            missing.difference_update(defined)
            if not missing:
                break
        if missing:
            raise Error(f"locked objects from {package} do not define {', '.join(sorted(missing))}")


def project_include_aliases(aliases):
    changed = False
    for old in INCLUDE_ALIASES.glob("*/*.inc"):
        if old.parent.is_symlink():
            continue
        path = old.relative_to(INCLUDE_ALIASES)
        if path.as_posix() not in aliases:
            destination = STATE / "include" / path
            target = os.path.relpath(old, destination.parent)
            if not destination.parent.is_symlink() and destination.is_symlink() and os.readlink(destination) == target:
                destination.unlink()
            old.unlink()
            changed = True
    for path, data in aliases.items():
        generated = INCLUDE_ALIASES / path
        if generated.is_symlink() or not generated.is_file() or generated.read_bytes() != data:
            atomic(generated, data)
            changed = True
        destination = STATE / "include" / path
        destination.parent.mkdir(parents=True, exist_ok=True)
        if not destination.is_symlink():
            destination.symlink_to(os.path.relpath(generated, destination.parent))
            changed = True
    return changed


def verify_archive_symbols(archive, artifacts):
    output = subprocess.check_output(
        ["nm", "-P", "-A", "--extern-only", "--defined-only", "--target=elf64-x86-64", "--", archive.name],
        cwd=archive.parent,
    )
    definitions = {}
    for line in output.splitlines():
        match = ARCHIVE_SYMBOL.fullmatch(line)
        if match is None:
            raise Error("cannot read a symbol record from the sparse archive")
        key, name = match.groups()
        key = key.decode()
        previous = definitions.setdefault(name, key)
        if previous != key:
            symbol = name.decode(errors="backslashreplace")
            raise Error(f"conflicting sparse symbol {symbol}: "
                        f"{artifacts[previous]['name']} and {artifacts[key]['name']}")


def installed_archive_digest():
    try:
        archive, _ = open_cache_entry(LIB)
    except OSError:
        return ""
    with archive:
        return hashlib.file_digest(archive, "sha256").hexdigest()


def install(lock, full):
    validate_sources(lock)
    aliases, externs, obsolete = dependency_projections(lock, full)
    archive_inputs = {}
    includes = {}
    artifacts = {f["sha256"]: f for f in lock["files"]}
    _, individual, bundles = choose_transfers(lock, artifacts, restore=True)
    with ThreadPoolExecutor(max_workers=8) as pool:
        jobs = [pool.submit(fetch_bundle, bundle, artifacts) for bundle in bundles]
        jobs.extend(pool.submit(fetch, artifacts[key]) for key in sorted(individual))
        for job in jobs:
            job.result()
    for file in lock["files"]:
        if file["kind"] == "o":
            archive_inputs[file["sha256"]] = file
        elif file["kind"] == "inc":
            includes[include_destination(file)] = file
        else:
            raise Error(f"unsupported artifact kind {file['kind']}")
    STATE.mkdir(exist_ok=True)
    marker = STATE / "reuse-installed.json"
    current_archive = installed_archive_digest()
    install_id = f"{INSTALL_SCHEMA} {digest(encode(lock))}"
    members_id = digest(encode(sorted(archive_inputs)))
    expected = f"{install_id} {members_id} {current_archive}"
    previous = marker.read_text() if marker.is_file() else ""
    archive_valid = bool(current_archive and previous.startswith(f"{INSTALL_SCHEMA} ")
                         and previous.split(" ", 2)[2:] == [f"{members_id} {current_archive}"])
    if previous == expected and all(
        checked_copy(dest, file["sha256"], file["size"]) for dest, file in includes.items()
    ) and (not archive_inputs or archive_valid):
        verify_include_externs(lock, externs)
        unproject_legacy(obsolete)
        if project_include_aliases(aliases):
            atomic(marker, expected.encode())
        return
    with tempfile.TemporaryDirectory(dir=STATE) as scratch:
        temp = Path(scratch)
        headers = {}
        for dest, file in includes.items():
            header = temp / "include" / dest.relative_to(INC)
            stage_artifact(file, header)
            headers[dest] = header
        if archive_valid:
            verify_include_externs(lock, externs)
        elif archive_inputs:
            inputs = {}
            for key, file in sorted(archive_inputs.items()):
                obj = temp / (key + ".o")
                stage_artifact(file, obj)
                inputs[key] = obj
            verify_include_externs(lock, externs, inputs)
            archive = temp / LIB.name
            arguments = temp / "members.args"
            arguments.write_text("\n".join(obj.name for obj in inputs.values()))
            subprocess.run(["ar", "rcsD", archive.name, f"@{arguments.name}"], cwd=temp, check=True)
            verify_archive_symbols(archive, artifacts)
            LIB.parent.mkdir(exist_ok=True)
            archive.replace(LIB)
            current_archive = installed_archive_digest()
        else:
            LIB.unlink(missing_ok=True)
            current_archive = ""
        for dest, source in headers.items():
            atomic(dest, source.read_bytes())
        for old in INC.glob("*/*.inc"):
            if old not in includes:
                old.unlink()
        unproject_legacy(obsolete)
        project_include_aliases(aliases)
        atomic(marker, f"{install_id} {members_id} {current_archive}".encode())

def require_target():
    if os.environ.get("ASMR_TARGET", "x86_64-linux") != "x86_64-linux":
        raise Error("sparse dependencies currently target x86_64-linux/GAS/SysV")

@contextlib.contextmanager
def project_lock():
    if not Path("asmr.toml").is_file():
        raise Error("no asmr.toml in the current directory")
    STATE.mkdir(exist_ok=True)
    with (STATE / "reuse.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def add_roots(roots, pinned, exports):
    requested = {parse_spec(spec)[0]: spec for spec in exports}
    roots.update(requested)
    for spec in requested.values():
        entry, rule = parse_spec(spec)
        package = entry.split("::", 1)[0]
        if package in pinned and not allows(pinned[package], rule):
            del pinned[package]


def compare_plans(index, old, full, approved, roots, exports, *, cold=False):
    results = []
    for spec in dict.fromkeys(exports):
        candidate_roots = roots.copy()
        pinned = old["versions"].copy()
        add_roots(candidate_roots, pinned, [spec])
        pinned.update((package, record["version"]) for package, record in full.items())
        try:
            plan = Resolver(index, pinned, old, approved).plan(candidate_roots.values())
        except Conflict as exc:
            results.append({"export": spec, "conflict": str(exc)})
            continue
        check_unchanged_releases(old, plan)
        result = {"export": spec, **describe(plan, brief=True, cold=cold)}
        if changes := api_upgrade_changes(index, old, plan):
            result["api_changes"] = [change.brief() for change in changes]
        results.append(result)
    return results


def suggested_import_row(entry, spec, record):
    if record is None:
        return {"export": entry, "request": spec, "status": "unavailable"}
    if record["kind"] != "macro":
        return {"export": entry, "request": spec, "status": "different_kind", "kind": record["kind"]}
    package = record["export"].split("::", 1)[0]
    validate_sources({"versions": {package: record["version"]}, "files": record["files"]})
    return {"request": spec, "status": "available", **api_brief(record)}


def check_approved_imports(index, lock, pinned, approved, specs):
    rows = []
    for entry, spec in specs.items():
        package = entry.split("::", 1)[0]
        releases = approved.get(entry, {})
        fixed = pinned.get(package)
        if not releases or (fixed is not None and fixed not in releases):
            rows.append({"export": entry, "request": spec, "status": "unapproved"})
            continue
        try:
            plan = Resolver(index, pinned, lock, approved).plan((*lock.get("roots", ()), spec))
        except Conflict as error:
            rows.append({"export": entry, "request": spec, "status": "conflict", "reason": str(error)})
            continue
        if lock:
            check_unchanged_releases(lock, plan)
        rows.append(suggested_import_row(entry, spec, index.api(spec, plan)))
    return rows


def check_suggested_imports(report, roots):
    requested = {}
    results = {}
    approved_index = Index()
    base = registry()
    roots = [path.resolve() for path in roots]
    for project, exports in report["suggested_imports"].items():
        directory = Path(project).resolve()
        if not any(directory.is_relative_to(root) for root in roots):
            raise Error(f"scanner reported imports outside the selected directories: {project}")
        path = directory / LOCK
        lock = json.loads(path.read_bytes()) if path.is_file() else {}
        if lock.get("registry", base) != base:
            results[project] = [{"export": entry, "status": "different_registry"} for entry in exports]
            continue
        pinned = lock.get("versions", {}).copy()
        pinned.update((name, pkg["version"]) for name, pkg in read_toml(directory / FULL_LOCK).get("pkg", {}).items())
        specs = {}
        for entry in exports:
            qualified, rule = parse_spec(entry)
            if rule:
                raise Error(f"scanner reported a version selector for {entry}")
            package = qualified.split("::", 1)[0]
            version_pin = pinned.get(package)
            specs[qualified] = f"{qualified}@={version_pin}" if version_pin else qualified
        approved = approved_exports(directory / TRUST)
        if approved is not None:
            results[project] = check_approved_imports(approved_index, lock, pinned, approved, specs)
        else:
            requested[project] = specs

    distinct = list(dict.fromkeys(spec for specs in requested.values() for spec in specs.values()))
    records = dict(zip(distinct, api_records(distinct, None, allow_missing=True), strict=True))
    for project, specs in requested.items():
        results[project] = [suggested_import_row(entry, spec, records[spec]) for entry, spec in specs.items()]
    for project, rows in results.items():
        project_stats = report.get("suggested_import_stats", {}).get(project, {})
        for row in rows:
            if row["export"] in project_stats:
                row["estimated_rewrites"] = project_stats[row["export"]]
    return results


def main(asmr_executable=None):
    parser = argparse.ArgumentParser(prog="asmr reuse", description=__doc__)
    commands = parser.add_subparsers(dest="mode", required=True)
    commands.add_parser("find").add_argument("symbol")
    api = commands.add_parser("api")
    api.add_argument("exports", nargs="+")
    api.add_argument("--brief", action="store_true", help="show compact API contracts and direct dependencies")
    api.add_argument("--locked", action="store_true", help="read exact API records from asmr.reuse.lock")
    search = commands.add_parser("search", help="find API names by start or underscore-separated word")
    search.add_argument("terms", nargs="*", metavar="term")
    search.add_argument("--package", help="scope a search or list the package’s published exports")
    search.add_argument("--exact", action="store_true", help="match complete case-sensitive export names")
    search.add_argument("--kind", choices=("alias", "constant", "data", "function", "macro"),
                        help="return only one type of API")
    search.add_argument("--contracts", action="store_true", help="include API contracts available in the search page")
    search.add_argument("--costs", action="store_true", help="include own artifact bytes and direct dependency counts")
    search.add_argument("--page", type=int, default=1)
    search.add_argument("--brief", action="store_true", help="print the result page as compact JSON")
    match = commands.add_parser("match", help="find exports by the SHA-256 of their published artifact")
    source = match.add_mutually_exclusive_group(required=True)
    source.add_argument("sha256", nargs="?")
    source.add_argument("--file", type=Path, help="hash a local sparse artifact")
    source.add_argument("--code", type=Path, help="match code in a standalone x86-64 function object")
    source.add_argument("--functions", type=Path, action="append",
                        help="match independent or explicitly sized functions in an object (repeatable)")
    source.add_argument("--headers", type=Path, action="append", metavar="PROJECT",
                        help="assemble a project's public headers and match its functions (repeatable)")
    source.add_argument("--sources", type=Path, action="append", metavar="PROJECT",
                        help="assemble a project's src/*.s units and match their functions (repeatable)")
    source.add_argument("--workspace", type=Path, metavar="DIRECTORY",
                        help="match source units and headers together in an ASMR workspace")
    source.add_argument("--macros", type=Path, action="append",
                        help="match GAS macro definitions in a source file (repeatable)")
    match.add_argument("--macro-templates", action="store_true", help="match GAS macros under workspace src/ and include/")
    match.add_argument("--ignore-param-names", action="store_true", help="compare supported macro parameters by position")
    match.add_argument("--macro-deps", action="store_true", help="search macro templates with sparse dependencies")
    match.add_argument("--page", type=int, default=1)
    match.add_argument("--contracts", action="store_true", help="include API contracts available in the match page")
    match.add_argument("--cross-project", action="store_true",
                       help="query only fingerprints shared across projects")
    match.add_argument("--external-only", action="store_true",
                       help="show published providers from outside each input project")
    match.add_argument("--skip-unassemblable", action="store_true",
                       help="report assembler errors and continue a source or header batch")
    match.add_argument("--extern-relocs", action="store_true", help="include functions with named external PC-relative references")
    match.add_argument("--rodata", action="store_true", help="include RIP-relative LEA references to local read-only data")
    match.add_argument("--symbol-ranges", action="store_true",
                       help="also check unsized exports up to the next symbol or section end")
    match.add_argument("--private-relocs", action="store_true", help="match reachable private ELF sections")
    match.add_argument("--support", type=Path, action="append", default=[],
                       help="add a private support object to --functions --private-relocs")
    for command in ("plan", "add", "remove"):
        action = commands.add_parser(command)
        action.add_argument("exports", nargs="+")
        action.add_argument("--prefer-locked", action="store_true",
                            help="reuse unchanged export pins and their verified metadata")
        if command == "plan":
            output = action.add_mutually_exclusive_group()
            output.add_argument("--json", action="store_true", help="show the lock without downloading artifacts")
            output.add_argument("--brief", action="store_true", help="show versions, cache hits and download cost as compact JSON")
            output.add_argument("--compare", action="store_true",
                                help="compare each requested export independently against the current project")
            action.add_argument("--standalone", action="store_true",
                                help="with --compare, price each export's closure in an empty project and cache")
        if command == "add":
            action.add_argument("--allow-api-change", action="store_true",
                                help="accept reviewed API changes when replacing an existing pin")
    commands.add_parser("sync").add_argument("--upgrade", action="store_true")
    upgrade = commands.add_parser("upgrade")
    upgrade.add_argument("package", nargs="?")
    upgrade.add_argument("--to", metavar="VERSION", help="set a new exact version for a direct dependency")
    upgrade.add_argument("--add", dest="add_exports", metavar="SYMBOL", action="append", default=[],
                         help="also import a symbol from the named package with --to (repeatable)")
    upgrade.add_argument("--with-deps", action="store_true", help="also update the named package's locked dependency closure")
    upgrade.add_argument("--prefer-locked", action="store_true", help="reuse export pins outside the upgrade scope")
    upgrade.add_argument("--dry-run", action="store_true", help="check API compatibility without installing")
    upgrade_output = upgrade.add_mutually_exclusive_group()
    upgrade_output.add_argument("--json", action="store_true", help="show proposed versions and API changes with --dry-run")
    upgrade_output.add_argument("--brief", action="store_true", help="show a compact API report with --dry-run")
    upgrade.add_argument("--allow-api-change", action="store_true", help="accept reviewed changes or missing API contracts")
    scan = commands.add_parser("scan")
    scan_scope = scan.add_mutually_exclusive_group(required=True)
    scan_scope.add_argument("--staged", action="store_true", help="scan staged assembly sources")
    scan_scope.add_argument("--workspace", type=Path, action="append", metavar="DIRECTORY",
                            help="scan ASMR projects under a directory (repeatable)")
    scan.add_argument("--source-only", action="store_true", help="limit workspace rewrites to src/ and include/")
    scan.add_argument("--apply", action="store_true")
    scan.add_argument("--json", action="store_true", help="emit the scan report as JSON")
    scan.add_argument("--diff", action="store_true", help="include proposed source changes in the report")
    scan.add_argument("--encoding", help="measure with a tiktoken encoding instead of UTF-8 bytes")
    scan.add_argument("--net-positive", action="store_true", help="keep only edits that pay for their macro definitions")
    scan.add_argument("--only-rule", metavar="NAME", action="append", default=[],
                      help="limit rewrites to named rules from the scan report (repeatable)")
    scan.add_argument("--macro", metavar="PACKAGE::MACRO", action="append", default=[],
                      help="verify rewrites using a locked macro template")
    scan.add_argument("--locked", action="store_true", help="discover macro templates in installed locked exports")
    scan.add_argument("--installed-only", action="store_true", help="skip suggestions for headers outside the include paths and lock")
    scan.add_argument("--suggest-imports", action="store_true", help="suggest missing sparse macro imports without installing them")
    scan.add_argument("--check-registry", action="store_true",
                      help="check suggested imports against project pins and emit a JSON report")
    scan.add_argument("--local", action="store_true", help="use project macro templates already visible to the source")
    scan.add_argument("--comments", action="store_true", help="allow rewrites that retain ordinary inline instruction comments")
    scan.add_argument("--api-check", action="store_true", help="compare generated API contracts before a rewrite")
    scan.add_argument("--asff-check", action="store_true", help="run ASFF on the proposed assembly units before writing")
    scan.add_argument("--compact-includes", action="store_true",
                      help="group exact sets of sparse includes using installed projection headers")
    scan.add_argument("--skip-failed", action="store_true", help="apply independent rewrites that pass verification")
    scan.add_argument("--stack", action="store_true", help="group register saves and restores")
    scan.add_argument("--args", action="store_true", help="group sequential SysV argument register copies")
    scan.add_argument("--clear", action="store_true", help="group consecutive qword stores of zero")
    scan.add_argument("--strings", action="store_true", help="group labeled strings with a GAS .irp")
    scan.add_argument("--tables", action="store_true", help="group symbol tables with a GAS .irp")
    scan.add_argument("--data-runs", action="store_true",
                      help="pack consecutive integer data directives of the same width")
    scan.add_argument("--cfi-runs", action="store_true",
                      help="group repeated stack unwind directives into local GAS macros")
    scan.add_argument("--repeat-data", action="store_true",
                      help="reuse exact repeated read-only integer tables through local GAS macros")
    scan.add_argument("--globals", action="store_true", help="group ELF function exports into GAS .globl lists")
    scan.add_argument("--rust-call-aliases", action="store_true",
                      help="shorten repeated calls to local Rust symbols in generated GAS")
    scan.add_argument("--rust-declarations", action="store_true",
                      help="group repeated Rust function declarations with GAS macros")
    scan.add_argument("--shared-compiler-macros", action="store_true",
                      help="replace identical compiler macros in .s files with verified locked sparse includes")
    scan.add_argument("--cases", action="store_true", help="group equality branches that jump to different targets")
    scan.add_argument("--tail-jumps", action="store_true", help="group annotated COMDAT tail wrappers")
    scan.add_argument("--discover", type=int, metavar="N", help="report up to N recurring instruction templates")
    scan.add_argument("--min-instructions", type=int, choices=(2, 3, 4, 5),
                      help="set the minimum size of discovered templates")
    scan.add_argument("--vary-registers", action="store_true", help="group templates with renamed registers")
    scan.add_argument("--vary-targets", action="store_true", help="group templates with renamed local branch targets")
    scan.add_argument("--vary-immediates", action="store_true", help="group templates with varying literal immediates")
    scan.add_argument("--unmatched", action="store_true", help="skip discovery sequences covered by known macro matches")
    scan.add_argument("--cross-project", action="store_true", help="discover templates shared across ASMR projects")
    callers = scan.add_mutually_exclusive_group()
    callers.add_argument("--unit", action="append", default=[],
                         help="verify one staged header through a GAS source that includes it")
    callers.add_argument("--callers", action="store_true",
                         help="verify staged headers through their tracked assembly callers")
    scan.add_argument("-I", dest="includes", action="append", default=[])
    opts = parser.parse_args()
    if opts.mode == "plan" and opts.standalone and (not opts.compare or opts.prefer_locked):
        parser.error("plan --standalone requires --compare and cannot use --prefer-locked")
    if opts.mode == "scan" and opts.workspace is not None and opts.unit:
        parser.error("scan --workspace cannot be combined with --unit")
    if opts.mode == "scan" and opts.source_only and opts.workspace is None:
        parser.error("scan --source-only requires --workspace")
    if opts.mode == "scan" and opts.skip_failed and not opts.apply:
        parser.error("scan --skip-failed requires --apply")
    if opts.mode == "scan" and opts.suggest_imports and (opts.apply or opts.installed_only):
        parser.error("scan --suggest-imports previews macros outside the installed set")
    if opts.mode == "scan" and opts.check_registry and not opts.suggest_imports:
        parser.error("scan --check-registry requires --suggest-imports")
    if opts.mode == "scan":
        opts.json |= opts.check_registry
        if opts.discover is not None and (opts.discover < 1 or opts.apply):
            parser.error("scan --discover requires a positive count and is read-only")
        if opts.discover is None and any((opts.min_instructions, opts.vary_registers, opts.vary_targets,
                                          opts.vary_immediates,
                                          opts.unmatched, opts.cross_project)):
            parser.error("scan discovery filters require --discover N")
    if opts.mode == "upgrade" and opts.add_exports and (opts.to is None or opts.package is None):
        parser.error("upgrade --add requires a package and --to VERSION")
    if opts.mode == "upgrade" and (opts.json or opts.brief) and not opts.dry_run:
        parser.error(f"upgrade {'--brief' if opts.brief else '--json'} requires --dry-run")
    if opts.mode == "match":
        project_input = any((opts.headers, opts.sources, opts.workspace))
        macro_input = bool(opts.macros) or opts.macro_templates
        function_input = bool(opts.functions) or (project_input and not opts.macro_templates)
        if opts.macro_templates and opts.workspace is None:
            raise Error("--macro-templates requires --workspace")
        if opts.cross_project and not project_input:
            raise Error("--cross-project requires --sources, --headers or --workspace")
        if opts.external_only and not project_input:
            raise Error("--external-only requires --sources, --headers or --workspace")
        if opts.skip_unassemblable and (not project_input or not function_input):
            raise Error("--skip-unassemblable requires workspace, source or header function matching")
        if opts.ignore_param_names and not macro_input:
            raise Error("--ignore-param-names requires --macros or --workspace --macro-templates")
        if opts.macro_deps and not macro_input:
            raise Error("--macro-deps requires --macros or --workspace --macro-templates")
        if opts.extern_relocs and not function_input:
            raise Error("--extern-relocs requires function inputs")
        if opts.rodata and not function_input:
            raise Error("--rodata requires function inputs")
        if opts.symbol_ranges and (not function_input or opts.private_relocs):
            raise Error("--symbol-ranges requires function inputs without --private-relocs")
        if opts.private_relocs and (not function_input or opts.extern_relocs or opts.rodata):
            raise Error("--private-relocs requires function inputs and selects its own matching mode")
        if opts.support and (not opts.private_relocs or opts.functions is None):
            raise Error("--support requires --functions --private-relocs")
        if len(opts.support) >= PRIVATE_OBJECT_COUNT:
            raise Error(f"private matching accepts up to {PRIVATE_OBJECT_COUNT - 1} support objects")
        if macro_input or function_input:
            skipped = [] if opts.skip_unassemblable else None
            paths = list(dict.fromkeys(opts.macros or opts.functions or opts.headers or opts.sources or ()))
            if len(paths) > 64:
                raise Error("batch matching accepts up to 64 input files")
            if opts.support and len(paths) != 1:
                raise Error("--support requires a single --functions input")
            projects = None
            if macro_input:
                if opts.macro_deps:
                    index_name = "macro-deps-params" if opts.ignore_param_names else "macro-deps"
                else:
                    index_name = "macro-params" if opts.ignore_param_names else "macros"
                if opts.macro_templates:
                    inputs, projects = match_workspace_macros(opts.workspace, opts.ignore_param_names)
                else:
                    inputs = [(path, macro_fingerprints(match_input(path, METADATA_LIMIT), opts.ignore_param_names))
                              for path in paths]
            elif opts.headers:
                index_name = "code"
                inputs = [(path, found) for path in paths
                          if (found := match_header_project(path, opts, skipped)) is not None]
            elif opts.sources:
                index_name = "code"
                units = source_project_units(paths)
                if len(units) > 64:
                    raise Error("batch matching accepts up to 64 input files")
                inputs = match_source_units(units, opts, skipped)
            elif opts.workspace:
                index_name = "code"
                inputs = match_workspace(opts.workspace, opts, skipped)
            else:
                index_name = "code"
                inputs = [(path, match_function_input(match_input(path, CODE_OBJECT_LIMIT), opts)) for path in paths]
            if (opts.cross_project or opts.external_only) and projects is None:
                projects = {str(path): path.resolve() if path.is_dir() else path.parent.parent for path, _ in inputs}
            owners = None
            if opts.external_only:
                owners_by_root = {root: read_toml(root / "asmr.toml")["package"]["name"]
                                  for root in set(projects.values())}
                owners = {path: owners_by_root[root] for path, root in projects.items()}
            matches = named_matches(inputs, opts.page, index_name, contracts=opts.contracts,
                                    projects=projects if opts.cross_project else None,
                                    workspace=opts.workspace is not None, owners=owners)
            if skipped is not None:
                matches["skipped"] = skipped
            sys.stdout.buffer.write(encode(matches))
            return
        sha = opts.sha256
        if opts.file is not None:
            if not opts.file.is_file():
                raise Error(f"expected a regular file: {opts.file}")
            with opts.file.open("rb") as stream:
                sha = hashlib.file_digest(stream, "sha256").hexdigest()
        elif opts.code is not None:
            sha = code_fingerprint(match_input(opts.code, CODE_OBJECT_LIMIT))
            if sha is None:
                raise Error("code matching requires one exported x86-64 function without relocations or data")
        index_name = "code" if opts.code is not None else "artifacts"
        sys.stdout.buffer.write(encode(Index().match_artifact(sha, opts.page, index_name,
                                                             contracts=opts.contracts)))
        return
    if opts.mode == "find":
        for pkg, candidates in sorted(Index().find(opts.symbol).items()):
            print(f"{pkg}::{opts.symbol}  {', '.join(sorted(candidates, key=version, reverse=True))}")
        return
    if opts.mode in ("search", "api"):
        if opts.mode == "search":
            result = Index().search(opts.terms, opts.page, opts.package, opts.kind, opts.contracts,
                                    exact=opts.exact, costs=opts.costs)
        else:
            lock = None
            if opts.locked:
                if not LOCK.is_file():
                    raise Error("no asmr.reuse.lock in the current directory")
                lock = json.loads(LOCK.read_bytes())
                if lock.get("registry") != registry():
                    raise Error("sparse lock belongs to a different ASMR registry")
            records = api_records(opts.exports, lock)
            if opts.brief:
                records = [api_brief(record) for record in records]
            result = records[0] if len(records) == 1 else records
        if opts.brief:
            sys.stdout.buffer.write(encode(result))
        else:
            print(json.dumps(result, indent=2))
        return
    if opts.mode == "scan":
        if opts.workspace is not None:
            files = opts.workspace
        else:
            paths = subprocess.check_output(["git", "diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z"])
            files = [os.fsdecode(p) for p in paths.split(b"\0") if p.endswith((b".s", b".inc"))]
            if files and subprocess.run(["git", "diff", "--quiet", "--", *files]).returncode != 0:
                raise Error("stage or revert unstaged edits to the selected assembly files first")
        if files:
            tool = os.environ.get("GAS_MACRO", "gas-macro")
            flags = ["--verify"]
            switches = ("workspace", "source_only", "json", "diff", "net_positive", "locked", "installed_only",
                        "local", "comments", "api_check", "asff_check", "compact_includes",
                        "skip_failed", "suggest_imports",
                        "stack", "args", "clear", "strings", "tables", "data_runs", "cfi_runs",
                        "repeat_data", "globals",
                        "rust_call_aliases", "rust_declarations", "shared_compiler_macros",
                        "cases", "tail_jumps", "callers", "vary_registers", "vary_targets", "vary_immediates",
                        "unmatched", "cross_project")
            flags.extend("--" + name.replace("_", "-") for name in switches if getattr(opts, name))
            for name in ("encoding", "discover", "min_instructions"):
                value = getattr(opts, name)
                if value is not None:
                    flags.extend(("--" + name.replace("_", "-"), str(value)))
            for macro in opts.macro:
                flags.extend(("--macro", macro))
            for rule in opts.only_rule:
                flags.extend(("--only-rule", rule))
            for path in opts.unit:
                flags.extend(("--unit", path))
            for path in opts.includes:
                flags.extend(("-I", path))
            env = os.environ
            if opts.api_check and asmr_executable and "ASMR_API" not in env:
                env = dict(env, ASMR_API=asmr_executable)
            command = [tool, "apply" if opts.apply else "scan", *flags, "--", *files]
            if opts.check_registry:
                scan = subprocess.run(command, env=env, stdout=subprocess.PIPE, check=False)
                if scan.returncode:
                    raise SystemExit(scan.returncode)
                report = json.loads(scan.stdout)
                report["registry_imports"] = check_suggested_imports(report, opts.workspace or [Path.cwd()])
                sys.stdout.buffer.write(encode(report))
                return
            raise SystemExit(subprocess.call(command, env=env))
        return
    require_target()
    if opts.mode == "plan" and opts.standalone:
        empty = {"versions": {}, "files": []}
        comparisons = compare_plans(Index(), empty, {}, approved_exports(), {}, opts.exports, cold=True)
        sys.stdout.buffer.write(encode(comparisons))
        return
    with project_lock():
        old = json.loads(LOCK.read_text()) if LOCK.exists() else {"roots": [], "versions": {}, "files": []}
        full = read_toml(FULL_LOCK).get("pkg", {})
        approved = approved_exports()
        if opts.mode == "sync" and opts.upgrade:
            opts.mode, opts.package = "upgrade", None
            opts.dry_run = opts.allow_api_change = opts.with_deps = False
            opts.to = None
        if opts.mode == "sync":
            if LOCK.exists():
                check_versions(old, full)
                if approved is not None:
                    check_approvals(old, approved)
                install(old, full)
            return
        if LOCK.exists():
            validate_sources(old)
        roots = {parse_spec(s)[0]: s for s in old["roots"]}
        pinned = dict(old["versions"])
        index = Index(prefer_locked=getattr(opts, "prefer_locked", False))
        if opts.mode == "plan" and opts.compare:
            sys.stdout.buffer.write(encode(compare_plans(index, old, full, approved, roots, opts.exports)))
            return
        if opts.mode in ("add", "plan"):
            add_roots(roots, pinned, opts.exports)
        if opts.mode == "remove":
            for spec in opts.exports:
                roots.pop(parse_spec(spec)[0], None)
        target_exports = []
        added_exports = []
        if opts.mode == "upgrade":
            target = identity(opts.package) if opts.package is not None else None
            if opts.with_deps and target is None:
                raise Error("--with-deps requires a named sparse dependency")
            scope = upgrade_scope(index, old, target) if opts.with_deps else {target}
            pinned = {k: v for k, v in pinned.items() if target is not None and k not in scope}
            if opts.to is not None:
                if target is None:
                    raise Error("--to requires a direct dependency package name")
                version(opts.to)
                target_exports = [entry for entry in roots if entry.split("::", 1)[0] == target]
                if not target_exports:
                    raise Error(f"{target} has no direct sparse dependency to pin")
                wanted = {f"{target}::{identity(symbol)}" for symbol in opts.add_exports}
                added_exports = sorted(wanted.difference(roots))
                target_exports.extend(added_exports)
                for entry in target_exports:
                    roots[entry] = f"{entry}@={opts.to}"
        pinned.update((k, v["version"]) for k, v in full.items())
        brief_preview = opts.mode == "upgrade" and getattr(opts, "brief", False)
        json_preview = opts.mode == "upgrade" and (brief_preview or getattr(opts, "json", False))
        resolver = Resolver(index, pinned, old, approved, locked_pins_only=opts.mode == "upgrade")
        try:
            new = resolver.plan(roots.values())
        except Conflict:
            if not target_exports or approved is not None:
                raise
            # Report every unavailable direct API after an exact upgrade fails.
            # The normal resolution path uses the same cached pin lookups.
            lost = [entry for entry in sorted(target_exports)
                    if next(index.candidates(target, entry.split("::", 1)[1], f"={opts.to}", None), None) is None]
            if not lost:
                raise
            missing = [{"package": target, "version": opts.to, "exports": lost}]
            if json_preview:
                return upgrade_preview({}, [], missing, opts.allow_api_change, brief=brief_preview)
            raise Error("Target release is missing requested APIs:\n  " + missing_exports_report(missing)) from None
        check_unchanged_releases(old, new)
        missing = removed_exports(index, new, pinned) if opts.mode == "upgrade" and approved is None else []
        if missing and not json_preview:
            raise Error("Newer releases are missing requested APIs:\n  " + missing_exports_report(missing))
        changes = api_upgrade_changes(index, old, new) if opts.mode in ("add", "upgrade") else []
        if opts.mode == "upgrade":
            updates = {package: {"from": old["versions"][package], "to": after}
                       for package, after in new["versions"].items()
                       if package in old["versions"] and old["versions"][package] != after}
            if json_preview:
                upgrade_preview(updates, changes, missing, opts.allow_api_change,
                                brief=brief_preview, added_exports=added_exports)
                return
        if changes:
            report = "\n  ".join(change.describe() for change in changes)
            if not opts.allow_api_change:
                raise Error(f"API review required:\n  {report}\n"
                            "After reviewing the changes, rerun with --allow-api-change.")
            print(f"Accepted API review items:\n  {report}", file=sys.stderr)
        if opts.mode == "upgrade":
            for package, update in sorted(updates.items()):
                print(f"{package}: {update['from']} → {update['to']}")
            if not updates:
                print("No dependency versions changed.")
            for entry in added_exports:
                print(f"{'Would add' if opts.dry_run else 'Adding'} {entry}@={opts.to}")
        if opts.mode == "plan" and opts.json:
            sys.stdout.buffer.write(encode(new))
        elif opts.mode == "plan" and opts.brief:
            sys.stdout.buffer.write(encode(describe(new, brief=True)))
        else:
            describe(new)
        if opts.mode != "plan" and not getattr(opts, "dry_run", False):
            install(new, full)
            atomic(LOCK, encode(new))

if __name__ == "__main__":
    try:
        executable = None
        if sys.argv[0] == "-c" and len(sys.argv) > 1 and sys.argv[1].startswith("/"):
            executable = sys.argv.pop(1)
        main(executable)
    except (Error, OSError, EOFError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        print(f"asmr-reuse: {exc}", file=sys.stderr)
        sys.exit(1)
