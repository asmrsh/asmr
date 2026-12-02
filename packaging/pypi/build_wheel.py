#!/usr/bin/env python3
"""Build a self-contained Linux x86_64 PyPI wheel for asmrsh."""

from __future__ import annotations

import argparse
import base64
import hashlib
import re
import zipfile
from pathlib import Path

WHEEL_TAGS = [
    "py3-none-manylinux_2_17_x86_64",
    "py3-none-manylinux2014_x86_64",
]
DIST_NAME = "asmrsh"


def read_asmr_toml(path: Path) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    meta: dict[str, str] = {}
    for key in ("version", "description", "license", "repository"):
        m = re.search(rf'^{key}\s*=\s*"([^"]*)"', text, re.MULTILINE)
        if m:
            meta[key] = m.group(1)
    return meta


def sha256_b64(data: bytes) -> str:
    digest = hashlib.sha256(data).digest()
    return base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")


def add_bytes(
    zf: zipfile.ZipFile,
    arcname: str,
    data: bytes,
    records: list[tuple[str, str, str]],
    executable: bool = False,
) -> None:
    info = zipfile.ZipInfo(arcname, date_time=(2026, 1, 1, 0, 0, 0))
    info.compress_type = zipfile.ZIP_DEFLATED
    mode = 0o100755 if executable else 0o100644
    info.external_attr = (mode & 0xFFFF) << 16
    zf.writestr(info, data)
    records.append((arcname, f"sha256={sha256_b64(data)}", str(len(data))))


def build_wheel(repo_root: Path, binary: Path, out_dir: Path) -> Path:
    meta = read_asmr_toml(repo_root / "asmr.toml")
    version = meta["version"]
    description = meta.get(
        "description",
        "Zero-server, self-hosted assembly package manager written in pure x86_64 assembly",
    )
    repository = meta.get("repository", "https://github.com/asmrsh/asmr")
    readme = (repo_root / "README.md").read_text(encoding="utf-8")
    license_bytes = (repo_root / "LICENSE").read_bytes()

    pkg_dir = repo_root / "packaging" / "pypi" / DIST_NAME
    init_src = (pkg_dir / "__init__.py").read_text(encoding="utf-8")
    init_src = re.sub(
        r'^__version__\s*=\s*"[^"]*"',
        f'__version__ = "{version}"',
        init_src,
        flags=re.MULTILINE,
    )
    main_src = (pkg_dir / "__main__.py").read_bytes()
    bin_bytes = binary.read_bytes()

    out_dir.mkdir(parents=True, exist_ok=True)
    wheel_name = f"{DIST_NAME}-{version}-py3-none-manylinux_2_17_x86_64.manylinux2014_x86_64.whl"
    wheel_path = out_dir / wheel_name
    dist_info = f"{DIST_NAME}-{version}.dist-info"

    metadata = (
        f"Metadata-Version: 2.4\n"
        f"Name: {DIST_NAME}\n"
        f"Version: {version}\n"
        f"Summary: {description}\n"
        f"License-Expression: MIT\n"
        f"License-File: LICENSE\n"
        f"Requires-Python: >=3.8\n"
        f"Keywords: assembly,x86_64,gas,package-manager,linux,cli\n"
        f"Classifier: Development Status :: 4 - Beta\n"
        f"Classifier: Environment :: Console\n"
        f"Classifier: Intended Audience :: Developers\n"
        f"Classifier: Operating System :: POSIX :: Linux\n"
        f"Classifier: Programming Language :: Assembly\n"
        f"Classifier: Topic :: Software Development :: Build Tools\n"
        f"Project-URL: Homepage, {repository}\n"
        f"Project-URL: Repository, {repository}\n"
        f"Project-URL: Registry, https://asmrsh.github.io/asmr-index/\n"
        f"Description-Content-Type: text/markdown\n"
        f"\n"
        f"{readme}"
    ).encode("utf-8")

    wheel_meta = (
        "Wheel-Version: 1.0\n"
        "Generator: asmr-build-wheel\n"
        "Root-Is-Purelib: false\n"
        + "".join(f"Tag: {tag}\n" for tag in WHEEL_TAGS)
    ).encode("utf-8")

    entry_points = (
        "[console_scripts]\n"
        f"asmr = {DIST_NAME}:main\n"
        f"asmrsh = {DIST_NAME}:main\n"
        f"asmrx = {DIST_NAME}:main_x\n"
    ).encode("utf-8")

    records: list[tuple[str, str, str]] = []
    with zipfile.ZipFile(wheel_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        add_bytes(zf, f"{DIST_NAME}/__init__.py", init_src.encode("utf-8"), records)
        add_bytes(zf, f"{DIST_NAME}/__main__.py", main_src, records)
        add_bytes(
            zf,
            f"{DIST_NAME}/bin/asmr-linux-x86_64",
            bin_bytes,
            records,
            executable=True,
        )
        add_bytes(zf, f"{dist_info}/METADATA", metadata, records)
        add_bytes(zf, f"{dist_info}/WHEEL", wheel_meta, records)
        add_bytes(zf, f"{dist_info}/entry_points.txt", entry_points, records)
        add_bytes(zf, f"{dist_info}/licenses/LICENSE", license_bytes, records)

        record_arcname = f"{dist_info}/RECORD"
        records.append((record_arcname, "", ""))
        record_bytes = (
            "".join(f"{name},{digest},{size}\n" for name, digest, size in records)
        ).encode("utf-8")
        info = zipfile.ZipInfo(record_arcname, date_time=(2026, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = (0o100644 & 0xFFFF) << 16
        zf.writestr(info, record_bytes)

    return wheel_path


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo-root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args()

    wheel_path = build_wheel(args.repo_root, args.binary, args.out_dir)
    print(wheel_path)


if __name__ == "__main__":
    main()
