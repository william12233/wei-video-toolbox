#!/usr/bin/env python3
"""Fail CI on silent catch blocks in lib/.

Every catch block must do at least one of: write the crash log,
surface the error (setState / snackbar / error field / notice),
return a documented fallback, rethrow, or carry a comment
explaining why swallowing is safe (best-effort cleanup etc.).
An empty `catch (_) {}` never passes.
"""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
SIGNALS = (
    "CrashLog",
    "setState",
    "_snack",
    "showSnackBar",
    "rethrow",
    "throw",
    "return",
    ".error =",
    "failed.add",
    "_notice",
    "decision =",
    "status =",
    "failure",
    "//",
)


def catch_blocks(text):
    """Yield (line_number, body) for each catch/on block."""
    for m in re.finditer(r"\}\s*(?:on\s+\w+\s+)?catch\s*(?:\([^)]*\))?\s*\{", text):
        depth = 1
        i = m.end()
        while i < len(text) and depth:
            if text[i] == "{":
                depth += 1
            elif text[i] == "}":
                depth -= 1
            i += 1
        body = text[m.end() : i - 1]
        yield text.count("\n", 0, m.start()) + 1, body


def main():
    problems = []
    for path in sorted((root / "lib").rglob("*.dart")):
        text = path.read_text(encoding="utf8")
        for line, body in catch_blocks(text):
            stripped = body.strip()
            if not stripped:
                problems.append(f"{path.relative_to(root)}:{line}: empty catch")
            elif not any(sig in body for sig in SIGNALS):
                problems.append(
                    f"{path.relative_to(root)}:{line}: catch with no log, "
                    "surface, fallback, or explanation"
                )
    if problems:
        print("\n".join(problems))
        return 1
    print("silent catch check ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
