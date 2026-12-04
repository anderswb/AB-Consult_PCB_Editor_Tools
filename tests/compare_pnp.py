"""Reference vs. new Pick and Place output comparator and format validator.

Can be imported by automated tests or executed directly from the command line:
    python tests/compare_pnp.py <reference_dir> <new_dir> [--design <design>] [--stem <stem>] [--tolerance 0.001]
"""

from __future__ import annotations

import argparse
import dataclasses
import pathlib
import re
import sys
from typing import Dict, List, Optional, Set, Tuple

CATEGORIES: Tuple[Tuple[str, str, str], ...] = (
    ("sm_top", "SMD", "Top"),
    ("sm_bot", "SMD", "Bottom"),
    ("th_top", "THR", "Top"),
    ("th_bot", "THR", "Bottom"),
)

CATEGORY_SUFFIXES: Tuple[str, ...] = tuple(c[0] for c in CATEGORIES)

# Auxiliary non-PnP .txt files produced by sibling AB-Consult output tools
# when sharing a unified output directory (e.g., 5-tool chained pipeline).
KNOWN_PIPELINE_AUX_TXT_FILES: Set[str] = {
    "art_param.txt",
    "nc_param.txt",
    "nc_tools_auto.txt",
    "ncroutebits_auto.txt",
}

STAR_BORDER = "*" * 75
DASH_DIVIDER = "-" * 75
COL_HEADER = "REFDES  X        Y        ROT      FOOTPRINT                        VALUE"
DATE_RE = re.compile(r"^\* Date: \d{2} [A-Z][a-z]{2} \d{4}$")
UNITS_RE = re.compile(r"^\* Data units = .+ and Data are space separated$")
ORIGIN_RE = re.compile(r"^\* Coordinate origin = (Symbol Origin|Body Center)$")


@dataclasses.dataclass(frozen=True)
class PnpRow:
    refdes: str
    x: float
    y: float
    rot: float
    footprint: str
    value: str
    line_no: int


@dataclasses.dataclass
class CompareResult:
    passed: bool
    design_name: str
    file_stem: str = ""
    file_errors: List[str] = dataclasses.field(default_factory=list)
    format_errors: List[str] = dataclasses.field(default_factory=list)
    duplicate_errors: List[str] = dataclasses.field(default_factory=list)
    missing_refdes: List[Tuple[str, str]] = dataclasses.field(default_factory=list)
    extra_refdes: List[Tuple[str, str]] = dataclasses.field(default_factory=list)
    misclassified_refdes: List[Tuple[str, str, str]] = dataclasses.field(default_factory=list)
    field_mismatches: List[str] = dataclasses.field(default_factory=list)
    counts: Dict[str, Tuple[int, int]] = dataclasses.field(default_factory=dict)

    def all_errors(self) -> List[str]:
        errs: List[str] = []
        errs.extend(self.file_errors)
        errs.extend(self.format_errors)
        errs.extend(self.duplicate_errors)
        for cat, ref in self.missing_refdes:
            errs.append(f"Missing REFDES in new ({cat}): {ref}")
        for cat, ref in self.extra_refdes:
            errs.append(f"Extra REFDES in new ({cat}): {ref}")
        for ref, ref_cat, new_cat in self.misclassified_refdes:
            errs.append(f"Misclassified REFDES {ref}: expected {ref_cat}, got {new_cat}")
        errs.extend(self.field_mismatches)
        return errs

    def format_report(self) -> str:
        stem_note = f" (stem: {self.file_stem})" if self.file_stem and self.file_stem != self.design_name else ""
        lines: List[str] = [f"Design: {self.design_name}{stem_note}"]
        for cat in CATEGORY_SUFFIXES:
            ref_n, new_n = self.counts.get(cat, (0, 0))
            lines.append(f"  {cat}: ref={ref_n}, new={new_n}")
        errs = self.all_errors()
        if not errs:
            lines.append("PASS: All files, counts, classifications, and fields match.")
        else:
            lines.append(f"FAIL: {len(errs)} issue(s) found:")
            for err in errs:
                lines.append(f"  - {err}")
        return "\n".join(lines)


