#!/usr/bin/env bash
set -euo pipefail

# Two-stage self-hosting bootstrap for `asmr` using `asmr-std` from the live `asmr-index` registry.
TARGET_DIR=$(cargo metadata --format-version 1 --no-deps | python3 -c "import sys,json; print(json.load(sys.stdin)['target_directory'])")

echo "==> [Stage 0] Building bootstrap asmr CLI..."
cargo build --release --quiet
STAGE0_BIN="$TARGET_DIR/release/asmr"

echo "==> [Stage 1] Syncing asmr-std from asmr-index registry..."
"$STAGE0_BIN" sync

echo "==> [Stage 1] Linting & assembling asmr's native x86_64 routines via asmr..."
"$STAGE0_BIN" lint
"$STAGE0_BIN" build

echo "==> [Stage 1] Rebuilding self-hosted asmr linking .asmr/build/libasmr_native.a..."
cargo build --release --quiet

echo "==> Verifying self-hosted binary..."
"$STAGE0_BIN" self-test
