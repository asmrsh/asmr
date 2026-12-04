#!/usr/bin/env python3
"""Resolve, lock and fetch individual ASMR exports."""
import argparse
from collections.abc import Iterator
from concurrent.futures import ThreadPoolExecutor
import contextlib
from dataclasses import dataclass
import fcntl
import gzip
import hashlib
from io import BytesIO
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import tomllib
from urllib.error import HTTPError, URLError
from urllib.parse import urljoin, urlsplit
from urllib.request import HTTPRedirectHandler, build_opener, url2pathname

DEFAULT = "https://asmrsh.github.io/asmr-index"
SCHEMA = "reuse/v1"
LOCK = Path("asmr.reuse.lock")
FULL_LOCK = Path("asmr.lock")
STATE = Path(".asmr")
LIB = STATE / "lib/libasmr-reuse.a"
INC = STATE / "include/asmr-reuse"
IDENT = re.compile(r"[A-Za-z0-9_.-]+")
HASH = re.compile(r"[0-9a-f]{64}")
BUNDLE_LIMIT = 4 << 20

class Error(Exception):
    pass

class Missing(Error):
    pass

class Conflict(Error):
    pass

def digest(data):
    return hashlib.sha256(data).hexdigest()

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

def allows(value, rule):
    if not rule or rule == "*":
        return True
    if rule.startswith("="):
        return version(value) == version(rule[1:])
    if not rule.startswith("^") and rule.count(".") == 2:
        return version(value) == version(rule)
    start = version(rule.removeprefix("^"))
    actual = version(value)
    significant = next((i for i, n in enumerate(start) if n), 2)
    significant = min(significant, rule.count("."))
    return actual >= start and actual[:significant + 1] == start[:significant + 1]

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

def get(url, limit):
    if urlsplit(url).scheme not in ("https", "http", "file"):
        raise Error(f"unsupported URL {url}")
    if urlsplit(url).scheme == "file" and urlsplit(registry()).scheme != "file":
        raise Error("registry cannot reference a local file")
    try:
        with OPENER.open(url, timeout=25) as response:
            data = response.read(limit + 1)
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
    path = cache_path(key)
    try:
        return path.stat().st_size == size and digest(path.read_bytes()) == key
    except FileNotFoundError:
        return False

