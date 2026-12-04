#!/usr/bin/env python3
"""Verify bounded parallel pin requests for a sparse dependency fan-out."""

import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from threading import Lock, Thread
import time


def digest(data):
    return hashlib.sha256(data).hexdigest()


def encode(value):
    return json.dumps(value).encode()


asmr = Path(sys.argv[1]).resolve()
responses = {}
leaf_pins = set()
version = "1.0.0"


def export(package, symbol, requires=()):
    record = encode({"kind": "alias", "files": [], "requires": requires, "description": package})
    pointer = digest(record)
    key = digest(f"{package}::{symbol}@{version}".encode())
    pin = f"/reuse/v1/pins/{key[:2]}/{key}.json"
    responses[pin] = encode({version: pointer})
    responses[f"/reuse/v1/packages/{package}/{version}/{pointer}.json"] = record
    return pin


requires = []
for number in range(12):
    package = f"leaf{number}"
    leaf_pins.add(export(package, "value"))
    requires.append((f"{package}::value", f"={version}"))
export("table", "rows", requires)


class Handler(BaseHTTPRequestHandler):
    lock = Lock()
    active = 0
    peak = 0
    requests = []

    def do_GET(self):
        with self.lock:
            self.requests.append(self.path)
        data = responses.get(self.path)
        if data is None:
            self.send_error(404)
            return
        if self.path in leaf_pins:
            with self.lock:
                Handler.active += 1
                Handler.peak = max(Handler.peak, Handler.active)
            try:
                time.sleep(0.04)
            finally:
                with self.lock:
                    Handler.active -= 1
        self.send_response(200)
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_):
        pass


with tempfile.TemporaryDirectory() as temp, ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    root = Path(temp)
    (root / "asmr.toml").write_text('[package]\nname="consumer"\nversion="1.0.0"\n')
    env = os.environ | {"ASMR_INDEX": f"http://127.0.0.1:{server.server_port}",
                        "XDG_CACHE_HOME": str(root / "cache")}
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        raw = subprocess.check_output([asmr, "reuse", "plan", "--json", "table::rows@=1.0.0"],
                                      cwd=root, env=env)
    finally:
        server.shutdown()
    plan = json.loads(raw)
    assert len(plan["records"]) == 13 and plan["files"] == [], plan
    assert sorted(Handler.requests) == sorted(responses), Handler.requests
    assert 3 <= Handler.peak <= 8, Handler.peak
    print(f"Resolved 12 exact transitive pins with {Handler.peak} concurrent requests and no artifact fetches.")
