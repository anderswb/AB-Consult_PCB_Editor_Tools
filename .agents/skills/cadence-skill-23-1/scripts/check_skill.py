"""Static syntax and inline-form validator for Cadence SPB 23.1 SKILL files.

Checks:
  1. Balanced parentheses across each .il file (ignoring ; comments and "..." strings).
  2. No unterminated string literals.
  3. Every inline FILE_TYPE=FORM_DEFN block has a tab character on every non-blank
     line and contains no unescaped parentheses '(' or ')'.

Usage:
    python .agents/skills/cadence-skill-23-1/scripts/check_skill.py [file.il ...]
"""

from __future__ import annotations

import pathlib
import re
import sys
from typing import List


def find_repo_root() -> pathlib.Path:
    return pathlib.Path(__file__).resolve().parents[4]


def check_file(path: pathlib.Path) -> List[str]:
    errors: List[str] = []
    text = path.read_text(encoding="utf-8")

    depth = 0
    in_str = False
    esc = False
    in_comment = False
    line_no = 1

    for ch in text:
        if ch == "\n":
            line_no += 1
            in_comment = False
            esc = False
            continue
        if in_comment:
            continue
        if in_str:
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
            continue
        if ch == ";":
            in_comment = True
        elif ch == '"':
            in_str = True
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth < 0:
                errors.append(f"{path}:{line_no}: unmatched closing ')'")
                depth = 0

    if in_str:
        errors.append(f"{path}: unterminated string literal")
    if depth != 0:
        errors.append(f"{path}: unclosed '(' (final depth={depth})")

    for idx, match in enumerate(re.finditer(r'=\s*\'\("(.*?)"\s*\)', text, re.S), start=1):
        block = match.group(1)
        if "FILE_TYPE=FORM_DEFN" not in block:
            continue
        for fline_no, line in enumerate(block.splitlines(), start=1):
            if not line.strip():
                continue
            if "\t" not in line:
                errors.append(
                    f"{path}: inline form #{idx} line {fline_no} missing tab character: {line!r}"
                )
            unesc = re.sub(r"\\[()]", "", line)
            if "(" in unesc or ")" in unesc:
                errors.append(
                    f"{path}: inline form #{idx} line {fline_no} has unescaped parentheses: {line!r}"
                )

    return errors


def main(argv: List[str]) -> int:
    repo_root = find_repo_root()
    if argv:
        targets = [pathlib.Path(arg) for arg in argv]
    else:
        targets = [
            repo_root / "ab_consult_init.il",
            repo_root / "ab_consult_menu.il",
            *sorted((repo_root / "tools").glob("*.il")),
        ]

    all_errors: List[str] = []
    for target in targets:
        if not target.is_file():
            all_errors.append(f"Missing SKILL file: {target}")
            continue
        errs = check_file(target)
        if errs:
            all_errors.extend(errs)
        else:
            print(f"OK: {target}")

    if all_errors:
        for err in all_errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