class Index:
    def __init__(self):
        self.base = registry() + "/"
        self.entries = {}
        self.exports = {}
        self.objects = {}
        self.qualified = None
        self.pins = {}
        self.pin_index = None

    def find(self, symbol):
        if symbol not in self.entries:
            self.entries[symbol] = json.loads(get(urljoin(self.base, index_file(symbol)), 4 << 20))
        return self.entries[symbol]

    def pinned_versions(self, package, symbol, exact):
        # Normalize numeric spellings just like allows(), including short exact rules.
        latest = exact == "latest"
        wanted = None if latest else version(exact)
        canonical = "latest" if latest else ".".join(map(str, wanted))
        key = digest(f"{identity(package)}::{identity(symbol)}@{canonical}".encode())
        if key in self.pins:
            return self.pins[key]
        try:
            data = get(urljoin(self.base, f"{SCHEMA}/pins/{key[:2]}/{key}.json"), 32 << 10)
        except Missing:
            if self.pin_index is None:
                try:
                    schema = get(urljoin(self.base, f"{SCHEMA}/pins/index.json"), 256)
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
            rows = json.loads(data)
            if (not isinstance(rows, dict) or not rows
                    or (len(rows) != 1 if latest else any(version(v) != wanted for v in rows))):
                raise Error("invalid exact-version index entry")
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
                data = get(urljoin(self.base, export_file(package, symbol)), 4 << 20)
            except Missing:
                if self.qualified is None:
                    try:
                        schema = get(urljoin(self.base, f"{SCHEMA}/exports/index.json"), 256)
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

    def candidates(self, package, symbol, rule, fixed):
        exact = fixed or exact_release(rule)
        primary = None
        if exact is None and self.pin_index is not False:
            latest = self.pinned_versions(package, symbol, "latest")
            if latest == {}:
                return
            if latest is not None:
                name, pointer = next(iter(latest.items()))
                if allows(name, rule):
                    primary = name
                    # Load the version history only if this candidate conflicts.
                    yield name, pointer
        available = self.versions(package, symbol, exact)
        for name in sorted(available, key=version, reverse=True):
            if name != primary and (not fixed or name == fixed) and allows(name, rule):
                yield name, available[name]

    def search(self, term, page, package=None):
        if page < 1:
            raise Error("search page must be positive")
        if term is None and package is None:
            raise Error("provide a search term or --package")
        query = identity(term).lower() if term is not None else ""
        if package is not None:
            query = f"{identity(package)}::{query}"
        key = digest(query.encode())
        path = f"{SCHEMA}/search/{key[:2]}/{key}/{page}.json"
        return json.loads(get(urljoin(self.base, path), 32 << 10))

    def api(self, spec):
        entry, rule = parse_spec(spec)
        package, symbol = entry.split("::")
        candidates = self.versions(package, symbol, exact_release(rule) if rule else "latest")
        selected = max((v for v in candidates if allows(v, rule)), key=version, default=None)
        if selected is None:
            raise Error(f"no published API for {spec}")
        record = self.object(package, selected, candidates[selected])
        files = record["files"]
        kind = ("macro" if files[0]["kind"] == "inc" else "object") if files else "alias"
        return {"export": entry, "version": selected, "kind": kind, **record}

    def object(self, package, selected, key):
        cache_key = (package, selected, key)
        if cache_key not in self.objects:
            path = f"{SCHEMA}/packages/{identity(package)}/{identity(selected)}/{key}.json"
            if not HASH.fullmatch(key):
                raise Error("invalid object metadata hash")
            data = get(urljoin(self.base, path), 1 << 20)
            if digest(data) != key:
                raise Error(f"metadata SHA-256 mismatch for {package}@{selected}")
            self.objects[cache_key] = json.loads(data)
        return self.objects[cache_key]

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
    def __init__(self, index, pinned):
        self.index = index
        self.pinned = pinned

    def visit(self, pending):
        versions, files, seen = {}, {}, {}
        bundle_indices = {}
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
                choices = self.index.candidates(package, symbol, rule, fixed)
                choice = next(choices, None)
                if choice is None:
                    problem = Conflict(f"{via}: no independently published object for {entry}@{fixed or rule or '*'}")
                    continue
                if not fixed:
                    alternatives.append(Alternatives(entry, package, choices, pending, len(undo)))

            selected, pointer = choice
            # Integrity errors are fatal. Only dependency conflicts can try another version.
            meta = self.index.object(package, selected, pointer)
            if "bundle_index" in meta:
                key = (package, selected)
                bundle_pointer = meta["bundle_index"]
                if bundle_indices.get(key, bundle_pointer) != bundle_pointer:
                    raise Error(f"conflicting bundle indexes for {package}@{selected}")
                remember(bundle_indices, key, bundle_pointer)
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
        return versions, files, bundle_indices, seen

    def plan(self, roots):
        pending = prepend([(*parse_spec(s), "project") for s in roots])
        versions, files, bundle_indices, records = self.visit(pending)
        lock = {"schema": 1, "registry": registry(), "roots": sorted(set(roots)),
                "versions": versions, "records": dict(sorted(records.items())),
                "files": [files[k] for k in sorted(files)]}
        groups = {}
        for file in lock["files"]:
            if file["kind"] == "o":
                groups.setdefault(file["name"].split("::", 1)[0], set()).add(file["sha256"])
        bundles = []
        for (package, selected), pointer in sorted(bundle_indices.items()):
            members = groups.get(package, set())
            if len(members) < 2:
                continue
            bundle = self.index.object(package, selected, pointer)["bundle"]
            if set(bundle_members(bundle)) <= members:
                bundles.append({**bundle, "package": package})
        if bundles:
            lock["bundles"] = bundles
        validate_sources(lock)
        return lock

def check_unchanged_releases(old, new):
    unchanged = {k for k, v in old["versions"].items() if v == new["versions"].get(k)}
    previous = old.get("records", {})
    for export, pointer in new["records"].items():
        package = export.split("::", 1)[0]
        if package in unchanged and previous.get(export, pointer) != pointer:
            raise Error(f"registry changed locked sparse metadata: {export}@{new['versions'][package]}")

    # Locks created before records were stored still pin overlapping artifact bytes.
    def artifacts(lock):
        return {(file["kind"], file["name"]): (file["sha256"], file["size"]) for file in lock["files"]}

    earlier = artifacts(old)
    for key, fingerprint in artifacts(new).items():
        kind, name = key
        package = name.split("::" if kind == "o" else "/", 1)[0]
        if package in unchanged and earlier.get(key, fingerprint) != fingerprint:
            raise Error(f"registry changed locked sparse artifact: {name}@{new['versions'][package]}")

