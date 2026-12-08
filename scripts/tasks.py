#!/usr/bin/env python3
"""Cross-platform development tasks invoked by justfile (macOS, Linux, Windows)."""

from __future__ import annotations

import pathlib
import re
import shutil
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CHECK_FILES = [
    "src/muxpm.sh",
    "src/muxpm.ps1",
    "src/reset-theme.conf",
    "tests/muxpm.bats",
    "tests/muxpm.Tests.ps1",
    ".githooks/pre-commit",
]
SITE_FILES = [
    ("website/index.html", "index.html"),
    ("src/muxpm.sh", "muxpm.sh"),
    ("src/muxpm.ps1", "muxpm.ps1"),
    ("src/reset-theme.conf", "reset-theme.conf"),
    ("VERSION", "VERSION"),
    ("README.md", "README.md"),
]
SITE_ASSETS = [
    "favicon.svg",
    "logo-light.svg",
    "logo-dark.svg",
    "logo-mark-light.svg",
    "logo-mark-dark.svg",
    "og-card.png",
]


def cmd_lint() -> int:
    errors: list[str] = []
    for rel in CHECK_FILES:
        lines = (ROOT / rel).read_text(encoding="utf-8").splitlines()
        for idx, line in enumerate(lines, 1):
            if len(line) > 90:
                errors.append(f"{rel}:{idx}: exceeds 90 chars ({len(line)})")
            if line.startswith("\t"):
                errors.append(f"{rel}:{idx}: leading tab indentation")

    ver = (ROOT / "VERSION").read_text(encoding="utf-8").strip()
    if not re.fullmatch(r"\d+\.\d+\.\d+([-+][0-9A-Za-z.+-]+)?", ver):
        errors.append(f"VERSION: invalid SemVer '{ver}'")

    sh_text = (ROOT / "src/muxpm.sh").read_text(encoding="utf-8")
    ps_text = (ROOT / "src/muxpm.ps1").read_text(encoding="utf-8")
    if f"VERSION='{ver}'" not in sh_text:
        errors.append(f"src/muxpm.sh: VERSION does not match VERSION ({ver})")
    if f"$script:Version = '{ver}'" not in ps_text:
        errors.append(f"src/muxpm.ps1: $script:Version does not match VERSION ({ver})")

    for msg in errors:
        print(msg, file=sys.stderr)
    return 1 if errors else 0


def cmd_copy_site() -> int:
    out = ROOT / "_site"
    out.mkdir(exist_ok=True)
    for src, dst in SITE_FILES:
        shutil.copy2(ROOT / src, out / dst)

    assets_src = ROOT / "website/assets"
    assets_dst = out / "assets"
    assets_dst.mkdir(exist_ok=True)
    for name in SITE_ASSETS:
        shutil.copy2(assets_src / name, assets_dst / name)
    return 0


def cmd_bump(version: str) -> int:
    if not re.fullmatch(r"\d+\.\d+\.\d+([-+][0-9A-Za-z.+-]+)?", version):
        print(f"Expected SemVer X.Y.Z, got '{version}'", file=sys.stderr)
        return 1

    (ROOT / "VERSION").write_text(version + "\n", encoding="utf-8")

    sh_path = ROOT / "src/muxpm.sh"
    sh_text = re.sub(
        r"^VERSION='[^']+'",
        f"VERSION='{version}'",
        sh_path.read_text(encoding="utf-8"),
        count=1,
        flags=re.MULTILINE,
    )
    sh_path.write_text(sh_text, encoding="utf-8")

    ps_path = ROOT / "src/muxpm.ps1"
    ps_text = re.sub(
        r"^\$script:Version = '[^']+'",
        f"$script:Version = '{version}'",
        ps_path.read_text(encoding="utf-8"),
        count=1,
        flags=re.MULTILINE,
    )
    ps_path.write_text(ps_text, encoding="utf-8")

    print(f"Bumped muxpm to {version}")
    return 0


def cmd_clean() -> int:
    shutil.rmtree(ROOT / "_site", ignore_errors=True)
    return 0


def main() -> int:
    if len(sys.argv) < 2:
        print("Usage: tasks.py <lint|copy-site|bump <ver>|clean>", file=sys.stderr)
        return 1
    cmd = sys.argv[1]
    if cmd == "lint":
        return cmd_lint()
    if cmd == "copy-site":
        return cmd_copy_site()
    if cmd == "bump" and len(sys.argv) == 3:
        return cmd_bump(sys.argv[2])
    if cmd == "clean":
        return cmd_clean()
    print(f"Unknown task: {cmd}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
