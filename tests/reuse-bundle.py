#!/usr/bin/env python3
"""Verify optional batched transport without changing installed objects."""

from functools import partial
import gzip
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

    def do_GET(self):
        self.requests.append(self.path)
        super().do_GET()

    def log_message(self, *_):
        pass


with tempfile.TemporaryDirectory() as temp:
    root = Path(temp)
    provider = root / "provider"
    (provider / "src").mkdir(parents=True)
    (provider / "asmr.toml").write_text('[package]\nname = "group"\nversion = "1.0.0"\n')
    functions = [f"group_fn{i:02}" for i in range(12)]
    (provider / "src/group.s").write_text("".join(
        f'.section .text.{name},"ax",@progbits\n.globl {name}\n{name}:\n    movl ${i}, %eax\n    ret\n'
        for i, name in enumerate(functions)
    ))
    terms = [f"group::{name}" for name in functions]

    with ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=root)) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        base = f"http://127.0.0.1:{server.server_port}"
        try:
            subprocess.run([sys.executable, publisher, "--compress", "--bundle", "--out", root,
                            "--url", base + "/assets/{package}/{version}/{asset}", provider], check=True)
            bundles = list((root / "assets").rglob("*.pack.gz"))
            assert len(bundles) == 1
            artifact = bundles[0]

            def call(project, *args, corrupt=False):
                env = dict(os.environ, ASMR_INDEX=base + "/index",
                           XDG_CACHE_HOME=str(project / "cache"))
                Handler.requests.clear()
                out = subprocess.run([asmr, "reuse", *args], cwd=project, env=env,
                                     capture_output=True, text=True)
                if corrupt:
                    assert out.returncode and "SHA-256 mismatch" in out.stderr, out
                else:
                    assert out.returncode == 0, out.stderr
                return [url for url in Handler.requests if url.startswith("/assets/")]

            def new_project(name):
                project = root / name
                project.mkdir()
                (project / "asmr.toml").write_text('[package]\nname = "consumer"\nversion = "1.0.0"\n')
                return project

            single = new_project("single")
            urls = call(single, "add", terms[0])
            assert len(urls) == 1 and urls[0].endswith(".o.gz"), urls

            cold = new_project("cold")
            assert not call(cold, "plan", *terms)
            urls = call(cold, "add", *terms)
            assert urls == ["/" + artifact.relative_to(root).as_posix()], urls
            lock = json.loads((cold / "asmr.reuse.lock").read_text())
            assert len(lock["files"]) == len(functions)
            for export, pointer in lock["records"].items():
                key = hashlib.sha256(export.encode()).hexdigest()
                versions = root / "index/reuse/v1/exports" / key[:2] / f"{key}.json"
                assert pointer == json.loads(versions.read_bytes())["1.0.0"]
            assert lock["bundles"][0]["size"] < sum(file["gzip"]["size"] for file in lock["files"])

            warm = new_project("warm")
            urls = call(warm, "add", *terms[:-1])
            assert len(urls) == len(terms) - 1 and all(u.endswith(".o.gz") for u in urls), urls
            urls = call(warm, "add", terms[-1])
            assert len(urls) == 1 and urls[0].endswith(".o.gz"), urls
            installed = ".asmr/lib/libasmr-reuse.a"
            assert (warm / installed).read_bytes() == (cold / installed).read_bytes()
            assert call(cold, "sync") == []
            restored = new_project("restored")
            (restored / "asmr.reuse.lock").write_bytes((cold / "asmr.reuse.lock").read_bytes())
            assert call(restored, "sync") == ["/" + artifact.relative_to(root).as_posix()]
            assert (restored / installed).read_bytes() == (cold / installed).read_bytes()

            bad_member = new_project("bad-member")
            unpacked = bytearray(gzip.decompress(artifact.read_bytes()))
            unpacked[0] ^= 1
            wire = gzip.compress(unpacked, mtime=0)
            tampered = artifact.with_name("bad-member.pack.gz")
            tampered.write_bytes(wire)
            lock["bundles"][0].update(sha256=hashlib.sha256(wire).hexdigest(), size=len(wire),
                                      url=base + "/" + tampered.relative_to(root).as_posix())
            (bad_member / "asmr.reuse.lock").write_text(json.dumps(lock))
            assert call(bad_member, "sync", corrupt=True) == ["/" + tampered.relative_to(root).as_posix()]
            assert not (bad_member / installed).exists()

            corrupted = new_project("corrupted")
            call(corrupted, "add", terms[0])
            old_lock = (corrupted / "asmr.reuse.lock").read_bytes()
            old_archive = (corrupted / installed).read_bytes()
            payload = bytearray(artifact.read_bytes())
            payload[-1] ^= 1
            artifact.write_bytes(payload)
            urls = call(corrupted, "add", *terms, corrupt=True)
            assert urls == ["/" + artifact.relative_to(root).as_posix()], urls
            assert (corrupted / "asmr.reuse.lock").read_bytes() == old_lock
            assert (corrupted / installed).read_bytes() == old_archive
        finally:
            server.shutdown()
            thread.join()

print("Verified cold bundles, warm single-object downloads, and corrupt-bundle rollback.")