def check_versions(lock, full):
    for name, selected in lock["versions"].items():
        installed = full.get(name, {}).get("version")
        if installed and installed != selected:
            raise Error(f"{name}: asmr.lock uses {installed}, asmr.reuse.lock uses {selected}")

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
    objects = {}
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
        if kind == "o":
            objects[package, file["sha256"]] = file["size"]
    packages = set()
    for bundle in lock.get("bundles", []):
        package = identity(bundle["package"])
        selected = identity(lock["versions"][package])
        members = bundle_members(bundle)
        if package in packages or any((package, key) not in objects for key in members):
            raise Error(f"invalid bundle membership for {package}@{selected}")
        validate_transfer(base, package, selected, bundle, f"reuse-{bundle['sha256']}.pack.gz")
        if bundle["size"] > BUNDLE_LIMIT or sum(objects[package, key] for key in members) > BUNDLE_LIMIT:
            raise Error(f"bundle exceeds the size limit for {package}@{selected}")
        packages.add(package)

def transfer(file):
    return file.get("gzip", file)

def choose_transfers(lock, artifacts):
    missing = {key for key, file in artifacts.items() if not cached(key, file["size"])}
    individual = set(missing)
    bundles = []
    for bundle in lock.get("bundles", []):
        covered = individual.intersection(bundle["members"])
        if bundle["size"] < sum(transfer(artifacts[key])["size"] for key in covered):
            bundles.append(bundle)
            individual.difference_update(covered)
    return missing, individual, bundles


def describe(lock):
    artifacts = {f["sha256"]: f for f in lock["files"]}
    missing, individual, bundles = choose_transfers(lock, artifacts)
    for file in lock["files"]:
        key = file["sha256"]
        status = "fetch" if key in individual else ("bundled" if key in missing else "cached")
        print(f"{status:6} {transfer(file)['size']:8} {file['name']}")
    for bundle in bundles:
        print(f"bundle {bundle['size']:8} {bundle['package']}")
    size = sum(transfer(artifacts[key])["size"] for key in individual) + sum(b["size"] for b in bundles)
    print(f"{len(missing)} objects, {size} implementation bytes to download")


def download(wire, name):
    data = get(wire["url"], wire["size"])
    if len(data) != wire["size"] or digest(data) != wire["sha256"]:
        raise Error(f"transfer size or SHA-256 mismatch for {name}")
    return data


def fetch(file):
    key, size = file["sha256"], file["size"]
    path = cache_path(key)
    if not cached(key, size):
        data = download(transfer(file), file["name"])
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


def install(lock):
    validate_sources(lock)
    archive_inputs = {}
    includes = {}
    artifacts = {f["sha256"]: f for f in lock["files"]}
    _, individual, bundles = choose_transfers(lock, artifacts)
    with ThreadPoolExecutor(max_workers=8) as pool:
        jobs = [pool.submit(fetch_bundle, bundle, artifacts) for bundle in bundles]
        jobs.extend(pool.submit(fetch, artifacts[key]) for key in sorted(individual))
        for job in jobs:
            job.result()
    for file in lock["files"]:
        source = cache_path(file["sha256"])
        if file["kind"] == "o":
            archive_inputs[file["sha256"]] = source
        elif file["kind"] == "inc":
            package, macro = file["name"].split("/")
            includes[INC / identity(package) / (identity(macro) + ".inc")] = source
        else:
            raise Error(f"unsupported artifact kind {file['kind']}")
    STATE.mkdir(exist_ok=True)
    marker = STATE / "reuse-installed.json"
    current_archive = digest(LIB.read_bytes()) if LIB.is_file() else ""
    expected = digest(encode(lock)) + " " + current_archive
    if marker.exists() and marker.read_text() == expected and all(
        dest.exists() and dest.read_bytes() == source.read_bytes() for dest, source in includes.items()
    ) and (not archive_inputs or LIB.is_file()):
        return
    with tempfile.TemporaryDirectory(dir=STATE) as scratch:
        temp = Path(scratch)
        if archive_inputs:
            inputs = []
            for key, source in sorted(archive_inputs.items()):
                obj = temp / (key + ".o")
                shutil.copyfile(source, obj)
                inputs.append(obj)
            archive = temp / LIB.name
            subprocess.run(["ar", "rcsD", archive, *inputs], check=True)
            LIB.parent.mkdir(exist_ok=True)
            archive.replace(LIB)
        else:
            LIB.unlink(missing_ok=True)
        for dest, source in includes.items():
            atomic(dest, source.read_bytes())
        for old in INC.glob("*/*.inc"):
            if old not in includes:
                old.unlink()
        archive_hash = digest(LIB.read_bytes()) if LIB.is_file() else ""
        atomic(marker, (digest(encode(lock)) + " " + archive_hash).encode())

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

