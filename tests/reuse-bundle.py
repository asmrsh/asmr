#!/usr/bin/env python3
"""Verify optional batched transport without changing installed objects."""

from functools import partial
import gzip
import hashlib
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
import json
import os
from pathlib import Path
from random import Random
import shutil
import subprocess
import sys
import tempfile
from threading import Thread
from unittest.mock import patch


asmr = Path(sys.argv[1]).resolve()
publisher = Path(__file__).resolve().parents[1] / "scripts/publish-reuse.py"


class Handler(SimpleHTTPRequestHandler):
    requests = []
    compressed = {}
    gzip_requests = []

    def do_GET(self):
        self.requests.append(self.path)
        if self.path in self.compressed and self.headers.get("Accept-Encoding") == "gzip":
            payload = self.compressed[self.path]
            self.gzip_requests.append(self.path)
            self.send_response(200)
            self.send_header("Content-Encoding", "gzip")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return
        super().do_GET()

    def log_message(self, *_):
        pass


with tempfile.TemporaryDirectory() as temp:
    root = Path(temp)
    provider = root / "provider"
    (provider / "src").mkdir(parents=True)
    (provider / "asmr.toml").write_text(
        '[package]\nname = "group"\nversion = "1.0.0"\n[reuse]\nbundle_member_counts = true\n'
    )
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

            def run(project, *args, error=None):
                env = dict(os.environ, ASMR_INDEX=base + "/index",
                           XDG_CACHE_HOME=str(project / "cache"))
                Handler.requests.clear()
                out = subprocess.run([asmr, "reuse", *args], cwd=project, env=env,
                                     capture_output=True, text=True)
                if error:
                    assert out.returncode and error in out.stderr, out
                else:
                    assert out.returncode == 0, out.stderr
                return out.stdout

            def call(project, *args, corrupt=False):
                run(project, *args, error="SHA-256 mismatch" if corrupt else None)
                return [url for url in Handler.requests if url.startswith("/assets/")]

            def preview(project, *exports):
                result = json.loads(run(project, "plan", "--brief", *exports))
                assert all(not url.startswith("/assets/") for url in Handler.requests)
                return result

            def new_project(name):
                project = root / name
                project.mkdir()
                (project / "asmr.toml").write_text('[package]\nname = "consumer"\nversion = "1.0.0"\n')
                return project

            single = new_project("single")
            urls = call(single, "add", terms[0])
            assert len(urls) == 1 and urls[0].endswith(".o.gz"), urls
            single_lock = (single / "asmr.reuse.lock").read_bytes()
            compared = json.loads(run(single, "plan", "--compare", *terms[:2]))
            assert all(not url.startswith("/assets/") for url in Handler.requests)
            assert compared[0]["download_bytes"] == 0, compared
            assert compared[1]["download_bytes"] > 0, compared
            assert compared[1] == {"export": terms[1], **preview(single, terms[1])}, compared
            assert (single / "asmr.reuse.lock").read_bytes() == single_lock

            cold = new_project("cold")
            standalone = json.loads(run(single, "plan", "--compare", "--standalone", *terms[:2]))
            assert not any(path.startswith("/assets/") for path in Handler.requests), Handler.requests
            assert standalone == [{"export": term, **preview(cold, term)} for term in terms[:2]], standalone
            assert (single / "asmr.reuse.lock").read_bytes() == single_lock
            assert not call(cold, "plan", *terms)
            assert preview(cold, *terms) == {
                "versions": {"group": "1.0.0"},
                "objects": {"cached": 0, "individual": 0, "bundled": len(terms)},
                "downloads": 1, "bundles": 1, "download_bytes": artifact.stat().st_size,
            }
            assert not (cold / "asmr.reuse.lock").exists()
            urls = call(cold, "add", *terms)
            assert urls == ["/" + artifact.relative_to(root).as_posix()], urls
            lock = json.loads((cold / "asmr.reuse.lock").read_text())
            assert len(lock["files"]) == len(functions)
            for export, pointer in lock["records"].items():
                key = hashlib.sha256(export.encode()).hexdigest()
                versions = root / "index/reuse/v1/exports" / key[:2] / f"{key}.json"
                assert pointer == json.loads(versions.read_bytes())["1.0.0"]
            assert lock["bundles"][0]["size"] < sum(file["gzip"]["size"] for file in lock["files"])

            metadata = root / "index/reuse/v1/packages/group/1.0.0"
            for name, pointer in lock["records"].items():
                record = json.loads((metadata / f"{pointer}.json").read_bytes())
                if "bundle_index" in record:
                    anchor = name
                    bundle_record = f"/{(metadata / (record['bundle_index'] + '.json')).relative_to(root)}"
                    assert record["bundle_index_member_count"] == len(terms)
                    break
            else:
                raise AssertionError("expected a whole-package bundle pointer")
            incomplete = new_project("incomplete")
            other = next(term for term in terms if term != anchor)
            assert preview(incomplete, anchor, other)["downloads"] == 2
            assert bundle_record not in Handler.requests, Handler.requests
            full_preview = new_project("full-preview")
            assert preview(full_preview, *terms)["bundles"] == 1
            assert bundle_record in Handler.requests, Handler.requests
            print(f"Skipped a {(root / bundle_record.lstrip('/')).stat().st_size}-byte bundle record for two exports.")

            key = hashlib.sha256(anchor.encode()).hexdigest()
            pointer_file = root / "index/reuse/v1/exports" / key[:2] / f"{key}.json"
            original_pointer = pointer_file.read_bytes()
            for count in (None, 2):
                modified = record.copy()
                if count is None:
                    del modified["bundle_index_member_count"]
                else:
                    modified["bundle_index_member_count"] = count
                payload = json.dumps(modified).encode()
                digest = hashlib.sha256(payload).hexdigest()
                (metadata / f"{digest}.json").write_bytes(payload)
                pointer_file.write_text(json.dumps({"1.0.0": digest}))
                project = new_project(f"member-count-{count}")
                if count is None:
                    assert preview(project, anchor, other)["downloads"] == 2
                else:
                    run(project, "plan", anchor, other, error="bundle member count mismatch")
                assert bundle_record in Handler.requests, Handler.requests
            pointer_file.write_bytes(original_pointer)

            warm = new_project("warm")
            urls = call(warm, "add", *terms[:-1])
            assert len(urls) == len(terms) - 1 and all(u.endswith(".o.gz") for u in urls), urls
            previous_lock = (warm / "asmr.reuse.lock").read_bytes()
            warm_preview = preview(warm, terms[-1])
            assert (warm / "asmr.reuse.lock").read_bytes() == previous_lock
            urls = call(warm, "add", terms[-1])
            assert len(urls) == 1 and urls[0].endswith(".o.gz"), urls
            assert warm_preview == {
                "versions": {"group": "1.0.0"},
                "objects": {"cached": len(terms) - 1, "individual": 1, "bundled": 0},
                "downloads": 1, "bundles": 0, "download_bytes": (root / urls[0].lstrip("/")).stat().st_size,
            }
            installed = ".asmr/lib/libasmr-reuse.a"
            assert (warm / installed).read_bytes() == (cold / installed).read_bytes()
            assert call(cold, "sync") == []
            cold_cache = cold / "cache/asmr/reuse/sha256"
            for file in lock["files"]:
                key = file["sha256"]
                (cold_cache / key[:2] / key).unlink()
            shim_dir = root / "trace-ar"
            shim_dir.mkdir()
            shim = shim_dir / "ar"
            log = root / "ar.log"
            real_ar = shutil.which("ar")
            shim.write_text(f"#!{sys.executable}\n"
                            "import os, sys\n"
                            f"with open({str(log)!r}, 'a') as output: output.write(sys.argv[1] + '\\n')\n"
                            f"os.execv({real_ar!r}, [{real_ar!r}, *sys.argv[1:]])\n")
            shim.chmod(0o755)
            trace_path = f"{shim_dir}{os.pathsep}{os.environ.get('PATH', os.defpath)}"
            with patch.dict(os.environ, PATH=trace_path):
                assert preview(cold, *terms)["download_bytes"] == 0
                assert log.read_text().splitlines() == ["tO"]
                assert not any(cold_cache.glob("*/*"))
                assert call(cold, "sync") == []
                assert log.read_text().splitlines() == ["tO", "tO"]
            for file in lock["files"]:
                key = file["sha256"]
                assert hashlib.sha256((cold_cache / key[:2] / key).read_bytes()).hexdigest() == key

            # The member name is only a lookup key. Its bytes must still
            # match the requested digest before reusing an installed archive.
            chosen = lock["files"][0]
            key = chosen["sha256"]
            (cold_cache / key[:2] / key).unlink()
            damaged = root / f"{key}.o"
            changed = bytearray(subprocess.check_output(["ar", "p", cold / installed, damaged.name]))
            changed[-1] ^= 1
            damaged.write_bytes(changed)
            subprocess.run(["ar", "rD", cold / installed, damaged], check=True)
            assert preview(cold, *terms)["downloads"] == 1
            assert call(cold, "sync") == [chosen["gzip"]["url"].removeprefix(base)]
            assert (warm / installed).read_bytes() == (cold / installed).read_bytes()

            # An oversized member whose prefix matches is not a valid local hit.
            changed = subprocess.check_output(["ar", "p", cold / installed, damaged.name])
            damaged.write_bytes(changed + b"x")
            subprocess.run(["ar", "rD", cold / installed, damaged], check=True)
            for file in lock["files"]:
                member = file["sha256"]
                (cold_cache / member[:2] / member).unlink()
            assert preview(cold, *terms)["downloads"] == 1
            assert call(cold, "sync") == [chosen["gzip"]["url"].removeprefix(base)]
            assert (warm / installed).read_bytes() == (cold / installed).read_bytes()

            restored = new_project("restored")
            (restored / "asmr.reuse.lock").write_bytes((cold / "asmr.reuse.lock").read_bytes())
            assert call(restored, "sync") == ["/" + artifact.relative_to(root).as_posix()]
            assert (restored / installed).read_bytes() == (cold / installed).read_bytes()

            # A bundle covering three objects saves more on its own than
            # either pair, but downloading two separate pairs saves even more.
            partial = new_project("partial")
            call(partial, "add", *terms[:4])
            partial_lock = json.loads((partial / "asmr.reuse.lock").read_bytes())
            files = partial_lock["files"]
            costs = [file.get("gzip", file)["size"] for file in files]
            pair_savings = min(costs) // 3

            def make_bundle(label, indexes, savings):
                members = [files[i] for i in indexes]
                payload = b"".join((root / file["url"].removeprefix(base + "/")).read_bytes()
                                   for file in members)
                target = sum(costs[i] for i in indexes) - savings
                padding = target - len(gzip.compress(payload, mtime=0)) - 1
                assert padding > 0
                output = BytesIO()
                with gzip.GzipFile(filename="x" * padding, fileobj=output, mode="wb", mtime=0) as stream:
                    stream.write(payload)
                wire = output.getvalue()
                assert len(wire) == target
                path = artifact.with_name(f"{label}.pack.gz")
                path.write_bytes(wire)
                url = "/" + path.relative_to(root).as_posix()
                return {"members": [file["sha256"] for file in members], "package": "group",
                        "url": base + url, "sha256": hashlib.sha256(wire).hexdigest(), "size": len(wire)}, url

            wide, wide_url = make_bundle("wide", [0, 1, 2], pair_savings * 3 // 2)
            left, left_url = make_bundle("left", [0, 1], pair_savings)
            right, right_url = make_bundle("right", [2, 3], pair_savings)
            partial_lock["object_bundles"] = [wide, left, right]
            smaller = new_project("smaller")
            (smaller / "asmr.reuse.lock").write_text(json.dumps(partial_lock))
            urls = call(smaller, "sync")
            assert sorted(urls) == sorted([left_url, right_url]) and wide_url not in urls, urls
            optimized_bytes = left["size"] + right["size"]
            greedy_bytes = wide["size"] + costs[3]
            assert optimized_bytes < greedy_bytes
            assert (smaller / installed).read_bytes() == (partial / installed).read_bytes()
            print(f"Overlapping bundles: {optimized_bytes} bytes instead of {greedy_bytes}.")

            headers = root / "headers"
            (headers / "include/headers").mkdir(parents=True)
            groups = [["header_first", "header_second"], ["header_third", "header_fourth", "header_fifth"]]
            names = sum(groups, [])
            (headers / "asmr.toml").write_text(
                '[package]\nname = "headers"\nversion = "1.0.0"\n'
                + f'[reuse]\nbundle_member_counts = true\nbundle_headers = {json.dumps(groups)}\n'
            )
            (headers / "include/headers/macros.inc").write_text("".join(
                f".macro {name}\n    .byte 0x90\n.endm\n" for name in names
            ) + ".macro header_large\n" + "    .byte 0x90\n" * 128 + ".endm\n")
            subprocess.run([sys.executable, publisher, "--compress", "--out", root,
                            "--url", base + "/assets/{package}/{version}/{asset}", headers], check=True)
            terms_for_headers = [f"headers::{name}" for name in names]
            single_header = new_project("single-header")
            urls = call(single_header, "add", terms_for_headers[0])
            assert len(urls) == 1 and urls[0].endswith(".inc"), urls
            records = [path for path in Handler.requests if "/packages/headers/" in path]
            assert len(records) == 1, Handler.requests

            url = urls[0]
            original_header = (root / url.lstrip("/")).read_bytes()
            Handler.compressed[url] = gzip.compress(original_header, mtime=0)
            negotiated = new_project("negotiated-header")
            assert call(negotiated, "add", terms_for_headers[0]) == [url]
            assert Handler.gzip_requests == [url]
            installed_header = f".asmr/include/asmr-reuse/headers/{names[0]}.inc"
            assert (negotiated / installed_header).read_bytes() == original_header

            rejected = new_project("untrusted-header")
            Handler.compressed[url] = gzip.compress(b"x" * len(original_header), mtime=0)
            run(rejected, "add", terms_for_headers[0], error="SHA-256 mismatch")
            Handler.compressed[url] = gzip.compress(original_header + b"x", mtime=0)
            run(rejected, "add", terms_for_headers[0], error="response exceeds")
            assert not (rejected / "asmr.reuse.lock").exists()
            assert not (rejected / installed_header).exists()
            del Handler.compressed[url]

            urls = call(new_project("large-header"), "add", "headers::header_large")
            assert len(urls) == 1 and urls[0].endswith(".inc.gz"), urls

            incomplete_headers = new_project("incomplete-headers")
            partial_terms = terms_for_headers[-3:-1]
            assert preview(incomplete_headers, *partial_terms)["downloads"] == 2
            records = [path for path in Handler.requests if "/packages/headers/" in path]
            assert len(records) == 2, Handler.requests

            two_groups = new_project("two-header-groups")
            urls = call(two_groups, "add", *terms_for_headers)
            assert len(urls) == 2 and all(url.endswith(".pack.gz") for url in urls), urls
            header_lock = json.loads((two_groups / "asmr.reuse.lock").read_bytes())
            assert len(header_lock["header_bundles"]) == 2
            assert len(header_lock["files"]) == len(names)
            assert not header_lock.get("bundles")
            header_dir = ".asmr/include/asmr-reuse/headers"
            for name in names:
                assert (two_groups / header_dir / f"{name}.inc").is_file()
            assert not call(two_groups, "sync")
            projected = header_lock["files"][0]
            key = projected["sha256"]
            (two_groups / "cache/asmr/reuse/sha256" / key[:2] / key).unlink()
            assert preview(two_groups, *terms_for_headers)["download_bytes"] == 0
            assert not call(two_groups, "sync")
            header = two_groups / header_dir / (projected["name"].split("/")[1] + ".inc")
            header.write_bytes(b"# invalid cached projection\n")
            (two_groups / "cache/asmr/reuse/sha256" / key[:2] / key).unlink()
            assert preview(two_groups, *terms_for_headers)["downloads"] == 1
            assert call(two_groups, "sync") == [projected.get("gzip", projected)["url"].removeprefix(base)]
            assert hashlib.sha256(header.read_bytes()).hexdigest() == key

            warm_headers = new_project("warm-headers")
            urls = call(warm_headers, "add", *terms_for_headers[:-1])
            assert len(urls) == 3 and sum(url.endswith(".pack.gz") for url in urls) == 1, urls
            assert not (warm_headers / header_dir / f"{names[-1]}.inc").exists()
            urls = call(warm_headers, "add", terms_for_headers[-1])
            assert len(urls) == 1 and urls[0].endswith((".inc", ".inc.gz")), urls

            individual_headers = new_project("individual-headers")
            del header_lock["header_bundles"]
            (individual_headers / "asmr.reuse.lock").write_text(json.dumps(header_lock))
            urls = call(individual_headers, "sync")
            assert len(urls) == len(names) and all(url.endswith((".inc", ".inc.gz")) for url in urls), urls
            for name in names:
                path = Path(header_dir) / f"{name}.inc"
                assert (two_groups / path).read_bytes() == (individual_headers / path).read_bytes()

            features = root / "features"
            (features / "src").mkdir(parents=True)
            groups = [["features_a", "features_b"], ["features_x", "features_y"], ["features_unused"]]
            names = [name for group in groups for name in group]
            (features / "asmr.toml").write_text(
                '[package]\nname = "features"\nversion = "1.0.0"\n'
                + f'[reuse]\nsplit_local_sections = true\nbundle_objects = {json.dumps(groups)}\n'
            )
            (features / "src/features.s").write_text(
                '.section .text.shared,"ax",@progbits\nshared_value:\n    movl $7, %eax\n    ret\n'
                + "".join(f'.section .text.{name},"ax",@progbits\n.globl {name}\n{name}:\n'
                          f'    call shared_value\n    addl ${i}, %eax\n    ret\n'
                          for i, name in enumerate(names))
            )
            subprocess.run([sys.executable, publisher, "--compress", "--out", root,
                            "--url", base + "/assets/{package}/{version}/{asset}", features], check=True)
            partial_objects = new_project("partial-objects")
            urls = call(partial_objects, "add", *[f"features::{name}" for name in groups[0]])
            assert len(urls) == 1 and urls[0].endswith(".pack.gz"), urls
            partial_lock = json.loads((partial_objects / "asmr.reuse.lock").read_bytes())
            assert len(partial_lock["object_bundles"]) == 1 and len(partial_lock["files"]) == 3
            assert {f["name"] for f in partial_lock["files"] if ".support." not in f["name"]} == {
                f"features::{name}" for name in groups[0]
            }
            assert not call(partial_objects, "sync")

            both_groups = new_project("both-object-groups")
            call(both_groups, "add", *[f"features::{name}" for name in names[:-1]])
            group_lock = json.loads((both_groups / "asmr.reuse.lock").read_bytes())
            assert len(group_lock["object_bundles"]) == 2
            first, second = group_lock["object_bundles"]
            assert len(set(first["members"]) & set(second["members"])) == 1
            assert len(group_lock["files"]) == 5
            assert not any(f["name"] == "features::features_unused" for f in group_lock["files"])

            single_closure = new_project("single-object-closure")
            urls = call(single_closure, "add", "features::features_unused")
            assert len(urls) == 1 and urls[0].endswith(".pack.gz"), urls
            one = json.loads((single_closure / "asmr.reuse.lock").read_bytes())
            assert len(one["object_bundles"]) == 1 and len(one["files"]) == 2, one
            assert {f["name"] for f in one["files"] if ".support." not in f["name"]} == {
                "features::features_unused"
            }
            assert not call(single_closure, "sync")

            inferred = root / "inferred"
            (inferred / "src").mkdir(parents=True)
            (inferred / "asmr.toml").write_text(
                '[package]\nname = "inferred"\nversion = "1.0.0"\n'
                '[reuse]\nsplit_local_sections = true\nbundle_single_exports = true\n'
            )
            (inferred / "payload").write_bytes(Random(0).randbytes(4096))
            (inferred / "src/inferred.s").write_text(
                '.section .text.big_support,"ax"\nbig_support: ret\n.incbin "payload"\n'
                '.section .text.large,"ax"\n.globl inferred_large\ninferred_large: call big_support\nret\n.incbin "payload"\n'
                '.section .text.tiny_support,"ax"\ntiny_support: ret\n'
                '.section .text.small,"ax"\n.globl inferred_small\ninferred_small: call tiny_support\nret\n'
            )
            subprocess.run([sys.executable, publisher, "--compress", "--out", root,
                            "--url", base + "/assets/{package}/{version}/{asset}", inferred], check=True)
            skim = new_project("inferred-single-export")
            urls = call(skim, "add", "inferred::inferred_large")
            assert len(urls) == 1 and urls[0].endswith(".pack.gz"), urls
            auto_lock = json.loads((skim / "asmr.reuse.lock").read_bytes())
            assert len(auto_lock["files"]) == 2 and len(auto_lock["object_bundles"]) == 1, auto_lock
            assert "inferred::inferred_small" not in {file["name"] for file in auto_lock["files"]}
            tiny = new_project("inferred-unprofitable")
            urls = call(tiny, "add", "inferred::inferred_small")
            assert len(urls) == 2 and all(not url.endswith(".pack.gz") for url in urls), urls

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
