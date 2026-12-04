#!/usr/bin/env python3
"""Ensure a cold client and an upgrade never request an unrelated 10 MiB object."""
from functools import partial
import hashlib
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
    (source / "include/huge").mkdir(parents=True)
    (source / "include/huge/ops.inc").write_text(".macro huge_nop\n    nop\n.endm\n")
    consumer = root / "consumer space"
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

    archive = consumer / ".asmr/lib/libasmr-reuse.a"
    installed = archive.stat()
    original_archive = archive.read_bytes()
    Handler.requests.clear()
    command("add", "huge::huge_nop")
    assert archive.stat().st_ino == installed.st_ino and archive.stat().st_mtime_ns == installed.st_mtime_ns
    assert archive.read_bytes() == original_archive
    header = consumer / ".asmr/include/asmr-reuse/huge/huge_nop.inc"
    assert header.is_file()
    requests = [p for p in Handler.requests if p.startswith("/assets/")]
    assert len(requests) == 1 and requests[0].endswith(".inc"), requests

    archive.write_bytes(b"damaged archive")
    Handler.requests.clear()
    command("remove", "huge::huge_nop")
    assert not header.exists() and archive.read_bytes() == original_archive
    assert all(not p.startswith("/assets/") for p in Handler.requests), Handler.requests

    peer = root / "peer"
    (peer / "src").mkdir(parents=True)
    (peer / "asmr.toml").write_text('[package]\nname="peer"\nversion="1.0.0"\nkind="lib"\n')
    symbols = [f"peer_value{i}" for i in range(8)]
    (peer / "src/lib.s").write_text("".join(
        f'.section .text.{symbol},"ax",@progbits\n.globl {symbol}\n{symbol}:\n    mov ${i}, %eax\n    ret\n'
        for i, symbol in enumerate(symbols)
    ))
    subprocess.run([sys.executable, publisher, "--out", root, "--url",
                    base + "/assets/{package}/{version}/{asset}", peer], check=True)
    command("add", "--prefer-locked", *(f"peer::{symbol}" for symbol in symbols))
    path = consumer / "asmr.reuse.lock"
    combined = path.read_bytes()
    lock_records = json.loads(combined)["records"]
    peer_exports = set()
    peer_records = set()
    peer_pins = set()
    for symbol in symbols:
        pin = hashlib.sha256(f"peer::{symbol}@1.0.0".encode()).hexdigest()
        peer_pins.add(f"/index/reuse/v1/pins/{pin[:2]}/{pin}.json")
        qualified = hashlib.sha256(f"peer::{symbol}".encode()).hexdigest()
        peer_exports.add(f"/index/reuse/v1/exports/{qualified[:2]}/{qualified}.json")
        peer_records.add(f"/index/reuse/v1/packages/peer/1.0.0/{lock_records[f'peer::{symbol}']}.json")
    peer_paths = peer_exports | peer_records | peer_pins

    publish("1.1.0", 11 * 1024 * 1024)
    Handler.requests.clear()
    assert "0 implementation bytes" in command("upgrade", "huge", "--prefer-locked", "--dry-run")
    assert peer_paths.isdisjoint(Handler.requests), Handler.requests
    cached_count = len(Handler.requests)
    assert path.read_bytes() == combined

    Handler.requests.clear()
    assert "0 implementation bytes" in command("upgrade", "huge", "--dry-run")
    assert peer_exports <= set(Handler.requests), Handler.requests
    assert peer_records.isdisjoint(Handler.requests), Handler.requests
    ordinary_count = len(Handler.requests)
    assert ordinary_count >= cached_count + len(peer_exports)
    assert path.read_bytes() == combined

    # Restore a missing or corrupt immutable record by its exact pinned digest.
    key = lock_records["peer::peer_value0"]
    record_path = root / "cache/asmr/reuse/metadata" / key[:2] / key
    record_path.write_bytes(b"bad local metadata")
    before_upgrade = archive.stat()
    Handler.requests.clear()
    assert "0 implementation bytes" in command("upgrade", "huge", "--prefer-locked")
    assert all(not p.startswith("/assets/") for p in Handler.requests), Handler.requests
    assert peer_paths.intersection(Handler.requests) == {
        f"/index/reuse/v1/packages/peer/1.0.0/{key}.json"
    }
    updated = json.loads(path.read_text())
    assert updated["versions"] == {"huge": "1.1.0", "peer": "1.0.0"}
    assert archive.stat().st_ino == before_upgrade.st_ino
    assert archive.stat().st_mtime_ns == before_upgrade.st_mtime_ns
    (updated_huge,) = [f for f in updated["files"] if f["name"] == "huge::huge_leaf"]
    assert updated_huge["sha256"] == lock["files"][0]["sha256"]
    server.shutdown()
    server.server_close()
print(f"cold install fetched {lock['files'][0]['size']} object bytes; upgrade fetched 0")
print(f"scoped metadata requests: {ordinary_count} → {cached_count} with --prefer-locked")
print("Macro-only changes and byte-identical upgrades keep the linked archive; damage rebuilds from cache.")