def detect_design_name(directory: pathlib.Path) -> str:
    """Auto-detect the design name prefix from *_<category>.txt files in directory."""
    if not directory.is_dir():
        raise FileNotFoundError(f"Directory does not exist: {directory}")

    prefixes: set[str] = set()
    for p in directory.iterdir():
        if not p.is_file():
            continue
        name = p.name
        for suffix in CATEGORY_SUFFIXES:
            tag = f"_{suffix}.txt"
            if name.endswith(tag):
                prefixes.add(name[: -len(tag)])
                break

    if not prefixes:
        raise ValueError(f"No Pick and Place files (*_sm_top.txt, etc.) found in {directory}")
    if len(prefixes) > 1:
        raise ValueError(
            f"Multiple design prefixes found in {directory}: {sorted(prefixes)}. "
            "Specify --design explicitly."
        )
    return next(iter(prefixes))


def validate_new_file_format(
    file_path: pathlib.Path,
    category: str,
    expected_design_name: Optional[str] = None,
    expected_origin: Optional[str] = None,
) -> List[str]:
    """Validate CRLF line endings, 75-char borders, and standardized header of a generated file."""
    errors: List[str] = []
    raw = file_path.read_bytes()

    if b"\r\r\n" in raw:
        errors.append(f"{file_path.name}: contains CRCRLF (\\r\\r\\n) instead of CRLF")
    stripped_rn = raw.replace(b"\r\n", b"")
    if b"\n" in stripped_rn or b"\r" in stripped_rn:
        errors.append(f"{file_path.name}: contains non-CRLF line endings")
    if raw and not raw.endswith(b"\r\n"):
        errors.append(f"{file_path.name}: missing trailing CRLF (\\r\\n) at end of file")

    text = raw.decode("utf-8", errors="replace")
    lines = text.splitlines()
    if len(lines) < 14:
        errors.append(f"{file_path.name}: fewer than 14 header lines ({len(lines)})")
        return errors

    cat_info = next((c for c in CATEGORIES if c[0] == category), None)
    if cat_info is None:
        errors.append(f"{file_path.name}: unknown category {category}")
        return errors

    _, tech_label, layer_label = cat_info
    expected_layer_line = f"* Pick and place data for {tech_label} on {layer_label} Layer"

    checks = [
        (0, STAR_BORDER, "top star border (75 '*')"),
        (1, "*", "blank star line"),
        (2, expected_layer_line, "layer/technology line"),
        (3, "*", "blank star line"),
        (5, "*", "blank star line"),
        (7, "*", "blank star line"),
        (10, "*", "blank star line"),
        (11, STAR_BORDER, "bottom star border (75 '*')"),
        (12, COL_HEADER, "column header line"),
        (13, DASH_DIVIDER, "dash divider (75 '-')"),
    ]
    for idx, expected, desc in checks:
        if lines[idx] != expected:
            errors.append(
                f"{file_path.name}: line {idx + 1} ({desc}) mismatch: "
                f"expected {expected!r}, got {lines[idx]!r}"
            )

    if expected_design_name is not None:
        expected_design_line = f'* Design name is: "{expected_design_name}"'
        if lines[4] != expected_design_line:
            errors.append(
                f"{file_path.name}: line 5 design name mismatch: "
                f"expected {expected_design_line!r}, got {lines[4]!r}"
            )
    elif not re.match(r'^\* Design name is: ".+"$', lines[4]):
        errors.append(f"{file_path.name}: line 5 invalid design line: {lines[4]!r}")

    if not DATE_RE.match(lines[6]):
        errors.append(f"{file_path.name}: line 7 invalid Date format: {lines[6]!r}")

    if not UNITS_RE.match(lines[8]):
        errors.append(f"{file_path.name}: line 9 invalid Data units line: {lines[8]!r}")

    if expected_origin is not None:
        expected_origin_line = f"* Coordinate origin = {expected_origin}"
        if lines[9] != expected_origin_line:
            errors.append(
                f"{file_path.name}: line 10 coordinate origin mismatch: "
                f"expected {expected_origin_line!r}, got {lines[9]!r}"
            )
    elif not ORIGIN_RE.match(lines[9]):
        errors.append(f"{file_path.name}: line 10 invalid Coordinate origin line: {lines[9]!r}")

    # Verify non-empty trailing data rows and no footer lines
    for idx, row_line in enumerate(lines[14:], start=15):
        if not row_line.strip():
            errors.append(f"{file_path.name}: line {idx} is blank (unexpected blank line or footer)")

    return errors


