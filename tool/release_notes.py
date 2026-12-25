#!/usr/bin/env python3
"""Extract one version's bullet list from CHANGELOG.md.

Usage: python3 tool/release_notes.py <version> [changelog]
Prints the bullets under `## <version>`; exits non-zero when
the section is missing or has no bullets, so CI blocks a
release without written changes.
"""
import pathlib
import re
import sys


def extract(text: str, version: str) -> str:
    pattern = re.compile(
        rf"^##\s+{re.escape(version)}\s*$(.*?)(?=^##\s+|\Z)",
        re.MULTILINE | re.DOTALL,
    )
    match = pattern.search(text)
    if not match:
        raise SystemExit(f"CHANGELOG.md has no section for {version}")
    body = match.group(1).strip()
    bullets = [line for line in body.splitlines()
               if line.strip().startswith(("-", "*"))]
    if not bullets:
        raise SystemExit(f"CHANGELOG.md section {version} has no bullets")
    return body


if __name__ == "__main__":
    # Windows CI stdout defaults to cp1252; bullets are Chinese.
    sys.stdout.reconfigure(encoding="utf-8")
    version = sys.argv[1]
    changelog = pathlib.Path(sys.argv[2]) if len(sys.argv) > 2 else \
        pathlib.Path(__file__).resolve().parent.parent / "CHANGELOG.md"
    print(extract(changelog.read_text(encoding="utf8"), version))
