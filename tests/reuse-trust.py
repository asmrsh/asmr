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
