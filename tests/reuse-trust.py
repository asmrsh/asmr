#!/usr/bin/env python3
"""Exercise registry and artifact origin checks without downloading foreign fixtures."""
from functools import partial
from http.server import BaseHTTPRequestHandler, SimpleHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
from threading import Lock, Thread
import time
from unittest.mock import patch

asmr = Path(sys.argv[1]).resolve()

class Handler(BaseHTTPRequestHandler):
    requests = []

    def do_GET(self):
        self.requests.append(self.path)
        self.send_response(302)
        self.send_header("Location", f"http://localhost:{self.server.server_port}/foreign")
        self.end_headers()

    def log_message(self, *_):
        pass

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    registry = (root / "index").as_uri()
    locked = {
        "schema": 1, "registry": registry, "roots": ["demo::hello"],
        "versions": {"demo": "1.0.0"}, "files": [],
    }
    (root / "asmr.toml").write_text('[package]\nname="trust-test"\nversion="0.1.0"\n')
    lock = root / "asmr.reuse.lock"

    def reject(index, error, *args):
        env = os.environ | {"ASMR_INDEX": index, "XDG_CACHE_HOME": str(root / "cache")}
        result = subprocess.run([asmr, "reuse", *args], cwd=root, env=env, capture_output=True, text=True)
        assert result.returncode and error in result.stderr, result

    lock.write_text(json.dumps(locked))
    reject((root / "different").as_uri(), "different ASMR registry", "sync")

    digest = hashlib.sha256(b"fixture").hexdigest()
    locked["files"] = [{
        "kind": "o", "name": "demo::hello", "size": 7, "sha256": digest,
        "url": (root / "outside" / "unrelated.o").as_uri(),
    }]
    lock.write_text(json.dumps(locked))
    reject(registry, "outside the local registry", "sync")
    canonical = "https://asmrsh.github.io/asmr-index"
    locked["registry"] = canonical
    locked["files"][0]["url"] = (
        f"https://github.com/different-owner/demo/releases/download/v1.0.0/reuse-{digest}.o"
    )
    lock.write_text(json.dumps(locked))
    reject(canonical, "source does not match demo@1.0.0", "sync")

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            reject(f"http://127.0.0.1:{server.server_port}", "cross-origin registry redirect rejected",
                   "find", "hello")
            assert len(Handler.requests) == 1 and Handler.requests[0].endswith("/hello.json")
        finally:
            server.shutdown()
            thread.join()

print("registry mismatch, foreign artifacts and cross-origin redirect rejected")

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    index = root / "index"
    shard = index / "de/mo/demo"
    shard.parent.mkdir(parents=True)
    (root / "asmr.toml").write_text(
        '[package]\nname="trust-test"\nversion="0.1.0"\n[dependencies]\ndemo="^1"\n'
    )
    lock = root / "asmr.lock"
    digest = "a" * 64
    trusted = "https://github.com/asmrsh/demo/releases/download/v1.0.0/demo-1.0.0.tar.gz"
    foreign = trusted.replace("/asmrsh/", "/outside/")
    cached = root / "home/.cache/asmr/cas" / digest / "verified-v2/include/demo"
    cached.mkdir(parents=True)
    (cached / "demo.inc").write_text("# cache fixture\n")
    projected = root / ".asmr/include/demo/demo.inc"

    def native(base, *args):
        env = os.environ | {"ASMR_INDEX": base, "HOME": str(root / "home")}
        return subprocess.run([asmr, *args], cwd=root, env=env, capture_output=True, text=True)

    def write_lock(url):
        lock.write_text(
            f'asmr_lock_version = 2\n[pkg.demo]\nversion="1.0.0"\ndl="{url}"\ncksum="{digest}"\n'
        )

    for url in (foreign, trusted.replace("v1.0.0", "v2.0.0"), "--help", (root / "local").as_uri()):
        write_lock(url)
        before = lock.read_bytes()
        result = native(canonical + "/", "sync")
        assert result.returncode and "configured registry policy" in result.stderr, result
        assert lock.read_bytes() == before and not projected.exists()
    for url in (trusted, trusted.replace(".tar.gz", "-x86_64-linux.tar.gz")):
        write_lock(url)
        result = native(canonical, "sync")
        assert not result.returncode and projected.read_text() == "# cache fixture\n", result

    write_lock(trusted)
    before = lock.read_bytes()
    for url, checksum in ((foreign, digest), (trusted, "b" * 64)):
        shard.write_text(json.dumps({"name": "demo", "vers": "1.0.0", "dl": url, "cksum": checksum}))
        result = native(index.as_uri(), "upgrade", "demo")
        assert result.returncode and "changed the source or SHA-256" in result.stderr, result
        assert lock.read_bytes() == before and projected.read_text() == "# cache fixture\n"

    shard.write_text(json.dumps({"name": "demo", "vers": "1.0.0", "dl": trusted, "cksum": digest,
                                 "deps": {"untrusted-new-dependency": "^1"}}))
    result = native(index.as_uri(), "upgrade", "demo")
    assert not result.returncode and "untrusted-new-dependency" not in lock.read_text(), result

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        Handler.requests.clear()
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            result = native(f"http://127.0.0.1:{server.server_port}", "upgrade", "demo")
            assert result.returncode, result
            assert Handler.requests == ["/de/mo/demo"], Handler.requests
        finally:
            server.shutdown()
            thread.join()

