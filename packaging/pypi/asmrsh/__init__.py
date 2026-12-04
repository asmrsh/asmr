from __future__ import annotations

import os
import platform
import stat
import sys
from pathlib import Path

__version__ = "0.10.11"


def _binary_path() -> Path:
    return Path(__file__).resolve().parent / "bin" / "asmr-linux-x86_64"


def _exec(argv0: str) -> None:
    if sys.platform != "linux" or platform.machine() not in ("x86_64", "AMD64"):
        sys.stderr.write(
            f"error: asmr only supports Linux x86_64 (detected {sys.platform}/{platform.machine()})\n"
        )
        raise SystemExit(1)

    bin_path = _binary_path()
    if not bin_path.is_file():
        sys.stderr.write(f"error: bundled asmr binary not found at {bin_path}\n")
        raise SystemExit(1)

    mode = bin_path.stat().st_mode
    if not (mode & stat.S_IXUSR):
        try:
            bin_path.chmod(mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        except OSError:
            pass

    os.execv(str(bin_path), [argv0, *sys.argv[1:]])


def main() -> None:
    _exec("asmr")


def main_x() -> None:
    _exec("asmrx")
