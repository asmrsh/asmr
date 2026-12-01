#!/usr/bin/env bash
set -euo pipefail

INDEX_URL="${ASMR_INDEX:-https://asmrsh.github.io/asmr-index}"
STAGE0="/tmp/asmr-stage0"
STAGE1="/tmp/asmr-stage1"

echo "==> [Stage 0] Bootstrapping pure x86_64 assembly asmr (zero Rust, zero C, zero libc)..."
if [ ! -d ".asmr/include/sys-linux" ] || [ ! -d ".asmr/include/asm-mem" ] || [ ! -d ".asmr/include/asmr-std" ] || [ ! -d ".asmr/include/asm-sha256" ]; then
  echo "    Fetching seed headers from $INDEX_URL..."
  mkdir -p .asmr/include /tmp/asmr-seed
  for spec in "sy/s-/sys-linux:sys-linux" "as/m-/asm-mem:asm-mem" "as/mr/asmr-std:asmr-std" "cl/as/clasm:clasm" "as/m-/asm-sha256:asm-sha256" "as/m-/asm-toml:asm-toml" "as/m-/asm-json:asm-json"; do
    shard="${spec%%:*}"
    pkg="${spec##*:}"
    dl=$(curl -fsSL "$INDEX_URL/$shard" | tail -n 1 | python3 -c 'import json,sys; print(json.load(sys.stdin)["dl"])')
    curl -fsSL "$dl" | tar -xz -C /tmp/asmr-seed
    cp -r "/tmp/asmr-seed/include/$pkg" ".asmr/include/"
  done
  rm -rf /tmp/asmr-seed
fi

mkdir -p .asmr/build
as -I .asmr/include src/main.s     -o .asmr/build/s0_main.o
as -I .asmr/include src/registry.s -o .asmr/build/s0_registry.o
as -I .asmr/include src/commands.s -o .asmr/build/s0_commands.o
as -I .asmr/include src/dup.s      -o .asmr/build/s0_dup.o
as -I .asmr/include src/api.s      -o .asmr/build/s0_api.o
ld -nostdlib -static -o "$STAGE0" .asmr/build/s0_main.o .asmr/build/s0_registry.o .asmr/build/s0_commands.o .asmr/build/s0_dup.o .asmr/build/s0_api.o
rm -f .asmr/build/s0_*.o

echo "==> [Stage 1] Stage 0 pure-asm asmr syncing all 5 deps & building Stage 1 asmr..."
rm -rf .asmr/include
"$STAGE0" sync
"$STAGE0" lint
"$STAGE0" build
cp .asmr/build/asmr "$STAGE1"

echo "==> [Stage 2] Stage 1 pure-asm asmr rebuilding itself (bit-for-bit reproducibility check)..."
"$STAGE1" build

H1=$(sha256sum "$STAGE1" | awk '{print $1}')
H2=$(sha256sum .asmr/build/asmr | awk '{print $1}')
SIZE=$(stat -c%s .asmr/build/asmr)
echo "    Stage 1 SHA-256: $H1"
echo "    Stage 2 SHA-256: $H2"
if [ "$H1" != "$H2" ]; then
  echo "✗ Bootstrap mismatch!" >&2
  exit 1
fi
rm -f "$STAGE0" "$STAGE1"

echo "==> [Verify] Pure-assembly static ELF binary (.asmr/build/asmr, ${SIZE} bytes):"
file .asmr/build/asmr
.asmr/build/asmr --version
.asmr/build/asmr self-test
