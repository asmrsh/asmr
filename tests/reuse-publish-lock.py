#!/usr/bin/env python3
"""Publish a library built from locked per-export dependencies."""
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
from unittest.mock import patch

asmr = Path(sys.argv[1]).resolve()
publisher = Path(__file__).resolve().parents[1] / "scripts/publish-reuse.py"

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    registry = root / "registry"
    env = os.environ | {"ASMR_INDEX": (registry / "index").as_uri(),
                        "XDG_CACHE_HOME": str(root / "cache")}

    def package(name, kind, code, header=""):
        project = root / name
        (project / "src").mkdir(parents=True)
        (project / "asmr.toml").write_text(
            f'[package]\nname="{name}"\nversion="1.0.0"\nkind="{kind}"\n'
        )
        (project / "src/main.s").write_text(code)
        if header:
            folder = project / "include" / name
            folder.mkdir(parents=True)
            (folder / "api.inc").write_text(header)
        return project

    def run(project, *args):
        return subprocess.check_output([asmr, *args], cwd=project, env=env, text=True, timeout=20)

    def publish(project, out=registry, check=True):
        return subprocess.run([sys.executable, publisher, "--out", out, project], env=env, text=True,
                              capture_output=True, check=check, timeout=20)

    direct = package("loop", "lib", "", ".macro loop_forever\n    loop_forever\n.endm\n")
    result = publish(direct, check=False)
    assert result.returncode and "loop::loop_forever -> loop::loop_forever" in result.stderr, result
    assert not registry.exists()

    first = package("left", "lib", "", ".macro left_expand\n    nop; right_expand\n.endm\n")
    second = package("right", "lib", "", ".macro right_expand\n    left_expand\n.endm\n")
    for consumer, needed in ((first, "right"), (second, "left")):
        with (consumer / "asmr.toml").open("a") as config:
            config.write(f'\n[dependencies]\n{needed} = "1.0.0"\n')
    result = subprocess.run([sys.executable, publisher, "--out", registry, first, second], env=env,
                            text=True, capture_output=True, timeout=20)
    assert result.returncode and "left::left_expand -> right::right_expand -> left::left_expand" in result.stderr
    assert not registry.exists()

    guarded = package("guarded", "lib", "", r""".macro guarded_count count
    .if \count == 0
        .exitm
    .endif
    .byte \count
    guarded_count "(\count-1)"
.endm
""")
    publish(guarded)
    resolved = json.loads(run(guarded, "reuse", "api", "guarded::guarded_count", "--brief"))
    assert resolved["includes"] == ["asmr-reuse/guarded/guarded_count.inc"]
    run(guarded, "reuse", "add", "guarded::guarded_count")
    probe = root / "guarded.s"
    probe.write_text('.include "asmr-reuse/guarded/guarded_count.inc"\n.text\nguarded_count 3\n')
    obj = probe.with_suffix(".o")
    subprocess.run(["as", "--fatal-warnings", "-I", guarded / ".asmr/include", "-o", obj, probe], check=True)
    raw = probe.with_suffix(".bin")
    subprocess.run(["objcopy", "-O", "binary", "-j", ".text", obj, raw], check=True)
    assert raw.read_bytes() == bytes((3, 2, 1))

    packed = package("packed", "lib", """.section .text.packed_value, "ax", @progbits
.globl packed_value
.type packed_value, @function
packed_value:
    movl $42, %edi
    ret
.size packed_value, .-packed_value
""", """.macro packed_entry
    nop; packed_middle # ; packed_unused
.endm
.macro packed_middle
    /* the next separator is not active; packed_unused */ nop; 1: packed_leaf
.endm
.macro packed_leaf
    .pushsection .rodata
    .ascii "; packed_unused #"; .popsection
    call packed_value
.endm
.macro packed_unused
    .error "must stay outside the sparse closure"
.endm
""")
    with (packed / "asmr.toml").open("a") as config:
        config.write("\n[reuse]\nmacro_fingerprints=true\n")
    publish(packed)
    for name, dependency in (("entry", "middle"), ("middle", "leaf"), ("leaf", "value")):
        api = json.loads(run(packed, "reuse", "api", f"packed::packed_{name}"))
        assert api["requires"] == [[f"packed::packed_{dependency}", ""]], api
    consumer = package("probe", "bin", "")
    run(consumer, "reuse", "add", "packed::packed_entry")
    headers = consumer / ".asmr/include"
    assert sorted(path.name for path in headers.rglob("*.inc")) == [
        "packed_entry.inc", "packed_leaf.inc", "packed_middle.inc",
    ]
    probe.write_text(''' .include "asmr-reuse/packed/packed_entry.inc"
.text
.globl _start
_start:
    packed_entry
    movl $60, %eax
    syscall
''')
    subprocess.run(["as", "--fatal-warnings", "-I", headers, "-o", obj, probe], check=True)
    binary = root / "packed-probe"
    subprocess.run(["ld", "-o", binary, obj, consumer / ".asmr/lib/libasmr-reuse.a"], check=True)
    assert subprocess.run([binary]).returncode == 42

    branch_helper = r""".macro gas_je_any width, value, target, immediates:vararg
    .irp immediate, \immediates
        cmp\width\() \immediate, \value
        je \target
    .endr
.endm
"""
    branches = package("gas-macros", "lib", "", branch_helper)
    publish(branches)
    branch_source = r""".include "asmr-reuse/gas-macros/gas_je_any.inc"
.macro wrapper_whitespace target
    gas_je_any l, %eax, \target, $' ', $'\t', $'\r', $'\n'
.endm
.macro wrapper_with_register target
    gas_je_any l, %eax, \target, %edx
.endm
.macro wrapper_with_operands width, value, target
    gas_je_any \width, "\value", \target, $1, $3
.endm
"""
    wrapper = package("wrapper", "lib", "", branch_source)
    run(wrapper, "reuse", "add", "gas-macros::gas_je_any@=1.0.0")
    publish(wrapper)
    ordinary = json.loads(run(wrapper, "reuse", "api", "wrapper::wrapper_whitespace"))
    assert ordinary["requires"] == [["gas-macros::gas_je_any", "=1.0.0"]]
    with (wrapper / "asmr.toml").open("a") as config:
        config.write("\n[reuse]\ninline_branch_wrappers=true\nmacro_fingerprints=true\n")
    optimized = root / "optimized"
    publish(wrapper, optimized)

    def branch_record(name):
        reuse = optimized / "index/reuse/v1"
        pointers = json.loads(next((reuse / "symbols").glob(f"*/{name}.json")).read_bytes())
        pointer = pointers["wrapper"]["1.0.0"]
        return json.loads((reuse / f"packages/wrapper/1.0.0/{pointer}.json").read_bytes())

    inline = branch_record("wrapper_whitespace")
    assert inline["requires"] == [] and "macro_sha256" in inline
    assert branch_record("wrapper_with_register")["requires"] == ordinary["requires"]
    selected_file = inline["files"][0]
    asset = optimized / "assets/wrapper/1.0.0" / f"reuse-{selected_file['sha256']}.inc"
    operands = branch_record("wrapper_with_operands")
    assert operands["requires"] == []
    other = optimized / "assets/wrapper/1.0.0" / f"reuse-{operands['files'][0]['sha256']}.inc"
    assert asset.stat().st_size < sum(
        meta["files"][0]["size"] for meta in (ordinary, json.loads(run(wrapper, "reuse", "api", "gas-macros::gas_je_any")))
    )
    objects = []
    for text in (branch_source, asset.read_text() + other.read_text()):
        source = root / "branch-probe.s"
        source.write_text(text + "\n.text\n.globl probe\nprobe:\n"
                          "    wrapper_whitespace 1f\n"
                          "    wrapper_with_operands l, %ecx, 1f\n"
                          '    wrapper_with_operands b, "(%rdi,%rsi,2)", 1f\n'
                          "    xorl %eax, %eax\n1:  ret\n")
        obj = source.with_suffix(".o")
        subprocess.run(["as", "--fatal-warnings", "-I", wrapper / ".asmr/include", "-o", obj, source], check=True)
        code = source.with_suffix(".bin")
        subprocess.run(["objcopy", "-O", "binary", "-j", ".text", obj, code], check=True)
        objects.append(code.read_bytes())
    assert objects[0] == objects[1]

    syscall_helper = r""".macro linux_syscall1 nr, a1
    movq \nr, %rax
    movq \a1, %rdi
    syscall
.endm
"""
    linux = package("linux", "lib", "", syscall_helper)
    publish(linux)
    syscall_source = r""".include "asmr-reuse/linux/linux_syscall1.inc"
.ifndef TEST_EXIT
.equ TEST_EXIT, 60
.endif
.macro syscall_test code
    xorq %rsi, %rsi
    linux_syscall1 $TEST_EXIT, \code
.endm
.macro syscall_external code
    linux_syscall1 $TEST_UNBOUND, \code
.endm
.macro syscall_conditional code
    .if \code
        nop
    .endif
    linux_syscall1 $TEST_EXIT, \code
.endm
"""
    syscalls = package("syscalls", "lib", "", syscall_source)
    (syscalls / "src/main.s").unlink()
    run(syscalls, "reuse", "add", "linux::linux_syscall1@=1.0.0")
    with (syscalls / "asmr.toml").open("a") as config:
        config.write("\n[reuse]\ninline_syscall_wrappers=true\nmacro_fingerprints=true\n"
                     "macro_fingerprints_with_constants=true\n")
    publish(syscalls)
    info = json.loads(run(syscalls, "reuse", "api", "syscalls::syscall_test"))
    assert info["requires"] == [] and "macro_sha256" in info
    unbound = json.loads(run(syscalls, "reuse", "api", "syscalls::syscall_external"))
    assert unbound["requires"] == [["linux::linux_syscall1", "=1.0.0"]]
    conditional = json.loads(run(syscalls, "reuse", "api", "syscalls::syscall_conditional"))
    assert conditional["requires"] == unbound["requires"]
    client = package("syscall-probe", "bin", "")
    run(client, "reuse", "add", "syscalls::syscall_test")
    lock = json.loads((client / "asmr.reuse.lock").read_bytes())
    assert [file["name"] for file in lock["files"]] == ["syscalls/syscall_test"]
    compiled = set()
    for override in ("", ".equ TEST_EXIT, 231\n"):
        objects = []
        for project, text in (
            (syscalls, syscall_source),
            (client, '.include "asmr-reuse/syscalls/syscall_test.inc"\n'),
        ):
            source = root / "syscall-probe.s"
            source.write_text(override + text + "\n.text\nsyscall_test $37\nsyscall_test %rax\n")
            obj, code = source.with_suffix(".o"), source.with_suffix(".bin")
            subprocess.run(["as", "--fatal-warnings", "-I", project / ".asmr/include", "-o", obj, source], check=True)
            subprocess.run(["objcopy", "-O", "binary", "-j", ".text", obj, code], check=True)
            objects.append(code.read_bytes())
        assert objects[0] == objects[1]
        compiled.add(objects[0])
    assert len(compiled) == 2

    provider = package("provider", "lib", """
.globl provider_value
provider_value:
    movl $40, %eax
    ret
""", """
# asmr-api: in: rax | clobber: rax, flags | ret: rax
.macro provider_add
    addl $2, %eax
.endm
""")
    publish(provider)
    brief = json.loads(run(provider, "reuse", "api", "provider::provider_add", "--brief"))
    assert brief["signature"] == "provider_add"
    assert brief["declared_contract"] == "in: rax | clobber: rax, flags | ret: rax"
    middle = package("middle", "lib", """
.include "provider/legacy.inc"
.include "provider/unused.inc"
.globl middle_value
middle_value:
    jmp provider_value
""", """
.include "provider/legacy.inc"
.macro middle_add
1:  provider_add
.endm
""")
    manifest = middle / "asmr.toml"
    manifest.write_text(manifest.read_text()
                        + '[reuse.includes]\n"provider/legacy.inc" = ["provider_add", "provider_value"]\n'
                        + '"provider/unused.inc" = []\n')
    run(middle, "reuse", "add", "provider::provider_value", "provider::provider_add")
    alias = middle / ".asmr/include/provider/legacy.inc"
    assert alias.is_symlink()
    assert alias.read_text() == '.include "asmr-reuse/provider/provider_add.inc"\n.extern provider_value\n'
    assert (middle / ".asmr/include/provider/unused.inc").read_bytes() == b""
    lockfile = middle / "asmr.reuse.lock"
    original_lock = lockfile.read_bytes()
    forged = json.loads(original_lock)
    forged["records"]["provider::missing_symbol"] = forged["records"]["provider::provider_value"]
    lockfile.write_text(json.dumps(forged))
    original_manifest = manifest.read_text()
    manifest.write_text(original_manifest.replace('"provider_value"', '"missing_symbol"'))
    missing_export = subprocess.run([asmr, "reuse", "sync"], cwd=middle, env=env,
                                    capture_output=True, text=True)
    assert missing_export.returncode and "do not define missing_symbol" in missing_export.stderr
    assert ".extern provider_value" in alias.read_text()
    lockfile.write_bytes(original_lock)
    manifest.write_text(original_manifest)
    publish(middle)

    consumer = package("consumer", "bin", """
.include "asmr-reuse/middle/middle_add.inc"
.globl _start
_start:
    call middle_value
    middle_add
    xorl %edi, %edi
    cmpl $42, %eax
    setne %dil
    movl $60, %eax
    syscall
""")
    for symbol, provider_symbol in (("middle_value", "provider_value"), ("middle_add", "provider_add")):
        meta = json.loads(run(consumer, "reuse", "api", f"middle::{symbol}"))
        assert meta["requires"] == [[f"provider::{provider_symbol}", "=1.0.0"]], meta
    run(consumer, "reuse", "add", "middle::middle_value", "middle::middle_add")
    lock = json.loads((consumer / "asmr.reuse.lock").read_text())
    assert {f["name"] for f in lock["files"]} == {
        "middle::middle_value", "middle/middle_add", "provider::provider_value", "provider/provider_add",
    }
    run(consumer, "build", "--no-check")
    subprocess.run([consumer / "build/consumer"], check=True, timeout=3)

    approval = middle / "asmr.reuse.trust.toml"
    approval.write_text(f'registry = "{env["ASMR_INDEX"]}"\n[exports]\n')
    unapproved = publish(middle, root / "unapproved", check=False)
    assert unapproved.returncode and "sparse metadata is not approved" in unapproved.stderr
    middle_lock = json.loads((middle / "asmr.reuse.lock").read_text())
    policy = [f'registry = "{env["ASMR_INDEX"]}"']
    for entry, digest in middle_lock["records"].items():
        package, _ = entry.split("::")
        version = middle_lock["versions"][package]
        policy.extend((f'[exports."{entry}"]', f'"{version}" = "{digest}"'))
    approval.write_text("\n".join(policy) + "\n")
    run(middle, "reuse", "sync")
    approved = publish(middle, root / "approved", check=False)
    assert approved.returncode == 0, approved.stderr
    approval.unlink()

    # Publishing uses verified build inputs instead of inferring ownership from a forged include.
    header = middle / ".asmr/include/asmr-reuse/provider/provider_add.inc"
    original = header.read_bytes()
    header.write_text(".error \"bad source\"\n")
    rejected = publish(middle, root / "rejected", check=False)
    assert rejected.returncode and "does not match asmr.reuse.lock" in rejected.stderr, rejected.stderr
    assert not (root / "rejected").exists()
    header.write_bytes(original)
    obj = next(f for f in middle_lock["files"] if f["kind"] == "o")
    archive = middle / ".asmr/lib/libasmr-reuse.a"
    subprocess.run(["ar", "d", archive, f"{obj['sha256']}.o"], check=True)
    missing_object = publish(middle, root / "missing", check=False)
    assert missing_object.returncode and "does not match asmr.reuse.lock" in missing_object.stderr

    # Checkout updates can replace asmr.lock before sync sees the old projections.
    # Model a verified full package without writing a fixture to the user's CAS.
    native_tree = root / ".cache/asmr/cas" / ("1" * 64) / "verified-v2"
    native_headers = native_tree / "include/provider"
    native_headers.mkdir(parents=True)
    native_libs = native_tree / "lib"
    native_libs.mkdir()
    alias.unlink()
    extra = alias.with_name("extra.inc")
    old_archive = archive.with_name("libprovider.a")
    for original, projected in (
        (native_headers / alias.name, alias),
        (native_headers / extra.name, extra),
        (native_libs / old_archive.name, old_archive),
    ):
        original.write_bytes(b"old verified projection")
        os.link(original, projected)
    local = extra.with_name("local.inc")
    local.write_text("# local include\n")
    install = runpy.run_path(str(publisher.parent.parent / "include/asmr-reuse.py.inc"))["install"]
    original_directory = Path.cwd()
    try:
        os.chdir(middle)
        with patch.object(Path, "home", return_value=root), patch.dict(os.environ, env):
            install(middle_lock, {})
            install(middle_lock, {})
    finally:
        os.chdir(original_directory)
    assert alias.is_symlink()
    assert not extra.exists() and not old_archive.exists()
    assert local.read_text() == "# local include\n"
    assert (native_headers / alias.name).read_bytes() == b"old verified projection"
    assert (native_libs / old_archive.name).read_bytes() == b"old verified projection"

    alias.unlink()
    alias.write_text("# local override\n")
    refused = subprocess.run([asmr, "reuse", "sync"], cwd=middle, env=env, capture_output=True, text=True)
    assert refused.returncode and "cannot replace unmanaged include" in refused.stderr
    manifest.write_text(manifest.read_text().split("[reuse.includes]")[0])
    # Direct sparse calls need no compatibility include. The old archive
    # would otherwise still be picked up by the native linker.
    extra_archive = archive.with_name("libprovider-extra.a")
    native_extra = native_libs / extra_archive.name
    native_extra.write_bytes(b"old secondary archive")
    os.link(native_libs / old_archive.name, old_archive)
    os.link(native_extra, extra_archive)
    unrelated = archive.with_name("liblocal.a")
    unrelated.write_bytes(b"local archive")
    try:
        os.chdir(middle)
        with patch.object(Path, "home", return_value=root), patch.dict(os.environ, env):
            install(middle_lock, {"provider": {"cksum": "1" * 64, "version": "1.0.0"}})
            assert old_archive.exists() and extra_archive.exists()
            install(middle_lock, {})
            install(middle_lock, {})
    finally:
        os.chdir(original_directory)
    assert not old_archive.exists() and not extra_archive.exists()
    assert unrelated.read_bytes() == b"local archive"
    assert native_extra.read_bytes() == b"old secondary archive"
    assert alias.read_text() == "# local override\n"
    assert not (middle / ".asmr/include/asmr-reuse/.aliases/provider/legacy.inc").exists()

    old_archive.write_bytes(b"local override")
    refused = subprocess.run([asmr, "reuse", "sync"], cwd=middle, env=env, capture_output=True, text=True)
    assert refused.returncode and "cannot replace unmanaged archive" in refused.stderr
    assert old_archive.read_bytes() == b"local override"

print("Sparse publication preserved pinned function and macro dependencies.")
