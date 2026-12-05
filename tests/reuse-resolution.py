#!/usr/bin/env python3
"""Exercise explicit pin changes, version backtracking and deep cyclic graphs."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def digest(data):
    return hashlib.sha256(data).hexdigest()


asmr = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory() as temp:
    root = Path(temp)
    schema = root / "reuse/v1"
    (schema / "pins").mkdir(parents=True)
    (schema / "pins/index.json").write_text('{"schema":1}')
    project = root / "project"
    project.mkdir()
    (project / "asmr.toml").write_text('[package]\nname = "consumer"\nversion = "1.0.0"\n')
    env = dict(os.environ, ASMR_INDEX=root.as_uri(), XDG_CACHE_HOME=str(root / "cache"))

    def publish(package, symbol, version, requires=(), content=None, damage=None, **api):
        files = []
        if content is not None:
            data = content.encode()
            sha = digest(data)
            path = root / "assets" / package / version / f"{sha}.inc"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"corrupt" if damage == "asset" else data)
            files = [{"kind": "inc", "name": f"{package}/{symbol}", "url": path.as_uri(),
                      "size": len(data), "sha256": sha}]
        data = json.dumps({"files": files, "requires": requires, **api}).encode()
        sha = digest(data)
        record = schema / "packages" / package / version / f"{sha}.json"
        record.parent.mkdir(parents=True, exist_ok=True)
        record.write_bytes(b"corrupt" if damage == "metadata" else data)
        key = digest(f"{package}::{symbol}".encode())
        index = schema / "exports" / key[:2] / f"{key}.json"
        index.parent.mkdir(parents=True, exist_ok=True)
        versions = json.loads(index.read_bytes()) if index.exists() else {}
        versions[version] = sha
        index.write_text(json.dumps(versions))
        latest = max(versions, key=lambda v: tuple(map(int, v.split("."))))
        for tag, value in ((version, version), ("latest", latest)):
            pin = digest(f"{package}::{symbol}@{tag}".encode())
            pin_index = schema / "pins" / pin[:2] / f"{pin}.json"
            pin_index.parent.mkdir(parents=True, exist_ok=True)
            pin_index.write_text(json.dumps({value: versions[value]}))

    def cli(*args, error=None):
        proc = subprocess.run([asmr, "reuse", *args], cwd=project, env=env,
                              text=True, capture_output=True)
        if error:
            assert proc.returncode != 0 and error in proc.stderr, proc
        else:
            assert proc.returncode == 0, proc.stderr
        return proc.stdout

    lock = project / "asmr.reuse.lock"
    installed = project / ".asmr/include/asmr-reuse/sample/probe.inc"
    publish("sample", "probe", "1.0.0", content="# old\n")
    publish("sample", "probe", "2.0.0", content="# new\n")
    publish("sample", "probe", "3.0.0", content="# damaged\n", damage="asset")
    publish("client", "check", "1.0.0", [("sample::probe", "=1.0.0")])
    publish("peer", "stable", "1.0.0")
    publish("peer", "stable", "2.0.0")
    cli("add", "sample::probe@=1.0.0", "client::check", "peer::stable@=1.0.0")
    cli("add", "peer::stable")
    original = lock.read_bytes()
    cli("add", "sample::probe@=2.0.0", error="already selected")
    conflicting = "sample::probe@=2.0.0"
    cached = "sample::probe@=1.0.0"
    compared = json.loads(cli("plan", "--compare", conflicting, cached))
    assert compared[0]["export"] == conflicting and "already selected" in compared[0]["conflict"], compared
    assert compared[1]["export"] == cached and compared[1]["download_bytes"] == 0, compared
    standalone = json.loads(cli("plan", "--compare", "--standalone", conflicting, "client::check"))
    assert standalone == [
        {"export": conflicting, "versions": {"sample": "2.0.0"},
         "objects": {"cached": 0, "individual": 1, "bundled": 0},
         "downloads": 1, "bundles": 0, "download_bytes": len("# new\n")},
        {"export": "client::check", "versions": {"client": "1.0.0", "sample": "1.0.0"},
         "objects": {"cached": 0, "individual": 1, "bundled": 0},
         "downloads": 1, "bundles": 0, "download_bytes": len("# old\n")},
    ], standalone
    assert lock.read_bytes() == original and installed.read_text() == "# old\n"
    cli("remove", "client::check")
    original = lock.read_bytes()
    cli("plan", "sample::probe@=2.0.0")
    assert lock.read_bytes() == original and installed.read_text() == "# old\n"
    cli("add", "sample::probe@=2.0.0", error="compatibility cannot be verified")
    assert lock.read_bytes() == original and installed.read_text() == "# old\n"
    cli("add", "sample::probe@=2.0.0", "--allow-api-change")
    assert json.loads(lock.read_bytes())["versions"] == {"peer": "1.0.0", "sample": "2.0.0"}
    assert installed.read_text() == "# new\n"

    original = lock.read_bytes()
    # Valid hashes from the same registry cannot rewrite a locked release.
    publish("sample", "probe", "2.0.0", [("peer::stable", "=1.0.0")], content="# new\n")
    cli("upgrade", "sample", error="registry changed locked sparse metadata")
    assert lock.read_bytes() == original and installed.read_text() == "# new\n"

    legacy = json.loads(original)
    del legacy["records"]
    lock.write_text(json.dumps(legacy))
    legacy_bytes = lock.read_bytes()
    publish("sample", "probe", "2.0.0", content="# replacement\n")
    cli("add", "sample::probe", error="registry changed locked sparse artifact")
    assert lock.read_bytes() == legacy_bytes and installed.read_text() == "# new\n"
    publish("sample", "probe", "2.0.0", content="# new\n")
    lock.write_bytes(original)

    cli("add", "sample::probe@=3.0.0", "--allow-api-change", error="SHA-256")
    assert lock.read_bytes() == original and installed.read_text() == "# new\n"

    publish("choice", "pick", "1.0.0", [("peer::stable", "=1.0.0")], content="# chosen\n")
    publish("choice", "pick", "2.0.0", [("peer::stable", "=2.0.0")], content="# rejected\n")
    cli("add", "choice::pick")
    assert json.loads(lock.read_bytes())["versions"]["choice"] == "1.0.0"
    assert (project / ".asmr/include/asmr-reuse/choice/pick.inc").read_text() == "# chosen\n"

    publish("choice", "pick", "3.0.0", content="# uncached candidate\n", damage="metadata")
    original = lock.read_bytes()
    cli("upgrade", "choice", error="metadata SHA-256 mismatch")
    assert lock.read_bytes() == original

    contract = {"kind": "function", "declared_contract": "in: rdi | clobber: rax | ret: rax"}
    publish("abi", "invoke", "1.0.0", **contract)
    cli("add", "abi::invoke@^1")
    original = lock.read_bytes()
    publish("abi", "invoke", "1.1.0", **contract)
    assert "abi: 1.0.0 → 1.1.0" in cli("upgrade", "abi", "--dry-run")
    preview = json.loads(cli("upgrade", "abi", "--dry-run", "--json"))
    assert preview == {"updates": {"abi": {"from": "1.0.0", "to": "1.1.0"}},
                       "api_changes": [], "missing_exports": [], "review_required": False}, preview
    cli("upgrade", "abi", "--json", error="upgrade --json requires --dry-run")
    cli("upgrade", "abi", "--brief", error="upgrade --brief requires --dry-run")
    assert lock.read_bytes() == original
    cli("upgrade", "abi")
    original = lock.read_bytes()
    assert json.loads(original)["versions"]["abi"] == "1.1.0"
    changed_contract = "in: rdi, rsi | clobber: rax | ret: rax, rdx"
    publish("abi", "invoke", "1.2.0", kind="function", declared_contract=changed_contract)
    newer = "abi::invoke@=1.2.0"
    current = "abi::invoke@=1.1.0"
    compared = json.loads(cli("plan", "--compare", newer, current))
    assert compared[0]["versions"]["abi"] == "1.2.0", compared
    assert compared[0]["api_changes"] == [{
        "export": "abi::invoke", "field": "declared_contract", "reason": "changed",
        "register_changes": {"in": ["rdi", "rdi, rsi"], "ret": ["rax", "rax, rdx"]},
    }], compared
    assert compared[1] == {"export": current, **json.loads(cli("plan", "--brief", current))}, compared
    cli("upgrade", "abi", error="declared_contract changed")
    assert lock.read_bytes() == original
    report = subprocess.run([asmr, "reuse", "upgrade", "abi", "--dry-run", "--json"], cwd=project, env=env,
                            text=True, capture_output=True)
    assert report.returncode == 1, report
    preview = json.loads(report.stdout)
    assert preview == {
        "updates": {"abi": {"from": "1.1.0", "to": "1.2.0"}},
        "api_changes": [{
            "export": "abi::invoke", "field": "declared_contract", "reason": "changed",
            "from_version": "1.1.0", "to_version": "1.2.0",
            "before": contract["declared_contract"], "after": changed_contract,
        }],
        "missing_exports": [],
        "review_required": True,
    }, preview
    compact = subprocess.run([asmr, "reuse", "upgrade", "abi", "--dry-run", "--brief"], cwd=project, env=env,
                             text=True, capture_output=True)
    assert compact.returncode == 1
    brief = json.loads(compact.stdout)
    assert brief == {**preview, "api_changes": [{
        "export": "abi::invoke", "field": "declared_contract", "reason": "changed",
        "register_changes": {"in": ["rdi", "rdi, rsi"], "ret": ["rax", "rax, rdx"]},
    }]}, brief
    assert len(compact.stdout) < len(report.stdout)
    approved_preview = json.loads(cli("upgrade", "abi", "--dry-run", "--json", "--allow-api-change"))
    assert approved_preview == {**preview, "review_required": False}, approved_preview
    assert lock.read_bytes() == original
    cli("upgrade", "abi", "--allow-api-change")
    assert json.loads(lock.read_bytes())["versions"]["abi"] == "1.2.0"
    original = lock.read_bytes()
    publish("abi", "invoke", "1.3.0", kind="function")
    cli("upgrade", "abi", error="compatibility cannot be verified")
    assert lock.read_bytes() == original
    cli("add", "abi::invoke@=1.1.0", "--allow-api-change")
    original = lock.read_bytes()
    assert "No dependency versions changed" in cli("upgrade", "abi")
    cli("upgrade", "abi", "--to", "1.2.0", error="declared_contract changed")
    assert lock.read_bytes() == original
    cli("upgrade", "abi", "--to", "1.2.0", "--allow-api-change")
    assert "abi::invoke@=1.2.0" in json.loads(lock.read_bytes())["roots"]

    # A compatibility wrapper can add its first API declaration without code churn.
    publish("abi-doc", "bridge", "1.0.0", content="# same implementation\n", kind="function")
    publish("abi-client", "run", "1.0.0", [("abi-doc::bridge", "^1")], **contract)
    cli("add", "abi-client::run")
    original = lock.read_bytes()
    publish("abi-doc", "bridge", "1.1.0", content="# new implementation\n", **contract)
    cli("upgrade", "abi-doc", error="compatibility cannot be verified")
    assert lock.read_bytes() == original
    publish("abi-helper", "read", "1.0.0", **contract)
    publish("abi-doc", "bridge", "1.2.0", [("abi-helper::read", "=1.0.0")],
            content="# same implementation\n", **contract)
    cli("upgrade", "abi-doc", error="compatibility cannot be verified")
    assert lock.read_bytes() == original
    publish("abi-doc", "bridge", "1.3.0", content="# same implementation\n", **contract)
    cli("upgrade", "abi-doc", "--dry-run")
    assert lock.read_bytes() == original
    cli("upgrade", "abi-doc")
    assert json.loads(lock.read_bytes())["versions"]["abi-doc"] == "1.3.0"
    cli("remove", "abi-client::run")

    macro = {"kind": "macro", "signature": "load target"}
    registers = "in: rdi | clobber: rax | ret: rax"
    publish("macro-api", "load", "1.0.0", content="# old\n", declared_contract=registers, **macro)
    cli("add", "macro-api::load@^1")
    publish("macro-api", "load", "1.1.0", content="# newer\n", declared_contract=registers, **macro)
    cli("upgrade", "macro-api")
    old_macro_lock = lock.read_bytes()
    macro_header = project / ".asmr/include/asmr-reuse/macro-api/load.inc"
    publish("macro-api", "load", "1.2.0", content="# changed clobber\n",
            declared_contract="in: rdi | clobber: rax, rdx | ret: rax", **macro)
    cli("upgrade", "macro-api", "--dry-run", error="declared_contract changed")
    assert lock.read_bytes() == old_macro_lock and macro_header.read_text() == "# newer\n"
    cli("upgrade", "macro-api", "--allow-api-change")
    old_macro_lock = lock.read_bytes()
    publish("macro-api", "load", "1.3.0", content="# no contract\n", **macro)
    cli("upgrade", "macro-api", error="after:  (missing)")
    compact = subprocess.run([asmr, "reuse", "upgrade", "macro-api", "--dry-run", "--brief"],
                             cwd=project, env=env, text=True, capture_output=True)
    assert compact.returncode == 1
    assert json.loads(compact.stdout)["api_changes"] == [{
        "export": "macro-api::load", "field": "declared_contract", "reason": "changed",
        "before": "in: rdi | clobber: rax, rdx | ret: rax", "after": None,
    }]
    assert lock.read_bytes() == old_macro_lock
    cli("remove", "macro-api::load")

    # An older registry can publish the declared contract without a signature.
    # ABI changes must still stop the upgrade even when the artifact is unchanged.
    publish("legacy-macro", "load", "1.0.0", content="# identical body\n",
            kind="macro", declared_contract=registers)
    cli("add", "legacy-macro::load@^1")
    old_macro_lock = lock.read_bytes()
    publish("legacy-macro", "load", "1.1.0", content="# identical body\n", kind="macro",
            declared_contract="in: rdi, rsi | clobber: rax, rdx | ret: rax, rdx")
    compact = subprocess.run([asmr, "reuse", "upgrade", "legacy-macro", "--dry-run", "--brief"],
                             cwd=project, env=env, text=True, capture_output=True)
    assert compact.returncode == 1, compact
    expected = [{
        "export": "legacy-macro::load", "field": "declared_contract", "reason": "changed",
        "register_changes": {"in": ["rdi", "rdi, rsi"], "clobber": ["rax", "rax, rdx"],
                             "ret": ["rax", "rax, rdx"]},
    }]
    assert json.loads(compact.stdout)["api_changes"] == expected
    comparison, = json.loads(cli("plan", "--compare", "legacy-macro::load@=1.1.0"))
    assert comparison["api_changes"] == expected
    cli("upgrade", "legacy-macro", error="declared_contract changed")
    assert lock.read_bytes() == old_macro_lock
    cli("upgrade", "legacy-macro", "--allow-api-change")
    assert json.loads(lock.read_bytes())["versions"]["legacy-macro"] == "1.1.0"
    cli("remove", "legacy-macro::load")

    publish("unannotated", "load", "1.0.0", content="# unchanged\n", **macro)
    cli("add", "unannotated::load@^1")
    publish("unannotated", "load", "1.1.0", content="# unchanged\n", **macro)
    cli("upgrade", "unannotated")
    publish("unannotated", "load", "1.2.0", content="# different\n", **macro)
    cli("upgrade", "unannotated", error="without the previous macro contract")
    publish("unannotated", "load", "1.3.0", content="# unchanged\n", declared_contract=registers, **macro)
    cli("upgrade", "unannotated")
    cli("remove", "unannotated::load")

    publish("withdraw", "invoke", "1.0.0", **contract)
    cli("add", "withdraw::invoke@^1")
    original = lock.read_bytes()
    head = digest(b"withdraw@1")
    head_file = schema / "release-heads" / head[:2] / f"{head}.json"
    head_file.parent.mkdir(parents=True)
    (schema / "release-heads/index.json").write_text('{"schema":1}')
    head_file.write_text('{"version":"1.1.0"}')
    cli("upgrade", "withdraw", error="Newer releases are missing requested APIs")
    report = subprocess.run([asmr, "reuse", "upgrade", "withdraw", "--dry-run", "--json", "--allow-api-change"],
                            cwd=project, env=env, text=True, capture_output=True)
    assert report.returncode == 1, report
    preview = json.loads(report.stdout)
    assert preview == {"updates": {}, "api_changes": [], "review_required": False,
                       "missing_exports": [{"package": "withdraw", "version": "1.1.0",
                                            "exports": ["withdraw::invoke"]}]}, preview
    assert lock.read_bytes() == original
    cli("remove", "withdraw::invoke")

    for symbol in ("keep", "read", "write"):
        publish("exact-api", symbol, "1.0.0", content=f"# {symbol}\n", **contract)
    cli("add", "exact-api::write", "exact-api::keep", "exact-api::read")
    original = lock.read_bytes()
    installed_api = project / ".asmr/include/asmr-reuse/exact-api"
    old_headers = {file.name: file.read_bytes() for file in installed_api.glob("*.inc")}
    publish("exact-api", "keep", "2.0.0", content="# changed\n", **contract)
    cli("upgrade", "exact-api", "--to", "2.0.0",
        error="exact-api@2.0.0 has no published sparse exports for exact-api::read, exact-api::write")
    report = subprocess.run([asmr, "reuse", "upgrade", "exact-api", "--to", "2.0.0",
                             "--dry-run", "--json", "--allow-api-change"],
                            cwd=project, env=env, text=True, capture_output=True)
    assert report.returncode == 1, report
    preview = json.loads(report.stdout)
    assert preview == {"updates": {}, "api_changes": [], "review_required": False,
                       "missing_exports": [{"package": "exact-api", "version": "2.0.0",
                                            "exports": ["exact-api::read", "exact-api::write"]}]}, preview
    assert lock.read_bytes() == original
    assert {file.name: file.read_bytes() for file in installed_api.glob("*.inc")} == old_headers
    publish("exact-api", "read", "2.0.0", [("peer::stable", "=2.0.0")], **contract)
    publish("exact-api", "write", "2.0.0", **contract)
    assert cli("upgrade", "exact-api", "--to", "2.0.0", "--dry-run", "--json",
               error="already selected") == ""
    assert lock.read_bytes() == original
    cli("remove", "exact-api::keep", "exact-api::read", "exact-api::write")

    # Add a macro while moving the existing imports to its release.
    macro_contract = {"kind": "macro", "declared_contract": "in: value | clobber: none | ret: value"}
    publish("rollout", "existing", "1.0.0", content="# old macro\n", signature="existing value", **macro_contract)
    cli("add", "rollout::existing@=1.0.0")
    original = lock.read_bytes()
    headers = project / ".asmr/include/asmr-reuse/rollout"
    publish("rollout", "existing", "2.0.0", content="# new macro\n", signature="existing value, target", **macro_contract)
    publish("rollout", "branch", "2.0.0", content="# branch macro\n", kind="macro", signature="branch target",
            damage="asset")
    cli("upgrade", "rollout", "--add", "branch", error="upgrade --add requires a package and --to VERSION")
    upgrade = ("upgrade", "rollout", "--to", "2.0.0", "--add", "branch")
    cli(*upgrade, "--add", "missing", error="rollout@2.0.0 has no published sparse exports for rollout::missing")
    cli(*upgrade, error="signature changed")
    preview = json.loads(cli(*upgrade, "--dry-run", "--brief", "--allow-api-change"))
    assert preview["updates"] == {"rollout": {"from": "1.0.0", "to": "2.0.0"}}, preview
    assert preview["added_exports"] == ["rollout::branch"], preview
    assert preview["api_changes"] == [{"export": "rollout::existing", "reason": "changed", "field": "signature",
                                      "before": "existing value", "after": "existing value, target"}], preview
    cli(*upgrade, "--allow-api-change", error="SHA-256")
    assert lock.read_bytes() == original
    assert sorted(path.name for path in headers.glob("*.inc")) == ["existing.inc"]
    assert (headers / "existing.inc").read_text() == "# old macro\n"
    publish("rollout", "branch", "2.0.0", content="# branch macro\n", kind="macro", signature="branch target")
    cli(*upgrade, "--allow-api-change")
    selected = json.loads(lock.read_bytes())
    assert selected["versions"]["rollout"] == "2.0.0"
    assert [root for root in selected["roots"] if root.startswith("rollout::")] == [
        "rollout::branch@=2.0.0", "rollout::existing@=2.0.0",
    ]
    assert (headers / "branch.inc").read_text() == "# branch macro\n"
    assert (headers / "existing.inc").read_text() == "# new macro\n"
    cli("remove", "rollout::branch", "rollout::existing")

    # An unconstrained upgrade also checks transitive APIs whose versions change.
    publish("dep", "token", "1.0.0", kind="constant", value="7")
    publish("client2", "entry", "1.0.0", [("dep::token", "^1")], kind="macro", signature="entry target")
    cli("add", "client2::entry")
    cli("remove", "abi::invoke")
    original = lock.read_bytes()
    publish("dep", "token", "1.1.0", kind="constant", value="8")
    cli("upgrade", "dep", error="value changed")
    assert lock.read_bytes() == original

    # A scoped upgrade may move several layers together and still checks their APIs.
    publish("leaf", "read", "1.0.0", **contract)
    publish("adapter", "read", "1.0.0", [("leaf::read", "=1.0.0")], **contract)
    publish("service", "run", "1.0.0", [("adapter::read", "=1.0.0")], **contract)
    publish("unrelated", "entry", "1.0.0", **contract)
    cli("add", "service::run@^1", "unrelated::entry@^1")
    original = lock.read_bytes()
    publish("leaf", "read", "1.1.0", kind="function",
            declared_contract="in: rdi, rsi | clobber: rax, rdx | ret: rax, rdx")
    publish("adapter", "read", "1.1.0", [("leaf::read", "=1.1.0")], **contract)
    publish("service", "run", "1.1.0", [("adapter::read", "=1.1.0")], **contract)
    publish("unrelated", "entry", "1.1.0", **contract)
    cli("upgrade", "--with-deps", error="requires a named sparse dependency")
    assert "No dependency versions changed" in cli("upgrade", "service", "--dry-run")
    publish("other-consumer", "entry", "1.0.0", [("leaf::read", "=1.0.0")], **contract)
    cli("add", "other-consumer::entry")
    shared = lock.read_bytes()
    cli("upgrade", "service", "--with-deps", "--to", "1.1.0", error="leaf::read@=")
    assert lock.read_bytes() == shared
    cli("remove", "other-consumer::entry")
    assert lock.read_bytes() == original
    review = "leaf::read (1.0.0 → 1.1.0): declared_contract changed"
    cli("upgrade", "service", "--with-deps", "--dry-run", error=review)
    compact = subprocess.run([asmr, "reuse", "upgrade", "service", "--with-deps", "--dry-run", "--brief"],
                             cwd=project, env=env, text=True, capture_output=True)
    assert compact.returncode == 1, compact
    brief = json.loads(compact.stdout)
    assert brief == {
        "updates": {name: {"from": "1.0.0", "to": "1.1.0"} for name in ("service", "adapter", "leaf")},
        "api_changes": [{"export": "leaf::read", "field": "declared_contract", "reason": "changed",
                         "register_changes": {"in": ["rdi", "rdi, rsi"], "clobber": ["rax", "rax, rdx"],
                                              "ret": ["rax", "rax, rdx"]}}],
        "missing_exports": [], "review_required": True,
    }, brief
    assert lock.read_bytes() == original
    # A verified cached copy provides the old contract even if its URL was retired.
    leaf_pointer = json.loads(original)["records"]["leaf::read"]
    (schema / "packages" / "leaf" / "1.0.0" / f"{leaf_pointer}.json").unlink()
    cli("upgrade", "service", "--with-deps", error=review)
    assert lock.read_bytes() == original
    cli("upgrade", "service", "--with-deps", "--allow-api-change", "--dry-run")
    assert lock.read_bytes() == original
    cli("upgrade", "service", "--with-deps", "--allow-api-change")
    selected = json.loads(lock.read_bytes())["versions"]
    assert {package: selected[package] for package in ("service", "adapter", "leaf", "unrelated")} == {
        "service": "1.1.0", "adapter": "1.1.0", "leaf": "1.1.0", "unrelated": "1.0.0",
    }

    # A newer release can disappear from a symbol's history because it dropped
    # the export altogether. Check the release head for indirect callers too.
    publish("sparse-leaf", "read", "1.0.0", content="# installed old leaf\n", **macro_contract, signature="read")
    publish("sparse-bridge", "read", "1.0.0", [("sparse-leaf::read", "^1")], **contract)
    publish("sparse-app", "read", "1.0.0", [("sparse-bridge::read", "^1")], **contract)
    cli("add", "sparse-app::read")
    original = lock.read_bytes()
    header = project / ".asmr/include/asmr-reuse/sparse-leaf/read.inc"
    publish("sparse-leaf", "only_new", "1.1.0", **contract)
    head = digest(b"sparse-leaf@1")
    head_file = schema / "release-heads" / head[:2] / f"{head}.json"
    head_file.parent.mkdir(parents=True, exist_ok=True)
    head_file.write_text('{"version":"1.1.0"}')
    missing = [{"package": "sparse-leaf", "version": "1.1.0", "exports": ["sparse-leaf::read"],
                "required_by": {"sparse-leaf::read": ["sparse-bridge::read@1.0.0"]}}]
    scoped = json.loads(cli("upgrade", "sparse-app", "--dry-run", "--brief"))
    assert not scoped["missing_exports"], scoped
    for command in (("upgrade", "sparse-leaf"), ("upgrade", "sparse-app", "--with-deps")):
        cli(*command, "--allow-api-change", error="sparse-leaf::read is required by sparse-bridge::read@1.0.0")
        preview = subprocess.run([asmr, "reuse", *command, "--dry-run", "--brief", "--allow-api-change"],
                                 cwd=project, env=env, text=True, capture_output=True)
        assert preview.returncode == 1, preview
        report = json.loads(preview.stdout)
        assert report["missing_exports"] == missing, report
        assert lock.read_bytes() == original and header.read_text() == "# installed old leaf\n"
    cli("add", "sparse-leaf::read@=1.0.0")
    pinned = json.loads(cli("upgrade", "sparse-app", "--with-deps", "--dry-run", "--brief"))
    assert not pinned["missing_exports"], pinned
    cli("remove", "sparse-leaf::read")
    assert lock.read_bytes() == original
    # Once a coordinated upgrade moves callers away from the removed export,
    # the old dependency is no longer required.
    publish("sparse-bridge", "read", "1.1.0", [("sparse-leaf::only_new", "^1")], **contract)
    cli("upgrade", "sparse-app", "--with-deps")
    resolver_lock = json.loads(lock.read_bytes())
    assert resolver_lock["versions"]["sparse-leaf"] == "1.1.0"
    assert "sparse-leaf::read" not in resolver_lock["records"]
    cli("remove", "sparse-app::read")

    # Even later exports of the package being upgraded are revalidated.
    publish("scoped", "first", "1.0.0", content="# first\n")
    publish("scoped", "second", "1.0.0", content="# second\n")
    cli("add", "scoped::first@=1.0.0", "scoped::second@=1.0.0", "--prefer-locked")
    original = lock.read_bytes()
    publish("scoped", "second", "1.0.0", content="# changed second\n")
    cli("upgrade", "scoped", "--prefer-locked", error="registry changed locked sparse metadata: scoped::second")
    assert lock.read_bytes() == original
    cli("remove", "scoped::first", "scoped::second", "--prefer-locked")

    old_macro = ".macro step src\n.endm\n"
    new_macro = ".macro step src, dst\n.endm\n"
    publish("ops", "step", "1.0.0", content=old_macro, kind="macro", signature="step src")
    cli("add", "ops::step@^1")
    original = lock.read_bytes()
    publish("ops", "step", "1.1.0", content=new_macro, kind="macro", signature="step src, dst")
    cli("upgrade", "ops", error="signature changed")
    assert lock.read_bytes() == original
    assert (project / ".asmr/include/asmr-reuse/ops/step.inc").read_text() == old_macro
    key = digest(new_macro.encode())
    assert not (root / "cache/asmr/reuse/sha256" / key[:2] / key).exists()

    for i in range(1200):
        publish(f"layer{i:04}", "entry", "1.0.0",
                [(f"layer{(i + 1) % 1200:04}::entry", "=1.0.0")])
    cli("add", "layer0000::entry")
    chosen_layers = {name: version for name, version in json.loads(lock.read_bytes())["versions"].items()
                     if name.startswith("layer")}
    assert len(chosen_layers) == 1200 and set(chosen_layers.values()) == {"1.0.0"}

    (project / "asmr.lock").write_text('[pkg.sample]\nversion = "2.0.0"\n')
    original = lock.read_bytes()
    cli("add", "sample::probe@=1.0.0", error="already selected at 2.0.0")
    assert lock.read_bytes() == original

print("Verified pin replacement, conflict and corruption rollback, and a 1,200-package cycle.")
