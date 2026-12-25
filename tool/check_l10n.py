#!/usr/bin/env python3
"""Fail CI on hard-coded display strings.

Display text must go through tr()/trf() with the Traditional
Chinese source string present in lib/l10n/app_zh.arb (and its
English translation in app_en.arb). This checker scans lib/
for CJK string literals outside tr()/trf() calls, and verifies
every tr()/trf() source string exists in the ARB files.

Allowlisted: comments, the generated l10n_strings.dart, and
strings that are data rather than display text (marked with a
trailing `// l10n-ok` comment).
"""
import json
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
zh = json.loads((root / "lib/l10n/app_zh.arb").read_text(encoding="utf8"))
en = json.loads((root / "lib/l10n/app_en.arb").read_text(encoding="utf8"))

errors = []
if set(zh) != set(en):
    errors.append(f"ARB key mismatch: {set(zh) ^ set(en)}")
known_sources = set(zh.values())

CJK = re.compile(r"[\u4e00-\u9fff]")
STRING = re.compile(r"""'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)\"""")
TR_CALL = re.compile(r"\btrf?\s*\(\s*$")

for path in sorted((root / "lib").rglob("*.dart")):
    if path.name == "l10n_strings.dart":
        continue
    lines = path.read_text(encoding="utf8").splitlines()
    for lineno, line in enumerate(lines, 1):
        code = line.split("//")[0] if "://" not in line else line
        if "l10n-ok" in line:
            continue
        context = "\n".join(lines[max(0, lineno - 4):lineno - 1])
        for match in STRING.finditer(code):
            text = match.group(1) if match.group(1) is not None else match.group(2)
            if not CJK.search(text):
                continue
            before = code[: match.start()]
            # trf( may end the previous line (dart format splits
            # long calls); the source string then starts this line.
            prev = ""
            for back in range(lineno - 2, -1, -1):
                if lines[back].strip():
                    prev = lines[back].strip()
                    break
            multiline_tr = before.strip() == "" and TR_CALL.search(prev)
            if TR_CALL.search(before) or multiline_tr:
                if text not in known_sources:
                    errors.append(
                        f"{path.relative_to(root)}:{lineno}: "
                        f"tr() source not in ARB: {text!r}"
                    )
            elif "nameKey:" in before or "label:" in before or \
                    "helpText:" in before or "text:" in before or \
                    "HelpIcon(" in before or "HelpIcon(" in context or \
                    "helpText:" in context:
                # Registry/settings pass source strings that the
                # receiving widget translates with tr().
                if text not in known_sources:
                    errors.append(
                        f"{path.relative_to(root)}:{lineno}: "
                        f"source string not in ARB: {text!r}"
                    )
            else:
                errors.append(
                    f"{path.relative_to(root)}:{lineno}: "
                    f"hard-coded display string: {text!r}"
                )

if errors:
    print("\n".join(errors))
    sys.exit(1)
print(f"l10n check ok ({len(zh)} strings)")