print("Native package identities and same-version pins verified before cache or download.")


class SparseRegistry(SimpleHTTPRequestHandler):
    requests = []
    observe_pins = False
    pending_pins = 0
    peak_pins = 0
    observation = Lock()

    def do_GET(self):
        self.requests.append(self.path)
        if self.observe_pins and "/pins/" in self.path:
            with self.observation:
                SparseRegistry.pending_pins += 1
                SparseRegistry.peak_pins = max(self.peak_pins, self.pending_pins)
            try:
                time.sleep(0.06)
                super().do_GET()
            finally:
                with self.observation:
                    SparseRegistry.pending_pins -= 1
            return
        super().do_GET()

    def log_message(self, *_):
        pass


with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    index = root / "index"
    trust = root / "asmr.reuse.trust.toml"
    lock = root / "asmr.reuse.lock"
    (root / "asmr.toml").write_text('[package]\nname="approve-test"\nversion="0.1.0"\n')

    def publish(package, release, requires, latest=True):
        content = json.dumps({"files": [], "requires": requires}).encode()
        fingerprint = hashlib.sha256(content).hexdigest()
        path = f"/reuse/v1/packages/{package}/{release}/{fingerprint}.json"
        record = index / path[1:]
        record.parent.mkdir(parents=True, exist_ok=True)
        record.write_bytes(content)
        for version in (release, "latest") if latest else (release,):
            key = hashlib.sha256(f"{package}::api@{version}".encode()).hexdigest()
            pointer = index / f"reuse/v1/pins/{key[:2]}/{key}.json"
            pointer.parent.mkdir(parents=True, exist_ok=True)
            pointer.write_text(json.dumps({release: fingerprint}))
        return fingerprint, path

    child, child_path = publish("child", "1.0.0", [])
    main, main_path = publish("main", "1.0.0", [["child::api", "=1.0.0"]])
    _, newer = publish("main", "2.0.0", [["imposter::api", "=1.0.0"]])

    with ThreadingHTTPServer(("127.0.0.1", 0), partial(SparseRegistry, directory=index)) as server:
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            base = f"http://127.0.0.1:{server.server_port}"
            env = os.environ | {"ASMR_INDEX": base, "XDG_CACHE_HOME": str(root / "cache")}

            def run(*args, cwd=root):
                SparseRegistry.requests.clear()
                return subprocess.run([asmr, "reuse", *args], cwd=cwd, env=env,
                                      capture_output=True, text=True)

            def approve(include_child):
                trust.write_text(f'registry = "{base}"\n[exports."main::api"]\n"1.0.0" = "{main}"\n'
                                 + (f'[exports."child::api"]\n"1.0.0" = "{child}"\n' if include_child else ""))

            approve(False)
            result = run("add", "main::api")
            assert result.returncode and "no approved and published sparse release for child::api" in result.stderr, result
            assert len(SparseRegistry.requests) == 2 and SparseRegistry.requests[-1] == main_path
            assert not lock.exists()

            approve(True)
            result = run("plan", "--json", "main::api")
            planned = json.loads(result.stdout)
            assert planned["records"] == {"main::api": main, "child::api": child}
            assert len(SparseRegistry.requests) == 3 and SparseRegistry.requests[-1] == child_path
            assert main_path not in SparseRegistry.requests
            assert newer not in SparseRegistry.requests and not lock.exists()
            assert run("add", "main::api").returncode == 0
            assert len(SparseRegistry.requests) == 2 and all("/pins/" in path for path in SparseRegistry.requests)
            assert json.loads(lock.read_bytes()) == planned
            assert run("sync").returncode == 0 and not SparseRegistry.requests

            locked_bytes = lock.read_bytes()
            result = run("upgrade", "main", "--to", "2.0.0", "--dry-run", "--json")
            assert result.returncode and "no approved and published sparse release" in result.stderr, result
            assert not result.stdout and not SparseRegistry.requests, result
            assert lock.read_bytes() == locked_bytes

            invalid_files = planned | {"files": [{
                "kind": "inc", "name": "main/unapproved", "size": 7,
                "sha256": hashlib.sha256(b"fixture").hexdigest(),
                "url": f"{base}/assets/main/unapproved.inc",
            }]}
            lock.write_text(json.dumps(invalid_files))
            result = run("sync")
            assert result.returncode and "files do not match the approved dependency closure" in result.stderr, result
            assert not SparseRegistry.requests and json.loads(lock.read_bytes()) == invalid_files
            assert not (root / ".asmr/include/asmr-reuse/main/unapproved.inc").exists()

            missing_child = planned | {"records": {"main::api": main}, "versions": {"main": "1.0.0"}}
            lock.write_text(json.dumps(missing_child))
            result = run("sync")
            assert result.returncode and "missing a required export: child::api" in result.stderr, result
            assert not SparseRegistry.requests and json.loads(lock.read_bytes()) == missing_child

            lock.write_text(json.dumps(planned))
            cached_child = root / "cache/asmr/reuse/metadata" / child[:2] / child
            cached_child.write_bytes(b"damaged approved record")
            result = run("sync")
            assert result.returncode == 0 and SparseRegistry.requests == [child_path], result
            assert hashlib.sha256(cached_child.read_bytes()).hexdigest() == child

            lookup = run("api", "--locked", "--brief", "main::api", "child::api")
            assert lookup.returncode == 0 and not SparseRegistry.requests, lookup
            assert [item["version"] for item in json.loads(lookup.stdout)] == ["1.0.0", "1.0.0"]

            # Cache repair must neither follow a symlink nor block on a FIFO.
            origin = index / child_path.lstrip("/")
            original = origin.read_bytes()
            saved_lock = lock.read_bytes()
            for make_entry in (lambda: cached_child.symlink_to(origin),
                               lambda: os.mkfifo(cached_child)):
                cached_child.unlink()
                make_entry()
                SparseRegistry.requests.clear()
                lookup = subprocess.run(
                    [asmr, "reuse", "api", "--locked", "--brief", "child::api"],
                    cwd=root, env=env, capture_output=True, text=True, timeout=10,
                )
                assert lookup.returncode == 0 and SparseRegistry.requests == [child_path], lookup
                assert not cached_child.is_symlink() and cached_child.is_file()
                assert cached_child.read_bytes() == origin.read_bytes() == original
                assert lock.read_bytes() == saved_lock

            lookup = run("api", "--locked", "main::api@=2.0.0")
            assert lookup.returncode and "locked at 1.0.0" in lookup.stderr and not SparseRegistry.requests
            lookup = run("api", "--locked", "imposter::api")
            assert lookup.returncode and "no API record" in lookup.stderr and not SparseRegistry.requests

            approve(False)
            result = run("sync")
            assert result.returncode and "sparse metadata is not approved: child::api" in result.stderr
            assert not SparseRegistry.requests

            approve(True)
            _, changed = publish("main", "1.0.0", [["imposter::api", "=1.0.0"]], latest=False)
            result = run("upgrade")
            assert result.returncode and "registry changed approved sparse metadata" in result.stderr, result
            assert len(SparseRegistry.requests) == 1 and changed not in SparseRegistry.requests

            trust.unlink()
            extra, extra_path = publish("extra", "1.0.0", [["child::api", "^1"]])
            extra_pin = hashlib.sha256(b"extra::api@latest").hexdigest()
            extra_requests = [f"/reuse/v1/pins/{extra_pin[:2]}/{extra_pin}.json", extra_path]
            result = run("add", "--prefer-locked", "extra::api")
            assert result.returncode == 0 and SparseRegistry.requests == extra_requests, result
            combined = json.loads(lock.read_bytes())
            assert combined["records"] == {**planned["records"], "extra::api": extra}
            result = run("remove", "--prefer-locked", "extra::api")
            assert result.returncode == 0 and not SparseRegistry.requests, result
            assert json.loads(lock.read_bytes()) == planned

            metadata = root / "cache/asmr/reuse/metadata" / child[:2] / child
            publish("main", "1.0.0", [["child::api", "=1.0.0"]])
            metadata.write_bytes(b"corrupt cache entry")
            result = run("plan", "--json", "main::api")
            assert result.returncode == 0 and json.loads(result.stdout) == planned, result
            assert len(SparseRegistry.requests) == 3 and SparseRegistry.requests[-1] == child_path
            assert all("/pins/" in path for path in SparseRegistry.requests[:2])
            assert hashlib.sha256(metadata.read_bytes()).hexdigest() == child
            metadata.write_bytes(b"corrupt cache entry")
            result = run("plan", "--prefer-locked", "--json", "main::api")
            assert result.returncode == 0 and json.loads(result.stdout) == planned, result
            assert SparseRegistry.requests == [child_path], SparseRegistry.requests
            assert hashlib.sha256(metadata.read_bytes()).hexdigest() == child

            approve(False)
            result = run("plan", "--prefer-locked", "main::api")
            assert result.returncode and "no approved and published sparse release for child::api" in result.stderr
            assert not SparseRegistry.requests
            trust.unlink()

            _, changed = publish("child", "1.0.0", [["imposter::api", "=1.0.0"]])
            publish("main", "1.0.0", [["child::api", "=1.0.0"]])
            result = run("add", "main::api")
            assert result.returncode and "registry changed locked sparse metadata: child::api" in result.stderr, result
            assert len(SparseRegistry.requests) == 2 and all("/pins/" in path for path in SparseRegistry.requests)
            assert changed not in SparseRegistry.requests
            assert json.loads(lock.read_bytes()) == planned

            project = root / "many-pins"
            project.mkdir()
            (project / "asmr.toml").write_text((root / "asmr.toml").read_text())
            peers = [f"peer-{i}" for i in range(10)]
            for peer in peers:
                publish(peer, "1.0.0", [])
            roots = [f"{peer}::api" for peer in peers]
            assert run("add", *roots, cwd=project).returncode == 0
            saved_lock = (project / "asmr.reuse.lock").read_bytes()
            SparseRegistry.observe_pins = True
            result = run("plan", "--json", roots[-1], cwd=project)
            assert result.returncode == 0 and json.loads(result.stdout) == json.loads(saved_lock), result
            assert len(SparseRegistry.requests) == len(peers)
            assert all("/pins/" in path for path in SparseRegistry.requests)
            assert 1 < SparseRegistry.peak_pins <= 8, SparseRegistry.peak_pins

            _, changed = publish(peers[3], "1.0.0", [["imposter::api", "=1.0.0"]])
            result = run("add", roots[-1], cwd=project)
            assert result.returncode and f"registry changed locked sparse metadata: {roots[3]}" in result.stderr, result
            assert changed not in SparseRegistry.requests and (project / "asmr.reuse.lock").read_bytes() == saved_lock
            SparseRegistry.observe_pins = False
        finally:
            server.shutdown()
            worker.join()