def main():
    parser = argparse.ArgumentParser(prog="asmr reuse", description=__doc__)
    commands = parser.add_subparsers(dest="mode", required=True)
    commands.add_parser("find").add_argument("symbol")
    commands.add_parser("api").add_argument("export")
    search = commands.add_parser("search", help="find API names by start or underscore-separated word")
    search.add_argument("term", nargs="?")
    search.add_argument("--package", help="scope a search or list the package’s published exports")
    search.add_argument("--page", type=int, default=1)
    for command in ("plan", "add", "remove"):
        commands.add_parser(command).add_argument("exports", nargs="+")
    commands.add_parser("sync").add_argument("--upgrade", action="store_true")
    commands.add_parser("upgrade").add_argument("package", nargs="?")
    scan = commands.add_parser("scan")
    scan.add_argument("--staged", action="store_true", required=True)
    scan.add_argument("--apply", action="store_true")
    scan.add_argument("-I", dest="includes", action="append", default=[])
    opts = parser.parse_args()
    if opts.mode == "find":
        for pkg, candidates in sorted(Index().find(opts.symbol).items()):
            print(f"{pkg}::{opts.symbol}  {', '.join(sorted(candidates, key=version, reverse=True))}")
        return
    if opts.mode == "search":
        print(json.dumps(Index().search(opts.term, opts.page, opts.package), indent=2))
        return
    if opts.mode == "api":
        print(json.dumps(Index().api(opts.export), indent=2))
        return
    if opts.mode == "scan":
        paths = subprocess.check_output(["git", "diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z"])
        files = [os.fsdecode(p) for p in paths.split(b"\0") if p.endswith((b".s", b".inc"))]
        if files:
            if subprocess.run(["git", "diff", "--quiet", "--", *files]).returncode != 0:
                raise Error("stage or revert unstaged edits to the selected assembly files first")
            tool = os.environ.get("GAS_MACRO", "gas-macro")
            raise SystemExit(subprocess.call([tool, "apply" if opts.apply else "scan",
                                              "--verify", *[x for path in opts.includes for x in ("-I", path)], "--", *files]))
        return
    require_target()
    with project_lock():
        old = json.loads(LOCK.read_text()) if LOCK.exists() else {"roots": [], "versions": {}, "files": []}
        full = read_toml(FULL_LOCK).get("pkg", {})
        if opts.mode == "sync" and opts.upgrade:
            opts.mode, opts.package = "upgrade", None
        if opts.mode == "sync":
            if LOCK.exists():
                check_versions(old, full)
                install(old)
            return
        if LOCK.exists():
            validate_sources(old)
        roots = {parse_spec(s)[0]: s for s in old["roots"]}
        pinned = dict(old["versions"])
        if opts.mode in ("add", "plan"):
            requested = {parse_spec(s)[0]: s for s in opts.exports}
            roots.update(requested)
            for spec in requested.values():
                entry, rule = parse_spec(spec)
                package = entry.split("::")[0]
                if package in pinned and not allows(pinned[package], rule):
                    del pinned[package]
        if opts.mode == "remove":
            for spec in opts.exports:
                roots.pop(parse_spec(spec)[0], None)
        if opts.mode == "upgrade":
            pinned = {k: v for k, v in pinned.items() if opts.package and k != opts.package}
        pinned.update((k, v["version"]) for k, v in full.items())
        new = Resolver(Index(), pinned).plan(roots.values())
        check_unchanged_releases(old, new)
        describe(new)
        if opts.mode != "plan":
            install(new)
            atomic(LOCK, encode(new))

if __name__ == "__main__":
    try:
        main()
    except (Error, OSError, EOFError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        print(f"asmr-reuse: {exc}", file=sys.stderr)
        sys.exit(1)
