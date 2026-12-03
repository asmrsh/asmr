#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/asmr-bootstrap.XXXXXXXX")"
OUT_TMP=
cleanup() {
  if [[ -n "$OUT_TMP" ]]; then
    rm -f -- "$OUT_TMP"
  fi
  rm -rf -- "$WORK"
}
trap cleanup EXIT

SOURCE="$WORK/source"
STAGE0="$WORK/asmr-stage0"
STAGE1="$WORK/asmr-stage1"
mkdir -p "$SOURCE"
cp -a "$REPO_ROOT"/{asmr.toml,asmr.lock,include,src} "$SOURCE/"
cd "$SOURCE"

echo "==> [Stage 0] Fetching and verifying bootstrap headers from asmr.lock..."
python3 - "$WORK" <<'PY'
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tomllib

work = Path(sys.argv[1]).resolve()
headers = work / "seed-headers"
headers.mkdir()
lock = tomllib.loads(Path("asmr.lock").read_text(encoding="utf-8"))
local_lock = ["asmr_lock_version = 2", ""] if lock.get("asmr_lock_version") == 2 else []
for name, package in lock["pkg"].items():
    if not re.fullmatch(r"[a-zA-Z0-9_-]+", name):
        sys.exit(f"Invalid bootstrap package name: {name}")
    version = package["version"]
    if not re.fullmatch(r"[0-9A-Za-z_.+-]+", version):
        sys.exit(f"Invalid bootstrap version for {name}")
    release = f"https://github.com/asmrsh/{name}/releases/download/v{version}/{name}-{version}"
    if package["dl"] not in {release + ".tar.gz", release + "-x86_64-linux.tar.gz"}:
        sys.exit(f"Bootstrap source does not match {name}@{version}")
    checksum = package["cksum"]
    if not re.fullmatch(r"[a-f0-9]{64}", checksum):
        sys.exit(f"Invalid bootstrap checksum for {name}")
    archive = work / f"{name}.tar.gz"
    with archive.open("wb") as stream:
        subprocess.run(["curl", "-q", "-fsSL", "--globoff", "--proto", "=https",
                        "--proto-redir", "=https", "--", package["dl"]], stdout=stream, check=True)
    with archive.open("rb") as stream:
        actual = hashlib.file_digest(stream, "sha256").hexdigest()
    if actual != checksum:
        sys.exit(f"Bootstrap SHA-256 mismatch for {name}")

    unpacked = work / f"{name}.unpacked"
    unpacked.mkdir()
    subprocess.run(["tar", "-xzf", archive, "--no-same-owner", "--no-same-permissions",
                    "-C", unpacked], check=True)
    shutil.copytree(unpacked / "include" / name, headers / name, symlinks=True)
    # The isolated native build re-uses the same bytes with its own digest check.
    local_lock.extend((f"[pkg.{name}]", f"version = {json.dumps(package['version'])}",
                       f"dl = {json.dumps(archive.as_uri())}", f'cksum = "{checksum}"', ""))
    deps = package.get("deps", {})
    if deps:
        local_lock.append(f"[pkg.{name}.deps]")
        for dep, requirement in deps.items():
            if not re.fullmatch(r"[a-zA-Z0-9_-]+", dep):
                sys.exit(f"Invalid bootstrap dependency name: {dep}")
            local_lock.append(f"{dep} = {json.dumps(requirement)}")
        local_lock.append("")
Path("asmr.lock").write_text("\n".join(local_lock), encoding="utf-8")
PY

mkdir -p "$WORK/obj"
objs=()
for f in src/*.s; do
  obj="$WORK/obj/$(basename "$f" .s).o"
  as -I include -I "$WORK/seed-headers" "$f" -o "$obj"
  objs+=("$obj")
done
ld -nostdlib -static -o "$STAGE0" "${objs[@]}"

echo "==> [Stage 1] Building with the seed assembler package manager..."
ASMR_INDEX="file://$WORK" "$STAGE0" sync
"$STAGE0" lint
"$STAGE0" build --no-check
mv build/asmr "$STAGE1"

echo "==> [Stage 2] Rebuilding and checking byte-for-byte reproducibility..."
rm -rf -- "$SOURCE/build"
"$STAGE1" build --no-check
if ! cmp -s "$STAGE1" build/asmr; then
  echo "Bootstrap binaries differ" >&2
  exit 1
fi
sha256sum build/asmr
file build/asmr
build/asmr --version
build/asmr self-test

mkdir -p "$REPO_ROOT/build"
OUT_TMP="$(mktemp "$REPO_ROOT/build/.asmr.XXXXXXXX")"
install -m 0755 build/asmr "$OUT_TMP"
mv -fT -- "$OUT_TMP" "$REPO_ROOT/build/asmr"
OUT_TMP=
ln -sfn asmr "$REPO_ROOT/build/asmrsh"
