#!/usr/bin/env python3
"""Verify bounded parallel metadata requests for a sparse dependency fan-out."""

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
leaf_records = set()
version = "1.0.0"


def export(package, symbol, requires=()):
    record = encode({"kind": "alias", "files": [], "requires": requires, "description": f"{package}::{symbol}"})
    pointer = digest(record)
    key = digest(f"{package}::{symbol}@{version}".encode())
    pin = f"/reuse/v1/pins/{key[:2]}/{key}.json"
    responses[pin] = encode({version: pointer})
    path = f"/reuse/v1/packages/{package}/{version}/{pointer}.json"
    responses[path] = record
    if package != "table":
        leaf_records.add(path)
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
    active_records = 0
    peak_records = 0
    requests = []

    def do_GET(self):
        with self.lock:
            self.requests.append(self.path)
        data = responses.get(self.path)
        if data is None:
            self.send_error(404)
            return
        if self.path in leaf_pins or self.path in leaf_records:
            record = self.path in leaf_records
            with self.lock:
                Handler.active += 1
                Handler.peak = max(Handler.peak, Handler.active)
                if record:
                    Handler.active_records += 1
                    Handler.peak_records = max(Handler.peak_records, Handler.active_records)
            try:
                time.sleep(0.04)
            finally:
                with self.lock:
                    Handler.active -= 1
                    if record:
                        Handler.active_records -= 1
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
        initial_responses = responses.copy()
        first = "table::rows@=1.0.0"
        second = "table::other@=1.0.0"
        export("table", "other", requires)
        missing = "table::missing@=1.0.0"
        comparison = json.loads(subprocess.check_output(
            [asmr, "reuse", "plan", "--compare", first, missing, second, first],
            cwd=root, env=env | {"XDG_CACHE_HOME": str(root / "comparison-cache")},
        ))
        assert [row["export"] for row in comparison] == [first, missing, second], comparison
        assert "no independently published object" in comparison[1]["conflict"], comparison
        assert comparison[0]["versions"] == comparison[2]["versions"]
        assert len(comparison[0]["versions"]) == 13 and comparison[0]["download_bytes"] == 0
        assert all(Handler.requests.count(path) == 1 for path in leaf_pins | leaf_records), Handler.requests
        assert not any(path.startswith("/assets/") for path in Handler.requests)
        assert not (root / "asmr.reuse.lock").exists()

        Handler.requests.clear()
        Handler.peak = Handler.peak_records = 0
        responses.clear()
        responses.update(initial_responses)
        raw = subprocess.check_output([asmr, "reuse", "plan", "--json", "table::rows@=1.0.0"],
                                      cwd=root, env=env)
        plan = json.loads(raw)
        assert len(plan["records"]) == 13 and plan["files"] == [], plan
        assert sorted(Handler.requests) == sorted(responses), Handler.requests
        assert 3 <= Handler.peak <= 8, Handler.peak
        assert 3 <= Handler.peak_records <= 8, Handler.peak_records
        print(f"Resolved 12 exact transitive pins with up to {Handler.peak_records} concurrent record requests.")

        # The first closure is already locked. Add another fan-out while
        # avoiding all registry reads for the old pins and their warm metadata.
        (root / "asmr.reuse.lock").write_bytes(raw)
        old_paths = set(responses)
        Handler.requests.clear()
        Handler.peak = 0
        Handler.peak_records = 0
        extra = []
        for number in range(12):
            symbol = f"extra{number:02}"
            leaf_pins.add(export("extra", symbol))
            extra.append((f"extra::{symbol}", f"={version}"))
        export("table", "extra", extra)
        raw_update = subprocess.check_output(
            [asmr, "reuse", "plan", "--json", "--prefer-locked", "table::extra@=1.0.0"],
            cwd=root, env=env,
        )
        update = json.loads(raw_update)
        assert len(update["records"]) == 26 and update["files"] == [], update
        assert all(update["records"][entry] == pointer for entry, pointer in plan["records"].items())
        assert sorted(Handler.requests) == sorted(set(responses) - old_paths), Handler.requests
        assert 3 <= Handler.peak <= 8, Handler.peak
        assert 3 <= Handler.peak_records <= 8, Handler.peak_records
        assert (root / "asmr.reuse.lock").read_bytes() == raw
        print(f"Resolved 12 new pins with {Handler.peak} concurrent requests and skipped all 26 old requests.")

        # A missing or corrupt record after a valid pin is an integrity
        # failure, rather than a missing export eligible for backtracking.
        pin = export("broken", "bad")
        leaf_pins.add(pin)
        leaf_pins.add(export("broken", "good"))
        export("table", "broken", [(f"broken::{name}", f"={version}") for name in ("bad", "good")])
        pointer = json.loads(responses[pin])[version]
        record_path = f"/reuse/v1/packages/broken/{version}/{pointer}.json"
        for payload, message in ((None, record_path), (b"{}", "metadata SHA-256 mismatch")):
            if payload is None:
                del responses[record_path]
            else:
                responses[record_path] = payload
            result = subprocess.run(
                [asmr, "reuse", "plan", "--json", "--prefer-locked", "table::broken@=1.0.0"],
                cwd=root, env=env, text=True, capture_output=True,
            )
            assert result.returncode and message in result.stderr, result
            assert "no independently published object" not in result.stderr, result
            assert (root / "asmr.reuse.lock").read_bytes() == raw
            result = subprocess.run(
                [asmr, "reuse", "plan", "--compare", "--prefer-locked", first, "table::broken@=1.0.0"],
                cwd=root, env=env, text=True, capture_output=True,
            )
            assert result.returncode and message in result.stderr and not result.stdout, result
    finally:
        server.shutdown()
