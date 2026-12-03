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
        '[reuse]\nconstant_prefixes=["DEMO_"]\n'
    )
    (include / "values.inc").write_text("""# Demo constants

.ifndef DEMO_VALUES_INC
.equ DEMO_VALUES_INC, 1
.equ DEMO_FD, -100
.equ DEMO_ZERO, 0
.equ DEMO_HIGH_BIT, 1 << 63
.equ INTERNAL_HELPER, 17
.text
DEMO_LABEL:
.endif
""")
    subprocess.run([sys.executable, "-B", publisher, "--out", root, package], check=True)
    index = root / "index"
    names = {shard.stem for shard in (index / "reuse/v1/symbols").glob("*/*.json")}
    assert names == {"DEMO_FD", "DEMO_ZERO", "DEMO_HIGH_BIT"}, names
    project = root / "consumer"
    project.mkdir()
    (project / "asmr.toml").write_text('[package]\nname="consumer"\nversion="1.0.0"\n')
    env = os.environ | {"ASMR_INDEX": index.as_uri(), "XDG_CACHE_HOME": str(root / "cache")}

    def reuse(*args):
        return subprocess.check_output([asmr, "reuse", *args], cwd=project, env=env, text=True)

    for name, value in {"DEMO_FD": -100, "DEMO_ZERO": 0, "DEMO_HIGH_BIT": -(1 << 63)}.items():
        api = json.loads(reuse("api", f"demo::{name}"))
        assert api["kind"] == "constant" and api["value"] == str(value), api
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

print("Verified independent constants, exact signed values, and exclusion of guards and labels.")