def parse_pnp_file(file_path: pathlib.Path) -> Tuple[List[PnpRow], List[str]]:
    """Parse data rows from a Pick and Place file, skipping header lines up to the dash divider."""
    text = file_path.read_text(encoding="utf-8", errors="replace")
    lines = text.splitlines()

    divider_idx: Optional[int] = None
    for idx, line in enumerate(lines):
        if line.strip() == DASH_DIVIDER:
            divider_idx = idx
            break

    if divider_idx is None:
        return [], [f"{file_path.name}: missing 75-dash header divider line"]

    rows: List[PnpRow] = []
    parse_errors: List[str] = []
    for idx, raw_line in enumerate(lines[divider_idx + 1 :], start=divider_idx + 2):
        stripped = raw_line.strip()
        if not stripped:
            continue
        parts = stripped.split(None, 5)
        if len(parts) < 5:
            parse_errors.append(
                f"{file_path.name}:{idx}: expected at least 5 columns, got {len(parts)}: {raw_line!r}"
            )
            continue
        refdes, x_s, y_s, rot_s, footprint = parts[:5]
        value = parts[5].strip() if len(parts) > 5 else ""
        try:
            x_val = float(x_s)
            y_val = float(y_s)
            rot_val = float(rot_s)
        except ValueError as exc:
            parse_errors.append(f"{file_path.name}:{idx}: invalid numeric field ({exc}): {raw_line!r}")
            continue
        rows.append(
            PnpRow(
                refdes=refdes,
                x=x_val,
                y=y_val,
                rot=rot_val,
                footprint=footprint,
                value=value,
                line_no=idx,
            )
        )

    return rows, parse_errors


def _load_category_map(
    directory: pathlib.Path,
    design_name: str,
) -> Tuple[Dict[str, pathlib.Path], Dict[str, Dict[str, PnpRow]], Dict[str, Tuple[str, PnpRow]], List[str]]:
    files: Dict[str, pathlib.Path] = {}
    by_cat: Dict[str, Dict[str, PnpRow]] = {}
    by_refdes: Dict[str, Tuple[str, PnpRow]] = {}
    errors: List[str] = []

    for cat in CATEGORY_SUFFIXES:
        p = directory / f"{design_name}_{cat}.txt"
        if not p.is_file():
            continue
        files[cat] = p
        rows, parse_errs = parse_pnp_file(p)
        errors.extend(parse_errs)
        cat_map: Dict[str, PnpRow] = {}
        for row in rows:
            if row.refdes in cat_map:
                errors.append(f"{p.name}:{row.line_no}: duplicate REFDES {row.refdes} within {cat}")
                continue
            if row.refdes in by_refdes:
                prev_cat, _ = by_refdes[row.refdes]
                errors.append(
                    f"{p.name}:{row.line_no}: REFDES {row.refdes} appears in multiple files "
                    f"({prev_cat} and {cat})"
                )
            cat_map[row.refdes] = row
            by_refdes[row.refdes] = (cat, row)
        by_cat[cat] = cat_map

    return files, by_cat, by_refdes, errors


