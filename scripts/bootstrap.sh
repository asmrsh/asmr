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
cp -a "$REPO_ROOT"/{asmr.toml,asmr.lock,asmr.reuse.lock,include,src} "$SOURCE/"
if [[ -f "$REPO_ROOT/asmr.reuse.trust.toml" ]]; then
  cp -a "$REPO_ROOT/asmr.reuse.trust.toml" "$SOURCE/"
fi
cd "$SOURCE"
unset ASMR_INDEX
export XDG_CACHE_HOME="$WORK/cache"
export ASMR_TARGET=x86_64-linux

echo "==> [Stage 0] Fetching and verifying locked bootstrap exports..."
python3 -I include/asmr-reuse.py.inc sync

mkdir -p "$WORK/obj"
objs=()
for f in src/*.s; do
  obj="$WORK/obj/$(basename "$f" .s).o"
  as -I include -I .asmr/include "$f" -o "$obj"
  objs+=("$obj")
done
ld -nostdlib -static -o "$STAGE0" "${objs[@]}" .asmr/lib/libasmr-reuse.a

echo "==> [Stage 1] Building with the seed assembler package manager..."
"$STAGE0" sync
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
