#!/usr/bin/env python3
"""Exercise registry and artifact origin checks without downloading foreign fixtures."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from threading import Thread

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