def compare_directories(
    ref_dir: pathlib.Path,
    new_dir: pathlib.Path,
    design_name: Optional[str] = None,
    file_stem: Optional[str] = None,
    tolerance: float = 0.001,
    check_format: bool = True,
    expected_origin: Optional[str] = None,
) -> CompareResult:
    """Compare reference and new Pick and Place output directories.

    `design_name` identifies the reference file prefix and expected header line 5
    (`* Design name is: "<design_name>"`). `file_stem` overrides the Option A
    filename stem in `new_dir` (`<file_stem>_<category>.txt`) when decoupled
    from `design_name`.
    """
    ref_dir = pathlib.Path(ref_dir)
    new_dir = pathlib.Path(new_dir)

    if design_name is None:
        design_name = detect_design_name(ref_dir)
    if file_stem is None:
        file_stem = design_name

    result = CompareResult(passed=False, design_name=design_name, file_stem=file_stem)

    ref_files, ref_by_cat, ref_by_ref, ref_parse_errs = _load_category_map(ref_dir, design_name)
    new_files, new_by_cat, new_by_ref, new_parse_errs = _load_category_map(new_dir, file_stem)

    result.duplicate_errors.extend(ref_parse_errs)
    result.duplicate_errors.extend(new_parse_errs)

    for cat in CATEGORY_SUFFIXES:
        ref_exists = cat in ref_files
        new_exists = cat in new_files
        ref_cnt = len(ref_by_cat.get(cat, {}))
        new_cnt = len(new_by_cat.get(cat, {}))
        result.counts[cat] = (ref_cnt, new_cnt)

        if ref_exists and not new_exists:
            result.file_errors.append(f"Missing expected output file: {file_stem}_{cat}.txt")
        elif not ref_exists and new_exists:
            result.file_errors.append(f"Unexpected extra output file: {file_stem}_{cat}.txt")

        if new_exists and check_format:
            result.format_errors.extend(
                validate_new_file_format(
                    new_files[cat],
                    cat,
                    design_name,
                    expected_origin=expected_origin,
                )
            )

    if new_dir.is_dir():
        stem_cat_names = {f"{file_stem}_{cat}.txt" for cat in CATEGORY_SUFFIXES}
        for p in sorted(new_dir.iterdir(), key=lambda x: x.name.lower()):
            if not p.is_file() or not p.name.lower().endswith(".txt"):
                continue
            if p.name in stem_cat_names or p.name in KNOWN_PIPELINE_AUX_TXT_FILES:
                continue
            result.file_errors.append(f"Unexpected/stale .txt file in output directory: {p.name}")

    all_refdes = sorted(set(ref_by_ref.keys()) | set(new_by_ref.keys()))
    for refdes in all_refdes:
        in_ref = refdes in ref_by_ref
        in_new = refdes in new_by_ref
        if in_ref and not in_new:
            ref_cat, _ = ref_by_ref[refdes]
            result.missing_refdes.append((ref_cat, refdes))
            continue
        if in_new and not in_ref:
            new_cat, _ = new_by_ref[refdes]
            result.extra_refdes.append((new_cat, refdes))
            continue

        ref_cat, ref_row = ref_by_ref[refdes]
        new_cat, new_row = new_by_ref[refdes]
        if ref_cat != new_cat:
            result.misclassified_refdes.append((refdes, ref_cat, new_cat))
            continue

        if abs(ref_row.x - new_row.x) > tolerance + 1e-12:
            result.field_mismatches.append(
                f"{ref_cat} {refdes}: X mismatch (ref={ref_row.x:.3f}, new={new_row.x:.3f})"
            )
        if abs(ref_row.y - new_row.y) > tolerance + 1e-12:
            result.field_mismatches.append(
                f"{ref_cat} {refdes}: Y mismatch (ref={ref_row.y:.3f}, new={new_row.y:.3f})"
            )
        if abs(ref_row.rot - new_row.rot) > tolerance + 1e-12:
            result.field_mismatches.append(
                f"{ref_cat} {refdes}: ROT mismatch (ref={ref_row.rot:.3f}, new={new_row.rot:.3f})"
            )
        if ref_row.footprint != new_row.footprint:
            result.field_mismatches.append(
                f"{ref_cat} {refdes}: FOOTPRINT mismatch "
                f"(ref={ref_row.footprint!r}, new={new_row.footprint!r})"
            )
        if ref_row.value != new_row.value:
            result.field_mismatches.append(
                f"{ref_cat} {refdes}: VALUE mismatch (ref={ref_row.value!r}, new={new_row.value!r})"
            )

    result.passed = len(result.all_errors()) == 0
    return result


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Compare reference vs. new Pick and Place outputs.")
    parser.add_argument("reference_dir", type=pathlib.Path, help="Directory with legacy reference files")
    parser.add_argument("new_dir", type=pathlib.Path, help="Directory with newly generated files")
    parser.add_argument(
        "--design",
        default=None,
        help="Expected design name in header and reference file prefix (auto-detected if omitted)",
    )
    parser.add_argument(
        "--stem",
        default=None,
        help="Option A filename stem in new_dir if different from --design (defaults to --design)",
    )
    parser.add_argument(
        "--tolerance",
        type=float,
        default=0.001,
        help="Numeric tolerance for X, Y, ROT comparison (default: 0.001)",
    )
    parser.add_argument(
        "--skip-format-check",
        action="store_true",
        help="Skip header/CRLF format checks on new files",
    )
    args = parser.parse_args(argv)

    try:
        res = compare_directories(
            args.reference_dir,
            args.new_dir,
            design_name=args.design,
            file_stem=args.stem,
            tolerance=args.tolerance,
            check_format=not args.skip_format_check,
        )
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    print(res.format_report())
    return 0 if res.passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
