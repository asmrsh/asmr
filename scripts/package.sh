#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

BIN="${1:-$REPO_ROOT/build/asmr}"
DIST_DIR="$REPO_ROOT/dist"

if [ ! -x "$BIN" ]; then
  echo "==> Binary $BIN not found; running scripts/bootstrap.sh..."
  bash "$REPO_ROOT/scripts/bootstrap.sh"
  BIN="$REPO_ROOT/build/asmr"
fi

VERSION="$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$REPO_ROOT/asmr.toml" | head -n 1)"
if [ -z "$VERSION" ]; then
  echo "error: failed to read version from asmr.toml" >&2
  exit 1
fi

echo "==> Packaging asmrsh v${VERSION} from ${BIN} ($(stat -c%s "$BIN") bytes)"

# Sync version in packaging/cargo/Cargo.toml and packaging/npm/package.json
python3 - "$REPO_ROOT" "$VERSION" <<'PY'
import json, re, sys
from pathlib import Path

root = Path(sys.argv[1])
ver = sys.argv[2]

cargo_toml = root / "packaging/cargo/Cargo.toml"
text = cargo_toml.read_text(encoding="utf-8")
text = re.sub(r'^version = "[^"]*"', f'version = "{ver}"', text, count=1, flags=re.MULTILINE)
cargo_toml.write_text(text, encoding="utf-8")

pkg_json = root / "packaging/npm/package.json"
data = json.loads(pkg_json.read_text(encoding="utf-8"))
data["version"] = ver
pkg_json.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY

rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR/pypi" "$DIST_DIR/cargo" "$DIST_DIR/npm"

# 1. PyPI wheel
echo "==> [1/3] Building PyPI wheel..."
python3 "$REPO_ROOT/packaging/pypi/build_wheel.py" \
  --repo-root "$REPO_ROOT" \
  --binary "$BIN" \
  --out-dir "$DIST_DIR/pypi"

# 2. Cargo crate
echo "==> [2/3] Staging & packaging Cargo crate..."
mkdir -p "$REPO_ROOT/packaging/cargo/bin"
install -m 755 "$BIN" "$REPO_ROOT/packaging/cargo/bin/asmr-linux-x86_64"
cp "$REPO_ROOT/README.md" "$REPO_ROOT/packaging/cargo/README.md"
cp "$REPO_ROOT/LICENSE" "$REPO_ROOT/packaging/cargo/LICENSE"
(
  cd "$REPO_ROOT/packaging/cargo"
  cargo package --allow-dirty --target-dir "$DIST_DIR/cargo"
)

# 3. npm package
echo "==> [3/3] Staging & packaging npm tarball..."
mkdir -p "$REPO_ROOT/packaging/npm/bin"
install -m 755 "$BIN" "$REPO_ROOT/packaging/npm/bin/asmr-linux-x86_64"
chmod +x "$REPO_ROOT/packaging/npm/bin/asmr.js" "$REPO_ROOT/packaging/npm/bin/asmrx.js"
cp "$REPO_ROOT/README.md" "$REPO_ROOT/packaging/npm/README.md"
cp "$REPO_ROOT/LICENSE" "$REPO_ROOT/packaging/npm/LICENSE"
(
  cd "$REPO_ROOT/packaging/npm"
  npm pack --pack-destination "$DIST_DIR/npm"
)

echo "==> Done! Artifacts in $DIST_DIR:"
ls -lh "$DIST_DIR/pypi" "$DIST_DIR/cargo/package" "$DIST_DIR/npm"