print("Sparse approvals reject unreviewed transitive exports and changed pointers before any artifact fetch.")

with tempfile.TemporaryDirectory(prefix="asmr-cache-integrity-") as directory:
    root = Path(directory)
    index = root / "index"
    index.mkdir()
    env = {"ASMR_INDEX": index.as_uri(), "XDG_CACHE_HOME": str(root / "cache")}
    (root / "asmr.toml").write_text('[package]\nname="cache-consumer"\n')
    install = runpy.run_path(str(Path(__file__).resolve().parents[1] / "scripts/asmr-reuse"))["install"]
    reuse = install.__globals__

    def prepare(value):
        assembly = f".text\n.globl demo_call\ndemo_call:\n movl ${value}, %eax\n ret\n"
        obj = root / "sample.o"
        subprocess.run(["as", "-o", obj, "-"], input=assembly.encode(), check=True)
        files = []
        for kind, name, data in (("inc", "demo/value", f".equ VALUE, {value}\n".encode()),
                                 ("o", "demo::demo_call", obj.read_bytes())):
            key = hashlib.sha256(data).hexdigest()
            asset = index / f"{key}.{kind}"
            asset.write_bytes(data)
            path = reuse["cache_path"](key)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            files.append({"kind": kind, "name": name, "sha256": key, "size": len(data), "url": asset.as_uri()})
        return {"schema": 1, "registry": index.as_uri(), "roots": [], "versions": {"demo": f"1.0.{value}"},
                "files": files}

    consumer = root / "asmr.reuse.lock"
    header = root / ".asmr/include/asmr-reuse/demo/value.inc"
    archive = root / ".asmr/lib/libasmr-reuse.a"
    marker = root / ".asmr/reuse-installed.json"
    with patch.dict(os.environ, env):
        old, new = prepare(1), prepare(2)
        consumer.write_text(json.dumps(old))
        subprocess.run([asmr, "reuse", "sync"], cwd=root, check=True)
        before = [path.read_bytes() for path in (consumer, header, archive, marker)]
        real_transfers = reuse["choose_transfers"]
        cache = reuse["cache_path"](new["files"][0]["sha256"])

        def damaged_after_check(lock, artifacts, **options):
            result = real_transfers(lock, artifacts, **options)
            assert result[0] == set(), result
            cache.write_bytes(b".equ VALUE, 9\n")
            return result

        prior = Path.cwd()
        try:
            os.chdir(root)
            with patch.dict(reuse, choose_transfers=damaged_after_check):
                try:
                    install(new, {})
                except reuse["Error"] as error:
                    assert "cached artifact changed during installation" in str(error), error
                else:
                    raise AssertionError("accepted a changed cache header")
            assert [path.read_bytes() for path in (consumer, header, archive, marker)] == before
        finally:
            os.chdir(prior)

        cache.unlink()
        cache.symlink_to(index / f'{new["files"][0]["sha256"]}.inc')
        consumer.write_text(json.dumps(new))
        subprocess.run([asmr, "reuse", "sync"], cwd=root, check=True)
        assert not cache.is_symlink() and header.read_text() == ".equ VALUE, 2\n"
        assert archive.read_bytes() != before[2]

print("A changed cache header leaves all projections intact, and sync rebuilds from a regular verified cache file.")
