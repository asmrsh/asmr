#!/usr/bin/env python3
"""Check registry yanking for lookup, dependency resolution, and locked restore."""

import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import tomllib


asmr, generator = (Path(arg).resolve() for arg in sys.argv[1:])


def sha(data):
    return hashlib.sha256(data).hexdigest()


with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    public = root / "public"

    def deploy(site, withdrawn=(), missing=()):
        schema = site / "reuse/v1"
        for package, versions in {"widget": ("1.0.0", "1.1.0"), "gone": ("1.0.0",)}.items():
            rows = []
            symbol = f"{package}_macro"
            exact = {}
            for version in versions:
                asset_dir = site / "assets" / package / version
                asset_dir.mkdir(parents=True)
                archive = asset_dir / "package.tar.gz"
                with (
                    archive.open("wb") as raw,
                    gzip.GzipFile(fileobj=raw, mode="wb", mtime=0) as packed,
                    tarfile.open(fileobj=packed, mode="w") as tf,
                ):
                    for name, text in (
                        ("asmr.toml", f'[package]\nname = "{package}"\nversion = "{version}"\n'),
                        (f"include/{package}/api.inc", f"# Whole package {version}\n"),
                    ):
                        content = text.encode()
                        member = tarfile.TarInfo(name)
                        member.size = len(content)
                        tf.addfile(member, io.BytesIO(content))
                rows.append({"name": package, "vers": version, "repo": f"asmrsh/{package}",
                             "kind": "lib", "deps": {}, "yanked": (package, version) in withdrawn,
                             "dl": (public / archive.relative_to(site)).as_uri(),
                             "cksum": sha(archive.read_bytes())})
                artifact = asset_dir / "macro.inc"
                content = f"# Sparse release {version}\n".encode()
                artifact.write_bytes(content)
                metadata = json.dumps({
                    "requires": [],
                    "files": [{"kind": "inc", "name": f"{package}/{symbol}",
                               "url": (public / artifact.relative_to(site)).as_uri(),
                               "sha256": sha(content), "size": len(content)}],
                }).encode()
                key = sha(metadata)
                record = schema / "packages" / package / version / f"{key}.json"
                record.parent.mkdir(parents=True, exist_ok=True)
                record.write_bytes(metadata)
                if (package, version) not in missing:
                    exact[version] = key
            shard = site / package[:2] / package[2:4] / package
            shard.parent.mkdir(parents=True)
            shard.write_text("".join(json.dumps(row) + "\n" for row in rows))
            symbol_shard = schema / "symbols" / sha(symbol.encode())[:2] / f"{symbol}.json"
            symbol_shard.parent.mkdir(parents=True, exist_ok=True)
            symbol_shard.write_text(json.dumps({package: exact}))
        subprocess.run([sys.executable, generator, "--root", schema, "--publish"], check=True)
        next_link = root / "next-public"
        next_link.symlink_to(site, target_is_directory=True)
        next_link.replace(public)

    def checkout(name, whole=False):
        project = root / name
        project.mkdir()
        manifest = '[package]\nname = "consumer"\nversion = "1.0.0"\n'
        if whole:
            manifest += '[dependencies]\nwidget = "^1"\n'
        (project / "asmr.toml").write_text(manifest)
        return project

    def cli(project, *args, error=None):
        env = dict(os.environ, ASMR_INDEX=public.as_uri(), HOME=str(project / "home"),
                   XDG_CACHE_HOME=str(project / "cache"))
        proc = subprocess.run([asmr, *args], cwd=project, env=env, text=True, capture_output=True)
        if error:
            assert proc.returncode and error in proc.stderr, proc
        else:
            assert proc.returncode == 0, proc.stderr
        return proc.stdout

    deploy(root / "before")
    sparse = checkout("old-sparse")
    whole = checkout("old-whole", whole=True)
    cli(sparse, "reuse", "add", "widget::widget_macro")
    cli(whole, "sync")
    old_sparse = (sparse / "asmr.reuse.lock").read_bytes()
    old_whole = (whole / "asmr.lock").read_bytes()
    assert json.loads(old_sparse)["versions"]["widget"] == "1.1.0"
    assert tomllib.loads(old_whole.decode())["pkg"]["widget"]["version"] == "1.1.0"

    deploy(root / "after", (("widget", "1.1.0"), ("gone", "1.0.0")))
    fresh = checkout("fresh-sparse")
    found = json.loads(cli(fresh, "reuse", "search", "widget"))
    assert found["results"] == [{"export": "widget::widget_macro", "version": "1.0.0"}]
    assert cli(fresh, "reuse", "find", "widget_macro").strip() == "widget::widget_macro  1.0.0"
    assert cli(fresh, "reuse", "find", "gone_macro") == ""
    assert json.loads(cli(fresh, "reuse", "match", sha(b"# Sparse release 1.1.0\n")))["results"] == []
    matches = json.loads(cli(fresh, "reuse", "match", sha(b"# Sparse release 1.0.0\n")))
    assert matches["results"] == [{"export": "widget::widget_macro", "version": "1.0.0", "kind": "inc"}]
    assert not (public / "go/ne/gone").read_text()
    cli(fresh, "reuse", "api", "widget::widget_macro@=1.1.0", error="no published API")
    cli(fresh, "reuse", "add", "widget::widget_macro@=1.1.0", error="no independently published")
    cli(fresh, "reuse", "add", "widget::widget_macro")
    assert json.loads((fresh / "asmr.reuse.lock").read_bytes())["versions"]["widget"] == "1.0.0"
    new_whole = checkout("new-whole", whole=True)
    cli(new_whole, "sync")
    assert tomllib.loads((new_whole / "asmr.lock").read_text())["pkg"]["widget"]["version"] == "1.0.0"

    restored_sparse = checkout("restored-sparse")
    restored_whole = checkout("restored-whole", whole=True)
    (restored_sparse / "asmr.reuse.lock").write_bytes(old_sparse)
    (restored_whole / "asmr.lock").write_bytes(old_whole)
    cli(restored_sparse, "sync")
    cli(restored_whole, "sync")
    assert (restored_sparse / ".asmr/include/asmr-reuse/widget/widget_macro.inc").read_text() == "# Sparse release 1.1.0\n"
    assert (restored_whole / ".asmr/include/widget/api.inc").read_text() == "# Whole package 1.1.0\n"
    deploy(root / "unyanked")
    assert json.loads(cli(fresh, "reuse", "api", "widget::widget_macro"))["version"] == "1.1.0"

    deploy(root / "removed-api", missing=(("widget", "1.1.0"),))
    removed = checkout("removed-api-consumer")
    cli(removed, "reuse", "add", "widget::widget_macro@^1")
    lock_path = removed / "asmr.reuse.lock"
    locked = lock_path.read_bytes()
    assert json.loads(locked)["versions"]["widget"] == "1.0.0"
    for flag in ("--dry-run", "--allow-api-change"):
        cli(removed, "reuse", "upgrade", "widget", flag,
            error="widget@1.1.0 has no published sparse exports for widget::widget_macro")
        assert lock_path.read_bytes() == locked
    assert (removed / ".asmr/include/asmr-reuse/widget/widget_macro.inc").read_text() == "# Sparse release 1.0.0\n"

print("Verified yank, unyank, restoration of old locks, and upgrades blocked by a removed export.")
