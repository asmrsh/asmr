#!/usr/bin/env python3
"""Ensure a cold client and an upgrade never request an unrelated 10 MiB object."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from threading import Thread

asmr = Path(sys.argv[1]).resolve()
publisher = Path(__file__).resolve().parents[1] / "scripts/publish-reuse.py"

class Handler(SimpleHTTPRequestHandler):
    requests = []

    def log_request(self, code="-", size="-"):
        self.requests.append(self.path)

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    index = root / "index"
    source = root / "provider"
    (source / "src").mkdir(parents=True)
    consumer = root / "consumer"
    consumer.mkdir()
    (consumer / "asmr.toml").write_text('[package]\nname="consumer"\nversion="0.1.0"\n')
    server = ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=root))
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    base = f"http://127.0.0.1:{server.server_port}"
    env = os.environ | {"ASMR_INDEX": base + "/index", "XDG_CACHE_HOME": str(root / "cache")}
    def publish(version, padding):
        (source / "asmr.toml").write_text(f'[package]\nname="huge"\nversion="{version}"\nkind="lib"\n')
        (source / "src/lib.s").write_text(f'''
.section .text.leaf,"axG",@progbits,huge_leaf,comdat
.globl huge_leaf
huge_leaf:
    mov $123, %eax
    ret
.section .rodata.padding,"aG",@progbits,huge_payload,comdat
.globl huge_payload
huge_payload:
    .fill {padding}, 1, 0x7f
''')
        subprocess.run([sys.executable, publisher, "--compress", "--out", root, "--url",
                        base + "/assets/{package}/{version}/{asset}", source], check=True)
    def command(*args):
        return subprocess.check_output([asmr, "reuse", *args], cwd=consumer, env=env, text=True)
    publish("1.0.0", 10 * 1024 * 1024)
    Handler.requests.clear()
    api = json.loads(command("api", "huge::huge_leaf@^1"))
    assert api["export"] == "huge::huge_leaf" and api["kind"] == "function"
    # The local publisher writes the legacy shard and metadata. The production
    # registry additionally generates paged history, which this mirror lacks.
    assert len(Handler.requests) == 4, Handler.requests
    assert all(p.startswith("/index/reuse/v1/history/") for p in Handler.requests[:2])
    assert Handler.requests[2].startswith("/index/reuse/v1/exports/")
    assert Handler.requests[3].startswith("/index/reuse/v1/packages/huge/")
    Handler.requests.clear()
    output = command("add", "huge::huge_leaf@^1")
    lock = json.loads((consumer / "asmr.reuse.lock").read_text())
    assert lock["versions"] == {"huge": "1.0.0"}
    assert len(lock["files"]) == 1 and lock["files"][0]["size"] < 1024, output
    requests = [p for p in Handler.requests if p.startswith("/assets/")]
    assert len(requests) == 1 and requests[0].endswith(".o.gz"), requests
    assert lock["files"][0]["gzip"]["size"] < lock["files"][0]["size"]
    assert any(p.stat().st_size >= 10 * 1024 * 1024 for p in (root / "assets").rglob("*.o"))
    publish("1.1.0", 11 * 1024 * 1024)
    Handler.requests.clear()
    assert "0 implementation bytes" in command("upgrade", "huge")
    assert all(not p.startswith("/assets/") for p in Handler.requests), Handler.requests
    updated = json.loads((consumer / "asmr.reuse.lock").read_text())
    assert updated["versions"] == {"huge": "1.1.0"}
    assert updated["files"][0]["sha256"] == lock["files"][0]["sha256"]
    server.shutdown()
    server.server_close()
print(f"cold install fetched {lock['files'][0]['size']} object bytes; upgrade fetched 0")
