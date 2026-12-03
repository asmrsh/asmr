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
        finally:
            server.shutdown()
            worker.join()
print("Discovery read one metadata page per request and downloaded no implementation.")
