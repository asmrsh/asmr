#!/usr/bin/env python3
"""Verify paged symbol discovery using the same generator as the registry."""

from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from functools import partial
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from threading import Thread

asmr, generator = (Path(arg).resolve() for arg in sys.argv[1:])


class Handler(SimpleHTTPRequestHandler):
    requests = []

    def do_GET(self):
        self.requests.append(self.path)
        super().do_GET()

    def log_message(self, *_):
        pass


with tempfile.TemporaryDirectory() as temporary:
    root = Path(temporary)
    schema = root / "reuse/v1"
    for i in range(50):
        name = f"p_read_{i:02}"
        key = hashlib.sha256(name.encode()).hexdigest()
        path = schema / "symbols" / key[:2] / (name + ".json")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"p": {"0.9.0": "old", "0.10.0": "new"}}))

    for i in range(70):
        name = f"a_probe_{i:02}"
        key = hashlib.sha256(name.encode()).hexdigest()
        path = schema / "symbols" / key[:2] / (name + ".json")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"rival": {"0.1.0": "old"}}))
    path = schema / "symbols" / "00/z_probe.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"p": {"1.0.0": "new"}}))

    metadata = b'{"files":[],"requires":[]}'
    digest = hashlib.sha256(metadata).hexdigest()
    symbol = "shared_lookup"
    qualified = hashlib.sha256(f"p::{symbol}".encode()).hexdigest()
    qualified_path = f"/reuse/v1/exports/{qualified[:2]}/{qualified}.json"
    metadata_path = f"/reuse/v1/packages/p/1.0.0/{digest}.json"
    symbol_key = hashlib.sha256(symbol.encode()).hexdigest()
    crowded = schema / "symbols" / symbol_key[:2] / f"{symbol}.json"
    crowded.parent.mkdir(parents=True, exist_ok=True)
    crowded.write_text(json.dumps({
        "p": {"1.0.0": digest},
        "rival": {f"1.0.{i}": digest for i in range(60_000)},
    }))
    assert crowded.stat().st_size > 4 << 20
    obj = root / metadata_path[1:]
    obj.parent.mkdir(parents=True, exist_ok=True)
    obj.write_bytes(metadata)

    legacy_name = "legacy_api"
    legacy_key = hashlib.sha256(legacy_name.encode()).hexdigest()
    legacy = schema / "symbols" / legacy_key[:2] / f"{legacy_name}.json"
    legacy.parent.mkdir(parents=True, exist_ok=True)
    legacy.write_text(json.dumps({"p": {"1.0.0": digest}}))
    subprocess.run([sys.executable, generator, "--root", schema], check=True)

    with ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=root)) as server:
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            env = os.environ | {"ASMR_INDEX": f"http://127.0.0.1:{server.server_port}"}
            hits = subprocess.check_output([asmr, "reuse", "search", "REA"], cwd=root, env=env)
            first = json.loads(hits)
            assert len(first["results"]) == 32 and first["next_page"] == 2
            hits = subprocess.check_output([asmr, "reuse", "search", "rea", "--page", "2"],
                                           cwd=root, env=env)
            second = json.loads(hits)
            assert len(second["results"]) == 18 and second["next_page"] is None
            names = first["results"] + second["results"]
            assert [hit["export"] for hit in names] == [f"p::p_read_{i:02}" for i in range(50)]
            assert all(hit["version"] == "0.10.0" for hit in names)
            assert len(Handler.requests) == 2
            assert all(path.startswith("/reuse/v1/search/") for path in Handler.requests)

            Handler.requests.clear()
            hits = subprocess.check_output([asmr, "reuse", "search", "PRO", "--package", "p"],
                                           cwd=root, env=env)
            assert json.loads(hits) == {"results": [{"export": "p::z_probe", "version": "1.0.0"}],
                                         "next_page": None}
            key = hashlib.sha256(b"p::pro").hexdigest()
            assert Handler.requests == [f"/reuse/v1/search/{key[:2]}/{key}/1.json"]

            Handler.requests.clear()
            hits = subprocess.check_output([asmr, "reuse", "search", "--package", "p", "--page", "2"],
                                           cwd=root, env=env)
            page = json.loads(hits)
            assert len(page["results"]) == 21 and page["next_page"] is None, page
            assert page["results"][-1]["export"] == "p::z_probe"
            assert all(hit["export"].startswith("p::") for hit in page["results"])
            key = hashlib.sha256(b"p::").hexdigest()
            assert Handler.requests == [f"/reuse/v1/search/{key[:2]}/{key}/2.json"]

            Handler.requests.clear()
            info = subprocess.check_output([asmr, "reuse", "api", f"p::{symbol}"], cwd=root, env=env)
            assert json.loads(info)["version"] == "1.0.0"
            assert Handler.requests == [qualified_path, metadata_path], Handler.requests
            assert (root / qualified_path[1:]).stat().st_size < 128

            Handler.requests.clear()
            result = subprocess.run([asmr, "reuse", "api", f"absent::{symbol}"],
                                    cwd=root, env=env, capture_output=True, text=True)
            assert result.returncode != 0
            assert "no published API" in result.stderr
            assert len(Handler.requests) == 2
            assert Handler.requests[1] == "/reuse/v1/exports/index.json"

            (schema / "exports" / "index.json").unlink()
            legacy_qualified = hashlib.sha256(f"p::{legacy_name}".encode()).hexdigest()
            (schema / "exports" / legacy_qualified[:2] / f"{legacy_qualified}.json").unlink()
            Handler.requests.clear()
            info = subprocess.check_output([asmr, "reuse", "api", f"p::{legacy_name}"], cwd=root, env=env)
            assert json.loads(info)["version"] == "1.0.0"
            assert Handler.requests[-2:] == ["/" + legacy.relative_to(root).as_posix(), metadata_path]
        finally:
            server.shutdown()
            worker.join()
print("Discovery read one page. Qualified lookup skipped the >4 MiB same-name index and legacy lookup still worked.")
