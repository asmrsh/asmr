#!/usr/bin/env python3
"""Publish only opted-in absolute symbols and import them as GAS constants."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

asmr = Path(sys.argv[1]).resolve()
publisher = Path(__file__).resolve().parents[1] / "scripts/publish-reuse.py"

with tempfile.TemporaryDirectory() as temporary:
    root = Path(temporary)
    package = root / "demo"
    include = package / "include/demo"
    include.mkdir(parents=True)
    (package / "asmr.toml").write_text(
        '[package]\nname="demo"\nversion="1.0.0"\n'
        '[reuse]\nconstant_prefixes=["DEMO_"]\n[reuse.aliases]\ndemo_alias="demo_func"\n'
    )
    (package / "api.inc").write_text(
        ".extern demo_func # in: none | clobber: none | ret: void\n"
    )
    (include / "values.inc").write_text("""# Demo constants

.ifndef DEMO_VALUES_INC
.equ DEMO_VALUES_INC, 1
.equ DEMO_FD, -100
.equ DEMO_ZERO, 0
.equ DEMO_HIGH_BIT, 1 << 63
.equ INTERNAL_HELPER, 17
.macro demo_private_macro
    nop
.endm
demo_private_macro
.purgem demo_private_macro
.macro demo_read_constant value
    movq \\value, %rax
.endm
.macro demo_load_fd
    demo_read_constant $DEMO_FD
.endm
.text
DEMO_LABEL:
.endif
""")
    (package / "src").mkdir()
    (package / "src/main.s").write_text(""".equ DEMO_PRIVATE, 51
.equ DEMO_FD, -1
.globl demo_func
demo_func: # asmr-api: in: rdi | clobber: rax | ret: rax
    movq %rdi, %rax
    ret
""")
    subprocess.run([sys.executable, "-B", publisher, "--out", root, package], check=True)
    index = root / "index"
    verifier = Path(__file__).with_name("reuse-registry.py")
    checked = subprocess.check_output([sys.executable, "-B", verifier, index], text=True)
    assert checked == "verified 7 published export/version pairs\n", checked
    names = {shard.stem for shard in (index / "reuse/v1/symbols").glob("*/*.json")}
    assert names == {"DEMO_FD", "DEMO_ZERO", "DEMO_HIGH_BIT", "demo_load_fd", "demo_read_constant", "demo_func", "demo_alias"}, names
    project = root / "consumer"
    project.mkdir()
    (project / "asmr.toml").write_text('[package]\nname="consumer"\nversion="1.0.0"\n')
    env = os.environ | {"ASMR_INDEX": index.as_uri(), "XDG_CACHE_HOME": str(root / "cache")}

    def reuse(*args):
        return subprocess.check_output([asmr, "reuse", *args], cwd=project, env=env, text=True)

    for name, value in {"DEMO_FD": -100, "DEMO_ZERO": 0, "DEMO_HIGH_BIT": -(1 << 63)}.items():
        api = json.loads(reuse("api", f"demo::{name}"))
        assert api["kind"] == "constant" and api["value"] == str(value), api
    terms = ["demo::DEMO_FD", "demo::demo_load_fd", "demo::demo_func", "demo::demo_alias"]
    full = json.loads(reuse("api", *terms))
    assert full == [json.loads(reuse("api", term)) for term in terms]
    text = reuse("api", "--brief", *terms)
    assert text.count("\n") == 1
    brief = json.loads(text)
    assert [item["export"] for item in brief] == terms
    assert brief[0] == {
        "export": "demo::DEMO_FD", "version": "1.0.0", "kind": "constant", "value": "-100",
        "includes": ["asmr-reuse/demo/DEMO_FD.inc"], "download_bytes": full[0]["files"][0]["size"],
    }
    assert brief[1]["signature"] == "demo_load_fd"
    assert brief[1]["requires"] == [["demo::demo_read_constant", ""]]
    assert brief[2]["declared_contract"] == "in: rdi | clobber: rax | ret: rax"
    assert brief[3]["requires"] == [["demo::demo_func", ""]]
    assert all("files" not in record for record in brief)
    assert not (project / "asmr.reuse.lock").exists()

    reuse("add", "demo::DEMO_FD")
    reuse("sync")
    selected = list((project / ".asmr/include/asmr-reuse/demo").glob("*.inc"))
    assert [path.name for path in selected] == ["DEMO_FD.inc"], selected
    assert not (project / ".asmr/lib/libasmr-reuse.a").exists()
    source = """.include "asmr-reuse/demo/DEMO_FD.inc"
.include "asmr-reuse/demo/DEMO_FD.inc"
.if DEMO_FD != -100
.error "wrong constant"
.endif
"""
    subprocess.run(["as", "--fatal-warnings", "-I", ".asmr/include", "-o", "probe.o", "-"],
                   cwd=project, text=True, input=source, check=True)

    # The macro must use the header value even when the implementation defines
    # a same-named, private constant with a different value.
    reuse("add", "demo::demo_load_fd")
    source = """.include "asmr-reuse/demo/demo_load_fd.inc"
.if DEMO_FD != -100
.error "macro used the implementation value"
.endif
demo_load_fd
"""
    subprocess.run(["as", "--fatal-warnings", "-I", ".asmr/include", "-o", "macro.o", "-"],
                   cwd=project, text=True, input=source, check=True)

print("Verified independent constants, exact signed values, and isolation from private implementation symbols.")
