#!/usr/bin/env python3
"""Verify paged symbol discovery using the same generator as the registry."""

from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from functools import partial
import gzip
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from threading import Barrier, BrokenBarrierError, Thread

asmr, generator = (Path(arg).resolve() for arg in sys.argv[1:])


class Handler(SimpleHTTPRequestHandler):
    requests = []
    compressed = {}
    gated = {}

    def do_GET(self):
        self.requests.append(self.path)
        if self.path in self.gated:
            try:
                self.gated[self.path].wait(timeout=5)
            except BrokenBarrierError:
                self.send_error(503, "independent API requests did not overlap")
                return
        if self.path in self.compressed and self.headers.get("Accept-Encoding") == "gzip":
            packed = self.compressed[self.path]
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Encoding", "gzip")
            self.send_header("Content-Length", str(len(packed)))
            self.end_headers()
            self.wfile.write(packed)
            return
        super().do_GET()

    def log_message(self, *_):
        pass


with tempfile.TemporaryDirectory(prefix="asmr-pin-search-") as temporary:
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
    def history(entry, scope, page=1):
        key = hashlib.sha256(f"{entry}@{scope}".encode()).hexdigest()
        return f"/reuse/v1/history/{key[:2]}/{key}/{page}.json"

    metadata_path = f"/reuse/v1/packages/p/1.0.0/{digest}.json"
    symbol_key = hashlib.sha256(symbol.encode()).hexdigest()
    crowded = schema / "symbols" / symbol_key[:2] / f"{symbol}.json"
    crowded.parent.mkdir(parents=True, exist_ok=True)
    crowded.write_text(json.dumps({
        "p": {"1.0.0": digest},
        "rival": {"0.2.7": digest, **{f"1.0.{i}": digest for i in range(60_000)}},
    }))
    assert crowded.stat().st_size > 4 << 20
    obj = root / metadata_path[1:]
    obj.parent.mkdir(parents=True, exist_ok=True)
    obj.write_bytes(metadata)

    selected = "1.0.29999"
    large_key = hashlib.sha256(f"rival::{symbol}".encode()).hexdigest()
    large_history = schema / "exports" / large_key[:2] / f"{large_key}.json"
    pin_key = hashlib.sha256(f"rival::{symbol}@{selected}".encode()).hexdigest()
    pin_path = f"/reuse/v1/pins/{pin_key[:2]}/{pin_key}.json"
    exact_record = f"/reuse/v1/packages/rival/{selected}/{digest}.json"
    record = root / exact_record[1:]
    record.parent.mkdir(parents=True)
    record.write_bytes(metadata)
    old_meta = f"/reuse/v1/packages/rival/0.2.7/{digest}.json"
    record = root / old_meta[1:]
    record.parent.mkdir(parents=True)
    record.write_bytes(metadata)
    latest = "1.0.59999"
    latest_key = hashlib.sha256(f"rival::{symbol}@latest".encode()).hexdigest()
    latest_path = f"/reuse/v1/pins/{latest_key[:2]}/{latest_key}.json"
    latest_meta = f"/reuse/v1/packages/rival/{latest}/{digest}.json"
    record = root / latest_meta[1:]
    record.parent.mkdir(parents=True)
    record.write_bytes(metadata)
    (root / "asmr.toml").write_text('[package]\nname="probe"\nversion="0.1.0"\n')

    legacy_name = "legacy_api"
    legacy_key = hashlib.sha256(legacy_name.encode()).hexdigest()
    legacy = schema / "symbols" / legacy_key[:2] / f"{legacy_name}.json"
    legacy.parent.mkdir(parents=True, exist_ok=True)
    legacy.write_text(json.dumps({"p": {"1.0.0": digest}}))
    for name, rows in (("gate", {"gate": {"1.0.0": digest}}), ("retry", {"retry": {}})):
        for i in range(70 if name == "retry" else 1):
            release = f"1.0.{i}"
            contents = (json.dumps({"files": [], "requires": [["gate::gate", "=2.0.0" if i > 34 else "=1.0.0"]]}).encode()
                        if name == "retry" else metadata)
            pointer = hashlib.sha256(contents).hexdigest()
            rows[name][release] = pointer
            dest = schema / "packages" / name / release / f"{pointer}.json"
            dest.parent.mkdir(parents=True)
            dest.write_bytes(contents)
        key = hashlib.sha256(name.encode()).hexdigest()
        dest = schema / "symbols" / key[:2] / f"{name}.json"
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(json.dumps(rows))
    contracts = {
        "macro": {"signature": "tag_pick_macro target, width",
                  "declared_contract": "in: rdi | clobber: rax | ret: rax"},
        "constant": {"value": "17"},
        "function": {"declared_contract": "in: rdi | clobber: rax | ret: rax"},
        "data": {},
    }
    for kind, count in (("macro", 35), ("constant", 1), ("function", 1), ("data", 1)):
        typed = json.dumps({"kind": kind, "files": [], "requires": [], **contracts[kind]}).encode()
        pointer = hashlib.sha256(typed).hexdigest()
        dest = schema / "packages/typed/1.0.0" / f"{pointer}.json"
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(typed)
        for i in range(count):
            name = f"tag_pick_{kind}_{i:02}"
            dest = schema / "symbols/01" / f"{name}.json"
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text(json.dumps({"typed": {"1.0.0": pointer}}))
    exact_record_bytes = json.dumps({"kind": "macro",
                                     "files": [{"kind": "inc", "sha256": "e" * 64, "size": 512,
                                                "gzip": {"size": 121}}],
                                     "requires": [["dep::seed", ""]],
                                     "signature": "exact_needle target"}).encode()
    exact_pointer = hashlib.sha256(exact_record_bytes).hexdigest()
    exact_record_path = schema / "packages/precise/2.0.0" / f"{exact_pointer}.json"
    exact_record_path.parent.mkdir(parents=True)
    exact_record_path.write_bytes(exact_record_bytes)
    for name in ["exact_needle", "exact_NEEDLE", *(f"a_exact_needle_{i:02d}" for i in range(40))]:
        (schema / "symbols/01" / f"{name}.json").write_text(json.dumps({"precise": {"2.0.0": exact_pointer}}))
    oversized = json.dumps({"kind": "macro", "files": [], "requires": [],
                            "signature": "wide " + "字" * 100}).encode()
    pointer = hashlib.sha256(oversized).hexdigest()
    (schema / "packages/typed/1.0.0" / f"{pointer}.json").write_bytes(oversized)
    (schema / "symbols/01/tag_wide.json").write_text(json.dumps({"typed": {"1.0.0": pointer}}))
    raw = b".equ TEST_CONSTANT, 1\n"
    artifact = root / "local-export.inc"
    artifact.write_bytes(raw)
    artifact_hash = hashlib.sha256(raw).hexdigest()
    support_hash = hashlib.sha256(b"support").hexdigest()
    payload = json.dumps({
        "kind": "constant", "requires": [],
        "files": [{"sha256": artifact_hash, "kind": "inc"},
                  {"sha256": support_hash, "kind": "inc"}],
    }).encode()
    meta_hash = hashlib.sha256(payload).hexdigest()
    meta = schema / "packages/byhash/1.0.0" / f"{meta_hash}.json"
    meta.parent.mkdir(parents=True, exist_ok=True)
    meta.write_bytes(payload)
    for i in range(35):
        symbol_name = f"artifact_fixture_{i:02}"
        dest = schema / "symbols/77" / (symbol_name + ".json")
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(json.dumps({"byhash": {"1.0.0": meta_hash}}))
    history_hash = hashlib.sha256(b"same implementation across releases").hexdigest()
    history_contracts = {
        "1.0.0": "in: rdi | clobber: rax | ret: rax",
        "1.1.0": "in: rdi | clobber: rax, rdx | ret: rax",
    }
    history_pointers = {}
    for release, contract in history_contracts.items():
        data = json.dumps({"kind": "function", "requires": [], "declared_contract": contract,
                           "files": [{"sha256": history_hash, "kind": "o"}]}).encode()
        pointer = hashlib.sha256(data).hexdigest()
        dest = schema / "packages/abi-history" / release / f"{pointer}.json"
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
        history_pointers[release] = pointer
    (schema / "symbols/77/historical_function.json").write_text(json.dumps({"abi-history": history_pointers}))
    code_package = root / "code-fixture"
    (code_package / "src").mkdir(parents=True)
    (code_package / "asmr.toml").write_text(
        '[package]\nname="code"\nversion="1.0.0"\n[reuse]\n'
        'code_fingerprints=true\nmacro_fingerprints=true\nsplit_local_sections=true\nsplit_merge_constants=true\n'
    )
    (code_package / "include").mkdir()
    macro_body = "    movq \\source, %rax\n    addq $7, %rax\n"
    constant_body = "    cmpq $CODE_STEP, %rax\n    jne 1f\n    addq $CODE_STEP, %rax\n1:\n"
    (code_package / "include/macros.inc").write_text(
        "# asmr-api: in: source operand | clobber: rax | ret: rax\n"
        ".macro code_add source\n" + macro_body + ".endm\n"
        ".macro code_call value\n    movq \\value, %rdi\n    addq $CODE_STEP, %rdi\n    call code_original\n.endm\n"
        ".macro code_step\n" + constant_body + ".endm\n"
        ".macro code_address\n    movq CODE_STEP(%rip), %rax\n.endm\n"
        ".macro code_default value=CODE_STEP\n    movq \\value, %rax\n.endm\n"
    )
    body = "    movq %rdi, %rax\n    addq $7, %rax\n    ret\n"
    (code_package / "src/code.s").write_text(
        '.equ CODE_STEP, 7\n.section .text.code_original,"axG",@progbits,code_original,comdat\n'
        '.globl code_original\n.type code_original,@function\ncode_original:\n'
        + body + '.size code_original,.-code_original\n'
        '.section .text.code_wrapper,"axG",@progbits,code_wrapper,comdat\n'
        '.globl code_wrapper\n.type code_wrapper,@function\ncode_wrapper:\n'
        '    call code_original\n    ret\n.size code_wrapper,.-code_wrapper\n'
        '.section .rodata.code_table,"aG",@progbits,code_lookup,comdat\n'
        '.p2align 3\n.Ltable: .quad 7, 11\n'
        '.section .text.code_lookup,"axG",@progbits,code_lookup,comdat\n'
        '.globl code_lookup\n.type code_lookup,@function\ncode_lookup:\n'
        '    leaq .Ltable+8(%rip), %rax\n    movq (%rax), %rax\n    ret\n'
        '.size code_lookup,.-code_lookup\n'
    )
    recursive_source = (
        '.section .text.code_recursive,"ax",@progbits\n'
        '.globl code_recursive\n.type code_recursive,@function\ncode_recursive:\n'
        '    testq %rdi, %rdi\n    jz 1f\n    decq %rdi\n'
        '    call code_recursive@PLT\n1:  ret\n'
        '.size code_recursive,.-code_recursive\n'
    )
    (code_package / "src/recursive.s").write_text(recursive_source)
    state_source = (
        '.section .bss.counter,"aw",@nobits\n.p2align 3\ncounter: .zero 8\n'
        '.section .text.code_state,"axG",@progbits,code_state,comdat\n'
        '.globl code_state\n.type code_state,@function\ncode_state:\n'
        '    cmpb $0, counter(%rip)\n    incq counter(%rip)\n    movq counter(%rip), %rax\n    ret\n'
        '.size code_state,.-code_state\n'
    )
    (code_package / "src/state.s").write_text(state_source)
    merge_source = (
        '.section .rodata.cst8,"aM",@progbits,8\n.p2align 3\n'
        '    .quad 99\nmerge_value: .quad 729\n'
        '.section .text.code_merge,"ax",@progbits\n.globl code_merge\ncode_merge:\n'
        '    movq merge_value(%rip), %rax\n    ret\n'
    )
    (code_package / "src/merge.s").write_text(merge_source)
    publisher = Path(__file__).resolve().parents[1] / "scripts/publish-reuse.py"
    legacy_published = root / "literal-legacy"
    subprocess.run([sys.executable, publisher, "--out", legacy_published, code_package], check=True)
    manifest = code_package / "asmr.toml"
    with manifest.open("a") as config:
        config.write("macro_fingerprints_with_constants=true\n")
    published = root / "fingerprinted"
    subprocess.run([sys.executable, publisher, "--out", published, code_package], check=True)
    shutil.copytree(published / "index/reuse/v1", schema, dirs_exist_ok=True)
    records = [json.loads(record.read_bytes()) for record in (schema / "packages/code/1.0.0").glob("*.json")]
    code_records = {record["files"][0]["name"]: record for record in records if "code_sha256" in record}
    code_hash = code_records["code::code_original"]["code_sha256"]
    wrapper = code_records["code::code_wrapper"]
    assert wrapper["requires"] == [["code::code_original", ""]]
    wrapper_hash = wrapper["code_sha256"]
    lookup_hash = code_records["code::code_lookup"]["code_sha256"]
    recursive_hash = code_records["code::code_recursive"]["code_sha256"]
    state_record = next(record for record in records if record["files"][0]["name"] == "code::code_state")
    assert len(state_record["files"]) == 2 and "code_sha256" not in state_record
    state_hash = state_record["private_code_sha256"]
    merge_record = next(record for record in records if record["files"][0]["name"] == "code::code_merge")
    merge_hash = merge_record["private_code_sha256"]
    merge_sidecar, = (schema / "source-code-records/code/1.0.0/code_merge").glob("*.json")
    source_merge_hash = json.loads(merge_sidecar.read_bytes())["source_private_code_sha256"]
    assert source_merge_hash != merge_hash and "source_private_code_sha256" not in merge_record
    merge_objects = [published / "assets/code/1.0.0" / f"reuse-{item['sha256']}.o"
                     for item in merge_record["files"]]
    macros_by_name = {record["files"][0]["name"]: record for record in records if record.get("kind") == "macro"}
    assert {name for name, record in macros_by_name.items() if "macro_sha256" in record} == {
        "code/code_add", "code/code_step",
    }
    legacy_records = [json.loads(p.read_bytes()) for p in
                      (legacy_published / "index/reuse/v1/packages/code/1.0.0").glob("*.json")]
    assert [record["files"][0]["name"] for record in legacy_records if "macro_sha256" in record] == [
        "code/code_add",
    ]
    macro_hash = macros_by_name["code/code_add"]["macro_sha256"]
    macro_params_hash = macros_by_name["code/code_add"]["macro_params_sha256"]
    literal_hash = macros_by_name["code/code_step"]["macro_sha256"]
    legacy_index = legacy_published / "index"
    legacy_env = dict(os.environ, ASMR_INDEX=legacy_index.as_uri(), XDG_CACHE_HOME=str(root / "legacy-cache"))
    backfill = [sys.executable, publisher.with_name("backfill-reuse-code.py"), "--macros"]
    legacy_backfill = backfill + ["--out", legacy_index / "reuse/v1"]
    legacy_path = Path(subprocess.check_output(legacy_backfill + ["code::code_step@=1.0.0"],
                                               env=legacy_env, text=True).strip())
    legacy_metadata = legacy_index / "reuse/v1/packages/code/1.0.0" / legacy_path.name
    assert hashlib.sha256(legacy_metadata.read_bytes()).hexdigest() == legacy_path.stem
    assert "macro_sha256" not in json.loads(legacy_metadata.read_bytes())
    assert json.loads(legacy_path.read_bytes())["macro_sha256"] == literal_hash
    failure = subprocess.run(legacy_backfill + ["code::code_call@=1.0.0"], env=legacy_env,
                             capture_output=True, text=True)
    assert failure.returncode and "macro has sparse dependencies" in failure.stderr, failure
    assert len(list(legacy_path.parent.glob("*.json"))) == 1
    dependent = macros_by_name["code/code_call"]
    dependent_path = Path(subprocess.check_output(
        legacy_backfill + ["--macro-deps", "code::code_call@=1.0.0"],
        env=legacy_env, text=True).strip())
    assert all(dependent[field] == value for field, value in json.loads(dependent_path.read_bytes()).items()
               if field.startswith("macro_"))
    private_path = Path(subprocess.check_output(
        [sys.executable, publisher.with_name("backfill-reuse-code.py"), "--out", schema,
         "--private-relocs", "code::code_lookup@=1.0.0"],
        env=dict(legacy_env, ASMR_INDEX=(published / "index").as_uri()), text=True).strip())
    private_hash = json.loads(private_path.read_bytes())["private_code_sha256"]
    section_package = root / "section-package"
    (section_package / "src").mkdir(parents=True)
    (section_package / "asmr.toml").write_text('[package]\nname="sectioned"\nversion="1.0.0"\n')
    section_names = ["sectioned_first", "sectioned_second"]
    (section_package / "src/kernel.s").write_text("".join(
        f'.section .text.{name},"ax",@progbits\n.globl {name}\n.type {name},@function\n{name}:\n'
        f".cfi_startproc\n    movl ${value}, %eax\n    ret\n.cfi_endproc\n.size {name},.-{name}\n"
        for name, value in zip(section_names, (401, 402), strict=True)
    ))
    section_release = root / "section-release"
    subprocess.run([sys.executable, publisher, "--out", section_release, section_package], check=True)
    section_schema = section_release / "index/reuse/v1"
    section_metadata, = (section_schema / "packages/sectioned/1.0.0").glob("*.json")
    original_metadata = section_metadata.read_bytes()
    section_hashes = []
    for name in section_names:
        sidecar = Path(subprocess.check_output(
            [sys.executable, publisher.with_name("backfill-reuse-code.py"), "--out", section_schema,
             "--function-section", f"sectioned::{name}@=1.0.0"],
            env=dict(legacy_env, ASMR_INDEX=(section_release / "index").as_uri()), text=True).strip())
        assert sidecar == section_schema / "code-records/sectioned/1.0.0" / name / section_metadata.name
        section_hashes.append(json.loads(sidecar.read_bytes())["code_sha256"])
    assert section_metadata.read_bytes() == original_metadata and len(set(section_hashes)) == 2
    shutil.copytree(section_schema, schema, dirs_exist_ok=True)

    priced = schema / "packages/priced/1.0.0"
    priced.mkdir(parents=True)

    def priced_record(record):
        payload = json.dumps(record).encode()
        pointer = hashlib.sha256(payload).hexdigest()
        (priced / f"{pointer}.json").write_bytes(payload)
        return pointer

    primary, shared, support, unrelated = [hashlib.sha256(x).hexdigest() for x in (b"p", b"s", b"q", b"u")]
    files = [{"kind": "o", "name": f"priced::{name}", "sha256": key, "size": size}
             for name, key, size in (("main", primary, 150), (".shared", shared, 170), (".support", support, 140))]
    left = priced_record({"bundle": {"members": [primary, shared], "size": 120}})
    right = priced_record({"bundle": {"members": [shared, support], "size": 110}})
    wrong = priced_record({"bundle": {"members": [shared, unrelated], "size": 1}})
    for name, bundle, count in (("priced_overlap", right, 2), ("priced_legacy_group", right, None),
                                ("priced_unrelated", wrong, 2)):
        record = {"kind": "function", "files": files, "requires": [["helper::needed", ""]],
                  "bundle_index": left, "bundle_index_member_count": 2, "object_bundle": bundle}
        if count is not None:
            record["object_bundle_member_count"] = count
        symbol_path = schema / "symbols/00" / f"{name}.json"
        symbol_path.write_text(json.dumps({"priced": {"1.0.0": priced_record(record)}}))
    dependent_macros = root / "dependent-macros.inc"
    dependent_macros.write_text(".macro wrapper value\n    movq \\value, %rdi\n    addq $7, %rdi\n"
                                "    call code_original\n.endm\n")
    literal_macros = root / "literal-macros.inc"
    literal_macros.write_text(".macro step\n" + constant_body.replace("CODE_STEP", "7") + ".endm\n"
                              ".macro different_step\n" + constant_body.replace("CODE_STEP", "8") + ".endm\n")
    macros = root / "local-macros.inc"
    macros.write_text("".join(f".macro {name} source\n{text}.endm\n"
                               for name, text in (("alpha", macro_body), ("beta", macro_body),
                                                  ("gamma", macro_body.replace("$7", "$8")))))
    second_macro_file = root / "second-macros.inc"
    second_macro_file.write_text(".macro alpha source\n" + macro_body + ".endm\n")
    renamed_macros = root / "renamed-macros.inc"
    renamed_macros.write_text(
        ".macro positional value\n" + macro_body.replace("\\source", "\\value") + ".endm\n"
        ".macro another arg\n" + macro_body.replace("\\source", "\\arg") + ".endm\n"
        ".macro required arg:req\n" + macro_body.replace("\\source", "\\arg") + ".endm\n"
        ".macro loop arg\n    .irp arg, 1, 2\n    .byte \\arg\n    .endr\n.endm\n"
    )
    alternate_macros = root / "alternate-macros.inc"
    alternate_macros.write_text(".altmacro\n" + renamed_macros.read_text())

    def assemble_fixture(name, source):
        assembly = root / f"{name}.s"
        assembly.write_text(source)
        output = root / f"{name}.o"
        subprocess.run(["as", "--64", assembly, "-o", output], check=True)
        return output

    module_source = (code_package / "src/code.s").read_text()
    recursive = assemble_fixture("recursive", recursive_source.replace("code_recursive", "local_recursive"))
    other_recursive = assemble_fixture("other_recursive",
                                       recursive_source.replace("call code_recursive", "call other_callee"))
    state = assemble_fixture("local_state", state_source.replace("code_state", "local_state").replace(
        "local_state:\n", "local_state:\n.globl __asmr_private_alias\n.hidden __asmr_private_alias\n"
        "__asmr_private_alias:\n"))
    full_module = assemble_fixture("full_module", module_source)
    merge_original = assemble_fixture("merge_original", merge_source.replace("code_merge", "local_merge"))
    merge_different = assemble_fixture("merge_different",
                                       merge_source.replace("code_merge", "local_merge").replace("729", "730"))
    hidden_callee = assemble_fixture("hidden_callee", module_source.replace(
        ".globl code_original\n", ".globl code_original\n.hidden code_original\n"))
    shared_callee = assemble_fixture("shared_callee", module_source.replace(
        "code_original:\n", ".globl second_entry\nsecond_entry:\ncode_original:\n"))
    renamed = assemble_fixture("renamed", ".text\n.globl renamed\nrenamed:\n" + body)
    extra_functions = "".join(
        f'.section .text.unknown_{i},"ax"\n.globl unknown_{i}\nunknown_{i}:\n    movl ${4791+i}, %eax\n    ret\n'
        for i in range(32)
    )
    filter_batch = assemble_fixture("filter_batch", ".text\n.globl known\nknown:\n" + body + extra_functions)
    filter_misses = assemble_fixture("filter_misses", extra_functions)
    prefixes = [code_hash[0], *(prefix for prefix in "0123456789abcdef" if prefix != code_hash[0])][:3]
    selected_hashes = {prefix: [] for prefix in prefixes}
    shard_counts = dict(zip(prefixes, (12, 2, 1), strict=True))
    for n in range(10_000, 15_000):
        instruction_bytes = b"\xb8" + n.to_bytes(4, "little") + b"\xc3"
        fingerprint = hashlib.sha256(b"asmr/x86_64/code/v1\0" + instruction_bytes).hexdigest()
        if fingerprint[0] in selected_hashes:
            bucket_hashes = selected_hashes[fingerprint[0]]
            if len(bucket_hashes) < shard_counts[fingerprint[0]]:
                bucket_hashes.append((n, fingerprint))
    assert {prefix: len(values) for prefix, values in selected_hashes.items()} == shard_counts
    shard_batch = assemble_fixture("shard_batch", ".text\n.globl known\nknown:\n" + body + "".join(
        f'.section .text.unknown_{n},"ax"\n.globl unknown_{n}\nunknown_{n}:\n    movl ${n}, %eax\n    ret\n'
        for selected in selected_hashes.values() for n, _ in selected
    ))
    table_fixture = ('.section .rodata.renamed,"a"\n.p2align 3\nlocal_table: .quad 7, 11\n'
                     '.text\n.globl local_lookup\nlocal_lookup:\n'
                     '    leaq local_table+8(%rip), %rax\n    movq (%rax), %rax\n    ret\n')
    table = assemble_fixture("table", table_fixture)
    support_symbol = "__asmr_private_test_table"
    private_main = assemble_fixture("private_main",
        ".text\n" + table_fixture.split(".text\n", 1)[1].replace("local_table", support_symbol))
    private_support = assemble_fixture("private_support",
        f'.section .rodata.renamed,"a"\n.globl {support_symbol}\n.hidden {support_symbol}\n'
        f'.p2align 3\n{support_symbol}: .quad 7, 11\n')
    changed_table = assemble_fixture("changed_table", table_fixture.replace("7, 11", "7, 12"))
    different_offset = assemble_fixture("different_offset", table_fixture.replace("local_table+8", "local_table"))
    writable_table = assemble_fixture("writable_table", table_fixture.replace('.rodata.renamed,"a"', '.data.renamed,"aw"'))
    relocated_table = assemble_fixture("relocated_table", table_fixture.replace("7, 11", "7, external"))
    different = assemble_fixture("different", ".text\n.globl different\ndifferent:\n"
                                 + body.replace("$7", "$8"))
    relocated = assemble_fixture("relocated", ".text\n.globl relocated\nrelocated:\n"
                                 "    leaq external(%rip), %rax\n    ret\n")
    multiple = assemble_fixture("multiple", ".text\n.globl a, b\na:\n    ret\nb:\n    ret\n")
    sized_source = ".text\n.type code_original,@function\n" + "".join(
        f".globl {name}\n.type {name},@function\n{name}:\n{text}.size {name},.-{name}\n"
        for name, text in (("plain", body), ("redirect", "    call code_original\n    ret\n"))
    )
    sized = assemble_fixture("sized", sized_source)
    unsized_external = assemble_fixture(
        "unsized_external",
        "\n".join(line for line in sized_source.split("\n") if not line.startswith(".size ")),
    )
    unsized = assemble_fixture("unsized", ".text\n.globl plain\n.type plain,@function\nplain:\n" + body
                               + ".globl tail\ntail:\n    ret\n")
    unsized_alias = assemble_fixture("unsized_alias", ".text\n.globl first, alias, end\nfirst:\nalias:\n"
                                     + body + "end:\n    ret\n")
    overlap = assemble_fixture("overlap", ".text\n.globl first, second\n.type first,@function\n"
                               ".type second,@function\nfirst:\n    nop\nsecond:\n"
                               + body + ".size second,.-second\n.size first,.-first\n")
    sections = assemble_fixture("sections", "".join(
        f'.section .text.{name},"ax",@progbits\n.globl {name}\n{name}:\n' + text
        for name, text in (("alpha", body), ("beta", body), ("gamma", body.replace("$7", "$8")),
                           ("uses_data", "    movl constant(%rip), %eax\n    ret\n"))
    ) + ".data\nconstant:\n    .long 123\n")
    aliases = assemble_fixture("aliases",
        '.section .text.shared,"ax",@progbits\n.globl alias_one, alias_two\n'
        ".type alias_one,@function\nalias_one:\nalias_two:\n" + body
        + ".size alias_one,.-alias_one\n")
    workspace = root / "match-workspace"
    header_project = workspace / "header-project"
    (header_project / "include").mkdir(parents=True)
    (header_project / ".asmr/include").mkdir(parents=True)
    (header_project / "asmr.toml").write_text(
        '[package]\nname="headers"\n[exports]\nprefix="demo_"\n[reuse]\nexports=["compat"]\n'
    )
    (header_project / "include/api.inc").write_text(
        '.include "dependency.inc"\n' + "".join(
            f'.section .text.{name},"ax",@progbits\n.globl {name}\n{name}:\n{body}'
            for name in ("demo_entry", "compat")
        )
    )
    (header_project / ".asmr/include/dependency.inc").write_text(
        '.section .text.dep,"ax",@progbits\n.globl dependency\ndependency:\n' + body
    )
    source_projects = [workspace / "first-project", workspace / "second-project"]
    source_units = []
    for i, project in enumerate(source_projects):
        (project / "src").mkdir(parents=True)
        (project / ".asmr/include").mkdir(parents=True)
        (project / "asmr.toml").write_text(f'[package]\nname="local-{i}"\n')
        (project / ".asmr/include/body.inc").write_text(body)
        source_unit = project / "src/main.s"
        source_unit.write_text(f'.text\n.globl entry_{i}\nentry_{i}:\n.include "body.inc"\n')
        source_units.append(source_unit)
    local = assemble_fixture("local",
        '.section .text.helper,"ax",@progbits\n.type helper,@function\nhelper:\n'
        + body + ".size helper,.-helper\n")
    combined = root / "aliases-local.o"
    subprocess.run(["ld", "-r", "-o", combined, aliases, local], check=True)
    duplicate = root / "duplicate-locals.o"
    subprocess.run(["ld", "-r", "--unique=.text.helper", "-o", duplicate, local, local], check=True)
    local_wrapper = assemble_fixture("local-wrapper",
        '.section .text.other,"ax",@progbits\n.type helper,@function\n.type code_original,@function\n'
        "helper:\n    call code_original\n    ret\n.size helper,.-helper\n")
    mixed = root / "mixed-locals.o"
    subprocess.run(["ld", "-r", "-o", mixed, local, local_wrapper], check=True)
    wrappers = assemble_fixture("wrappers", ".type code_original,@function\n.type other_target,@function\n" + "".join(
        f'.section .text.{name},"ax",@progbits\n.globl {name}\n{name}:\n'
        f'    call {target}\n    ret\n'
        for name, target in (("local_wrapper", "code_original"), ("local_duplicate", "code_original"),
                             ("other_wrapper", "other_target"), ("different_addend", "code_original+1"))
    ))
    subprocess.run([sys.executable, generator, "--root", schema], check=True)

    with ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=root)) as server:
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            env = os.environ | {"ASMR_INDEX": f"http://127.0.0.1:{server.server_port}",
                                "XDG_CACHE_HOME": str(root / "cache")}
            def match(*args):
                Handler.requests.clear()
                answer = subprocess.check_output([asmr, "reuse", "match", *args], cwd=root, env=env)
                return json.loads(answer)

            def shard(sha, page=1):
                return f"/reuse/v1/artifacts/{sha[:2]}/{sha}/{page}.json"

            first = match(artifact_hash)
            assert len(first["results"]) == 32 and first["next_page"] == 2
            assert first["results"][0] == {
                "export": "byhash::artifact_fixture_00", "version": "1.0.0", "kind": "constant",
            }
            assert Handler.requests == [shard(artifact_hash)]
            artifact_page = shard(artifact_hash)
            row = first["results"][0]
            Handler.compressed[artifact_page] = gzip.compress(json.dumps({
                "results": [row | {"unexpected": "ignored"}], "next_page": None,
                "symbols": ["forged_symbol"],
            }).encode())
            assert match(artifact_hash, "--contracts") == {"results": [row], "next_page": None}
            for payload, message in (
                ({"results": [row] * 33, "next_page": None}, b"invalid artifact match page"),
                ({"results": [], "next_page": 3}, b"invalid artifact match page"),
                ({"results": [row | {"export": "byhash::artifact_fixture_00@=1"}], "next_page": None},
                 b"invalid artifact match result"),
            ):
                Handler.compressed[artifact_page] = gzip.compress(json.dumps(payload).encode())
                response = subprocess.run([asmr, "reuse", "match", artifact_hash],
                                          cwd=root, env=env, capture_output=True)
                assert response.returncode and message in response.stderr, response
            del Handler.compressed[artifact_page]
            second = match("--file", artifact, "--page", "2")
            assert len(second["results"]) == 3 and second["next_page"] is None
            assert Handler.requests == [shard(artifact_hash, 2)]
            assert match(support_hash) == {"results": [], "next_page": None}
            assert Handler.requests == [shard(support_hash), "/reuse/v1/artifacts/index.json"]
            assert match(history_hash, "--contracts") == {
                "results": [
                    {"export": "abi-history::historical_function", "version": release,
                     "kind": "function", "declared_contract": contract}
                    for release, contract in history_contracts.items()
                ],
                "next_page": None,
            }
            assert Handler.requests == [shard(history_hash)]

            assert match("--code", renamed) == {
                "results": [{"export": "code::code_original", "version": "1.0.0", "kind": "function"}],
                "next_page": None,
            }
            assert Handler.requests == [f"/reuse/v1/code/{code_hash[:2]}/{code_hash}/1.json"]
            presence_path = "/reuse/v1/code/presence-v1.bin"
            known_path = Handler.requests[0]
            expected_batch = {"checked": 33, "matches": [{
                "symbols": ["known"],
                "results": [{"export": "code::code_original", "version": "1.0.0", "kind": "function"}],
                "next_page": None,
            }]}
            assert match("--functions", filter_batch) == expected_batch
            assert Handler.requests == [presence_path, known_path], Handler.requests
            assert match("--functions", filter_misses) == {"checked": 32, "matches": []}
            assert Handler.requests == [presence_path], Handler.requests

            # A bad checksum must fall back to the exact result pages, even
            # when the damaged bitmap would have hidden a valid match.
            Handler.compressed[presence_path] = gzip.compress(bytes(288))
            assert match("--functions", filter_batch) == expected_batch
            assert Handler.requests[0] == presence_path and len(Handler.requests) == 34
            assert known_path in Handler.requests
            del Handler.compressed[presence_path]

            Handler.compressed[presence_path] = gzip.compress(b"ASMRSHARD1\x01")
            shard_paths = [f"/reuse/v1/code/presence-shards-v1/{prefix}.bin" for prefix in prefixes]
            shards = [bytearray(256), bytearray(256)]
            for i in range(1, 17, 4):
                bit = int(code_hash[i:i + 4], 16) & 2047
                shards[0][bit >> 3] |= 1 << (bit & 7)
            for path, bits in zip(shard_paths[:2], shards, strict=True):
                Handler.compressed[path] = gzip.compress(hashlib.sha256(bits).digest() + bits)
            sparse_digest = selected_hashes[prefixes[2]][0][1]
            sparse_path = f"/reuse/v1/code/{sparse_digest[:2]}/{sparse_digest}/1.json"
            assert match("--functions", shard_batch) == expected_batch | {"checked": 16}
            assert sorted(Handler.requests) == sorted([presence_path, *shard_paths[:2], known_path, sparse_path])
            del Handler.compressed[shard_paths[0]]
            assert match("--functions", shard_batch) == expected_batch | {"checked": 16}
            assert len(Handler.requests) == 17 and known_path in Handler.requests, Handler.requests
            del Handler.compressed[shard_paths[1]]
            del Handler.compressed[presence_path]

            for name, key, value in zip(section_names, section_hashes, (401, 402), strict=True):
                leaf = assemble_fixture(f"{name}-leaf", f".text\n.globl leaf\nleaf:\n    movl ${value}, %eax\n    ret\n")
                assert match("--code", leaf)["results"] == [
                    {"export": f"sectioned::{name}", "version": "1.0.0", "kind": "function"}
                ]
                assert Handler.requests == [f"/reuse/v1/code/{key[:2]}/{key}/1.json"]
            matched_sources = match("--sources", source_projects[0], "--sources", source_projects[1])
            assert matched_sources == {
                "checked": 2,
                "matches": [{
                    "files": [{"path": str(source), "symbols": [f"entry_{i}"]}
                              for i, source in enumerate(source_units)],
                    "results": [{"export": "code::code_original", "version": "1.0.0", "kind": "function"}],
                    "next_page": None,
                }],
            }, matched_sources
            assert Handler.requests == [f"/reuse/v1/code/{code_hash[:2]}/{code_hash}/1.json"]
            assert not any((project / "build").exists() or (project / "asmr.reuse.lock").exists()
                           for project in source_projects)
            mixed_workspace = match("--workspace", workspace, "--cross-project")
            assert mixed_workspace == {
                "checked": 4,
                "matches": [matched_sources["matches"][0] | {
                    "files": matched_sources["matches"][0]["files"] + [
                        {"path": str(header_project), "symbols": ["compat", "demo_entry"]}
                    ]
                }],
            }, mixed_workspace
            assert Handler.requests == [f"/reuse/v1/code/{code_hash[:2]}/{code_hash}/1.json"]
            assert match("--workspace", header_project, "--cross-project") == {"checked": 2, "matches": []}
            assert not Handler.requests
            manifest = source_projects[0] / "asmr.toml"
            original_manifest = manifest.read_text()
            manifest.write_text('[package]\nname="code"\n')
            code_page = f"/reuse/v1/code/{code_hash[:2]}/{code_hash}/1.json"
            try:
                external = match("--workspace", workspace, "--external-only")
                assert external == {"checked": 4, "matches": [mixed_workspace["matches"][0] | {
                    "files": mixed_workspace["matches"][0]["files"][1:],
                }]}, external
                assert Handler.requests == [code_page], Handler.requests
                other = {"export": "second::other", "version": "1.0.0", "kind": "function"}
                original = mixed_workspace["matches"][0]["results"][0]
                Handler.compressed[code_page] = gzip.compress(json.dumps({
                    "results": [original, other], "next_page": 2,
                }).encode())
                groups = match("--workspace", workspace, "--external-only")["matches"]
                assert groups == [
                    {"files": mixed_workspace["matches"][0]["files"][:1], "results": [other], "next_page": 2},
                    {"files": mixed_workspace["matches"][0]["files"][1:],
                     "results": [original, other], "next_page": 2},
                ], groups
                assert Handler.requests == [code_page], Handler.requests
            finally:
                manifest.write_text(original_manifest)
                Handler.compressed.pop(code_page, None)
            # Workspace discovery must exceed both the explicit batch limit and
            # the old source-unit limit without splitting local duplicate groups.
            large_workspace = root / "large-match-workspace"
            for project_index in range(2):
                source_dir = large_workspace / f"large-{project_index}" / "src"
                source_dir.mkdir(parents=True)
                (source_dir.parent / "asmr.toml").write_text(f'[package]\nname="large-{project_index}"\n')
                for unit in range(65):
                    index = project_index * 65 + unit
                    unique = "".join(
                        f'.section .text.unique_{word},"ax",@progbits\n'
                        f".globl unique_{word}\nunique_{word}:\n    movl ${word+10000}, %eax\n    ret\n"
                        for word in range(index * 32, index * 32 + 32)
                    )
                    (source_dir / f"unit-{unit:02d}.s").write_text(
                        f'.text\n.globl shared_{index}\nshared_{index}:\n{body}{unique}')
            wide = match("--workspace", large_workspace, "--cross-project")
            assert wide["checked"] == 4290 and len(wide["matches"]) == 1, wide
            wide_hit, = wide["matches"]
            assert len(wide_hit["files"]) == 130 and wide_hit["results"] == mixed_workspace["matches"][0]["results"]
            assert Handler.requests == [f"/reuse/v1/code/{code_hash[:2]}/{code_hash}/1.json"], Handler.requests

            # Force exact-page fallback using a file registry, so thousands of
            # non-overlapping hashes exercise the queue without network traffic.
            presence = schema / "code/presence-v1.bin"
            bitmap = presence.read_bytes()
            presence.unlink()
            try:
                exact_wide = subprocess.check_output(
                    [asmr, "reuse", "match", "--workspace", large_workspace], cwd=root,
                    env=env | {"ASMR_INDEX": root.as_uri()})
                assert json.loads(exact_wide) == wide
            finally:
                presence.write_bytes(bitmap)
            binary_project = source_projects[0]
            (binary_project / "asmr.toml").write_text('[package]\nname="local-0"\nkind="bin"\n')
            (binary_project / "include").mkdir()
            (binary_project / "include/internal.inc").write_text(".error \"private header\"\n")
            assert match("--workspace", workspace, "--cross-project") == mixed_workspace
            shared_local = b"\x90\x90\xc3"
            for project in source_projects:
                (project / "src/other.s").write_text(
                    ".text\n.globl local_pair\nlocal_pair:\n    nop\n    nop\n    ret\n"
                )
            (source_projects[0] / "src/unique.s").write_text(".text\n.globl unique\nunique:\n    ret\n")
            assert match("--sources", source_projects[0], "--cross-project") == {"checked": 3, "matches": []}
            assert not Handler.requests
            shared = match("--sources", source_projects[0], "--sources", source_projects[1], "--cross-project")
            assert shared == {
                "checked": 5,
                "matches": [matched_sources["matches"][0], {
                    "files": [{"path": str(project / "src/other.s"), "symbols": ["local_pair"]}
                              for project in source_projects],
                    "results": [],
                    "next_page": None,
                }],
            }, shared
            local_hash = hashlib.sha256(b"asmr/x86_64/code/v1\0" + shared_local).hexdigest()
            assert sorted(Handler.requests) == sorted(
                f"/reuse/v1/code/{key[:2]}/{key}/1.json" for key in (code_hash, local_hash)
            ), Handler.requests
            broken_source = source_projects[0] / "src/broken.s"
            broken_source.write_text(".error \"test broken source\"\n")
            partial_scan = match("--sources", source_projects[0], "--sources", source_projects[1],
                                 "--cross-project", "--skip-unassemblable")
            skipped = partial_scan.pop("skipped")
            assert len(skipped) == 1 and skipped[0]["path"] == str(broken_source), skipped
            assert "test broken source" in skipped[0]["error"], skipped
            assert partial_scan == shared, partial_scan
            assert sorted(Handler.requests) == sorted(
                f"/reuse/v1/code/{key[:2]}/{key}/1.json" for key in (code_hash, local_hash)
            ), Handler.requests
            broken_source.unlink()
            assert match("--functions", renamed, "--functions", full_module) == {
                "checked": 2,
                "matches": [{
                    "files": [{"path": str(renamed), "symbols": ["renamed"]},
                              {"path": str(full_module), "symbols": ["code_original"]}],
                    "results": [{"export": "code::code_original", "version": "1.0.0", "kind": "function"}],
                    "next_page": None,
                }],
            }
            assert Handler.requests == [f"/reuse/v1/code/{code_hash[:2]}/{code_hash}/1.json"]
            assert match("--functions", recursive, "--extern-relocs") == {
                "checked": 1,
                "matches": [{"symbols": ["local_recursive"],
                             "results": [{"export": "code::code_recursive", "version": "1.0.0", "kind": "function"}],
                             "next_page": None}],
            }
            assert Handler.requests == [f"/reuse/v1/code/{recursive_hash[:2]}/{recursive_hash}/1.json"]
            assert match("--functions", other_recursive, "--extern-relocs") == {"checked": 1, "matches": []}
            assert match("--functions", table) == {"checked": 0, "matches": []}
            assert not Handler.requests
            assert match("--functions", table, "--rodata") == {
                "checked": 1,
                "matches": [{
                    "symbols": ["local_lookup"],
                    "results": [{"export": "code::code_lookup", "version": "1.0.0", "kind": "function"}],
                    "next_page": None,
                }],
            }
            assert Handler.requests == [f"/reuse/v1/code/{lookup_hash[:2]}/{lookup_hash}/1.json"]
            for local_object, extra in ((table, []), (private_main, ["--support", private_support])):
                assert match("--functions", local_object, "--private-relocs", *extra) == {
                    "checked": 1,
                    "matches": [{
                        "symbols": ["local_lookup"],
                        "results": [{"export": "code::code_lookup", "version": "1.0.0", "kind": "function"}],
                        "next_page": None,
                    }],
                }
                assert Handler.requests == [f"/reuse/v1/code/{private_hash[:2]}/{private_hash}/1.json"]
            for different_table in (changed_table, different_offset, writable_table):
                assert match("--functions", different_table, "--private-relocs") == {"checked": 1, "matches": []}
            assert match("--functions", relocated_table, "--private-relocs") == {"checked": 1, "matches": []}
            merge_main, merge_support = merge_objects
            for candidate, support, entry_point, fingerprint in (
                (merge_original, [], "local_merge", source_merge_hash),
                (merge_main, ["--support", merge_support], "code_merge", merge_hash),
            ):
                assert match("--functions", candidate, "--private-relocs", *support) == {
                    "checked": 1,
                    "matches": [{
                        "symbols": [entry_point],
                        "results": [{"export": "code::code_merge", "version": "1.0.0", "kind": "function"}],
                        "next_page": None,
                    }],
                }
                assert Handler.requests == [f"/reuse/v1/code/{fingerprint[:2]}/{fingerprint}/1.json"]
            assert match("--functions", merge_different, "--private-relocs") == {"checked": 1, "matches": []}
            assert match("--functions", state, "--private-relocs") == {
                "checked": 1,
                "matches": [{
                    "symbols": ["local_state"],
                    "results": [{"export": "code::code_state", "version": "1.0.0", "kind": "function"}],
                    "next_page": None,
                }],
            }
            assert Handler.requests == [f"/reuse/v1/code/{state_hash[:2]}/{state_hash}/1.json"]
            for different_table in (changed_table, different_offset):
                assert match("--functions", different_table, "--rodata") == {"checked": 1, "matches": []}
            for unsupported_table in (writable_table, relocated_table):
                assert match("--functions", unsupported_table, "--rodata") == {"checked": 0, "matches": []}
                assert not Handler.requests
            assert match("--code", different) == {"results": [], "next_page": None}
            missing_code = Handler.requests[0]
            assert match("--functions", sections) == {
                "checked": 3,
                "matches": [{
                    "symbols": ["alpha", "beta"],
                    "results": [{"export": "code::code_original", "version": "1.0.0", "kind": "function"}],
                    "next_page": None,
                }],
            }
            assert sorted(Handler.requests) == sorted([
                f"/reuse/v1/code/{code_hash[:2]}/{code_hash}/1.json", missing_code,
            ]), Handler.requests
            assert match("--functions", multiple) == {"checked": 0, "matches": []}
            assert not Handler.requests
            sized_match = match("--functions", sized, "--extern-relocs")
            assert sized_match["checked"] == 2, sized_match
            assert {row["symbols"][0]: row["results"][0]["export"] for row in sized_match["matches"]} == {
                "plain": "code::code_original",
                "redirect": "code::code_wrapper",
            }, sized_match
            assert sorted(Handler.requests) == sorted(
                f"/reuse/v1/code/{key[:2]}/{key}/1.json" for key in (code_hash, wrapper_hash)
            ), Handler.requests
            assert match("--functions", unsized) == {"checked": 0, "matches": []}
            assert match("--functions", overlap) == {"checked": 0, "matches": []}
            assert not Handler.requests
            assert match("--functions", unsized, "--symbol-ranges") == {
                "checked": 2,
                "matches": [{
                    "symbols": ["plain"],
                    "results": [{"export": "code::code_original", "version": "1.0.0", "kind": "function"}],
                    "next_page": None,
                }],
            }
            ret_hash = hashlib.sha256(b"asmr/x86_64/code/v1\0\xc3").hexdigest()
            assert sorted(Handler.requests) == sorted(
                f"/reuse/v1/code/{key[:2]}/{key}/1.json" for key in (code_hash, ret_hash)
            ), Handler.requests
            assert match("--functions", unsized_alias, "--symbol-ranges") == {"checked": 1, "matches": []}
            assert match("--functions", overlap, "--symbol-ranges") == {"checked": 0, "matches": []}
            assert match("--functions", unsized_external, "--symbol-ranges", "--extern-relocs") == sized_match
            assert match("--headers", header_project) == {
                "checked": 2,
                "matches": [{
                    "symbols": ["compat", "demo_entry"],
                    "results": [{"export": "code::code_original", "version": "1.0.0", "kind": "function"}],
                    "next_page": None,
                }],
            }
            assert Handler.requests == [f"/reuse/v1/code/{code_hash[:2]}/{code_hash}/1.json"]
            broken_header = header_project / "include/broken.inc"
            broken_header.write_text(".error \"test broken header\"\n")
            partial_headers = match("--headers", header_project, "--skip-unassemblable")
            skipped = partial_headers.pop("skipped")
            assert len(skipped) == 1 and skipped[0]["path"] == str(header_project), skipped
            assert "test broken header" in skipped[0]["error"], skipped
            assert partial_headers == {"checked": 0, "matches": []} and not Handler.requests
            broken_header.unlink()
            assert match("--functions", combined) == {
                "checked": 3,
                "matches": [{
                    "symbols": ["alias_one", "alias_two", "helper"],
                    "results": [{"export": "code::code_original", "version": "1.0.0", "kind": "function"}],
                    "next_page": None,
                }],
            }
            assert Handler.requests == [f"/reuse/v1/code/{code_hash[:2]}/{code_hash}/1.json"]
            assert match("--functions", duplicate) == {"checked": 0, "matches": []}
            assert not Handler.requests
            assert match("--functions", mixed, "--extern-relocs") == {"checked": 0, "matches": []}
            assert not Handler.requests
            wrapped = match("--functions", wrappers, "--extern-relocs")
            assert wrapped == {
                "checked": 4,
                "matches": [{
                    "symbols": ["local_duplicate", "local_wrapper"],
                    "results": [{"export": "code::code_wrapper", "version": "1.0.0", "kind": "function"}],
                    "next_page": None,
                }],
            }, wrapped
            assert len(Handler.requests) == 3, Handler.requests
            assert f"/reuse/v1/code/{wrapper_hash[:2]}/{wrapper_hash}/1.json" in Handler.requests
            full = match("--functions", full_module, "--extern-relocs", "--rodata")
            assert full["checked"] == 3
            assert {hit["export"] for group in full["matches"] for hit in group["results"]} == {
                "code::code_original", "code::code_wrapper", "code::code_lookup",
            }
            assert sorted(Handler.requests) == sorted(
                f"/reuse/v1/code/{key[:2]}/{key}/1.json" for key in (code_hash, wrapper_hash, lookup_hash))
            assert match("--functions", hidden_callee, "--extern-relocs") == {"checked": 0, "matches": []}
            assert not Handler.requests
            assert match("--functions", shared_callee, "--extern-relocs") == {
                "checked": 2,
                "matches": [{
                    "symbols": ["code_original", "second_entry"],
                    "results": [{"export": "code::code_original", "version": "1.0.0", "kind": "function"}],
                    "next_page": None,
                }],
            }
            # The aliases match their own code, but do not qualify as an
            # unambiguous relocation target for the wrapper.
            assert Handler.requests == [f"/reuse/v1/code/{code_hash[:2]}/{code_hash}/1.json"]
            assert match("--functions", wrappers) == {"checked": 0, "matches": []}
            assert not Handler.requests
            assert match("--functions", sections, "--extern-relocs")["checked"] == 3
            assert match("--macros", macros) == {
                "checked": 3,
                "matches": [{
                    "symbols": ["alpha", "beta"],
                    "results": [{"export": "code::code_add", "version": "1.0.0", "kind": "macro"}],
                    "next_page": None,
                }],
            }
            assert len(Handler.requests) == 2 and all("/reuse/v1/macros/" in path for path in Handler.requests)
            assert f"/reuse/v1/macros/{macro_hash[:2]}/{macro_hash}/1.json" in Handler.requests
            assert match("--macros", macros, "--macros", second_macro_file, "--macros", macros) == {
                "checked": 4,
                "matches": [{
                    "files": [{"path": str(macros), "symbols": ["alpha", "beta"]},
                              {"path": str(second_macro_file), "symbols": ["alpha"]}],
                    "results": [{"export": "code::code_add", "version": "1.0.0", "kind": "macro"}],
                    "next_page": None,
                }],
            }
            assert len(Handler.requests) == 2
            assert Handler.requests.count(f"/reuse/v1/macros/{macro_hash[:2]}/{macro_hash}/1.json") == 1
            macro_workspace = root / "macro-workspace"
            left, right = (macro_workspace / name for name in ("left", "right"))
            left_header = left / "include/local/shared.inc"
            left_copy = left / "include/other/copy.inc"
            right_source = right / "src/shared.s"
            for project, files in ((left, [left_header, left_copy]), (right, [right_source])):
                for path in files:
                    path.parent.mkdir(parents=True, exist_ok=True)
                (project / "asmr.toml").write_text(f'[package]\nname="{project.name}"\n')
            left_header.write_bytes(macros.read_bytes())
            left_copy.write_text(".macro local_only\n    ud2\n.endm\n")
            right_source.write_bytes(second_macro_file.read_bytes())
            common = ("--workspace", macro_workspace, "--macro-templates", "--cross-project")
            first = match(*common)
            assert first == {"checked": 5, "matches": [{
                "files": [{"path": str(left_header), "symbols": ["alpha", "beta"]},
                          {"path": str(right_source), "symbols": ["alpha"]}],
                "results": [{"export": "code::code_add", "version": "1.0.0", "kind": "macro"}],
                "next_page": None,
            }]}
            assert Handler.requests == [f"/reuse/v1/macros/{macro_hash[:2]}/{macro_hash}/1.json"]
            assert match("--workspace", left, "--macro-templates", "--cross-project") == {
                "checked": 4, "matches": [],
            }
            assert not Handler.requests
            right_source.write_text(second_macro_file.read_text().replace("source", "operand"))
            assert match(*common) == {"checked": 5, "matches": []}
            assert not Handler.requests
            positional = match(*common, "--ignore-param-names")
            assert positional == first
            assert Handler.requests == [f"/reuse/v1/macro-params/{macro_params_hash[:2]}/{macro_params_hash}/1.json"]

            assert match("--macros", dependent_macros) == {"checked": 1, "matches": []}
            for flags, field, index_name in (
                ([], "macro_deps_sha256", "macro-deps"),
                (["--ignore-param-names"], "macro_deps_params_sha256", "macro-deps-params"),
            ):
                if flags:
                    dependent_macros.write_text(dependent_macros.read_text().replace("value", "operand"))
                result = match("--macros", dependent_macros, "--macro-deps", *flags)
                assert result == {
                    "checked": 1,
                    "matches": [{
                        "symbols": ["wrapper"],
                        "results": [{"export": "code::code_call", "version": "1.0.0", "kind": "macro",
                                     "requires": [["code::code_original", ""]]}],
                        "next_page": None,
                    }],
                }, result
                key = dependent[field]
                assert Handler.requests == [f"/reuse/v1/{index_name}/{key[:2]}/{key}/1.json"]
            dependent_path = Handler.requests[0]
            for fields, message in (
                ({"kind": "function", "requires": [["code::code_original", ""]]},
                 b"artifact match result is outside the requested scope"),
                ({"kind": "macro", "requires": [["code::code_original"]]},
                 b"invalid dependent macro match requirements"),
                ({"kind": "macro", "requires": [["code::code_original", "=latest"]]},
                 b"unsupported version"),
            ):
                Handler.compressed[dependent_path] = gzip.compress(json.dumps({
                    "results": [{"export": "code::code_call", "version": "1.0.0", **fields}],
                    "next_page": None,
                }).encode())
                response = subprocess.run([asmr, "reuse", "match", "--macros", dependent_macros,
                                           "--macro-deps", "--ignore-param-names"],
                                          cwd=root, env=env, capture_output=True)
                assert response.returncode and message in response.stderr, response
            del Handler.compressed[dependent_path]
            annotated = match("--macros", macros, "--contracts")
            assert annotated["matches"][0]["results"] == [{
                "export": "code::code_add", "version": "1.0.0", "kind": "macro",
                "signature": "code_add source",
                "declared_contract": "in: source operand | clobber: rax | ret: rax",
            }]
            assert len(Handler.requests) == 2 and all("/reuse/v1/macros/" in path for path in Handler.requests)
            assert match("--macros", renamed_macros) == {"checked": 4, "matches": []}
            assert match("--macros", renamed_macros, "--ignore-param-names") == {
                "checked": 3,
                "matches": [{
                    "symbols": ["another", "positional"],
                    "results": [{"export": "code::code_add", "version": "1.0.0", "kind": "macro"}],
                    "next_page": None,
                }],
            }
            assert len(Handler.requests) == 2 and all("/reuse/v1/macro-params/" in path for path in Handler.requests)
            assert f"/reuse/v1/macro-params/{macro_params_hash[:2]}/{macro_params_hash}/1.json" in Handler.requests
            assert match("--macros", alternate_macros, "--ignore-param-names") == {"checked": 0, "matches": []}
            assert not Handler.requests
            assert match("--macros", literal_macros, "--contracts") == {
                "checked": 2,
                "matches": [{
                    "symbols": ["step"],
                    "results": [{"export": "code::code_step", "version": "1.0.0",
                                 "kind": "macro", "signature": "code_step"}],
                    "next_page": None,
                }],
            }
            assert len(Handler.requests) == 2
            assert f"/reuse/v1/macros/{literal_hash[:2]}/{literal_hash}/1.json" in Handler.requests
            for path in (relocated, multiple, aliases, local, sections, artifact):
                Handler.requests.clear()
                proc = subprocess.run([asmr, "reuse", "match", "--code", path],
                                      cwd=root, env=env, capture_output=True)
                assert proc.returncode and b"one exported x86-64 function" in proc.stderr
                assert not Handler.requests

            Handler.requests.clear()
            search_key = hashlib.sha256(b"rea").hexdigest()
            search_page = f"/reuse/v1/search/{search_key[:2]}/{search_key}/1.json"
            raw_page = (root / search_page[1:]).read_bytes()
            assert len(gzip.compress(raw_page)) < len(raw_page)
            Handler.compressed[search_page] = gzip.compress(raw_page)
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

            exact_args = ["search", "--exact", "exact_needle", "--contracts", "--brief"]
            prefix = json.loads(subprocess.check_output([asmr, "reuse", "search", "exact_needle"], cwd=root, env=env))
            expected = {"export": "precise::exact_needle", "version": "2.0.0", "kind": "macro",
                        "signature": "exact_needle target"}
            assert prefix["next_page"] == 2 and not any(row["export"] == expected["export"] for row in prefix["results"])
            for directory, query, filters in (("exact", "exact_needle", []),
                    ("exact/kinds/macro", "precise::exact_needle", ["--package", "precise", "--kind", "macro"])):
                Handler.requests.clear()
                found = json.loads(subprocess.check_output([asmr, "reuse", *exact_args, *filters], cwd=root, env=env))
                assert found == {"results": [expected], "next_page": None}, found
                key = hashlib.sha256(query.encode()).hexdigest()
                assert Handler.requests == [f"/reuse/v1/search/{directory}/{key[:2]}/{key}/1.json"]
            exact_page = Handler.requests[0]
            Handler.requests.clear()
            cost_args = [*exact_args, "--costs", "--package", "precise", "--kind", "macro"]
            found = json.loads(subprocess.check_output([asmr, "reuse", *cost_args], cwd=root, env=env))
            assert found == {"results": [expected | {"download_bytes": 121, "direct_dependencies": 1}],
                             "next_page": None}, found
            assert Handler.requests == [exact_page]
            for name, cost in (("priced_overlap", 230), ("priced_legacy_group", 260), ("priced_unrelated", 260)):
                Handler.requests.clear()
                priced_response = json.loads(subprocess.check_output(
                    [asmr, "reuse", "search", "--exact", name, "--costs", "--brief"],
                    cwd=root, env=env))
                assert priced_response == {"results": [{"export": f"priced::{name}", "version": "1.0.0",
                                                        "download_bytes": cost,
                                                        "direct_dependencies": 1}], "next_page": None}, priced_response
                key = hashlib.sha256(name.encode()).hexdigest()
                assert Handler.requests == [f"/reuse/v1/search/exact/{key[:2]}/{key}/1.json"]
            Handler.compressed[exact_page] = gzip.compress(json.dumps({
                "results": [expected], "next_page": None,
            }).encode())
            Handler.requests.clear()
            old_page = json.loads(subprocess.check_output([asmr, "reuse", *cost_args], cwd=root, env=env))
            assert old_page == {"results": [expected], "next_page": None}
            assert Handler.requests == [exact_page]
            Handler.compressed[exact_page] = gzip.compress(json.dumps({
                "results": [expected | {"cost": [-1, 1]}], "next_page": None,
            }).encode())
            invalid = subprocess.run([asmr, "reuse", *cost_args], cwd=root, env=env, capture_output=True)
            assert invalid.returncode and b"invalid API search result cost" in invalid.stderr, invalid
            Handler.compressed[exact_page] = gzip.compress(json.dumps({
                "results": [{**expected, "export": "precise::exact_NEEDLE"}], "next_page": None,
            }).encode())
            proc = subprocess.run([asmr, "reuse", *exact_args, "--package", "precise", "--kind", "macro"],
                                  cwd=root, env=env, capture_output=True)
            assert proc.returncode and b"outside the requested scope" in proc.stderr, proc
            del Handler.compressed[exact_page]
            Handler.requests.clear()
            missing = json.loads(subprocess.check_output([asmr, "reuse", "search", "--exact", "exact_Needle"],
                                                         cwd=root, env=env))
            assert missing == {"results": [], "next_page": None}, missing
            assert len(Handler.requests) == 2 and Handler.requests[-1] == "/reuse/v1/search/exact/index.json"

            Handler.requests.clear()
            shared = json.loads(subprocess.check_output([asmr, "reuse", "search", "--exact", symbol], cwd=root, env=env))
            assert shared == {"results": [{"export": f"p::{symbol}", "version": "1.0.0"},
                                          {"export": f"rival::{symbol}", "version": latest}], "next_page": None}
            assert Handler.requests == [f"/reuse/v1/search/exact/{symbol_key[:2]}/{symbol_key}/1.json"]

            Handler.requests.clear()
            hits = subprocess.check_output(
                [asmr, "reuse", "search", "REA", "rea", "no-such-export", "PRO", "--package", "p", "--brief"],
                cwd=root, env=env,
            )
            batch = json.loads(hits)
            assert [row["term"] for row in batch] == ["rea", "no-such-export", "pro"]
            assert len(batch[0]["results"]) == 32 and batch[0]["next_page"] == 2
            assert batch[1] == {"term": "no-such-export", "results": [], "next_page": None}
            assert batch[2] == {"term": "pro", "results": [{"export": "p::z_probe", "version": "1.0.0"}],
                                "next_page": None}
            paths = [hashlib.sha256(f"p::{row['term']}".encode()).hexdigest() for row in batch]
            assert sorted(Handler.requests) == sorted(f"/reuse/v1/search/{h[:2]}/{h}/1.json" for h in paths)

            # A sparse batch reads the filter and positive result pages only.
            # A damaged filter must yield the same results using direct requests.
            missing_terms = [f"no-such-macro-{i:02d}" for i in range(40)]
            query = [asmr, "reuse", "search", "--exact", "--kind", "macro", "--package", "precise",
                     *missing_terms, "exact_needle"]
            directory = "search/exact/kinds/macro"
            presence = schema / directory / "presence-v1.bin"
            bitmap = presence.read_bytes()
            Handler.requests.clear()
            filtered = json.loads(subprocess.check_output(query, cwd=root, env=env))
            assert [row["term"] for row in filtered] == missing_terms + ["exact_needle"]
            assert all(row["results"] == [] and row["next_page"] is None for row in filtered[:-1])
            assert filtered[-1]["results"] == [{"export": "precise::exact_needle", "version": "2.0.0"}]
            assert Handler.requests == [f"/reuse/v1/{directory}/presence-v1.bin", exact_page], Handler.requests
            try:
                presence.write_bytes(bitmap[:-1] + bytes((bitmap[-1] ^ 1,)))
                Handler.requests.clear()
                assert json.loads(subprocess.check_output(query, cwd=root, env=env)) == filtered
                assert len(Handler.requests) == len(filtered) + 1
            finally:
                presence.write_bytes(bitmap)

            Handler.requests.clear()
            hits = subprocess.check_output([asmr, "reuse", "search", "missing", "MISSING",
                                            "still-missing", "--kind", "macro"], cwd=root, env=env)
            assert json.loads(hits) == [{"term": term, "results": [], "next_page": None}
                                       for term in ("missing", "still-missing")]
            assert len(Handler.requests) == 3 and Handler.requests[-1] == "/reuse/v1/search/kinds/index.json"

            scoped_page = f"/reuse/v1/search/{paths[2][:2]}/{paths[2]}/1.json"
            for payload, error in (
                ({"results": [], "next_page": 4}, b"invalid API search page"),
                ({"results": [{"export": "other::z_probe", "version": "1.0.0"}], "next_page": None},
                 b"API search result is outside the requested scope"),
                ({"results": [{"export": "p::z_unrelated", "version": "1.0.0"}], "next_page": None},
                 b"API search result is outside the requested scope"),
            ):
                Handler.requests.clear()
                Handler.compressed[scoped_page] = gzip.compress(json.dumps(payload).encode())
                proc = subprocess.run([asmr, "reuse", "search", "pro", "--package", "p"],
                                      cwd=root, env=env, capture_output=True)
                assert proc.returncode and error in proc.stderr, proc
                assert Handler.requests == [scoped_page]
            del Handler.compressed[scoped_page]

            for oversized, error in ((gzip.compress(b" " * (32 << 11)), b"response exceeds 32768 bytes"),
                                     (gzip.compress(raw_page)[:-4], b"invalid gzip metadata response"),
                                     (b"x" * (35 << 10), b"compressed response exceeds")):
                Handler.requests.clear()
                Handler.compressed[search_page] = oversized
                proc = subprocess.run([asmr, "reuse", "search", "rea"], cwd=root, env=env, capture_output=True)
                assert proc.returncode and error in proc.stderr, proc.stderr
                assert Handler.requests == [search_page]
            del Handler.compressed[search_page]
            Handler.compressed[metadata_path] = gzip.compress(metadata + b"\n")
            proc = subprocess.run([asmr, "reuse", "api", f"p::{symbol}@=1.0.0"],
                                  cwd=root, env=env, capture_output=True)
            assert proc.returncode and b"metadata SHA-256 mismatch" in proc.stderr, proc.stderr
            Handler.compressed[metadata_path] = gzip.compress(metadata)

            Handler.requests.clear()
            hits = subprocess.check_output([asmr, "reuse", "search", "pick", "--kind", "macro",
                                            "--package", "typed", "--page", "2"], cwd=root, env=env)
            page = json.loads(hits)
            assert page == {"results": [
                {"export": f"typed::tag_pick_macro_{i:02}", "version": "1.0.0"} for i in range(32, 35)
            ], "next_page": None}
            key = hashlib.sha256(b"typed::pick").hexdigest()
            assert Handler.requests == [f"/reuse/v1/search/kinds/macro/{key[:2]}/{key}/2.json"]

            Handler.requests.clear()
            hits = subprocess.check_output([asmr, "reuse", "search", "--kind", "function",
                                            "--package", "typed"], cwd=root, env=env)
            assert json.loads(hits)["results"] == [{"export": "typed::tag_pick_function_00", "version": "1.0.0"}]
            assert len(Handler.requests) == 1 and "/search/kinds/function/" in Handler.requests[0]

            Handler.requests.clear()
            hits = subprocess.check_output([asmr, "reuse", "search", "pick", "--package", "typed",
                                            "--kind", "macro", "--contracts", "--brief"], cwd=root, env=env)
            page = json.loads(hits)
            assert page["next_page"] == 2 and len(page["results"]) == 32
            assert page["results"][0] == {
                "export": "typed::tag_pick_macro_00", "version": "1.0.0",
                "kind": "macro", **contracts["macro"],
            }
            assert Handler.requests == [f"/reuse/v1/search/kinds/macro/{key[:2]}/{key}/1.json"]

            Handler.requests.clear()
            hits = subprocess.check_output([asmr, "reuse", "search", "pick", "--package", "typed",
                                            "--contracts", "--page", "2"], cwd=root, env=env)
            assert {hit["kind"] for hit in json.loads(hits)["results"]} == {"macro"}
            hits = subprocess.check_output([asmr, "reuse", "search", "pick", "--package", "typed",
                                            "--contracts"], cwd=root, env=env)
            for hit in json.loads(hits)["results"]:
                for field, value in contracts[hit["kind"]].items():
                    assert hit[field] == value
            assert len(Handler.requests) == 2 and all("/search/" in req for req in Handler.requests)
            Handler.requests.clear()
            hits = subprocess.check_output([asmr, "reuse", "search", "wide", "--contracts"],
                                            cwd=root, env=env)
            assert json.loads(hits)["results"] == [
                {"export": "typed::tag_wide", "version": "1.0.0", "kind": "macro"},
            ]
            assert len(Handler.requests) == 1 and "/search/" in Handler.requests[0]

            Handler.requests.clear()
            hits = subprocess.check_output([asmr, "reuse", "search", "pick", "--kind", "alias"],
                                           cwd=root, env=env)
            assert json.loads(hits) == {"results": [], "next_page": None}
            assert len(Handler.requests) == 2 and Handler.requests[-1] == "/reuse/v1/search/kinds/index.json"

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
            info = subprocess.check_output([asmr, "reuse", "api", f"p::{symbol}@^1"], cwd=root, env=env)
            assert json.loads(info)["version"] == "1.0.0"
            assert Handler.requests == [history(f"p::{symbol}", "1"), metadata_path], Handler.requests
            Handler.requests.clear()
            result = subprocess.check_output(
                [asmr, "reuse", "api", "--brief", f"p::{symbol}@^1", f"p::{symbol}@^1"],
                cwd=root, env=env,
            )
            brief = {"export": f"p::{symbol}", "kind": "alias", "version": "1.0.0"}
            assert json.loads(result) == [brief, brief] and result.count(b"\n") == 1
            assert Handler.requests == [history(f"p::{symbol}", "1")], Handler.requests

            pin_entry = f"p::{symbol}"
            pin_in_use = hashlib.sha256(f"{pin_entry}@1.0.0".encode()).hexdigest()
            pin_presence = schema / "pins/presence-v1.bin"
            marker = pin_presence.read_bytes()
            pin_bitmap = pin_presence
            filter_paths = ["/reuse/v1/pins/presence-v1.bin"]
            prefix = ""
            if marker.startswith(b"ASMRSHARD1"):
                prefix = pin_in_use[:marker[-1]]
                pin_bitmap = schema / f"pins/presence-shards-v1/{prefix}.bin"
                filter_paths.append(f"/reuse/v1/pins/presence-shards-v1/{prefix}.bin")
            absent_specs = []
            for number in range(1 << 20):
                entry = f"p::missing_pin_{number}"
                if hashlib.sha256(f"{entry}@1.0.0".encode()).hexdigest().startswith(prefix):
                    absent_specs.append(f"{entry}@=1")
                    if len(absent_specs) == 40:
                        break
            assert len(absent_specs) == 40
            pin_project = root / "pin-presence-project"
            pin_project.mkdir()
            (pin_project / "asmr.reuse.lock").write_text(json.dumps({"versions": {"p": "1.0.0"}}))
            pin_scanner = pin_project / "scan"
            suggested = [pin_entry, *(item.split("@")[0] for item in absent_specs)]
            pin_scanner.write_text("#!/bin/sh\ncat <<'EOF'\n" + json.dumps({"suggested_imports": {
                str(pin_project): suggested,
            }}) + "\nEOF\n")
            pin_scanner.chmod(0o755)
            pin_query = [asmr, "reuse", "scan", "--workspace", pin_project, "--suggest-imports", "--check-registry"]
            pin_env = env | {"XDG_CACHE_HOME": str(root / "presence-pin-cache"), "GAS_MACRO": str(pin_scanner)}
            pin_page = f"/reuse/v1/pins/{pin_in_use[:2]}/{pin_in_use}.json"
            Handler.requests.clear()
            found = json.loads(subprocess.check_output(pin_query, cwd=root, env=pin_env))["registry_imports"]
            assert [row["status"] for row in found[str(pin_project)]] == ["different_kind"] + ["unavailable"] * 40
            assert sorted(Handler.requests) == sorted([*filter_paths, pin_page, metadata_path]), Handler.requests
            bitmap = pin_bitmap.read_bytes()
            try:
                pin_bitmap.write_bytes(bitmap[:-1] + bytes((bitmap[-1] ^ 1,)))
                Handler.requests.clear()
                fallback = json.loads(subprocess.check_output(pin_query, cwd=root, env=pin_env))["registry_imports"]
                assert fallback == found, fallback
                assert len(Handler.requests) == len(filter_paths) + len(absent_specs) + 2, Handler.requests
            finally:
                pin_bitmap.write_bytes(bitmap)

            # Distinct exact lookups overlap, and alternate spellings that
            # resolve to the same pointer share both metadata requests.
            batch_pins, batch_metadata, batch_records = [], [], {}
            for name, value in (("parallel_first", "17"), ("parallel_second", "19")):
                entry = f"batch::{name}"
                payload = json.dumps({"files": [], "requires": [], "kind": "constant", "value": value}).encode()
                pointer = hashlib.sha256(payload).hexdigest()
                key = hashlib.sha256(f"{entry}@1.0.0".encode()).hexdigest()
                pin = f"/reuse/v1/pins/{key[:2]}/{key}.json"
                record = f"/reuse/v1/packages/batch/1.0.0/{pointer}.json"
                for path, data in ((pin, json.dumps({"1.0.0": pointer}).encode()), (record, payload)):
                    full_path = root / path[1:]
                    full_path.parent.mkdir(parents=True, exist_ok=True)
                    full_path.write_bytes(data)
                batch_pins.append(pin)
                batch_metadata.append(record)
                batch_records[entry] = pointer
            Handler.requests.clear()
            shared_pin_gate = Barrier(2)
            Handler.gated = dict.fromkeys(batch_pins, shared_pin_gate)
            batch_specs = ("batch::parallel_first@=1.0.0", "batch::parallel_first@=1",
                           "batch::parallel_second@=1.0.0", "batch::parallel_first@=1.0.0")
            batch_env = env | {"XDG_CACHE_HOME": str(root / "batch-cache")}
            try:
                result = subprocess.check_output([asmr, "reuse", "api", "--brief", *batch_specs],
                                                 cwd=root, env=batch_env)
            finally:
                Handler.gated = {}
            rows = json.loads(result)
            assert [row["export"] for row in rows] == [spec.split("@")[0] for spec in batch_specs]
            assert [row["value"] for row in rows] == ["17", "17", "19", "17"]
            assert sorted(Handler.requests) == sorted(batch_pins + batch_metadata), Handler.requests

            locked = root / "locked-batch"
            locked.mkdir()
            (locked / "asmr.reuse.lock").write_text(json.dumps({
                "versions": {"batch": "1.0.0"}, "records": batch_records, "registry": env["ASMR_INDEX"],
            }))
            Handler.requests.clear()
            result = subprocess.check_output([asmr, "reuse", "api", "--brief", "--locked", *batch_specs],
                                             cwd=locked, env=batch_env)
            assert json.loads(result) == rows and not Handler.requests, Handler.requests

            # Two consumers pinned to the same release share one registry
            # lookup. A third consumer pinned to an older release reports a miss.
            entry = "scancheck::present"
            asset_hash = "e" * 64
            payload = json.dumps({"kind": "macro", "requires": [], "files": [{
                "kind": "inc", "name": "scancheck/present", "size": 100, "sha256": asset_hash,
                "url": env["ASMR_INDEX"] + f"/assets/reuse-{asset_hash}.inc",
            }]}).encode()
            pointer = hashlib.sha256(payload).hexdigest()
            record_path = f"/reuse/v1/packages/scancheck/0.2.0/{pointer}.json"
            pin_key = hashlib.sha256(f"{entry}@0.2.0".encode()).hexdigest()
            pin_path_scan = f"/reuse/v1/pins/{pin_key[:2]}/{pin_key}.json"
            for relative, contents in ((record_path, payload),
                                       (pin_path_scan, json.dumps({"0.2.0": pointer}).encode())):
                destination = root / relative[1:]
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_bytes(contents)
            projects = {}
            for name, version in (("first", "0.2.0"), ("second", "0.2.0"), ("older", "0.1.0"),
                                  ("foreign", "0.2.0")):
                project = root / "scancheck" / name
                project.mkdir(parents=True)
                (project / "asmr.reuse.lock").write_text(json.dumps({
                    "versions": {"scancheck": version},
                    "registry": "https://different.invalid" if name == "foreign" else env["ASMR_INDEX"],
                }))
                projects[str(project)] = [entry]
            scanner = root / "macro-scanner"
            estimates = {str(root / "scancheck" / "first"): {entry: {"files": 2, "matches": 7, "source_saved": 61}}}
            scan_report = {"suggested_imports": projects, "suggested_import_stats": estimates}
            scanner.write_text("#!/bin/sh\ncat <<'EOF'\n" + json.dumps(scan_report) + "\nEOF\n")
            scanner.chmod(0o755)
            Handler.requests.clear()
            result = subprocess.check_output([asmr, "reuse", "scan", "--workspace", root / "scancheck",
                                               "--suggest-imports", "--check-registry"],
                                             cwd=root, env=env | {"GAS_MACRO": str(scanner)})
            checked = json.loads(result)["registry_imports"]
            for project in projects:
                row, = checked[project]
                if Path(project).name == "older":
                    assert row == {"export": entry, "request": entry + "@=0.1.0", "status": "unavailable"}, row
                elif Path(project).name == "foreign":
                    assert row == {"export": entry, "status": "different_registry"}, row
                else:
                    estimate = row.pop("estimated_rewrites", None)
                    assert estimate == estimates.get(project, {}).get(entry), row
                    assert row == {"export": entry, "request": entry + "@=0.2.0", "status": "available",
                                   "kind": "macro", "version": "0.2.0", "download_bytes": 100,
                                   "includes": ["asmr-reuse/scancheck/present.inc"]}, row
            assert Handler.requests.count(pin_path_scan) == Handler.requests.count(record_path) == 1, Handler.requests
            missing_key = hashlib.sha256(f"{entry}@0.1.0".encode()).hexdigest()
            assert set(Handler.requests) == {pin_path_scan, record_path,
                                             f"/reuse/v1/pins/{missing_key[:2]}/{missing_key}.json",
                                             "/reuse/v1/pins/index.json"}, Handler.requests

            trusted = root / "scancheck" / "trusted"
            trusted.mkdir()
            (trusted / "asmr.toml").write_text('[package]\nname="trusted"\n')
            approval = trusted / "asmr.reuse.trust.toml"
            approval_prefix = f'registry = "{env["ASMR_INDEX"]}"\n[exports]\n'
            dependent_entry = "scancheck::with_dep"
            raw = json.dumps({"kind": "macro", "requires": [[entry, "=0.2.0"]], "files": []}).encode()
            dependent_pointer = hashlib.sha256(raw).hexdigest()
            dependent_key = hashlib.sha256(f"{dependent_entry}@0.2.0".encode()).hexdigest()
            dependent_pin = schema / "pins" / dependent_key[:2] / f"{dependent_key}.json"
            dependent_pin.parent.mkdir(parents=True, exist_ok=True)
            dependent_pin.write_text(json.dumps({"0.2.0": dependent_pointer}))
            (root / record_path[1:]).with_name(f"{dependent_pointer}.json").write_bytes(raw)
            scanner.write_text("#!/bin/sh\ncat <<'EOF'\n" +
                               json.dumps({"suggested_imports": {str(trusted): [dependent_entry]}}) + "\nEOF\n")
            command = [asmr, "reuse", "scan", "--workspace", trusted, "--suggest-imports", "--check-registry"]

            def trusted_suggestion():
                Handler.requests.clear()
                return json.loads(subprocess.check_output(
                    command, cwd=trusted, env=env | {"GAS_MACRO": str(scanner)}
                ))["registry_imports"][str(trusted)][0]

            approval.write_text(approval_prefix)
            assert trusted_suggestion()["status"] == "unapproved"
            assert not Handler.requests
            direct = f'"{dependent_entry}" = {{ "0.2.0" = "{dependent_pointer}" }}\n'
            approval.write_text(approval_prefix + direct)
            unavailable = trusted_suggestion()
            assert unavailable["status"] == "conflict" and f"no approved and published sparse release for {entry}" in unavailable["reason"]
            assert pin_path_scan not in Handler.requests
            approval.write_text(approval_prefix + direct + f'"{entry}" = {{ "0.2.0" = "{pointer}" }}\n')
            available = trusted_suggestion()
            assert available["status"] == "available" and available["requires"] == [[entry, "=0.2.0"]]
            assert set(Handler.requests) == {pin_path_scan, "/" + dependent_pin.relative_to(root).as_posix()}
            assert not (trusted / "asmr.reuse.lock").exists() and not (trusted / ".asmr").exists()

            Handler.requests.clear()
            result = subprocess.check_output(
                [asmr, "reuse", "search", "--brief", "--package", "p", "--page", "2"],
                cwd=root, env=env,
            )
            assert json.loads(result) == page and result.count(b"\n") == 1
            key = hashlib.sha256(b"p::").hexdigest()
            assert Handler.requests == [f"/reuse/v1/search/{key[:2]}/{key}/2.json"], Handler.requests

            assert (root / qualified_path[1:]).stat().st_size < 128
            for verb in ("api", "plan"):
                Handler.requests.clear()
                response = subprocess.check_output([asmr, "reuse", verb, f"rival::{symbol}@^0.2"], cwd=root, env=env)
                if verb == "api":
                    assert json.loads(response)["version"] == "0.2.7"
                assert Handler.requests == [history(f"rival::{symbol}", "0.2")], Handler.requests
            Handler.requests.clear()
            result = subprocess.run([asmr, "reuse", "api", f"rival::{symbol}@^0.2.8"],
                                    cwd=root, env=env, capture_output=True, text=True)
            assert result.returncode and "no published API" in result.stderr
            assert Handler.requests == [history(f"rival::{symbol}", "0.2")], Handler.requests

            assert large_history.stat().st_size > 4 << 20
            assert (root / pin_path[1:]).stat().st_size < 128
            for verb in ("api", "plan"):
                Handler.requests.clear()
                result = subprocess.check_output([asmr, "reuse", verb, f"rival::{symbol}@={selected}"],
                                                 cwd=root, env=env)
                if verb == "api":
                    assert json.loads(result)["version"] == selected
                assert Handler.requests == [pin_path], Handler.requests

            Handler.requests.clear()
            for verb in ("api", "plan"):
                Handler.requests.clear()
                info = subprocess.check_output([asmr, "reuse", verb, f"rival::{symbol}"], cwd=root, env=env)
                if verb == "api":
                    assert json.loads(info)["version"] == latest
                assert Handler.requests == [latest_path], Handler.requests

            Handler.requests.clear()
            absent_version = "8.9.10"
            result = subprocess.run([asmr, "reuse", "api", f"rival::{symbol}@={absent_version}"],
                                    cwd=root, env=env, capture_output=True, text=True)
            assert result.returncode and "no published API" in result.stderr, result
            assert len(Handler.requests) == 2
            assert Handler.requests[1] == "/reuse/v1/pins/index.json"

            Handler.requests.clear()
            result = subprocess.run([asmr, "reuse", "api", f"absent::{symbol}@^1"],
                                    cwd=root, env=env, capture_output=True, text=True)
            assert result.returncode != 0
            assert "no published API" in result.stderr
            assert len(Handler.requests) == 2
            assert Handler.requests[1] == "/reuse/v1/history/index.json"

            Handler.requests.clear()
            result = subprocess.check_output([asmr, "reuse", "plan", "--json", "retry::retry"], cwd=root, env=env)
            assert json.loads(result)["versions"] == {"retry": "1.0.34", "gate": "1.0.0"}
            assert [p for p in Handler.requests if "/history/" in p] == [
                history("retry::retry", "*"), history("retry::retry", "*", 2)]
            assert not any("/exports/" in p or "/symbols/" in p for p in Handler.requests)

            (schema / "exports" / "index.json").unlink()
            legacy_qualified = hashlib.sha256(f"p::{legacy_name}".encode()).hexdigest()
            (schema / "exports" / legacy_qualified[:2] / f"{legacy_qualified}.json").unlink()
            (schema / "pins" / "index.json").unlink()
            legacy_pin = hashlib.sha256(f"p::{legacy_name}@1.0.0".encode()).hexdigest()
            (schema / "pins" / legacy_pin[:2] / f"{legacy_pin}.json").unlink()
            Handler.requests.clear()
            info = subprocess.check_output([asmr, "reuse", "api", f"p::{legacy_name}@=1.0"], cwd=root, env=env)
            assert json.loads(info)["version"] == "1.0.0"
            assert Handler.requests[1] == "/reuse/v1/pins/index.json"
            assert Handler.requests[-1] == "/" + legacy.relative_to(root).as_posix()
            (schema / "history" / "index.json").unlink()
            (root / history(f"p::{legacy_name}", "1")[1:]).unlink()
            Handler.requests.clear()
            info = subprocess.check_output([asmr, "reuse", "api", f"p::{legacy_name}@^1"], cwd=root, env=env)
            assert json.loads(info)["version"] == "1.0.0"
            assert Handler.requests[1] == "/reuse/v1/history/index.json"
            assert Handler.requests[-1] == "/" + legacy.relative_to(root).as_posix()
        finally:
            server.shutdown()
            worker.join()
print("Paged discovery, exact/latest pointers over a 4 MiB version history, and legacy fallbacks passed.")
