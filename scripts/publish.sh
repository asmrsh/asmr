#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

TARGETS=("$@")
if [ "${#TARGETS[@]}" -eq 0 ]; then
  TARGETS=(pypi cargo npm)
fi

bash "$REPO_ROOT/scripts/package.sh"

for target in "${TARGETS[@]}"; do
  case "$target" in
    pypi)
      echo "==> Publishing to PyPI..."
      if [ -n "${UV_PUBLISH_TOKEN:-}" ] || [ -n "${PYPI_API_TOKEN:-}" ]; then
        UV_PUBLISH_TOKEN="${UV_PUBLISH_TOKEN:-${PYPI_API_TOKEN:-}}" uv publish "$REPO_ROOT"/dist/pypi/*.whl
      else
        uv publish "$REPO_ROOT"/dist/pypi/*.whl
      fi
      ;;
    cargo)
      echo "==> Publishing to crates.io..."
      (
        cd "$REPO_ROOT/packaging/cargo"
        cargo publish --allow-dirty --registry crates-io
      )
      ;;
    npm)
      echo "==> Publishing to npm..."
      (
        cd "$REPO_ROOT/packaging/npm"
        npm publish --access public --registry https://registry.npmjs.org/
      )
      ;;
    *)
      echo "error: unknown target '$target' (expected: pypi, cargo, npm)" >&2
      exit 1
      ;;
  esac
done
