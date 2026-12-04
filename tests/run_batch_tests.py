"""Unit tests and headless Allegro 23.1 batch fixture runner for AB-Consult tools.

Run unit tests only (no Allegro license needed):
    python tests/run_batch_tests.py --unit-only

Run full suite including headless Cadence PCB Editor 23.1 fixture tests:
    python tests/run_batch_tests.py
    python tests/run_batch_tests.py --product OrCAD_X_Professional_Layout
"""

from __future__ import annotations

import argparse
import contextlib
import io
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from typing import Any, Dict, List, Optional, Tuple

TESTS_DIR = pathlib.Path(__file__).resolve().parent
REPO_ROOT = TESTS_DIR.parent
FIXTURES_DIR = TESTS_DIR / "fixtures"
INIT_SKILL_PATH = (REPO_ROOT / "ab_consult_init.il").as_posix()

if str(TESTS_DIR) not in sys.path:
    sys.path.insert(0, str(TESTS_DIR))

import compare_pnp  # noqa: E402

DEFAULT_ALLEGRO_EXE = r"C:\Cadence\SPB_23.1\tools\bin\allegro.exe"
DEFAULT_PRODUCT = "OrCAD_X_Professional_Layout"


class _BatchConfig:
    unit_only: bool = False
    fixture_filter: Optional[str] = None
    allegro_exe: Optional[str] = None
    product: Optional[str] = os.environ.get("ALLEGRO_PRODUCT", DEFAULT_PRODUCT)
    use_orcad: bool = False
    keep_temp: bool = False
    timeout: int = 120


_CONFIG = _BatchConfig()


def _skill_quote(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"')


def _non_echo_output(stdout: str, jrl_text: str) -> str:
    """Combine stdout with non-echo journal lines (excluding \\i .scr echoes)."""
    jrl_lines = [line for line in jrl_text.splitlines() if not line.startswith("\\i ")]
    return stdout + "\n" + "\n".join(jrl_lines)


def resolve_allegro_exe(explicit: Optional[str] = None) -> Optional[str]:
    candidates = [
        explicit,
        os.environ.get("ALLEGRO_EXE"),
        DEFAULT_ALLEGRO_EXE,
        shutil.which("allegro"),
    ]
    for cand in candidates:
        if cand and pathlib.Path(cand).is_file():
            return str(pathlib.Path(cand))
    return None


def discover_fixtures(
    fixtures_root: pathlib.Path = FIXTURES_DIR,
    fixture_filter: Optional[str] = None,
) -> List[Tuple[str, pathlib.Path, pathlib.Path, Optional[pathlib.Path]]]:
    if not fixtures_root.is_dir():
        return []
    cases = []
    for case_dir in sorted(fixtures_root.iterdir()):
        if not case_dir.is_dir():
            continue
        if fixture_filter and case_dir.name != fixture_filter:
            continue
        ref_dir = case_dir / "reference"
        brds = sorted(case_dir.glob("*.brd"))
        if not ref_dir.is_dir() or len(brds) != 1:
            continue
        overrides = case_dir / "pnp_overrides.json"
        cases.append((case_dir.name, brds[0], ref_dir, overrides if overrides.is_file() else None))
    return cases


def _discover_primary_fixture() -> Optional[Tuple[str, pathlib.Path, pathlib.Path, Optional[pathlib.Path]]]:
    cases = discover_fixtures(FIXTURES_DIR, _CONFIG.fixture_filter)
    return cases[0] if cases else None


def _discover_primary_brd() -> Optional[pathlib.Path]:
    primary = _discover_primary_fixture()
    if primary is not None:
        return primary[1]
    if not FIXTURES_DIR.is_dir():
        return None
    for case_dir in sorted(FIXTURES_DIR.iterdir()):
        if not case_dir.is_dir():
            continue
        if _CONFIG.fixture_filter and case_dir.name != _CONFIG.fixture_filter:
            continue
        brds = sorted(case_dir.glob("*.brd"))
        if len(brds) == 1:
            return brds[0]
    return None


def _make_sample_pnp_bytes(
    category: str,
    design_name: str,
    rows: List[Tuple[str, float, float, float, str, str]],
    units: str = "millimeters",
    date_str: str = "23 Nov 2026",
    newline: bytes = b"\r\n",
    origin_label: str = "Symbol Origin",
) -> bytes:
    cat_info = next(c for c in compare_pnp.CATEGORIES if c[0] == category)
    _, tech, layer = cat_info
    lines = [
        compare_pnp.STAR_BORDER,
        "*",
        f"* Pick and place data for {tech} on {layer} Layer",
        "*",
        f'* Design name is: "{design_name}"',
        "*",
        f"* Date: {date_str}",
        "*",
        f"* Data units = {units} and Data are space separated",
        f"* Coordinate origin = {origin_label}",
        "*",
        compare_pnp.STAR_BORDER,
        compare_pnp.COL_HEADER,
        compare_pnp.DASH_DIVIDER,
    ]
    for ref, x, y, rot, fp, val in rows:
        ref_s = f"{ref[:7]:<8}"
        x_s = f"{x:.3f}"
        x_col = f"{x_s:<9}" if len(x_s) < 9 else x_s + " "
        y_s = f"{y:.3f}"
        y_col = f"{y_s:<9}" if len(y_s) < 9 else y_s + " "
        r_s = f"{rot:.3f}"
        r_col = f"{r_s:<9}" if len(r_s) < 9 else r_s + " "
        fp_s = f"{fp[:32]:<33}"
        lines.append(f"{ref_s}{x_col}{y_col}{r_col}{fp_s}{val}")
    return (newline.decode("ascii").join(lines) + newline.decode("ascii")).encode("utf-8")


class TestComparePnp(unittest.TestCase):
    def test_reference_fixture_self_check(self) -> None:
        if not FIXTURES_DIR.is_dir():
            self.skipTest("No local fixtures directory present")
        checked = 0
        for case_dir in sorted(FIXTURES_DIR.iterdir()):
            if not case_dir.is_dir():
                continue
            ref_root = case_dir / "reference"
            if not ref_root.is_dir():
                continue
            mode_dirs = [ref_root / sub for sub in ("symbol origin", "body center") if (ref_root / sub).is_dir()]
            if not mode_dirs:
                mode_dirs = [ref_root]
            for ref_dir in mode_dirs:
                res = compare_pnp.compare_directories(ref_dir, ref_dir, check_format=False)
                self.assertTrue(res.passed, res.format_report())
                total_rows = sum(pair[0] for pair in res.counts.values())
                self.assertGreater(total_rows, 0, f"Empty reference directory: {ref_dir}")
                checked += 1
        if checked == 0:
            self.skipTest("No local fixture reference directory present")

    def test_order_independent_spaces_and_blank_value(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            ref_dir = tmp_path / "ref"
            new_dir = tmp_path / "new"
            ref_dir.mkdir()
            new_dir.mkdir()

            rows_top = [
                ("U1", 10.0, 20.5, 90.0, "QFN-32", "STM32F4"),
                ("MECH1", 87.6, 52.9, 0.0, "STANDOFF_M2_SMD", "M2 STANDOFF 5.80H"),
                ("FID1", 5.0, 5.0, 0.0, "FIDUCIAL_1MM", ""),
            ]
            (ref_dir / "BRD_sm_top.txt").write_bytes(_make_sample_pnp_bytes("sm_top", "BRD", rows_top))
            (new_dir / "BRD_sm_top.txt").write_bytes(
                _make_sample_pnp_bytes("sm_top", "BRD", list(reversed(rows_top)))
            )

            res = compare_pnp.compare_directories(ref_dir, new_dir, check_format=True)
            self.assertTrue(res.passed, res.format_report())

    def test_missing_extra_and_misclassified(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            ref_dir = tmp_path / "ref"
            new_dir = tmp_path / "new"
            ref_dir.mkdir()
            new_dir.mkdir()

            (ref_dir / "BRD_sm_top.txt").write_bytes(
                _make_sample_pnp_bytes(
                    "sm_top",
                    "BRD",
                    [
                        ("R1", 1.0, 2.0, 0.0, "R_0402", "10k"),
                        ("R2", 3.0, 4.0, 90.0, "R_0402", "1k"),
                        ("J1", 5.0, 6.0, 0.0, "CONN_2", "HDR"),
                    ],
                )
            )
            (ref_dir / "BRD_th_top.txt").write_bytes(
                _make_sample_pnp_bytes("th_top", "BRD", [("MH1", 7.0, 8.0, 0.0, "MH_4MM", "Hole")])
            )

            (new_dir / "BRD_sm_top.txt").write_bytes(
                _make_sample_pnp_bytes(
                    "sm_top",
                    "BRD",
                    [
                        ("R1", 1.0, 2.0, 0.0, "R_0402", "10k"),
                        ("R99", 9.0, 9.0, 0.0, "R_0402", "0R"),
                    ],
                )
            )
            (new_dir / "BRD_th_top.txt").write_bytes(
                _make_sample_pnp_bytes(
                    "th_top",
                    "BRD",
                    [
                        ("MH1", 7.0, 8.0, 0.0, "MH_4MM", "Hole"),
                        ("J1", 5.0, 6.0, 0.0, "CONN_2", "HDR"),
                    ],
                )
            )

            res = compare_pnp.compare_directories(ref_dir, new_dir)
            self.assertFalse(res.passed)
            self.assertEqual(res.missing_refdes, [("sm_top", "R2")])
            self.assertEqual(res.extra_refdes, [("sm_top", "R99")])
            self.assertEqual(res.misclassified_refdes, [("J1", "sm_top", "th_top")])

    def test_tolerance_and_field_mismatches(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            ref_dir = tmp_path / "ref"
            new_dir = tmp_path / "new"
            ref_dir.mkdir()
            new_dir.mkdir()

            (ref_dir / "BRD_sm_bot.txt").write_bytes(
                _make_sample_pnp_bytes(
                    "sm_bot",
                    "BRD",
                    [
                        ("C1", 10.000, 20.000, 90.000, "C_0402", "100nF"),
                        ("C2", 30.000, 40.000, 0.000, "C_0603", "10uF"),
                    ],
                )
            )
            (new_dir / "BRD_sm_bot.txt").write_bytes(
                _make_sample_pnp_bytes(
                    "sm_bot",
                    "BRD",
                    [
                        ("C1", 10.001, 19.999, 90.000, "C_0402", "100nF"),
                        ("C2", 30.002, 40.000, 180.000, "C_0805", "22uF"),
                    ],
                )
            )

            res = compare_pnp.compare_directories(ref_dir, new_dir, tolerance=0.001)
            self.assertFalse(res.passed)
            joined = "\n".join(res.field_mismatches)
            self.assertNotIn("C1:", joined)
            self.assertIn("C2: X mismatch", joined)
            self.assertIn("C2: ROT mismatch", joined)
            self.assertIn("C2: FOOTPRINT mismatch", joined)
            self.assertIn("C2: VALUE mismatch", joined)

    def test_crlf_crcrlf_and_file_mismatch_checks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            ref_dir = tmp_path / "ref"
            new_lf = tmp_path / "new_lf"
            new_crcrlf = tmp_path / "new_crcrlf"
            ref_dir.mkdir()
            new_lf.mkdir()
            new_crcrlf.mkdir()

            rows = [("R1", 1.0, 2.0, 0.0, "R_0402", "10k")]
            (ref_dir / "BRD_sm_top.txt").write_bytes(_make_sample_pnp_bytes("sm_top", "BRD", rows))
            (new_lf / "BRD_sm_top.txt").write_bytes(
                _make_sample_pnp_bytes("sm_top", "BRD", rows, newline=b"\n")
            )
            (new_crcrlf / "BRD_sm_top.txt").write_bytes(
                _make_sample_pnp_bytes("sm_top", "BRD", rows).replace(b"\r\n", b"\r\r\n")
            )

            res_lf = compare_pnp.compare_directories(ref_dir, new_lf, check_format=True)
            self.assertFalse(res_lf.passed)
            self.assertTrue(any("non-CRLF" in e for e in res_lf.format_errors))

            res_crcrlf = compare_pnp.compare_directories(ref_dir, new_crcrlf, check_format=True)
            self.assertFalse(res_crcrlf.passed)
            self.assertTrue(any("CRCRLF" in e for e in res_crcrlf.format_errors))

    def test_missing_trailing_crlf_and_empty_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            ref_dir = tmp_path / "ref"
            new_no_eol = tmp_path / "new_no_eol"
            new_empty = tmp_path / "new_empty"
            ref_dir.mkdir()
            new_no_eol.mkdir()
            new_empty.mkdir()

            rows = [("R1", 1.0, 2.0, 0.0, "R_0402", "10k")]
            sample = _make_sample_pnp_bytes("sm_top", "BRD", rows)
            (ref_dir / "BRD_sm_top.txt").write_bytes(sample)
            (new_no_eol / "BRD_sm_top.txt").write_bytes(sample[:-2])
            (new_empty / "BRD_sm_top.txt").write_bytes(b"")

            res = compare_pnp.compare_directories(ref_dir, new_no_eol, check_format=True)
            self.assertFalse(res.passed)
            self.assertTrue(any("trailing CRLF" in e for e in res.format_errors), res.format_errors)

            res_empty = compare_pnp.compare_directories(ref_dir, new_empty, check_format=True)
            self.assertFalse(res_empty.passed)
            self.assertTrue(any("fewer than 14 header lines (0)" in e for e in res_empty.format_errors), res_empty.format_errors)
            self.assertEqual(res_empty.missing_refdes, [("sm_top", "R1")], res_empty.all_errors())

    def test_duplicate_refdes_within_and_across_files(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            ref_dir = tmp_path / "ref"
            new_dup_same = tmp_path / "new_dup_same"
            new_dup_cross = tmp_path / "new_dup_cross"
            ref_dir.mkdir()
            new_dup_same.mkdir()
            new_dup_cross.mkdir()

            (ref_dir / "BRD_sm_top.txt").write_bytes(
                _make_sample_pnp_bytes("sm_top", "BRD", [("R1", 1.0, 2.0, 0.0, "R_0402", "10k")])
            )
            (ref_dir / "BRD_th_top.txt").write_bytes(
                _make_sample_pnp_bytes("th_top", "BRD", [("J1", 5.0, 6.0, 0.0, "HDR_2", "HDR")])
            )

            (new_dup_same / "BRD_sm_top.txt").write_bytes(
                _make_sample_pnp_bytes(
                    "sm_top",
                    "BRD",
                    [
                        ("R1", 1.0, 2.0, 0.0, "R_0402", "10k"),
                        ("R1", 2.0, 3.0, 0.0, "R_0402", "10k"),
                    ],
                )
            )
            (new_dup_same / "BRD_th_top.txt").write_bytes(
                _make_sample_pnp_bytes("th_top", "BRD", [("J1", 5.0, 6.0, 0.0, "HDR_2", "HDR")])
            )
            res_same = compare_pnp.compare_directories(ref_dir, new_dup_same, check_format=True)
            self.assertFalse(res_same.passed)
            self.assertTrue(any("duplicate REFDES R1 within sm_top" in e for e in res_same.duplicate_errors))

            (new_dup_cross / "BRD_sm_top.txt").write_bytes(
                _make_sample_pnp_bytes("sm_top", "BRD", [("R1", 1.0, 2.0, 0.0, "R_0402", "10k")])
            )
            (new_dup_cross / "BRD_th_top.txt").write_bytes(
                _make_sample_pnp_bytes(
                    "th_top",
                    "BRD",
                    [
                        ("J1", 5.0, 6.0, 0.0, "HDR_2", "HDR"),
                        ("R1", 1.0, 2.0, 0.0, "R_0402", "10k"),
                    ],
                )
            )
            res_cross = compare_pnp.compare_directories(ref_dir, new_dup_cross, check_format=True)
            self.assertFalse(res_cross.passed)
            self.assertTrue(any("appears in multiple files" in e for e in res_cross.duplicate_errors))

    def test_missing_divider_and_malformed_lines(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            no_div = tmp_path / "no_div.txt"
            no_div.write_bytes(b"REFDES  X        Y\r\nR1 1.0 2.0 0.0 R_0402 10k\r\n")
            rows, errs = compare_pnp.parse_pnp_file(no_div)
            self.assertEqual(rows, [])
            self.assertTrue(any("missing 75-dash" in e for e in errs), errs)

            bad_rows = tmp_path / "bad_rows.txt"
            bad_rows.write_bytes(
                (
                    compare_pnp.DASH_DIVIDER
                    + "\r\n"
                    + "R1 1.0 2.0\r\n"
                    + "R2 abc 2.0 0.0 R_0402 10k\r\n"
                    + "R3 1.0 2.0 0.0 R_0402 10k\r\n"
                ).encode("utf-8")
            )
            rows2, errs2 = compare_pnp.parse_pnp_file(bad_rows)
            self.assertEqual(len(rows2), 1)
            self.assertEqual(rows2[0].refdes, "R3")
            self.assertTrue(any("expected at least 5 columns" in e for e in errs2), errs2)
            self.assertTrue(any("invalid numeric field" in e for e in errs2), errs2)

    def test_unexpected_stale_txt_files_and_pipeline_aux_txt(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            ref_dir = tmp_path / "ref"
            new_dir = tmp_path / "new"
            ref_dir.mkdir()
            new_dir.mkdir()

            rows = [("R1", 1.0, 2.0, 0.0, "R_0402", "10k")]
            (ref_dir / "BRD_sm_top.txt").write_bytes(_make_sample_pnp_bytes("sm_top", "BRD", rows))
            (new_dir / "BRD_sm_top.txt").write_bytes(_make_sample_pnp_bytes("sm_top", "BRD", rows))
            # Known pipeline aux .txt files in shared outputDir must be allowed
            (new_dir / "art_param.txt").write_text("DEVICE-TYPE GERBER_RS274X\n", encoding="utf-8")
            (new_dir / "nc_param.txt").write_text("OUTPUT-UNITS METRIC\n", encoding="utf-8")
            (new_dir / "nc_tools_auto.txt").write_text("T01 0.30mm\n", encoding="utf-8")
            (new_dir / "ncroutebits_auto.txt").write_text("T01 1.00mm\n", encoding="utf-8")

            res_ok = compare_pnp.compare_directories(ref_dir, new_dir, check_format=True)
            self.assertTrue(res_ok.passed, res_ok.format_report())

            # Stale PnP or unexpected .txt/.TXT file must fail (case-insensitive extension)
            (new_dir / "OLD_sm_top.txt").write_bytes(_make_sample_pnp_bytes("sm_top", "BRD", rows))
            res_stale = compare_pnp.compare_directories(ref_dir, new_dir, check_format=True)
            self.assertFalse(res_stale.passed)
            self.assertTrue(any("OLD_sm_top.txt" in e for e in res_stale.file_errors), res_stale.file_errors)

            (new_dir / "OLD_sm_top.txt").unlink()
            (new_dir / "STALE_sm_top.TXT").write_bytes(_make_sample_pnp_bytes("sm_top", "BRD", rows))
            res_upper = compare_pnp.compare_directories(ref_dir, new_dir, check_format=True)
            self.assertFalse(res_upper.passed)
            self.assertTrue(any("STALE_sm_top.TXT" in e for e in res_upper.file_errors), res_upper.file_errors)

    def test_decoupled_stem_vs_header_design_and_cli(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            ref_dir = tmp_path / "ref"
            new_dir = tmp_path / "new"
            bad_hdr_dir = tmp_path / "bad_hdr"
            ref_dir.mkdir()
            new_dir.mkdir()
            bad_hdr_dir.mkdir()

            rows = [("R1", 1.0, 2.0, 0.0, "R_0402", "10k")]
            (ref_dir / "BRD_FULL_NAME_sm_top.txt").write_bytes(
                _make_sample_pnp_bytes("sm_top", "BRD_FULL_NAME", rows)
            )
            # Option A: file stem is REV2, header line 5 keeps BRD_FULL_NAME
            (new_dir / "REV2_sm_top.txt").write_bytes(
                _make_sample_pnp_bytes("sm_top", "BRD_FULL_NAME", rows)
            )
            # Broken header: header line 5 mistakenly uses REV2
            (bad_hdr_dir / "REV2_sm_top.txt").write_bytes(
                _make_sample_pnp_bytes("sm_top", "REV2", rows)
            )

            res_ok = compare_pnp.compare_directories(
                ref_dir,
                new_dir,
                design_name="BRD_FULL_NAME",
                file_stem="REV2",
                check_format=True,
            )
            self.assertTrue(res_ok.passed, res_ok.format_report())

            res_bad = compare_pnp.compare_directories(
                ref_dir,
                bad_hdr_dir,
                design_name="BRD_FULL_NAME",
                file_stem="REV2",
                check_format=True,
            )
            self.assertFalse(res_bad.passed)
            self.assertTrue(any("line 5 design name mismatch" in e for e in res_bad.format_errors))

            with contextlib.redirect_stdout(io.StringIO()):
                rc_cli = compare_pnp.main([str(ref_dir), str(new_dir), "--design", "BRD_FULL_NAME", "--stem", "REV2"])
            self.assertEqual(rc_cli, 0)

    def test_coordinate_origin_header_validation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = pathlib.Path(tmp)
            ref_dir = base / "ref"
            sym_dir = base / "sym"
            body_dir = base / "body"
            bad_dir = base / "bad"
            for d in (ref_dir, sym_dir, body_dir, bad_dir):
                d.mkdir()

            rows = [("R1", 1.0, 2.0, 0.0, "R_0402", "10k")]
            (ref_dir / "BRD_sm_top.txt").write_bytes(_make_sample_pnp_bytes("sm_top", "BRD", rows, origin_label="Symbol Origin"))
            (sym_dir / "BRD_sm_top.txt").write_bytes(_make_sample_pnp_bytes("sm_top", "BRD", rows, origin_label="Symbol Origin"))
            (body_dir / "BRD_sm_top.txt").write_bytes(_make_sample_pnp_bytes("sm_top", "BRD", rows, origin_label="Body Center"))
            (bad_dir / "BRD_sm_top.txt").write_bytes(_make_sample_pnp_bytes("sm_top", "BRD", rows, origin_label="Unknown"))

            res_sym = compare_pnp.compare_directories(ref_dir, sym_dir, check_format=True, expected_origin="Symbol Origin")
            self.assertTrue(res_sym.passed, res_sym.format_report())

            res_body = compare_pnp.compare_directories(ref_dir, body_dir, check_format=True, expected_origin="Body Center")
            self.assertTrue(res_body.passed, res_body.format_report())

            res_mismatch = compare_pnp.compare_directories(ref_dir, sym_dir, check_format=True, expected_origin="Body Center")
            self.assertFalse(res_mismatch.passed)
            self.assertTrue(any("line 10 coordinate origin mismatch" in e for e in res_mismatch.format_errors))

            res_bad = compare_pnp.compare_directories(ref_dir, bad_dir, check_format=True)
            self.assertFalse(res_bad.passed)
            self.assertTrue(any("line 10 invalid Coordinate origin line" in e for e in res_bad.format_errors))


class TestPnpWiring(unittest.TestCase):
    def test_package_wiring_for_pnp_export(self) -> None:
        il_path = REPO_ROOT / "tools" / "abc_pnp_export.il"
        spec_path = REPO_ROOT / "specs" / "pick_n_place.md"
        self.assertTrue(il_path.is_file(), f"Missing SKILL file: {il_path}")
        self.assertTrue(spec_path.is_file(), f"Missing spec file: {spec_path}")

        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        il_text = il_path.read_text(encoding="utf-8")

        self.assertIn("tools/abc_pnp_export.il", init_text)
        self.assertIn("abc_pnp_export", menu_text)
        self.assertIn("Pick n Place", menu_text)
        self.assertIn("abcPnpRun", il_text)
        self.assertIn("abcPnpExportCmd", il_text)
        self.assertIn('axlCmdRegister("abc_pnp_export"', il_text)
        self.assertIn("axlDBRefreshId(nil)", il_text)
        self.assertIn("axlDMDirectoryBrowse", il_text)
        self.assertIn('_abcRecordLastResult("pnp"', il_text)
        self.assertIn("pcreMatchp", il_text)


class TestCommonWiring(unittest.TestCase):
    def test_package_wiring_for_common_and_menu(self) -> None:
        common_path = REPO_ROOT / "tools" / "abc_common.il"
        self.assertTrue(common_path.is_file(), f"Missing SKILL file: {common_path}")

        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        common_text = common_path.read_text(encoding="utf-8")

        # tools/abc_common.il must be loaded first in abConsultToolFiles
        idx_common = init_text.find("tools/abc_common.il")
        idx_pnp = init_text.find("tools/abc_pnp_export.il")
        self.assertNotEqual(idx_common, -1)
        self.assertNotEqual(idx_pnp, -1)
        self.assertLess(idx_common, idx_pnp)

        for sym in (
            "_abcTrim",
            "_abcGetEnvString",
            "_abcResolveOutputDir",
            "_abcResolveLogPath",
            "_abcNormalizeBaseStem",
            "_abcValidateStem",
            "_abcResolveBaseStem",
            "_abcEscapePercent",
            "_abcRunInOutputDir",
            "_abcWithSavedState",
            "_abcParseCliArgs",
            "abcGetLastResult",
            "_abcToRelativeOutputDir",
            "_abcLoadAllSettings",
            "_abcSaveAllSettings",
            "_abcSetSectionSettings",
            "abcPrintSettingsRun",
            "abcResetSettingsRun",
        ):
            self.assertIn(f"procedure( {sym}(", common_text)

        load_idx = init_text.find("procedure( abConsultLoadAll()")
        reload_idx = init_text.find("procedure( abConsultReloadCmd()")
        ensure_idx = init_text.find("abConsultEnsureMenu()")
        self.assertNotEqual(load_idx, -1)
        self.assertNotEqual(reload_idx, -1)
        self.assertNotEqual(ensure_idx, -1)
        self.assertGreater(ensure_idx, reload_idx)
        self.assertNotIn("abConsultEnsureMenu", init_text[load_idx:reload_idx])

        self.assertIn("'(end)", menu_text)
        self.assertIn("_abConsultCanEditMenu", menu_text)
        self.assertIn("fixp(anchorId)", menu_text)
        self.assertNotIn("!= 0", menu_text)
        self.assertNotIn("'displayText", menu_text)
        self.assertIn('\'(popup "AB-Consult")', menu_text)
        self.assertIn('\'(popup "Output")', menu_text)
        self.assertIn('\'(popup "Tools")', menu_text)
        self.assertIn('\'(popup "Developer")', menu_text)
        self.assertLess(menu_text.find('\'(popup "Output")'), menu_text.find('\'(popup "Tools")'))
        self.assertLess(menu_text.find('\'(popup "Tools")'), menu_text.find('\'(popup "Developer")'))
        self.assertIn("abc_assembly_check", menu_text)
        self.assertIn("abc_print_settings", menu_text)
        self.assertIn("abc_reset_settings", menu_text)
        self.assertIn("abc_reload", menu_text)


class TestRunnerCli(unittest.TestCase):
    def test_unknown_cli_flag_rejected(self) -> None:
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as cm:
            main(["--definitely-unknown-flag"])
        self.assertNotEqual(cm.exception.code, 0)


def _discover_reference_modes(
    ref_dir: pathlib.Path,
) -> List[Tuple[str, str, pathlib.Path, str]]:
    modes: List[Tuple[str, str, pathlib.Path, str]] = []
    if (ref_dir / "symbol origin").is_dir():
        modes.append(("symbol", "SYMBOL", ref_dir / "symbol origin", "output_symbol"))
    if (ref_dir / "body center").is_dir():
        modes.append(("bodyCenter", "BODY_CENTER", ref_dir / "body center", "output_body_center"))
    if not modes:
        modes.append(("symbol", "SYMBOL", ref_dir, "output"))
    return modes


def _run_allegro_headless(
    allegro_exe: str,
    brd_copy: pathlib.Path,
    work_dir: pathlib.Path,
    mode_runs: List[Tuple[str, str, pathlib.Path]],
    overrides: Dict[str, Any],
    product: Optional[str],
    use_orcad: bool,
    timeout: int,
    run_tag: str,
) -> Tuple[int, str, str, str]:
    scr_path = work_dir / f"run_{run_tag}.scr"
    jrl_path = work_dir / f"run_{run_tag}.jrl"

    scr_lines = [f'skill load("{_skill_quote(INIT_SKILL_PATH)}")']
    has_overrides = False
    for fp_name, pnp_type in overrides.get("by_footprint", {}).items():
        has_overrides = True
        scr_lines.append(
            f'skill abcPnpSetPnpTypeByFootprint("{_skill_quote(fp_name)}" "{_skill_quote(pnp_type)}")'
        )
    for refdes, pnp_type in overrides.get("by_refdes", {}).items():
        has_overrides = True
        scr_lines.append(
            f'skill abcPnpSetPnpTypeByRefdes("{_skill_quote(refdes)}" "{_skill_quote(pnp_type)}")'
        )

    for origin_sym, status_tag, out_dir in mode_runs:
        out_posix = _skill_quote(out_dir.as_posix())
        marker = f"ABC_PNP_STATUS_{status_tag}:"
        meta_marker = f"ABC_PNP_META_{status_tag}:"
        scr_lines.append(
            f'skill if(abcPnpRun(?outputDir "{out_posix}" ?originMode \'{origin_sym} ?interactive nil) '
            f'then axlMsgPut("%s %s" "{marker}" "OK") '
            f'else axlMsgPut("%s %s" "{marker}" "FAIL"))'
        )
        scr_lines.append(
            f'skill let((r hdr) r = abcGetLastResult("pnp") '
            f'hdr = (and r r->details r->details->headerDesign) '
            f'axlMsgPut("%s %s|%s|%s" "{meta_marker}" (if (and r r->stem) then r->stem else "") '
            f'(if hdr then hdr else "") (if (and r r->status) then r->status else "")))'
        )
    if has_overrides:
        scr_lines.append("skill axlSaveDesign(?noConfirm t)")
    scr_lines.append("exit")
    scr_path.write_text("\n".join(scr_lines) + "\n", encoding="utf-8")

    cmd = [allegro_exe]
    if product:
        cmd.extend(["-product", product])
    elif use_orcad:
        cmd.append("-orcad")
    cmd.extend(["-nographic", "-j", str(jrl_path), "-s", str(scr_path), str(brd_copy)])

    try:
        proc = subprocess.run(
            cmd,
            cwd=str(work_dir),
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        jrl_text = jrl_path.read_text(encoding="utf-8", errors="replace") if jrl_path.is_file() else ""
        return proc.returncode, proc.stdout, proc.stderr, jrl_text
    except subprocess.TimeoutExpired as exc:
        out_s = exc.stdout.decode("utf-8", errors="replace") if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        err_s = exc.stderr.decode("utf-8", errors="replace") if isinstance(exc.stderr, bytes) else (exc.stderr or "")
        jrl_text = jrl_path.read_text(encoding="utf-8", errors="replace") if jrl_path.is_file() else ""
        return -1, out_s, f"{err_s}\nTIMEOUT after {timeout}s", jrl_text


class TestAllegroFixtures(unittest.TestCase):
    def test_headless_fixtures(self) -> None:
        if _CONFIG.unit_only:
            self.skipTest("--unit-only specified")

        allegro_exe = resolve_allegro_exe(_CONFIG.allegro_exe)
        if not allegro_exe:
            self.skipTest("Allegro executable not found (pass --allegro or set ALLEGRO_EXE)")

        fixtures = discover_fixtures(FIXTURES_DIR, _CONFIG.fixture_filter)
        if not fixtures:
            self.skipTest("No test fixtures found under tests/fixtures/")

        for case_name, brd_src, ref_dir, overrides_path in fixtures:
            overrides: Dict[str, Any] = {}
            if overrides_path is not None:
                overrides = json.loads(overrides_path.read_text(encoding="utf-8"))

            modes = _discover_reference_modes(ref_dir)

            tmp_mgr = None
            if _CONFIG.keep_temp:
                tmp_dir = pathlib.Path(tempfile.mkdtemp(prefix=f"abc_pnp_{case_name}_"))
            else:
                tmp_mgr = tempfile.TemporaryDirectory(prefix=f"abc_pnp_{case_name}_")
                tmp_dir = pathlib.Path(tmp_mgr.name)

            try:
                brd_copy = tmp_dir / brd_src.name
                shutil.copy2(brd_src, brd_copy)
                mode_runs = [(orig, tag, tmp_dir / folder) for orig, tag, _, folder in modes]

                rc, stdout, stderr, jrl = _run_allegro_headless(
                    allegro_exe=allegro_exe,
                    brd_copy=brd_copy,
                    work_dir=tmp_dir,
                    mode_runs=mode_runs,
                    overrides=overrides,
                    product=_CONFIG.product,
                    use_orcad=_CONFIG.use_orcad,
                    timeout=_CONFIG.timeout,
                    run_tag="export",
                )
                diag = (
                    f"fixture={case_name} rc={rc}\n"
                    f"--- stdout ---\n{stdout}\n"
                    f"--- stderr ---\n{stderr}\n"
                    f"--- jrl (tail) ---\n{jrl[-2500:]}"
                )
                combined = _non_echo_output(stdout, jrl)

                for origin_sym, status_tag, mode_ref_dir, folder in modes:
                    out_dir = tmp_dir / folder
                    with self.subTest(fixture=case_name, origin=origin_sym):
                        self.assertEqual(rc, 0, diag)
                        self.assertIn(f"ABC_PNP_STATUS_{status_tag}: OK", combined, diag)
                        meta_match = re.search(rf"ABC_PNP_META_{re.escape(status_tag)}:\s*([^\r\n]+)", combined)
                        self.assertIsNotNone(meta_match, diag)
                        stem_val, hdr_design, status_val = meta_match.group(1).strip().split("|", 2)
                        self.assertEqual(status_val, "ok", diag)
                        expected_ref_design = compare_pnp.detect_design_name(mode_ref_dir)
                        self.assertEqual(hdr_design, expected_ref_design, diag)
                        self.assertTrue(stem_val, diag)
                        expected_origin_label = "Body Center" if origin_sym == "bodyCenter" else "Symbol Origin"
                        res = compare_pnp.compare_directories(
                            mode_ref_dir,
                            out_dir,
                            design_name=expected_ref_design,
                            file_stem=stem_val,
                            check_format=True,
                            expected_origin=expected_origin_label,
                        )
                        self.assertTrue(res.passed, res.format_report() + "\n" + diag)

                if overrides.get("expect_ambiguous_without_overrides"):
                    with self.subTest(fixture=case_name, mode="headless_ambiguous_fail"):
                        clean_brd_copy = tmp_dir / f"clean_{brd_src.name}"
                        shutil.copy2(brd_src, clean_brd_copy)
                        fail_out_dir = tmp_dir / "output_no_overrides"
                        rc2, stdout2, stderr2, jrl2 = _run_allegro_headless(
                            allegro_exe=allegro_exe,
                            brd_copy=clean_brd_copy,
                            work_dir=tmp_dir,
                            mode_runs=[("symbol", "SYMBOL", fail_out_dir)],
                            overrides={},
                            product=_CONFIG.product,
                            use_orcad=_CONFIG.use_orcad,
                            timeout=_CONFIG.timeout,
                            run_tag="no_overrides",
                        )
                        diag2 = (
                            f"fixture={case_name} rc={rc2}\n"
                            f"--- stdout ---\n{stdout2}\n"
                            f"--- stderr ---\n{stderr2}\n"
                            f"--- jrl (tail) ---\n{jrl2[-2000:]}"
                        )
                        self.assertEqual(rc2, 0, diag2)
                        combined2 = _non_echo_output(stdout2, jrl2)
                        self.assertIn("ABC_PNP_STATUS_SYMBOL: FAIL", combined2, diag2)
                        self.assertIn("ABC_PNP_META_SYMBOL:", combined2, diag2)
                        self.assertIn("|error", combined2, diag2)
                        if fail_out_dir.exists():
                            self.assertEqual(list(fail_out_dir.glob("*.txt")), [], diag2)
            finally:
                if _CONFIG.keep_temp:
                    print(f"[keep-temp] {case_name}: {tmp_dir}")
                elif tmp_mgr is not None:
                    tmp_mgr.cleanup()


def _parse_artwork_cfg(path: pathlib.Path) -> List[Tuple[str, Dict[str, Any]]]:
    sections: List[Tuple[str, Dict[str, Any]]] = []
    cur_name: Optional[str] = None
    cur_data: Dict[str, Any] = {}
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or line.startswith(";"):
            continue
        if line.startswith("[") and line.endswith("]"):
            if cur_name is not None:
                sections.append((cur_name, cur_data))
            cur_name = line[1:-1].strip()
            cur_data = {"layers": []}
        elif "=" in line and cur_name is not None:
            k, v = line.split("=", 1)
            key = k.strip().lower()
            val = v.strip()
            if key == "layers":
                cur_data["layers"].extend(p.strip() for p in val.split(",") if p.strip())
            elif key == "layer":
                if val:
                    cur_data["layers"].append(val)
            else:
                cur_data[key] = val
    if cur_name is not None:
        sections.append((cur_name, cur_data))
    return sections


class TestArtworkConfig(unittest.TestCase):
    def test_default_artwork_films_cfg(self) -> None:
        cfg_path = REPO_ROOT / "config" / "artwork_films.cfg"
        self.assertTrue(cfg_path.is_file(), f"Missing config file: {cfg_path}")
        sections = _parse_artwork_cfg(cfg_path)
        names = [name for name, _ in sections]
        expected_names = [
            "Etch",
            "NCLegend",
            "Board_outline",
            "Soldermask_top",
            "Soldermask_bot",
            "Solderpaste_top",
            "Solderpaste_bot",
            "Silkscreen_top",
            "Silkscreen_bot",
            "Assembly_top",
            "Assembly_bot",
            "Masterdrawing",
            "Impedance_Control",
        ]
        self.assertEqual(names, expected_names)

        by_name = dict(sections)
        self.assertEqual(by_name["Etch"].get("type"), "etch")
        self.assertEqual(by_name["NCLegend"].get("type"), "nclegend")
        self.assertEqual(by_name["Impedance_Control"].get("type"), "zctrl")
        for name in expected_names:
            self.assertEqual(by_name[name].get("enabled"), "true")
            if name not in ("Etch", "NCLegend", "Impedance_Control"):
                self.assertEqual(by_name[name].get("type"), "static")
            if name in ("Silkscreen_top", "Silkscreen_bot"):
                self.assertEqual(by_name[name].get("silk"), "true")
            else:
                self.assertNotEqual(by_name[name].get("silk"), "true")

        cfg_text = cfg_path.read_text(encoding="utf-8")
        self.assertNotIn("TITLE_BLOCK", cfg_text)
        self.assertNotIn("BOARD GEOMETRY/OUTLINE", cfg_text)

        self.assertEqual(
            by_name["Assembly_top"]["layers"],
            [
                "PACKAGE GEOMETRY/ASSEMBLY_TOP",
                "REF DES/ASSEMBLY_TOP",
                "BOARD GEOMETRY/ASSEMBLY_TOP",
                "BOARD GEOMETRY/DESIGN_OUTLINE",
                "BOARD GEOMETRY/CUTOUT",
            ],
        )
        self.assertEqual(
            by_name["Assembly_bot"]["layers"],
            [
                "PACKAGE GEOMETRY/ASSEMBLY_BOTTOM",
                "REF DES/ASSEMBLY_BOTTOM",
                "BOARD GEOMETRY/ASSEMBLY_BOTTOM",
                "BOARD GEOMETRY/DESIGN_OUTLINE",
                "BOARD GEOMETRY/CUTOUT",
            ],
        )
        self.assertEqual(
            by_name["Masterdrawing"]["layers"],
            [
                "MANUFACTURING/STACKUP_FIGURE",
                "BOARD GEOMETRY/DESIGN_OUTLINE",
                "BOARD GEOMETRY/CUTOUT",
                "BOARD GEOMETRY/DIMENSION",
                "BOARD GEOMETRY/ASSEMBLY_DETAIL",
                "BOARD GEOMETRY/ASSEMBLY_NOTES",
            ],
        )
        self.assertEqual(
            by_name["Impedance_Control"]["layers"],
            [
                "MANUFACTURING/{LAYER}",
                "BOARD GEOMETRY/DESIGN_OUTLINE",
                "BOARD GEOMETRY/CUTOUT",
            ],
        )

    def test_package_wiring_for_artwork_setup(self) -> None:
        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        self.assertIn("tools/abc_artwork_setup.il", init_text)
        self.assertIn("abc_artwork_setup", menu_text)
        self.assertIn("Artwork Setup", menu_text)


def _run_allegro_script(
    allegro_exe: str,
    brd_copy: pathlib.Path,
    work_dir: pathlib.Path,
    scr_lines: List[str],
    run_tag: str,
    env: Optional[Dict[str, str]] = None,
) -> Tuple[int, str, str, str]:
    scr_path = work_dir / f"art_{run_tag}.scr"
    jrl_path = work_dir / f"art_{run_tag}.jrl"
    scr_path.write_text("\n".join(scr_lines) + "\n", encoding="utf-8")
    cmd = [allegro_exe]
    if _CONFIG.product:
        cmd.extend(["-product", _CONFIG.product])
    elif _CONFIG.use_orcad:
        cmd.append("-orcad")
    cmd.extend(["-nographic", "-j", str(jrl_path), "-s", str(scr_path), str(brd_copy)])
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(work_dir),
            env=env,
            capture_output=True,
            text=True,
            timeout=_CONFIG.timeout,
            check=False,
        )
        jrl_text = jrl_path.read_text(encoding="utf-8", errors="replace") if jrl_path.is_file() else ""
        return proc.returncode, proc.stdout, proc.stderr, jrl_text
    except subprocess.TimeoutExpired as exc:
        out_s = exc.stdout.decode("utf-8", errors="replace") if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        err_s = exc.stderr.decode("utf-8", errors="replace") if isinstance(exc.stderr, bytes) else (exc.stderr or "")
        jrl_text = jrl_path.read_text(encoding="utf-8", errors="replace") if jrl_path.is_file() else ""
        return -1, out_s, f"{err_s}\nTIMEOUT after {_CONFIG.timeout}s", jrl_text


def _dump_artwork_report_il(report_path: pathlib.Path) -> str:
    rep_posix = _skill_quote(report_path.as_posix())
    return (
        f'let((p sdart films fObj off layersStr domsStr ipcStr) '
        f'p = outfile("{rep_posix}" "w") '
        f'sdart = axlGetVariable("ads_sdart") '
        f'fprintf(p "ADS_SDART\\t%s\\n" if(stringp(sdart) then sdart else "")) '
        f'fprintf(p "PREFIX\\t%L\\n" axlDBGetDesign()->prop->ARTWORK_PREFIX) '
        f'films = axlGetParam("artwork")->groupMembers '
        f'fprintf(p "FILMS\\t%s\\n" buildString(films "|")) '
        f'foreach(f films '
        f'  fObj = axlGetParam(strcat("artwork:" f)) '
        f'  off = fObj->offset '
        f'  layersStr = if(fObj->groupMembers then buildString(fObj->groupMembers "|") else "") '
        f'  domsStr = if(fObj->domains then buildString(fObj->domains ",") else "") '
        f'  ipcStr = if(fObj->ipc2581 then buildString(fObj->ipc2581 ",") else "") '
        f'  fprintf(p "FILM\\t%s\\t%L\\t%.6f\\t%d\\t%L\\t%.6f\\t%L\\t%L\\t%L\\t%d\\t%.4f,%.4f\\t%s\\t%s\\t%s\\n" '
        f'    f fObj->negative float(fObj->undefineLineWidth) fObj->sequence fObj->vectorBasedPad '
        f'    float(fObj->shapeBoundingBox) fObj->mirrored fObj->fullContact fObj->suppressUnconnectPads '
        f'    fObj->rotation float(car(off)) float(cadr(off)) domsStr ipcStr layersStr) '
        f') '
        f'close(p))'
    )


def _parse_artwork_report(report_path: pathlib.Path) -> Tuple[str, str, List[str], Dict[str, Dict[str, Any]]]:
    ads_sdart = ""
    prefix_repr = "nil"
    film_order: List[str] = []
    films: Dict[str, Dict[str, Any]] = {}
    for line in report_path.read_text(encoding="utf-8").splitlines():
        parts = line.split("\t")
        tag = parts[0]
        if tag == "ADS_SDART":
            ads_sdart = parts[1] if len(parts) > 1 else ""
        elif tag == "PREFIX":
            prefix_repr = parts[1] if len(parts) > 1 else "nil"
        elif tag == "FILMS":
            film_order = [p for p in (parts[1].split("|") if len(parts) > 1 else []) if p]
        elif tag == "FILM":
            name = parts[1]
            films[name] = {
                "negative": parts[2],
                "undefineLineWidth": float(parts[3]),
                "sequence": int(parts[4]),
                "vectorBasedPad": parts[5],
                "shapeBoundingBox": float(parts[6]),
                "mirrored": parts[7],
                "fullContact": parts[8],
                "suppressUnconnectPads": parts[9],
                "rotation": int(parts[10]),
                "offset": parts[11],
                "domains": [d for d in parts[12].split(",") if d],
                "ipc2581": [d for d in parts[13].split(",") if d],
                "layers": [l for l in parts[14].split("|") if l] if len(parts) > 14 else [],
            }
    return ads_sdart, prefix_repr, film_order, films


def _parse_art_param(path: pathlib.Path) -> Dict[str, str]:
    parsed: Dict[str, str] = {}
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) == 2:
            parsed[parts[0]] = parts[1]
    return parsed


def _extract_vf_vis_view_responses(jrl_text: str) -> Dict[str, List[str]]:
    responses: Dict[str, List[str]] = {}
    current_view: Optional[str] = None
    marker = "FORM vf_vis colorview_list Film: "
    for raw_line in jrl_text.splitlines():
        if raw_line.startswith("\\i "):
            current_view = None
            idx = raw_line.find(marker)
            if idx != -1:
                current_view = raw_line[idx + len(marker) :].strip()
                responses.setdefault(current_view, [])
        elif current_view is not None:
            responses[current_view].append(raw_line)
    return responses


class TestAllegroArtworkFixtures(unittest.TestCase):
    def _skip_unless_ready(self) -> Tuple[str, pathlib.Path]:
        if _CONFIG.unit_only:
            self.skipTest("--unit-only specified")
        allegro_exe = resolve_allegro_exe(_CONFIG.allegro_exe)
        if not allegro_exe:
            self.skipTest("Allegro executable not found (pass --allegro or set ALLEGRO_EXE)")
        src_brd = _discover_primary_brd()
        if src_brd is None or not src_brd.is_file():
            self.skipTest("No local fixture board found under tests/fixtures")
        return allegro_exe, src_brd

    def _make_temp_dir(self, tag: str) -> Tuple[Optional[tempfile.TemporaryDirectory[str]], pathlib.Path]:
        if _CONFIG.keep_temp:
            return None, pathlib.Path(tempfile.mkdtemp(prefix=f"abc_art_{tag}_"))
        mgr = tempfile.TemporaryDirectory(prefix=f"abc_art_{tag}_")
        return mgr, pathlib.Path(mgr.name)

    def _resolve_art_param_path(self, tmp_dir: pathlib.Path, ads_sdart: str) -> pathlib.Path:
        sdart = ads_sdart.strip()
        if sdart and sdart != ".":
            cand = (tmp_dir / sdart / "art_param.txt") if not pathlib.Path(sdart).is_absolute() else (pathlib.Path(sdart) / "art_param.txt")
            if cand.is_file():
                return cand
        return tmp_dir / "art_param.txt"

    def test_artwork_default_setup_and_form_validation(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("default")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "report_default.txt"
            orig_prefix_path = tmp_dir / "orig_prefix.txt"
            form_dump_path = tmp_dir / "main_form.txt"
            reopen_path = tmp_dir / "reopen_default.txt"

            form_dump_il = (
                f'let((p cfg fStr) '
                f'cfg = _abcArtParseConfig(car(_abcArtResolveConfigPath(nil))) '
                f'fStr = _abcArtBuildMainFormDefn(cfg) '
                f'p = outfile("{_skill_quote(form_dump_path.as_posix())}" "w") '
                f'fprintf(p "%s" fStr) close(p))'
            )
            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill let((p) p=outfile("{_skill_quote(orig_prefix_path.as_posix())}" "w") '
                f'fprintf(p "%L" axlDBGetDesign()->prop->ARTWORK_PREFIX) close(p))',
                f'skill {form_dump_il}',
                'skill if(abcArtworkRun() then axlMsgPut("%s %s" "ABC_ART_DEFAULT:" "OK") else axlMsgPut("%s %s" "ABC_ART_DEFAULT:" "FAIL"))',
                f'skill {_dump_artwork_report_il(report_path)}',
                'skill axlSaveDesign(?noConfirm t)',
                'setwindow form.vf_vis',
                'FORM vf_vis colorview_list Film: 1_TOP',
                'FORM vf_vis colorview_list Film: __abc_tmp_film__',
                'FORM vf_vis colorview_list Film: 01_TOP',
                'setwindow pcb',
                'exit',
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "default")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3000:]}"
            self.assertEqual(rc, 0, diag)
            combined = _non_echo_output(stdout, jrl)
            self.assertIn("ABC_ART_DEFAULT: OK", combined, diag)
            self.assertIn("Package default", combined, diag)
            self.assertIn("BOARD GEOMETRY/ASSEMBLY_TOP", combined, diag)
            self.assertIn("BOARD GEOMETRY/ASSEMBLY_BOTTOM", combined, diag)
            self.assertIn("no MANUFACTURING/Z-CTRL_* subclasses found", combined, diag)

            vis_responses = _extract_vf_vis_view_responses(jrl)
            for deleted_view in ("1_TOP", "__abc_tmp_film__"):
                self.assertIn(deleted_view, vis_responses, diag)
                resp_text = "\n".join(vis_responses[deleted_view])
                self.assertIn("Value for field is not legal", resp_text, diag)
                self.assertNotIn("Film not found", resp_text, diag)
            self.assertIn("01_TOP", vis_responses, diag)
            resp_01_top = "\n".join(vis_responses["01_TOP"])
            self.assertNotIn("Value for field is not legal", resp_01_top, diag)
            self.assertNotIn("Film not found", resp_01_top, diag)

            # Verify dynamically generated inline form obeys finline.il rules
            form_text = form_dump_path.read_text(encoding="utf-8")
            self.assertIn("FILE_TYPE=FORM_DEFN VERSION=2", form_text)
            for idx, fline in enumerate(form_text.splitlines(), start=1):
                if not fline.strip():
                    continue
                self.assertIn("\t", fline, f"Inline form line {idx} missing tab: {fline!r}")
                self.assertNotIn("(", fline, f"Inline form line {idx} has '(': {fline!r}")
                self.assertNotIn(")", fline, f"Inline form line {idx} has ')': {fline!r}")

            orig_prefix = orig_prefix_path.read_text(encoding="utf-8").strip()
            _, prefix_repr, film_order, films = _parse_artwork_report(report_path)
            self.assertEqual(prefix_repr, orig_prefix)
            expected_films = [
                "01_TOP", "02_L2", "03_L3", "04_L4", "05_L5", "06_L6", "07_L7", "08_BOTTOM",
                "NCLEGEND-1-8", "NCLEGEND-SLOTS-1-8",
                "Board_outline",
                "Soldermask_top", "Soldermask_bot",
                "Solderpaste_top", "Solderpaste_bot",
                "Silkscreen_top", "Silkscreen_bot",
                "Assembly_top", "Assembly_bot",
                "Masterdrawing",
            ]
            self.assertEqual(film_order, expected_films)
            self.assertNotIn("__abc_tmp_film__", film_order)

            for seq_idx, fname in enumerate(expected_films, start=1):
                finfo = films[fname]
                self.assertEqual(finfo["negative"], "nil", f"{fname} must be Positive")
                self.assertEqual(finfo["vectorBasedPad"], "t", f"{fname} must be vectorBasedPad")
                self.assertAlmostEqual(finfo["shapeBoundingBox"], 2.54, places=3, msg=fname)
                self.assertEqual(finfo["sequence"], seq_idx, fname)
                self.assertEqual(finfo["domains"], ["ipc2581", "pdf", "artwork", "visibility"], fname)
                self.assertEqual(finfo["ipc2581"], [], fname)
                self.assertEqual(finfo["mirrored"], "nil", fname)
                self.assertEqual(finfo["fullContact"], "nil", fname)
                self.assertEqual(finfo["suppressUnconnectPads"], "nil", fname)
                self.assertEqual(finfo["rotation"], 0, fname)
                self.assertEqual(finfo["offset"], "0.0000,0.0000", fname)
                expected_lw = 0.15 if fname in ("Silkscreen_top", "Silkscreen_bot") else 0.10
                self.assertAlmostEqual(finfo["undefineLineWidth"], expected_lw, places=3, msg=fname)

            self.assertEqual(
                films["Masterdrawing"]["layers"],
                [
                    "MANUFACTURING/STACKUP_FIGURE",
                    "BOARD GEOMETRY/DESIGN_OUTLINE",
                    "BOARD GEOMETRY/CUTOUT",
                    "BOARD GEOMETRY/DIMENSION",
                    "BOARD GEOMETRY/ASSEMBLY_DETAIL",
                    "BOARD GEOMETRY/ASSEMBLY_NOTES",
                ],
            )
            self.assertEqual(
                films["Assembly_top"]["layers"],
                [
                    "PACKAGE GEOMETRY/ASSEMBLY_TOP",
                    "REF DES/ASSEMBLY_TOP",
                    "BOARD GEOMETRY/DESIGN_OUTLINE",
                    "BOARD GEOMETRY/CUTOUT",
                ],
            )
            self.assertEqual(
                films["Assembly_bot"]["layers"],
                [
                    "PACKAGE GEOMETRY/ASSEMBLY_BOTTOM",
                    "REF DES/ASSEMBLY_BOTTOM",
                    "BOARD GEOMETRY/DESIGN_OUTLINE",
                    "BOARD GEOMETRY/CUTOUT",
                ],
            )

            art_param_path = tmp_dir / "output" / "art_param.txt"
            self.assertTrue(art_param_path.is_file(), f"Missing art_param.txt at {art_param_path}")
            ap = _parse_art_param(art_param_path)
            self.assertEqual(ap.get("DEVICE-TYPE"), "GERBER_RS274X")
            self.assertEqual(ap.get("OUTPUT-UNITS"), "MM")
            self.assertEqual(ap.get("FORMAT"), "3.5")
            self.assertEqual(ap.get("SUPPRESS-LEAD-ZEROES"), "YES")
            self.assertEqual(ap.get("SUPPRESS-TRAIL-ZEROES"), "NO")
            self.assertEqual(ap.get("SUPPRESS-EQUAL"), "YES")
            self.assertEqual(ap.get("ABORT-ON-ERROR"), "NO")
            self.assertEqual(ap.get("UNDEF-APT-CONT"), "NO")
            self.assertEqual(ap.get("SCALE"), "1")

            # Reopen saved board and confirm omitted prefix preserved ARTWORK_PREFIX,
            # then explicitly clear ARTWORK_PREFIX with ?prefix "" and verify on reopen.
            clear_check_path = tmp_dir / "reopen_cleared.txt"
            scr_reopen = [
                f'skill let((p) p=outfile("{_skill_quote(reopen_path.as_posix())}" "w") '
                f'fprintf(p "%L" axlDBGetDesign()->prop->ARTWORK_PREFIX) close(p))',
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                'skill if(abcArtworkRun(?prefix "" ?interactive nil) then axlMsgPut("%s %s" "ABC_ART_CLEAR:" "OK") else axlMsgPut("%s %s" "ABC_ART_CLEAR:" "FAIL"))',
                'skill axlSaveDesign(?noConfirm t)',
                'exit',
            ]
            rc2, stdout2, stderr2, jrl2 = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_reopen, "reopen_default")
            self.assertEqual(rc2, 0, f"{stdout2}\n{stderr2}\n{jrl2[-2000:]}")
            self.assertIn("ABC_ART_CLEAR: OK", _non_echo_output(stdout2, jrl2))
            self.assertEqual(reopen_path.read_text(encoding="utf-8").strip(), orig_prefix)

            scr_reopen2 = [
                f'skill let((p) p=outfile("{_skill_quote(clear_check_path.as_posix())}" "w") '
                f'fprintf(p "%L" axlDBGetDesign()->prop->ARTWORK_PREFIX) close(p))',
                'exit',
            ]
            rc3, _, _, _ = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_reopen2, "reopen_cleared")
            self.assertEqual(rc3, 0)
            self.assertEqual(clear_check_path.read_text(encoding="utf-8").strip(), "nil")
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] artwork_default: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()

    def test_artwork_custom_params_and_merge_mode(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("merge")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "report_merge.txt"

            scr1 = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                'skill axlFilmCreate("Custom_Keep_Film" ?layers \'("BOARD GEOMETRY/DESIGN_OUTLINE"))',
                'skill if(abcArtworkRun(?units \'inches ?formatInt 2 ?formatDec 4 ?prefix "REV2_" ?replaceExisting nil ?films \'("Silkscreen_top")) then axlMsgPut("%s %s" "ABC_ART_MERGE:" "OK") else axlMsgPut("%s %s" "ABC_ART_MERGE:" "FAIL"))',
                'skill axlSaveDesign(?noConfirm t)',
                'exit',
            ]
            rc1, stdout1, stderr1, jrl1 = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr1, "merge1")
            diag1 = f"rc={rc1}\n{stdout1}\n{stderr1}\n{jrl1[-2500:]}"
            self.assertEqual(rc1, 0, diag1)
            self.assertIn("ABC_ART_MERGE: OK", _non_echo_output(stdout1, jrl1), diag1)

            scr2 = [
                f'skill {_dump_artwork_report_il(report_path)}',
                'exit',
            ]
            rc2, stdout2, stderr2, jrl2 = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr2, "merge2")
            self.assertEqual(rc2, 0, f"{stdout2}\n{stderr2}\n{jrl2[-2000:]}")

            ads_sdart, prefix_repr, film_order, films = _parse_artwork_report(report_path)
            self.assertEqual(prefix_repr, '"REV2_"')
            self.assertIn("Custom_Keep_Film", film_order)
            self.assertIn("Silkscreen_top", film_order)
            self.assertAlmostEqual(films["Silkscreen_top"]["undefineLineWidth"], 0.15, places=3)

            art_param_path = self._resolve_art_param_path(tmp_dir, ads_sdart)
            ap = _parse_art_param(art_param_path)
            self.assertEqual(ap.get("DEVICE-TYPE"), "GERBER_RS274X")
            self.assertEqual(ap.get("OUTPUT-UNITS"), "INCHES")
            self.assertEqual(ap.get("FORMAT"), "2.4")
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] artwork_merge: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()

    def test_artwork_local_cfg_override_and_missing_nclegend(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("override")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)

            local_cfg = tmp_dir / "artwork_films.cfg"
            local_cfg.write_text(
                "\n".join(
                    [
                        "[NCLegend]",
                        "type = nclegend",
                        "enabled = true",
                        "layers = MANUFACTURING/{LAYER}",
                        "",
                        "[Custom_Outline]",
                        "type = static",
                        "enabled = true",
                        "line_width_mm = 0.25",
                        "layer = BOARD GEOMETRY/DESIGN_OUTLINE",
                        "layer = BOARD GEOMETRY/CUTOUT",
                        "layer = BOARD GEOMETRY/NONEXISTENT_LAYER",
                        "",
                        "[All_Missing]",
                        "type = static",
                        "enabled = true",
                        "layer = BOARD GEOMETRY/DOES_NOT_EXIST",
                        "",
                    ]
                ),
                encoding="utf-8",
            )

            report_path = tmp_dir / "report_override.txt"
            del_nc_il = (
                'let((lay objs) '
                'foreach(sub \'("NCLEGEND-1-8" "NCLEGEND-SLOTS-1-8") '
                '  lay = strcat("MANUFACTURING/" sub) '
                '  axlClearSelSet() '
                '  axlSetFindFilter(?enabled \'("NOALL" "TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS") '
                '    ?onButtons \'("TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS")) '
                '  axlVisibleDesign(nil) '
                '  axlVisibleLayer(lay t) '
                '  axlAddSelectAll() '
                '  objs = axlGetSelSet() '
                '  when(objs axlDeleteObject(objs)) '
                '  axlDeleteObject(axlLayerGet(lay)) '
                '))'
            )
            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill {del_nc_il}',
                'skill if(abcArtworkRun(?interactive nil) then axlMsgPut("%s %s" "ABC_ART_OVR:" "OK") else axlMsgPut("%s %s" "ABC_ART_OVR:" "FAIL"))',
                f'skill {_dump_artwork_report_il(report_path)}',
                'exit',
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "override")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3000:]}"
            self.assertEqual(rc, 0, diag)
            combined = _non_echo_output(stdout, jrl)
            self.assertIn("ABC_ART_OVR: OK", combined, diag)
            self.assertIn("Local override", combined, diag)
            self.assertIn("BOARD GEOMETRY/NONEXISTENT_LAYER", combined, diag)
            self.assertIn("All_Missing", combined, diag)
            self.assertIn("No MANUFACTURING/NCLEGEND* subclass found", combined, diag)

            _, _, film_order, films = _parse_artwork_report(report_path)
            self.assertEqual(film_order, ["Custom_Outline"])
            self.assertEqual(
                films["Custom_Outline"]["layers"],
                ["BOARD GEOMETRY/DESIGN_OUTLINE", "BOARD GEOMETRY/CUTOUT"],
            )
            self.assertAlmostEqual(films["Custom_Outline"]["undefineLineWidth"], 0.25, places=3)
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] artwork_override: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()

    def test_artwork_impedance_control_zctrl_films(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("zctrl")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "report_zctrl.txt"
            vis_path = tmp_dir / "vis_zctrl.txt"

            setup_zctrl_il = (
                'let((l100 l45 l50) '
                'l100 = "MANUFACTURING/Z-CTRL_Z100_L01" '
                'l45 = "MANUFACTURING/Z-CTRL_Z45_L03" '
                'l50 = "MANUFACTURING/Z-CTRL_Z50_EMPTY_L02" '
                'axlLayerCreateNonConductor(l100) '
                'axlLayerCreateNonConductor(l45) '
                'axlLayerCreateNonConductor(l50) '
                'axlDBCreateLine(list(list(0.0 0.0) list(10.0 0.0)) 0.2 l100) '
                'axlDBCreateLine(list(list(0.0 5.0) list(10.0 5.0)) 0.2 l45) '
                'axlVisibleLayer("ETCH/TOP" t) '
                'axlVisibleLayer(l45 nil) '
                'axlVisibleUpdate(t))'
            )
            vis_dump_il = (
                f'let((p) p = outfile("{_skill_quote(vis_path.as_posix())}" "w") '
                f'fprintf(p "VIS_ETCH_TOP\\t%L\\n" axlIsVisibleLayer("ETCH/TOP")) '
                f'fprintf(p "VIS_Z45\\t%L\\n" axlIsVisibleLayer("MANUFACTURING/Z-CTRL_Z45_L03")) '
                f'close(p))'
            )
            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill {setup_zctrl_il}',
                'skill if(abcArtworkRun(?interactive nil) then axlMsgPut("%s %s" "ABC_ART_ZCTRL:" "OK") else axlMsgPut("%s %s" "ABC_ART_ZCTRL:" "FAIL"))',
                f'skill {_dump_artwork_report_il(report_path)}',
                f'skill {vis_dump_il}',
                'exit',
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "zctrl")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3000:]}"
            self.assertEqual(rc, 0, diag)
            combined = _non_echo_output(stdout, jrl)
            self.assertIn("ABC_ART_ZCTRL: OK", combined, diag)
            self.assertIn("MANUFACTURING/Z-CTRL_Z50_EMPTY_L02", combined, diag)

            _, _, film_order, films = _parse_artwork_report(report_path)
            expected_films = [
                "01_TOP", "02_L2", "03_L3", "04_L4", "05_L5", "06_L6", "07_L7", "08_BOTTOM",
                "NCLEGEND-1-8", "NCLEGEND-SLOTS-1-8",
                "Board_outline",
                "Soldermask_top", "Soldermask_bot",
                "Solderpaste_top", "Solderpaste_bot",
                "Silkscreen_top", "Silkscreen_bot",
                "Assembly_top", "Assembly_bot",
                "Masterdrawing",
                "Z-CTRL_Z45_L03",
                "Z-CTRL_Z100_L01",
            ]
            self.assertEqual(film_order, expected_films)
            self.assertNotIn("Z-CTRL_Z50_EMPTY_L02", film_order)
            self.assertNotIn("TOP_Z50", film_order)

            for seq_idx, fname in [(21, "Z-CTRL_Z45_L03"), (22, "Z-CTRL_Z100_L01")]:
                finfo = films[fname]
                self.assertEqual(
                    finfo["layers"],
                    [f"MANUFACTURING/{fname}", "BOARD GEOMETRY/DESIGN_OUTLINE", "BOARD GEOMETRY/CUTOUT"],
                )
                self.assertEqual(finfo["negative"], "nil", fname)
                self.assertAlmostEqual(finfo["undefineLineWidth"], 0.10, places=3, msg=fname)
                self.assertEqual(finfo["vectorBasedPad"], "t", fname)
                self.assertAlmostEqual(finfo["shapeBoundingBox"], 2.54, places=3, msg=fname)
                self.assertEqual(finfo["domains"], ["ipc2581", "pdf", "artwork", "visibility"], fname)
                self.assertEqual(finfo["sequence"], seq_idx, fname)

            vis_lines = dict(line.split("\t") for line in vis_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(vis_lines.get("VIS_ETCH_TOP"), "t")
            self.assertEqual(vis_lines.get("VIS_Z45"), "nil")
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] artwork_zctrl: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()


class TestImpedanceControlWiring(unittest.TestCase):
    def test_package_wiring_for_impedance_control(self) -> None:
        il_path = REPO_ROOT / "tools" / "abc_impedance_control.il"
        spec_path = REPO_ROOT / "specs" / "impedance_control.md"
        self.assertTrue(il_path.is_file(), f"Missing SKILL file: {il_path}")
        self.assertTrue(spec_path.is_file(), f"Missing spec file: {spec_path}")

        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        il_text = il_path.read_text(encoding="utf-8")

        self.assertIn("tools/abc_impedance_control.il", init_text)
        self.assertIn("abc_impedance_control", menu_text)
        self.assertIn("Impedance Control", menu_text)
        self.assertIn("abcImpedanceControlRun", il_text)
        self.assertIn("abcImpedanceControlCmd", il_text)
        self.assertIn('axlCmdRegister("abc_impedance_control"', il_text)


class TestAllegroImpedanceControlFixtures(unittest.TestCase):
    def _skip_unless_ready(self) -> Tuple[str, pathlib.Path]:
        if _CONFIG.unit_only:
            self.skipTest("--unit-only specified")
        allegro_exe = resolve_allegro_exe(_CONFIG.allegro_exe)
        if not allegro_exe:
            self.skipTest("Allegro executable not found (pass --allegro or set ALLEGRO_EXE)")
        src_brd = _discover_primary_brd()
        if src_brd is None or not src_brd.is_file():
            self.skipTest("No local fixture board found under tests/fixtures")
        return allegro_exe, src_brd

    def _make_temp_dir(self, tag: str) -> Tuple[Optional[tempfile.TemporaryDirectory[str]], pathlib.Path]:
        if _CONFIG.keep_temp:
            return None, pathlib.Path(tempfile.mkdtemp(prefix=f"abc_zctrl_{tag}_"))
        mgr = tempfile.TemporaryDirectory(prefix=f"abc_zctrl_{tag}_")
        return mgr, pathlib.Path(mgr.name)

    def test_impedance_control_matching_geometry_and_visibility(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("main")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "zctrl_main_report.txt"
            helper_il = tmp_dir / "test_zctrl_main.il"

            helper_il.write_text(
                f'''
procedure( _tSegSig(seg)
  let( (se p1 p2 base cxy)
    se = seg->startEnd
    p1 = car(se)
    p2 = cadr(se)
    base = sprintf(nil "%s:%.4f:(%.4f,%.4f)-(%.4f,%.4f)"
      seg->objType float(seg->width)
      float(car(p1)) float(cadr(p1)) float(car(p2)) float(cadr(p2)))
    if( seg->objType == "arc" then
      cxy = seg->xy
      sprintf(nil "%s:arc(%.4f,%.4f,%L)" base float(car(cxy)) float(cadr(cxy)) seg->isClockwise)
    else
      base
    )
  )
)

procedure( _tResolveNetPcs(net)
  let( (raw cur candList g seen queue nextQ xnets dps buses ngs ncs ownNc b anc found)
    raw = (and net net->prop net->prop->PHYSICAL_CONSTRAINT_SET)
    if( stringp(raw) && raw != "" then
      raw
    else
      seen = makeTable("tAncSeen" nil)
      seen[net] = t
      queue = list(net)
      xnets = nil
      dps = nil
      buses = nil
      ngs = nil
      ncs = nil
      while( queue
        nextQ = nil
        foreach( cur queue
          candList = nil
          when( cur->parentGroups
            foreach( g cur->parentGroups
              candList = cons(g candList)
            )
          )
          when( (cur->objType == "net" || (cur->objType == "group" && cur->type == "XNET")) && cur->bus
            candList = cons(cur->bus candList)
          )
          when( cur->objType == "group" && cur->type == "XNET" && cur->diffpair
            candList = cons(cur->diffpair candList)
          )
          foreach( g reverse(candList)
            when( g && !seen[g]
              seen[g] = t
              nextQ = cons(g nextQ)
              cond(
                (g->type == "XNET" xnets = cons(g xnets))
                (g->type == "DIFF_PAIR" dps = cons(g dps))
                (g->type == "BUS" buses = cons(g buses))
                (g->type == "NET_GROUP" ngs = cons(g ngs))
                (g->type == "NETCLASS" && g->physical ncs = cons(g ncs))
              )
            )
          )
        )
        queue = reverse(nextQ)
      )
      ownNc = axlNetClassGet(net 'physical t)
      when( ownNc && !seen[ownNc]
        ncs = cons(ownNc ncs)
      )
      found = nil
      foreach( b list(reverse(xnets) reverse(dps) reverse(buses) reverse(ngs) reverse(ncs))
        unless( found
          foreach( anc b
            unless( found
              raw = (and anc anc->prop anc->prop->PHYSICAL_CONSTRAINT_SET)
              when( stringp(raw) && raw != ""
                found = raw
              )
            )
          )
        )
      )
      found
    )
  )
)

let( (p design regexOk posCases negCases c freeNets net grp br bchild hasTopCline hasAnyCline
      inGroup pinCnt n1 n2 n3 n4 n5 n6 n7 topPt x0 y0 w1 w2 pth arcRes rectRes
      ncFunc ncNoCset dpObj dpAddOk filmsBefore filmsAfter visTop visL2
      runOk mfgGrp zSubs sub fullLay visVal etchGrp etchLayers etchIdxBySub
      csetKeysByName expByCset csetName pathCnt segCnt arcCnt
      nonPathCnt isEtchBad objs obj sig s se p1 p2 cxy layIdx targetLay
      sigList)

  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  design = axlDBGetDesign()

  posCases = '("Z45" "Z50_SE" "Z80_DIFF" "Z30_SE" "Z100" "Z90_USB_DIFF")
  negCases = '("z50" "z80_diff" "Z_TEST" "ZERO" "50Z" "GND" "DEFAULT" "" nil)
  regexOk = t
  foreach( c posCases
    unless( _abcZCtrlIsMatchingName(c)
      regexOk = nil
      fprintf(p "REGEX_FAIL\\tpos\\t%L\\n" c)
    )
  )
  foreach( c negCases
    when( _abcZCtrlIsMatchingName(c)
      regexOk = nil
      fprintf(p "REGEX_FAIL\\tneg\\t%L\\n" c)
    )
  )
  fprintf(p "REGEX_CHECK\\t%s\\n" if(regexOk then "OK" else "FAIL"))

  freeNets = nil
  n1 = nil
  foreach( net design->nets
    when( net && net->objType == "net" && stringp(net->name) && net->name != "" && !net->bus
      inGroup = nil
      foreach( grp net->parentGroups
        when( grp && (grp->type == "DIFF_PAIR" || grp->type == "XNET")
          inGroup = t
        )
      )
      when( !inGroup && !axlNetClassGet(net 'physical t) && !axlNetClassGet(net 'spacing t) && !net->prop->VOLTAGE && length(net->branches) >= 1 && length(net->branches) <= 4
        hasTopCline = nil
        hasAnyCline = nil
        pinCnt = 0
        foreach( br net->branches
          foreach( bchild br->children
            when( bchild && bchild->objType == "pin"
              pinCnt++
            )
            when( bchild && bchild->objType == "path" && bchild->isEtch
              hasAnyCline = t
              when( upperCase(bchild->layer) == "ETCH/TOP"
                hasTopCline = t
              )
            )
          )
        )
        when( hasAnyCline && pinCnt <= 10
          if( null(n1) && hasTopCline then
            n1 = net
          else
            when( length(freeNets) < 6
              freeNets = cons(net freeNets)
            )
          )
        )
      )
    )
  )
  freeNets = reverse(freeNets)
  n2 = nth(0 freeNets)
  n3 = nth(1 freeNets)
  n4 = nth(2 freeNets)
  n5 = nth(3 freeNets)
  n6 = nth(4 freeNets)
  n7 = nth(5 freeNets)

  if( !(n1 && n2 && n3 && n4 && n5 && n6 && n7) then
    fprintf(p "SETUP_FAIL\\tnot enough free routed nets\\n")
  else
    ; 1. Direct net Physical CSet (Z99_DIRECT) + synthetic variable-width arc cline and copper rectangle
    axlCNSCreate('physical "Z99_DIRECT" nil)
    axlDBAddProp(n1 list("PHYSICAL_CONSTRAINT_SET" "Z99_DIRECT"))

    topPt = nil
    foreach( br n1->branches
      foreach( bchild br->children
        when( !topPt && bchild && bchild->objType == "path" && bchild->isEtch && upperCase(bchild->layer) == "ETCH/TOP"
          when( bchild->segments && car(bchild->segments)->startEnd
            topPt = car(car(bchild->segments)->startEnd)
          )
        )
      )
    )
    when( topPt
      x0 = float(car(topPt))
      y0 = float(cadr(topPt))
      w1 = axlMKSConvert(0.37 "mm")
      w2 = axlMKSConvert(0.19 "mm")
      pth = axlPathStart(list(list(x0 y0)) w1)
      pth = axlPathLine(pth w1 list((x0 + 1.0) y0))
      pth = axlPathArcCenter(pth w2 list((x0 + 2.0) (y0 + 1.0)) nil list((x0 + 1.0) (y0 + 1.0)))
      arcRes = axlDBCreatePath(pth "ETCH/TOP" n1->name)
      rectRes = axlDBCreateRectangle(list(list((x0 - 0.5) (y0 - 0.5)) list((x0 + 0.5) (y0 + 0.5))) t "ETCH/TOP" n1->name)
      fprintf(p "SYNTH_ARC_RES\\t%s\\n" if(arcRes && car(arcRes) then "OK" else "FAIL"))
      fprintf(p "SYNTH_RECT_RES\\t%s\\n" if(rectRes && car(rectRes) then "OK" else "FAIL"))
    )

    ; 2. Diff Pair Physical CSet (Z88_DP_CSET) + per-net DEFAULT override on n3
    axlCNSCreate('physical "Z88_DP_CSET" nil)
    dpObj = axlDiffPair("ABC_TEST_DP" n2->name n3->name)
    dpAddOk = (dpObj && dpObj->objType == "group" && dpObj->groupMembers &&
               axlDBAddProp(dpObj list("PHYSICAL_CONSTRAINT_SET" "Z88_DP_CSET")) &&
               axlDBAddProp(n3 list("PHYSICAL_CONSTRAINT_SET" "DEFAULT")))
    fprintf(p "SYNTH_DP_RES\\t%s\\n" if(dpAddOk then "OK" else "FAIL"))

    ; 3. Functionally named NetClass referencing Z77_FUNC_CSET
    axlCNSCreate('physical "Z77_FUNC_CSET" nil)
    ncFunc = axlNetClassCreate("FUNC_SIGNAL_CLASS" 'physical)
    when( ncFunc
      axlDBAddProp(ncFunc list("PHYSICAL_CONSTRAINT_SET" "Z77_FUNC_CSET"))
      axlNetClassAdd(ncFunc n4)
    )

    ; 4. Negative: Z*-named NetClass without a Z* CSet (DEFAULT)
    ncNoCset = axlNetClassCreate("Z66_NO_CSET" 'physical)
    when( ncNoCset
      axlNetClassAdd(ncNoCset n5)
    )

    ; 5. Negative: Spacing CSet matching ^Z[0-9]+
    axlCNSCreate('spacing "Z90_SPAC_CSET" nil)
    axlDBAddProp(n6 list("SPACING_CONSTRAINT_SET" "Z90_SPAC_CSET"))

    ; 6. Negative: Non-digit Physical CSet
    axlCNSCreate('physical "Z_TEST_CSET" nil)
    axlDBAddProp(n7 list("PHYSICAL_CONSTRAINT_SET" "Z_TEST_CSET"))

    filmsBefore = axlGetParam("artwork")->groupMembers
    axlVisibleLayer("ETCH/TOP" t)
    axlVisibleLayer("ETCH/L2" nil)

    runOk = abcImpedanceControlRun()
    if( runOk then
      axlMsgPut("%s %s" "ABC_ZCTRL_RUN1:" "OK")
    else
      axlMsgPut("%s %s" "ABC_ZCTRL_RUN1:" "FAIL")
    )

    fprintf(p "N2_RESOLVED\\t%L\\n" _abcZCtrlResolveNetPhysicalCSet(n2))
    fprintf(p "N3_RESOLVED\\t%L\\n" _abcZCtrlResolveNetPhysicalCSet(n3))

    visTop = axlIsVisibleLayer("ETCH/TOP")
    visL2  = axlIsVisibleLayer("ETCH/L2")
    filmsAfter = axlGetParam("artwork")->groupMembers
    fprintf(p "VIS_TOP\\t%L\\n" visTop)
    fprintf(p "VIS_L2\\t%L\\n" visL2)
    fprintf(p "FILMS_BEFORE\\t%s\\n" buildString(filmsBefore "|"))
    fprintf(p "FILMS_AFTER\\t%s\\n" buildString(filmsAfter "|"))

    mfgGrp = axlGetParam("paramLayerGroup:MANUFACTURING")
    zSubs = nil
    when( mfgGrp && mfgGrp->groupMembers
      foreach( sub mfgGrp->groupMembers
        when( stringp(sub) && strlen(sub) >= 7 && upperCase(substring(sub 1 7)) == "Z-CTRL_"
          fullLay = strcat("MANUFACTURING/" sub)
          visVal = axlIsVisibleLayer(fullLay)
          zSubs = cons(list(sub visVal) zSubs)
          fprintf(p "ZCTRL_SUB\\t%s\\t%L\\n" sub visVal)
        )
      )
    )

    ; Build expected source cline stats independently by resolving each net's effective Physical CSet
    etchGrp = axlGetParam("paramLayerGroup:ETCH")
    etchLayers = if( etchGrp && etchGrp->groupMembers then etchGrp->groupMembers else axlSubclassRoute() )
    etchIdxBySub = makeTable("tEtchIdx" nil)
    let( (eidx el)
      eidx = 0
      foreach( el etchLayers
        eidx++
        etchIdxBySub[upperCase(el)] = eidx
      )
    )

    expByCset = makeTable("tExpByCset" nil)
    csetKeysByName = nil
    when( design->nets
      foreach( net design->nets
        when( net && net->objType == "net" && stringp(net->name) && net->name != ""
          let( (pcs clByIdx seenLay eSub lIdx laySeen)
            pcs = _tResolveNetPcs(net)
            when( pcs && _abcZCtrlIsMatchingName(pcs)
              unless( expByCset[pcs]
                expByCset[pcs] = list(makeTable("tExpClines" nil) makeTable("tExpSeen" nil))
                csetKeysByName = cons(pcs csetKeysByName)
              )
              clByIdx = car(expByCset[pcs])
              seenLay = cadr(expByCset[pcs])
              foreach( br net->branches
                foreach( bchild br->children
                  when( bchild && bchild->objType == "path" && bchild->isEtch
                    eSub = _abcZCtrlExtractEtchSub(bchild->layer)
                    lIdx = when( eSub etchIdxBySub[eSub] )
                    when( lIdx
                      laySeen = seenLay[lIdx]
                      unless( laySeen
                        laySeen = makeTable("tExpLaySeen" nil)
                        seenLay[lIdx] = laySeen
                      )
                      unless( laySeen[bchild]
                        laySeen[bchild] = t
                        clByIdx[lIdx] = cons(bchild clByIdx[lIdx])
                      )
                    )
                  )
                )
              )
            )
          )
        )
      )
    )

    csetKeysByName = sort(copy(csetKeysByName) 'axlStrcmpAlpNum)
    foreach( csetName csetKeysByName
      let( (tok clByIdx lIdx)
        tok = car(_abcZCtrlSanitizeToken(csetName))
        clByIdx = car(expByCset[csetName])
        for( lIdx 1 length(etchLayers)
          when( clByIdx[lIdx]
            targetLay = sprintf(nil "MANUFACTURING/Z-CTRL_%s_L%02d" tok lIdx)
            pathCnt = 0
            segCnt = 0
            arcCnt = 0
            sigList = nil
            foreach( obj clByIdx[lIdx]
              pathCnt++
              foreach( s obj->segments
                segCnt++
                when( s->objType == "arc" arcCnt++ )
                sigList = cons(_tSegSig(s) sigList)
              )
            )
            sigList = sort(copy(sigList) 'axlStrcmpAlpNum)
            fprintf(p "EXPECTED\\t%s\\t%d\\t%d\\t%d\\t%s\\n"
              targetLay pathCnt segCnt arcCnt buildString(sigList "|"))

            axlClearSelSet()
            axlSetFindFilter(
              ?enabled '("NOALL" "LINES" "SHAPES" "TEXT" "CLINES" "VIAS" "PINS")
              ?onButtons '("LINES" "SHAPES" "TEXT" "CLINES" "VIAS" "PINS")
            )
            axlVisibleDesign(nil)
            axlVisibleLayer(targetLay t)
            axlAddSelectAll()
            objs = axlGetSelSet()
            axlClearSelSet()

            pathCnt = 0
            nonPathCnt = 0
            isEtchBad = 0
            segCnt = 0
            arcCnt = 0
            sigList = nil
            foreach( obj objs
              if( obj->objType == "path" then
                pathCnt++
                when( obj->isEtch isEtchBad++ )
                foreach( s obj->segments
                  segCnt++
                  when( s->objType == "arc" arcCnt++ )
                  sigList = cons(_tSegSig(s) sigList)
                )
              else
                nonPathCnt++
              )
            )
            sigList = sort(copy(sigList) 'axlStrcmpAlpNum)
            fprintf(p "ACTUAL\\t%s\\t%L\\t%d\\t%d\\t%d\\t%d\\t%d\\t%s\\n"
              targetLay axlIsLayer(targetLay) pathCnt nonPathCnt isEtchBad segCnt arcCnt buildString(sigList "|"))
          )
        )
      )
    )
  )
  close(p)
)
''',
                encoding="utf-8",
            )

            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "zctrl_main")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3000:]}"
            self.assertEqual(rc, 0, diag)
            combined = _non_echo_output(stdout, jrl)
            self.assertIn("ABC_ZCTRL_RUN1: OK", combined, diag)
            self.assertIn("save the .brd file", combined, diag)

            lines = report_path.read_text(encoding="utf-8").splitlines()
            tags: Dict[str, List[List[str]]] = {}
            for line in lines:
                parts = line.split("\t")
                tags.setdefault(parts[0], []).append(parts[1:])

            self.assertNotIn("SETUP_FAIL", tags, diag)
            self.assertEqual(tags.get("REGEX_CHECK"), [["OK"]], lines)
            self.assertEqual(tags.get("SYNTH_ARC_RES"), [["OK"]], lines)
            self.assertEqual(tags.get("SYNTH_RECT_RES"), [["OK"]], lines)
            self.assertEqual(tags.get("SYNTH_DP_RES"), [["OK"]], lines)
            self.assertEqual(tags.get("N2_RESOLVED"), [['"Z88_DP_CSET"']], lines)
            self.assertEqual(tags.get("N3_RESOLVED"), [['"DEFAULT"']], lines)
            self.assertEqual(tags.get("VIS_TOP"), [["t"]], lines)
            self.assertEqual(tags.get("VIS_L2"), [["nil"]], lines)
            self.assertEqual(tags.get("FILMS_BEFORE"), tags.get("FILMS_AFTER"), lines)

            zctrl_subs = {row[0]: row[1] for row in tags.get("ZCTRL_SUB", [])}
            expected_board_subs = {
                "Z-CTRL_Z45_L01", "Z-CTRL_Z45_L03",
                "Z-CTRL_Z50_L01", "Z-CTRL_Z50_L03", "Z-CTRL_Z50_L06", "Z-CTRL_Z50_L08",
                "Z-CTRL_Z100_DIFF_L01", "Z-CTRL_Z100_DIFF_L03", "Z-CTRL_Z100_DIFF_L06", "Z-CTRL_Z100_DIFF_L08",
                "Z-CTRL_Z80_DIFF_L01", "Z-CTRL_Z80_DIFF_L08",
                "Z-CTRL_Z99_DIRECT_L01",
            }
            for req_sub in expected_board_subs:
                self.assertIn(req_sub, zctrl_subs, zctrl_subs)
            self.assertTrue(any(k.startswith("Z-CTRL_Z88_DP_CSET_L") for k in zctrl_subs), zctrl_subs)
            self.assertTrue(any(k.startswith("Z-CTRL_Z77_FUNC_CSET_L") for k in zctrl_subs), zctrl_subs)
            self.assertFalse(any(k.startswith("Z-CTRL_FUNC_SIGNAL_CLASS_") for k in zctrl_subs), zctrl_subs)
            self.assertFalse(any(k.startswith("Z-CTRL_Z66_NO_CSET_") for k in zctrl_subs), zctrl_subs)
            self.assertFalse(any(k.startswith("Z-CTRL_Z90_SPAC_CSET_") for k in zctrl_subs), zctrl_subs)
            self.assertFalse(any(k.startswith("Z-CTRL_Z_TEST_CSET_") for k in zctrl_subs), zctrl_subs)
            for sub_name, vis_val in zctrl_subs.items():
                self.assertEqual(vis_val, "nil", f"{sub_name} must be hidden (nil)")

            expected_rows = {row[0]: row[1:] for row in tags.get("EXPECTED", [])}
            actual_rows = {row[0]: row[1:] for row in tags.get("ACTUAL", [])}
            self.assertEqual(set(expected_rows.keys()), set(actual_rows.keys()))
            self.assertEqual(
                {f"MANUFACTURING/{k}" for k in zctrl_subs.keys()},
                set(expected_rows.keys()),
                "No empty Z-CTRL_* layers should be created",
            )

            for lay, exp in expected_rows.items():
                act = actual_rows[lay]
                exp_cnt, exp_segs, exp_arcs, exp_sigs = int(exp[0]), int(exp[1]), int(exp[2]), exp[3]
                act_exists, act_cnt, act_nonpath, act_is_etch, act_segs, act_arcs, act_sigs = (
                    act[0], int(act[1]), int(act[2]), int(act[3]), int(act[4]), int(act[5]), act[6]
                )
                self.assertEqual(act_exists, "t", lay)
                self.assertEqual(act_nonpath, 0, f"{lay} copied non-path objects")
                self.assertEqual(act_is_etch, 0, f"{lay} copied path has isEtch != nil")
                self.assertEqual(act_cnt, exp_cnt, lay)
                self.assertEqual(act_segs, exp_segs, lay)
                self.assertEqual(act_arcs, exp_arcs, lay)
                self.assertEqual(act_sigs, exp_sigs, lay)

            z99_l01_exp = expected_rows["MANUFACTURING/Z-CTRL_Z99_DIRECT_L01"]
            self.assertGreaterEqual(int(z99_l01_exp[2]), 1, "Expected synthetic arc segment on Z99_DIRECT L01")
            self.assertIn(":0.3700:", z99_l01_exp[3])
            self.assertIn(":0.1900:", z99_l01_exp[3])
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] zctrl_main: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()

    def test_impedance_control_rerun_cleanup_and_referenced_subclass(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("cleanup")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "zctrl_cleanup_report.txt"
            helper_il = tmp_dir / "test_zctrl_cleanup.il"

            helper_il.write_text(
                f'''
procedure( _tCountLayerObjs(lay)
  let( (objs)
    if( !axlIsLayer(lay) then
      0
    else
      axlClearSelSet()
      axlSetFindFilter(
        ?enabled '("NOALL" "LINES" "SHAPES" "TEXT" "CLINES" "VIAS" "PINS")
        ?onButtons '("LINES" "SHAPES" "TEXT" "CLINES" "VIAS" "PINS")
      )
      axlVisibleDesign(nil)
      axlVisibleLayer(lay t)
      axlAddSelectAll()
      objs = axlGetSelSet()
      axlClearSelSet()
      length(objs)
    )
  )
)

let( (p design net targetNet inGroup grp br bchild ncZ45 p1 p2 cmdOk run2Ok)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  design = axlDBGetDesign()

  ; 1. Create stale subclass and film-referenced subclass
  axlLayerCreateNonConductor("MANUFACTURING/Z-CTRL_STALE_L01")
  p1 = axlPathStart(list(list(0.0 0.0) list(5.0 0.0)) 0.2)
  axlDBCreatePath(p1 "MANUFACTURING/Z-CTRL_STALE_L01" 'line)
  axlVisibleLayer("MANUFACTURING/Z-CTRL_STALE_L01" t)

  axlLayerCreateNonConductor("MANUFACTURING/Z-CTRL_FILMREF_L02")
  p2 = axlPathStart(list(list(0.0 2.0) list(5.0 2.0)) 0.2)
  axlDBCreatePath(p2 "MANUFACTURING/Z-CTRL_FILMREF_L02" 'line)
  axlVisibleLayer("MANUFACTURING/Z-CTRL_FILMREF_L02" t)
  axlFilmCreate("ZCtrl_Ref_Film" ?layers '("MANUFACTURING/Z-CTRL_FILMREF_L02"))

  ; 2. Pick a free routed net on ETCH/TOP and assign Physical CSet Z99_CLEANUP directly
  targetNet = nil
  foreach( net design->nets
    when( !targetNet && net && net->objType == "net" && stringp(net->name) && net->name != "" && !net->bus
      inGroup = nil
      foreach( grp net->parentGroups
        when( grp && (grp->type == "DIFF_PAIR" || grp->type == "XNET")
          inGroup = t
        )
      )
      when( !inGroup && !axlNetClassGet(net 'physical t) && !net->prop->VOLTAGE
        foreach( br net->branches
          foreach( bchild br->children
            when( bchild && bchild->objType == "path" && bchild->isEtch && upperCase(bchild->layer) == "ETCH/TOP"
              targetNet = net
            )
          )
        )
      )
    )
  )
  axlCNSCreate('physical "Z99_CLEANUP" nil)
  when( targetNet
    axlDBAddProp(targetNet list("PHYSICAL_CONSTRAINT_SET" "Z99_CLEANUP"))
  )

  cmdOk = abcImpedanceControlCmd()
  fprintf(p "RUN1_OK\\t%L\\n" cmdOk)
  fprintf(p "STALE_EXISTS\\t%L\\n" axlIsLayer("MANUFACTURING/Z-CTRL_STALE_L01"))
  fprintf(p "FILMREF_EXISTS\\t%L\\n" axlIsLayer("MANUFACTURING/Z-CTRL_FILMREF_L02"))
  fprintf(p "FILMREF_VIS\\t%L\\n" axlIsVisibleLayer("MANUFACTURING/Z-CTRL_FILMREF_L02"))
  fprintf(p "Z99_L01_EXISTS\\t%L\\n" axlIsLayer("MANUFACTURING/Z-CTRL_Z99_CLEANUP_L01"))
  fprintf(p "Z99_L01_VIS\\t%L\\n" axlIsVisibleLayer("MANUFACTURING/Z-CTRL_Z99_CLEANUP_L01"))
  fprintf(p "NCLEGEND_EXISTS\\t%L\\n" axlIsLayer("MANUFACTURING/NCLEGEND-1-8"))
  fprintf(p "STACKUP_EXISTS\\t%L\\n" axlIsLayer("MANUFACTURING/STACKUP_FIGURE"))
  fprintf(p "FILMREF_OBJ_COUNT\\t%d\\n" _tCountLayerObjs("MANUFACTURING/Z-CTRL_FILMREF_L02"))
  fprintf(p "Z99_L01_OBJ_COUNT\\t%d\\n" _tCountLayerObjs("MANUFACTURING/Z-CTRL_Z99_CLEANUP_L01"))

  ; 3. Clear PHYSICAL_CONSTRAINT_SET property on targetNet and re-run -> Z-CTRL_Z99_CLEANUP_L01 must be removed cleanly
  when( targetNet
    axlDBDeleteProp(targetNet list("PHYSICAL_CONSTRAINT_SET"))
  )
  run2Ok = abcImpedanceControlRun()
  fprintf(p "RUN2_OK\\t%L\\n" run2Ok)
  fprintf(p "RUN2_Z99_L01_EXISTS\\t%L\\n" axlIsLayer("MANUFACTURING/Z-CTRL_Z99_CLEANUP_L01"))
  close(p)
)
''',
                encoding="utf-8",
            )

            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "zctrl_cleanup")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3000:]}"
            self.assertEqual(rc, 0, diag)
            combined = _non_echo_output(stdout, jrl)

            kv = {}
            for line in report_path.read_text(encoding="utf-8").splitlines():
                k, v = line.split("\t", 1)
                kv[k] = v

            self.assertEqual(kv.get("RUN1_OK"), "t", kv)
            self.assertEqual(kv.get("STALE_EXISTS"), "nil", kv)
            self.assertEqual(kv.get("FILMREF_OBJ_COUNT"), "0", kv)
            if kv.get("FILMREF_EXISTS") == "t":
                self.assertEqual(kv.get("FILMREF_VIS"), "nil", kv)
                self.assertIn("Z-CTRL_FILMREF_L02", combined, diag)
            self.assertEqual(kv.get("Z99_L01_EXISTS"), "t", kv)
            self.assertEqual(kv.get("Z99_L01_VIS"), "nil", kv)
            self.assertGreater(int(kv.get("Z99_L01_OBJ_COUNT", "0")), 0, kv)
            self.assertEqual(kv.get("NCLEGEND_EXISTS"), "t", kv)
            self.assertEqual(kv.get("STACKUP_EXISTS"), "t", kv)
            self.assertEqual(kv.get("RUN2_OK"), "t", kv)
            self.assertEqual(kv.get("RUN2_Z99_L01_EXISTS"), "nil", kv)
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] zctrl_cleanup: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()


class TestArtworkGeneratorWiring(unittest.TestCase):
    def test_package_wiring_for_artwork_generator(self) -> None:
        il_path = REPO_ROOT / "tools" / "abc_artwork_gen.il"
        spec_path = REPO_ROOT / "specs" / "artwork_generator.md"
        self.assertTrue(il_path.is_file(), f"Missing SKILL file: {il_path}")
        self.assertTrue(spec_path.is_file(), f"Missing spec file: {spec_path}")

        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        il_text = il_path.read_text(encoding="utf-8")

        self.assertIn("tools/abc_artwork_gen.il", init_text)
        self.assertIn("abc_artwork_gen", menu_text)
        self.assertIn("Generate Artwork (Gerbers)", menu_text)
        quoted_strings = re.findall(r'"([^"]*)"', menu_text)
        self.assertFalse(any("&" in s for s in quoted_strings), quoted_strings)
        self.assertIn("abcArtworkGenRun", il_text)
        self.assertIn("abcArtworkGenCmd", il_text)
        self.assertIn('axlCmdRegister("abc_artwork_gen"', il_text)
        self.assertIn("_abcArtGenMainFormDefn", il_text)
        self.assertIn("FIELD output_dir", il_text)
        self.assertIn("axlDMDirectoryBrowse", il_text)
        self.assertIn('_abcRecordLastResult("artwork_gen"', il_text)
        self.assertIn("_abcArtGenStageNcParam", il_text)
        self.assertIn("_abcArtGenHasSlotLegendFilm", il_text)


class TestNcGeneratorWiring(unittest.TestCase):
    def test_package_wiring_for_nc_generator(self) -> None:
        il_path = REPO_ROOT / "tools" / "abc_nc_gen.il"
        spec_path = REPO_ROOT / "specs" / "nc_drill_route.md"
        self.assertTrue(il_path.is_file(), f"Missing SKILL file: {il_path}")
        self.assertTrue(spec_path.is_file(), f"Missing spec file: {spec_path}")

        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        il_text = il_path.read_text(encoding="utf-8")

        self.assertIn("tools/abc_nc_gen.il", init_text)
        self.assertIn("abc_nc_gen", menu_text)
        self.assertIn("Generate Drill / Route", menu_text)
        quoted_strings = re.findall(r'"([^"]*)"', menu_text)
        self.assertFalse(any("&" in s for s in quoted_strings), quoted_strings)
        self.assertIn("abcNcGenRun", il_text)
        self.assertIn("abcNcGenCmd", il_text)
        self.assertIn('axlCmdRegister("abc_nc_gen"', il_text)
        self.assertIn("FIELD output_dir", il_text)
        self.assertIn("axlDMDirectoryBrowse", il_text)
        self.assertIn('_abcRecordLastResult("nc_gen"', il_text)


def _parse_nc_param(path: pathlib.Path) -> Dict[str, str]:
    parsed: Dict[str, str] = {}
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) == 2:
            parsed[parts[0]] = parts[1].strip()
    return parsed


class TestAllegroArtworkGeneratorFixtures(unittest.TestCase):
    def _skip_unless_ready(self) -> Tuple[str, pathlib.Path]:
        if _CONFIG.unit_only:
            self.skipTest("--unit-only specified")
        allegro_exe = resolve_allegro_exe(_CONFIG.allegro_exe)
        if not allegro_exe:
            self.skipTest("Allegro executable not found (pass --allegro or set ALLEGRO_EXE)")
        src_brd = _discover_primary_brd()
        if src_brd is None or not src_brd.is_file():
            self.skipTest("No local fixture board found under tests/fixtures")
        return allegro_exe, src_brd

    def _make_temp_dir(self, tag: str) -> Tuple[Optional[tempfile.TemporaryDirectory[str]], pathlib.Path]:
        if _CONFIG.keep_temp:
            return None, pathlib.Path(tempfile.mkdtemp(prefix=f"abc_artgen_{tag}_"))
        mgr = tempfile.TemporaryDirectory(prefix=f"abc_artgen_{tag}_")
        return mgr, pathlib.Path(mgr.name)

    def test_artwork_gen_blocks_on_drc_unplaced_ood_shapes_and_missing_art_param(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("fail")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "artgen_fail_report.txt"
            helper_il = tmp_dir / "test_artgen_fail.il"

            helper_il.write_text(
                f'''
let( (p design resA comp unplacedName bShapes bShape layParts etchLay bbox
      x0 y0 resB oodBefore oodAfter drcAfter)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  design = axlDBGetDesign()

  ; Case A: unmodified fixture has out-of-date DRCs, 92 unwaived DRCs, and no art_param.txt
  resA = abcArtworkGenRun(?interactive nil)
  fprintf(p "CASE_A_RES\\t%L\\n" resA)

  ; Setup films + art_param.txt, then introduce unplaced component + out-of-date dynamic shape
  abcArtworkRun(?interactive nil)

  unplacedName = nil
  foreach( comp design->components
    when( !unplacedName && comp && comp->symbol && stringp(comp->name) && comp->name != ""
      axlDBDeleteProp(comp list("FIXED"))
      axlDBDeleteProp(comp->symbol list("FIXED"))
      axlDeleteObject(comp->symbol)
      axlDBRefreshId(comp)
      when( null(comp->symbol)
        unplacedName = comp->name
      )
    )
  )
  fprintf(p "UNPLACED_NAME\\t%s\\n" if(unplacedName then unplacedName else "NONE"))

  axlDBControl('dynamicFillMode nil)
  bShapes = axlDBGetShapes("BOUNDARY")
  foreach( bShape bShapes
    when( bShape && bShape->bBox && axlDBDynamicShapes(nil) == 0
      layParts = parseString(bShape->layer "/")
      when( length(layParts) >= 2
        etchLay = strcat("ETCH/" cadr(layParts))
        when( axlIsLayer(etchLay)
          bbox = bShape->bBox
          x0 = (car(car(bbox)) + car(cadr(bbox))) / 2.0
          y0 = (cadr(car(bbox)) + cadr(cadr(bbox))) / 2.0
          axlDBCreateRectangle(list(list((x0 - 1.0) (y0 - 1.0)) list((x0 + 1.0) (y0 + 1.0))) t etchLay nil)
        )
      )
    )
  )
  oodBefore = axlDBDynamicShapes(nil)
  fprintf(p "OOD_BEFORE\\t%d\\n" oodBefore)

  resB = abcPreflightRun(?interactive nil)
  oodAfter = axlDBDynamicShapes(nil)
  drcAfter = axlDBGetDesign()->drcState
  fprintf(p "CASE_B_RES\\t%L\\n" resB)
  fprintf(p "OOD_AFTER\\t%d\\n" oodAfter)
  fprintf(p "DRC_STATE_AFTER\\t%L\\n" drcAfter)
  close(p)
)
''',
                encoding="utf-8",
            )

            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "artgen_fail")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)
            combined = _non_echo_output(stdout, jrl)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(kv.get("CASE_A_RES"), "nil", kv)
            self.assertEqual(kv.get("CASE_B_RES"), "nil", kv)
            unplaced_name = kv.get("UNPLACED_NAME", "NONE")
            self.assertNotEqual(unplaced_name, "NONE", kv)
            ood_before = int(kv.get("OOD_BEFORE", "0"))
            self.assertGreater(ood_before, 0, f"Expected OOD dynamic shape > 0 in test setup: {kv}")
            self.assertEqual(int(kv.get("OOD_AFTER", "0")), ood_before, "Verify-only must not auto-update shapes")
            self.assertEqual(kv.get("DRC_STATE_AFTER"), "nil", "Verify-only must not auto-update DRCs")

            self.assertIn("Missing art_param.txt", combined, diag)
            self.assertIn(f"Unplaced components (1): {unplaced_name}", combined, diag)
            self.assertIn("Shapes out of date", combined, diag)
            self.assertRegex(combined, r"\[FAIL\] DRCs \(drcState=nil, unwaived=\d+")

            out_dir = tmp_dir / "output"
            art_files = list(out_dir.glob("*.art")) if out_dir.is_dir() else []
            self.assertEqual(art_files, [], f"Expected zero .art files on failure, found {art_files}")
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] artgen_fail: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()

    def test_artwork_gen_succeeds_when_clean_with_waived_drcs_and_other_cwd(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("ok")
        other_mgr, other_cwd = self._make_temp_dir("othercwd")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "artgen_ok_report.txt"
            helper_il = tmp_dir / "test_artgen_ok.il"

            helper_il.write_text(
                f'''
let( (p design drcs oldCwd cwdAfter resRun cmdRes)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  abcArtworkRun(?prefix "GEN_" ?interactive nil)
  axlDRCUpdate(nil)
  design = axlDBGetDesign()
  drcs = design->drcs
  when( drcs
    axlDRCWaive(t drcs "Test waiver")
  )
  design = axlDBGetDesign()
  fprintf(p "PRE_OOD\\t%d\\n" axlDBDynamicShapes(nil))
  fprintf(p "PRE_DRC_STATE\\t%L\\n" design->drcState)
  fprintf(p "PRE_DRC_CNT\\t%d\\n" axlDRCGetCount())
  fprintf(p "PRE_WAIVED\\t%d\\n" axlDRCWaiveGetCount())

  changeWorkingDir("{_skill_quote(other_cwd.as_posix())}")
  oldCwd = axlOSSlash(getWorkingDir())
  fprintf(p "PREFLIGHT_RES\\t%L\\n" abcPreflightRun(?interactive nil))
  resRun = abcArtworkGenRun(?interactive nil)
  cwdAfter = axlOSSlash(getWorkingDir())

  fprintf(p "RUN_RES\\t%L\\n" resRun)
  fprintf(p "CWD_BEFORE\\t%s\\n" oldCwd)
  fprintf(p "CWD_AFTER\\t%s\\n" cwdAfter)

  cmdRes = abcArtworkGenCmd("batch")
  fprintf(p "CMD_BATCH_RES\\t%L\\n" cmdRes)
  close(p)
)
''',
                encoding="utf-8",
            )

            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "artgen_ok")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)
            combined = _non_echo_output(stdout, jrl)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(kv.get("PRE_OOD"), "0", kv)
            self.assertEqual(kv.get("PRE_DRC_STATE"), "t", kv)
            self.assertEqual(kv.get("PRE_DRC_CNT"), "0", kv)
            self.assertGreater(int(kv.get("PRE_WAIVED", "0")), 0, kv)
            self.assertEqual(kv.get("RUN_RES"), "t", diag)
            self.assertEqual(kv.get("CMD_BATCH_RES"), "t", diag)
            self.assertEqual(
                pathlib.Path(kv.get("CWD_AFTER", "")).resolve(),
                other_cwd.resolve(),
                f"Expected cwd restored to {other_cwd}, got {kv}",
            )
            self.assertEqual(kv.get("PREFLIGHT_RES"), "t", diag)
            self.assertRegex(combined, r"DRCs up to date \(0 unwaived, \d+ waived\)", diag)

            expected_films = [
                "01_TOP", "02_L2", "03_L3", "04_L4", "05_L5", "06_L6", "07_L7", "08_BOTTOM",
                "NCLEGEND-1-8", "NCLEGEND-SLOTS-1-8",
                "Board_outline",
                "Soldermask_top", "Soldermask_bot",
                "Solderpaste_top", "Solderpaste_bot",
                "Silkscreen_top", "Silkscreen_bot",
                "Assembly_top", "Assembly_bot",
                "Masterdrawing",
            ]
            out_dir = tmp_dir / "output"
            for film in expected_films:
                art_path = out_dir / f"GEN_{film}.art"
                self.assertTrue(art_path.is_file(), f"Missing generated Gerber file: {art_path}")
                self.assertGreater(art_path.stat().st_size, 100, f"Empty Gerber file: {art_path}")
            outline_txt = (out_dir / "GEN_Board_outline.art").read_text(encoding="utf-8", errors="replace")
            self.assertIn("%FSLAX35Y35*MOMM*%", outline_txt)
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] artgen_ok: {tmp_dir}")
            else:
                if tmp_mgr is not None:
                    tmp_mgr.cleanup()
                if other_mgr is not None:
                    other_mgr.cleanup()


class TestAllegroNcGeneratorFixtures(unittest.TestCase):
    def _skip_unless_ready(self) -> Tuple[str, pathlib.Path]:
        if _CONFIG.unit_only:
            self.skipTest("--unit-only specified")
        allegro_exe = resolve_allegro_exe(_CONFIG.allegro_exe)
        if not allegro_exe:
            self.skipTest("Allegro executable not found (pass --allegro or set ALLEGRO_EXE)")
        src_brd = _discover_primary_brd()
        if src_brd is None or not src_brd.is_file():
            self.skipTest("No local fixture board found under tests/fixtures")
        return allegro_exe, src_brd

    def _make_temp_dir(self, tag: str) -> Tuple[Optional[tempfile.TemporaryDirectory[str]], pathlib.Path]:
        if _CONFIG.keep_temp:
            return None, pathlib.Path(tempfile.mkdtemp(prefix=f"abc_ncgen_{tag}_"))
        mgr = tempfile.TemporaryDirectory(prefix=f"abc_ncgen_{tag}_")
        return mgr, pathlib.Path(mgr.name)

    def test_nc_gen_default_settings_and_outputs(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("default")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)

            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                'skill if(abcNcGenRun(?interactive nil) then axlMsgPut("%s %s" "ABC_NC_DEF:" "OK") else axlMsgPut("%s %s" "ABC_NC_DEF:" "FAIL"))',
                'skill let((r) r = abcGetLastResult("nc_gen") axlMsgPut("%s %L|%s|%s|%d|%d|%L" "ABC_NC_DIAG:" r->ok r->status r->stem r->details->drillCount r->details->routeCount r->details->slotless))',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "nc_default")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)
            combined = _non_echo_output(stdout, jrl)
            self.assertIn("ABC_NC_DEF: OK", combined, diag)
            diag_match = re.search(r"ABC_NC_DIAG:\s*t\|ok\|([^|\r\n]+)\|2\|1\|nil", combined)
            self.assertIsNotNone(diag_match, diag)
            def_stem = diag_match.group(1).strip()

            out_dir = tmp_dir / "output"
            nc_param_path = out_dir / "nc_param.txt"
            self.assertTrue(nc_param_path.is_file(), f"Missing {nc_param_path}")
            nc_param_raw = nc_param_path.read_text(encoding="utf-8")
            self.assertNotIn("NCROUTE-AUTO-BIT", nc_param_raw)
            self.assertNotIn("TAPE-FILE", nc_param_raw)
            self.assertNotIn("ROUTE-FILE", nc_param_raw)

            params = _parse_nc_param(nc_param_path)
            expected_params = {
                "INTEGER-PLACES": "3",
                "DECIMAL-PLACES": "5",
                "X-OFFSET": "0.000000",
                "Y-OFFSET": "0.000000",
                "FEEDRATE": "1",
                "COORDINATES": "ABSOLUTE",
                "OUTPUT-UNITS": "METRIC",
                "TOOL-ORDER": "INCREASING",
                "REPEAT-CODES": "YES",
                "SUPPRESS-LEAD-ZEROES": "NO",
                "SUPPRESS-TRAIL-ZEROES": "NO",
                "SUPPRESS-EQUAL": "NO",
                "TOOL-SELECT": "YES",
                "OPTIMIZE_DRILLING": "YES",
                "ENHANCED_EXCELLON": "YES",
                "HEADER": "none",
                "LEADER": "12",
                "CODE": "ASCII",
                "SEPARATE": "YES",
                "SEPARATE-ROUTING": "YES",
                "DRILLING": "LAYER-PAIR",
                "BACKDRILL": "NO",
                "CAVITY": "NO",
                "COUNTER": "NO",
            }
            for k, v in expected_params.items():
                self.assertEqual(params.get(k), v, f"nc_param.txt mismatch for {k}: {params}")

            drl_plated = out_dir / f"{def_stem}-1-8.drl"
            drl_np = out_dir / f"{def_stem}-1-8-np.drl"
            rou_plated = out_dir / f"{def_stem}_1-8_plated.rou"
            tools_auto = out_dir / "nc_tools_auto.txt"
            bits_auto = out_dir / "ncroutebits_auto.txt"

            for p in (drl_plated, drl_np, rou_plated, tools_auto, bits_auto):
                self.assertTrue(p.is_file(), f"Missing NC output file: {p}")
                self.assertGreater(p.stat().st_size, 0, f"Empty NC output file: {p}")

            all_out_names = [p.name for p in out_dir.iterdir()]
            self.assertFalse(any("-bd-" in n for n in all_out_names), all_out_names)
            self.assertFalse(any("-bl-" in n for n in all_out_names), all_out_names)

            drl_txt = drl_plated.read_text(encoding="utf-8", errors="replace")
            for tok in ("M48", "METRIC", "T01C", ";LEADER: 12", ";HEADER:", ";CODE  : ASCII", "%", "G90"):
                self.assertIn(tok, drl_txt, f"Missing {tok!r} in {drl_plated}")
            self.assertNotIn("METRIC,LZ", drl_txt)
            self.assertNotIn("METRIC,TZ", drl_txt)
            self.assertRegex(drl_txt, r"(?m)^X-?\d{8}Y-?\d{8}$")

            rou_txt = rou_plated.read_text(encoding="utf-8", errors="replace")
            for tok in ("M48", "METRIC", "T01C", ";LEADER: 12", ";HEADER:", ";CODE  : ASCII", "%", "G90"):
                self.assertIn(tok, rou_txt, f"Missing {tok!r} in {rou_plated}")
            self.assertNotIn("METRIC,LZ", rou_txt)
            self.assertNotIn("METRIC,TZ", rou_txt)
            self.assertRegex(rou_txt, r"G00X-?\d{8}Y-?\d{8}")
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] nc_default: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()

    def test_nc_gen_custom_format_prefix_selective_cwd_and_batch(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("custom")
        other_mgr, other_cwd = self._make_temp_dir("othercwd")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            out_dir = tmp_dir / "output"
            out_dir.mkdir(parents=True, exist_ok=True)
            (out_dir / "nc_param.txt").write_text(
                "TOTAL_DRILL            YES\nTOOL_SIZE              YES\n",
                encoding="utf-8",
            )

            report_path = tmp_dir / "nc_custom_report.txt"
            helper_il = tmp_dir / "test_nc_custom.il"
            helper_il.write_text(
                f'''
let( (p inv1 inv2 inv3 inv4 cwdBefore resDrill cwdAfter resRoute cmdRes)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  inv1 = abcNcGenRun(?formatInt 0 ?interactive nil)
  inv2 = abcNcGenRun(?formatDec 10 ?interactive nil)
  inv3 = abcNcGenRun(?prefix "bad/p" ?interactive nil)
  inv4 = abcNcGenRun(?runDrill nil ?runRoute nil ?interactive nil)
  fprintf(p "INV\\t%L,%L,%L,%L\\n" inv1 inv2 inv3 inv4)

  changeWorkingDir("{_skill_quote(other_cwd.as_posix())}")
  cwdBefore = axlOSSlash(getWorkingDir())
  resDrill = abcNcGenRun(?formatInt 4 ?formatDec 3 ?prefix "REV2_" ?runDrill t ?runRoute nil ?interactive nil)
  cwdAfter = axlOSSlash(getWorkingDir())
  fprintf(p "DRILL_RES\\t%L\\n" resDrill)
  fprintf(p "CWD_BEFORE\\t%s\\n" cwdBefore)
  fprintf(p "CWD_AFTER\\t%s\\n" cwdAfter)
  fprintf(p "HAS_ROU_BEFORE_ROUTE\\t%L\\n" isFile("{_skill_quote((out_dir / 'REV2_1-8_plated.rou').as_posix())}"))

  resRoute = abcNcGenRun(?formatInt 4 ?formatDec 3 ?prefix "REV2_" ?runDrill nil ?runRoute t ?interactive nil)
  fprintf(p "ROUTE_RES\\t%L\\n" resRoute)

  cmdRes = abcNcGenCmd("batch")
  fprintf(p "CMD_BATCH_RES\\t%L\\n" cmdRes)
  fprintf(p "DEF_STEM\\t%s\\n" (if abcGetLastResult("nc_gen")->stem then abcGetLastResult("nc_gen")->stem else ""))
  close(p)
)
''',
                encoding="utf-8",
            )

            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "nc_custom")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(kv.get("INV"), "nil,nil,nil,nil", kv)
            self.assertEqual(kv.get("DRILL_RES"), "t", diag)
            self.assertEqual(kv.get("HAS_ROU_BEFORE_ROUTE"), "nil", kv)
            self.assertEqual(kv.get("ROUTE_RES"), "t", diag)
            self.assertEqual(kv.get("CMD_BATCH_RES"), "t", diag)
            self.assertEqual(
                pathlib.Path(kv.get("CWD_AFTER", "")).resolve(),
                other_cwd.resolve(),
                kv,
            )

            rev2_drl = out_dir / "REV2-1-8.drl"
            rev2_np = out_dir / "REV2-1-8-np.drl"
            rev2_rou = out_dir / "REV2_1-8_plated.rou"
            for p in (rev2_drl, rev2_np, rev2_rou):
                self.assertTrue(p.is_file(), f"Missing prefixed NC file: {p}")

            # 4.3 format produces 7-digit coordinates (verify on REV2_ files)
            rev2_drl_txt = rev2_drl.read_text(encoding="utf-8", errors="replace")
            self.assertRegex(rev2_drl_txt, r"(?m)^X-?\d{7}Y-?\d{7}$")
            self.assertNotRegex(rev2_drl_txt, r"(?m)^X-?\d{8}Y-?\d{8}$")

            # Batch run restored 3.5 format, preserved TOTAL_DRILL / TOOL_SIZE, and used Option A default stem
            def_stem = kv.get("DEF_STEM", "")
            self.assertTrue(def_stem, kv)
            params = _parse_nc_param(out_dir / "nc_param.txt")
            self.assertEqual(params.get("INTEGER-PLACES"), "3")
            self.assertEqual(params.get("DECIMAL-PLACES"), "5")
            self.assertEqual(params.get("TOTAL_DRILL"), "YES")
            self.assertEqual(params.get("TOOL_SIZE"), "YES")
            self.assertTrue((out_dir / f"{def_stem}-1-8.drl").is_file())
            self.assertTrue((out_dir / f"{def_stem}_1-8_plated.rou").is_file())
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] nc_custom: {tmp_dir}")
            else:
                if tmp_mgr is not None:
                    tmp_mgr.cleanup()
                if other_mgr is not None:
                    other_mgr.cleanup()


class TestAllegroR2R4Integration(unittest.TestCase):
    def _skip_unless_ready(self) -> Tuple[str, pathlib.Path, pathlib.Path, Dict[str, Any]]:
        if _CONFIG.unit_only:
            self.skipTest("--unit-only specified")
        allegro_exe = resolve_allegro_exe(_CONFIG.allegro_exe)
        if not allegro_exe:
            self.skipTest("Allegro executable not found (pass --allegro or set ALLEGRO_EXE)")
        primary = _discover_primary_fixture()
        if primary is None:
            self.skipTest("No local fixture with board and reference directory found under tests/fixtures")
        _, src_brd, ref_base, ovr_path = primary
        ref_dir = (ref_base / "symbol origin") if (ref_base / "symbol origin").is_dir() else ref_base
        if not src_brd.is_file() or not ref_dir.is_dir():
            self.skipTest(f"Fixture not found: {src_brd}")
        overrides = json.loads(ovr_path.read_text(encoding="utf-8")) if ovr_path is not None and ovr_path.is_file() else {}
        return allegro_exe, src_brd, ref_dir, overrides

    def _make_temp_dir(self, tag: str) -> Tuple[Optional[tempfile.TemporaryDirectory[str]], pathlib.Path]:
        if _CONFIG.keep_temp:
            return None, pathlib.Path(tempfile.mkdtemp(prefix=f"abc_r2r4_{tag}_"))
        mgr = tempfile.TemporaryDirectory(prefix=f"abc_r2r4_{tag}_")
        return mgr, pathlib.Path(mgr.name)

    def _pnp_override_il(self, overrides: Dict[str, Any]) -> List[str]:
        lines: List[str] = []
        for fp_name, pnp_type in overrides.get("by_footprint", {}).items():
            lines.append(f'abcPnpSetPnpTypeByFootprint("{_skill_quote(fp_name)}" "{_skill_quote(pnp_type)}")')
        for refdes, pnp_type in overrides.get("by_refdes", {}).items():
            lines.append(f'abcPnpSetPnpTypeByRefdes("{_skill_quote(refdes)}" "{_skill_quote(pnp_type)}")')
        return lines

    def test_five_tool_chained_pipeline_and_pass2_idempotency(self) -> None:
        allegro_exe, src_brd, ref_dir, overrides = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("pipeline")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            pipe_out = tmp_dir / "pipe_out"
            report_path = tmp_dir / "pipe_report.txt"
            helper_il = tmp_dir / "test_pipeline.il"

            ovr_il = "\n  ".join(self._pnp_override_il(overrides))
            pipe_posix = _skill_quote(pipe_out.as_posix())
            rep_posix = _skill_quote(report_path.as_posix())

            helper_il.write_text(
                f'''
let( (p design drcs r1 r2 r3 r4 r5 d1 d2 d3 d4 d5 films1 films2 p2_1 p2_2 p2_3 p2_4 p2_5)
  p = outfile("{rep_posix}" "w")
  {ovr_il}
  axlDRCUpdate(nil)
  design = axlDBGetDesign()
  drcs = design->drcs
  when( drcs
    axlDRCWaive(t drcs "Pipeline waiver")
  )

  ; Pass 1: all 5 tools chained with shared Option A stem "PIPE1_" and ?outputDir
  r1 = abcImpedanceControlRun()
  r2 = abcArtworkRun(?prefix "PIPE1_" ?outputDir "{pipe_posix}" ?interactive nil)
  r3 = abcArtworkGenRun(?outputDir "{pipe_posix}" ?prefix "PIPE1_" ?interactive nil)
  r4 = abcNcGenRun(?outputDir "{pipe_posix}" ?prefix "PIPE1_" ?interactive nil)
  r5 = abcPnpRun(?outputDir "{pipe_posix}" ?prefix "PIPE1_" ?interactive nil)

  d1 = abcGetLastResult("impedance_control")
  d2 = abcGetLastResult("artwork_setup")
  d3 = abcGetLastResult("artwork_gen")
  d4 = abcGetLastResult("nc_gen")
  d5 = abcGetLastResult("pnp")
  films1 = copy(axlGetParam("artwork")->groupMembers)

  fprintf(p "PASS1_RES\\t%L,%L,%L,%L,%L\\n" r1 r2 r3 r4 r5)
  fprintf(p "PASS1_PROP\\t%L\\n" axlDBGetDesign()->prop->ARTWORK_PREFIX)
  fprintf(p "PASS1_ZCTRL_DIAG\\t%L|%s|%d\\n" d1->ok d1->status d1->details->totalClinesCopied)
  fprintf(p "PASS1_ARTSET_DIAG\\t%L|%s|%s|%d\\n" d2->ok d2->status d2->stem d2->details->filmCount)
  fprintf(p "PASS1_ARTGEN_DIAG\\t%L|%s|%s|%d\\n" d3->ok d3->status d3->stem length(d3->generatedFiles))
  fprintf(p "PASS1_NC_DIAG\\t%L|%s|%s|%d|%d\\n" d4->ok d4->status d4->stem d4->details->drillCount d4->details->routeCount)
  fprintf(p "PASS1_PNP_DIAG\\t%L|%s|%s|%s|%d\\n" d5->ok d5->status d5->stem d5->details->headerDesign length(d5->generatedFiles))

  ; Pass 2: idempotent re-run in same directory relying on persisted ARTWORK_PREFIX ("PIPE1_")
  p2_1 = abcImpedanceControlRun()
  p2_2 = abcArtworkRun(?outputDir "{pipe_posix}" ?interactive nil)
  p2_3 = abcArtworkGenRun(?outputDir "{pipe_posix}" ?interactive nil)
  p2_4 = abcNcGenRun(?outputDir "{pipe_posix}" ?interactive nil)
  p2_5 = abcPnpRun(?outputDir "{pipe_posix}" ?interactive nil)
  films2 = copy(axlGetParam("artwork")->groupMembers)

  fprintf(p "PASS2_RES\\t%L,%L,%L,%L,%L\\n" p2_1 p2_2 p2_3 p2_4 p2_5)
  fprintf(p "FILMS_EQ\\t%L\\n" (films1 == films2))
  fprintf(p "FILM_COUNT\\t%d\\n" length(films2))
  close(p)
)
''',
                encoding="utf-8",
            )

            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "pipeline")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)

            design_name = src_brd.stem
            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(kv.get("PASS1_RES"), "t,t,t,t,t", kv)
            self.assertEqual(kv.get("PASS1_PROP"), '"PIPE1_"', kv)
            self.assertTrue(kv.get("PASS1_ZCTRL_DIAG", "").startswith("t|ok|"), kv)
            self.assertEqual(kv.get("PASS1_ARTSET_DIAG"), "t|ok|PIPE1|32", kv)
            self.assertTrue(kv.get("PASS1_ARTGEN_DIAG", "").startswith("t|"), kv)
            self.assertTrue(kv.get("PASS1_ARTGEN_DIAG", "").endswith("|PIPE1|32"), kv)
            self.assertEqual(kv.get("PASS1_NC_DIAG"), "t|ok|PIPE1|2|1", kv)
            self.assertEqual(kv.get("PASS1_PNP_DIAG"), f"t|ok|PIPE1|{design_name}|3", kv)

            self.assertEqual(kv.get("PASS2_RES"), "t,t,t,t,t", kv)
            self.assertEqual(kv.get("FILMS_EQ"), "t", kv)
            self.assertEqual(kv.get("FILM_COUNT"), "32", kv)

            # Verify Option A outputs and Pass-2 ,1 backups in pipe_out
            for expected_name in (
                "art_param.txt",
                "nc_param.txt",
                "PIPE1_01_TOP.art",
                "PIPE1_Z-CTRL_Z45_L01.art",
                "PIPE1-1-8.drl",
                "PIPE1-1-8-np.drl",
                "PIPE1_1-8_plated.rou",
                "nc_tools_auto.txt",
                "ncroutebits_auto.txt",
                "PIPE1_sm_top.txt",
                "PIPE1_sm_bot.txt",
                "PIPE1_th_top.txt",
            ):
                p = pipe_out / expected_name
                self.assertTrue(p.is_file(), f"Missing pipeline output {p}")
                self.assertGreater(p.stat().st_size, 0, f"Empty pipeline output {p}")

            for bak_name in (
                "PIPE1_01_TOP.art,1",
                "PIPE1-1-8.drl,1",
                "PIPE1_1-8_plated.rou,1",
            ):
                self.assertTrue((pipe_out / bak_name).is_file(), f"Missing Pass-2 backup {bak_name}")

            pnp_cmp = compare_pnp.compare_directories(
                ref_dir,
                pipe_out,
                design_name=design_name,
                file_stem="PIPE1",
                check_format=True,
            )
            self.assertTrue(pnp_cmp.passed, pnp_cmp.format_report())
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] r2r4_pipeline: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()

    def test_partial_rerun_zctrl_preservation_and_zero_csets(self) -> None:
        allegro_exe, src_brd, _, _ = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("partial_zctrl")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            out_dir = tmp_dir / "out_partial"
            report_path = tmp_dir / "partial_report.txt"
            helper_il = tmp_dir / "test_partial_zctrl.il"

            out_posix = _skill_quote(out_dir.as_posix())
            rep_posix = _skill_quote(report_path.as_posix())

            helper_il.write_text(
                f'''
procedure( _tCountZCtrlObjs(lay)
  let( (objs)
    if( !axlIsLayer(lay) then
      0
    else
      axlClearSelSet()
      axlSetFindFilter(
        ?enabled '("NOALL" "TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS")
        ?onButtons '("TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS")
      )
      axlVisibleDesign(nil)
      axlVisibleLayer(lay t)
      axlAddSelectAll()
      objs = axlGetSelSet()
      axlClearSelSet()
      length(objs)
    )
  )
)

let( (p r1 r2 z45Before z45MembersBefore z45MembersAfter z80ObjBefore z80ObjAfter
      z45ObjAfter z80MembersAfter grp obj r3 d3 drcs genOk z45Art z80Art rZero dZero)
  p = outfile("{rep_posix}" "w")
  r1 = abcImpedanceControlRun()
  r2 = abcArtworkRun(?outputDir "{out_posix}" ?interactive nil)

  z45Before = _tCountZCtrlObjs("MANUFACTURING/Z-CTRL_Z45_L01")
  z80ObjBefore = _tCountZCtrlObjs("MANUFACTURING/Z-CTRL_Z80_DIFF_L01")
  z45MembersBefore = copy(axlGetParam("artwork:Z-CTRL_Z45_L01")->groupMembers)

  ; Make Z80_DIFF obsolete while keeping Z45 active: remove PHYSICAL_CONSTRAINT_SET from Z80_DIFF netclasses/groups/nets
  foreach( net axlDBGetDesign()->nets
    when( net && net->prop && net->prop->PHYSICAL_CONSTRAINT_SET == "Z80_DIFF"
      axlDBDeleteProp(net list("PHYSICAL_CONSTRAINT_SET"))
    )
    foreach( grp net->parentGroups
      when( grp && grp->prop && grp->prop->PHYSICAL_CONSTRAINT_SET == "Z80_DIFF"
        axlDBDeleteProp(grp list("PHYSICAL_CONSTRAINT_SET"))
      )
    )
    when( net->bus && net->bus->prop && net->bus->prop->PHYSICAL_CONSTRAINT_SET == "Z80_DIFF"
      axlDBDeleteProp(net->bus list("PHYSICAL_CONSTRAINT_SET"))
    )
    let( (ownNc)
      ownNc = axlNetClassGet(net 'physical t)
      when( ownNc && ownNc->prop && ownNc->prop->PHYSICAL_CONSTRAINT_SET == "Z80_DIFF"
        axlDBDeleteProp(ownNc list("PHYSICAL_CONSTRAINT_SET"))
      )
    )
  )

  ; Partial re-run WITHOUT calling abcArtworkRun() again
  r3 = abcImpedanceControlRun()
  d3 = abcGetLastResult("impedance_control")
  z45MembersAfter = copy(axlGetParam("artwork:Z-CTRL_Z45_L01")->groupMembers)
  z80MembersAfter = copy(axlGetParam("artwork:Z-CTRL_Z80_DIFF_L01")->groupMembers)
  z45ObjAfter = _tCountZCtrlObjs("MANUFACTURING/Z-CTRL_Z45_L01")
  z80ObjAfter = _tCountZCtrlObjs("MANUFACTURING/Z-CTRL_Z80_DIFF_L01")

  fprintf(p "INIT_OK\\t%L,%L\\n" r1 r2)
  fprintf(p "PARTIAL_OK\\t%L|%s|%d|%d\\n" r3 d3->status length(d3->details->undeletableLayers) length(d3->details->deletedLayers))
  fprintf(p "Z45_MEMBERS_EQ\\t%L\\n" (z45MembersBefore == z45MembersAfter))
  fprintf(p "Z45_HAS_LAYER\\t%L\\n" (member("MANUFACTURING/Z-CTRL_Z45_L01" z45MembersAfter) != nil))
  fprintf(p "Z45_CNT\\t%d->%d\\n" z45Before z45ObjAfter)
  fprintf(p "Z80_CNT\\t%d->%d\\n" z80ObjBefore z80ObjAfter)
  fprintf(p "Z80_LAYER_EXISTS\\t%L\\n" axlIsLayer("MANUFACTURING/Z-CTRL_Z80_DIFF_L01"))
  fprintf(p "Z80_STILL_IN_FILM\\t%L\\n" (member("MANUFACTURING/Z-CTRL_Z80_DIFF_L01" z80MembersAfter) != nil))

  ; Generate Gerber .art files after partial re-run without re-running Artwork Setup
  axlDRCUpdate(nil)
  drcs = axlDBGetDesign()->drcs
  when( drcs
    axlDRCWaive(t drcs "Partial rerun test")
  )
  genOk = abcArtworkGenRun(?outputDir "{out_posix}" ?interactive nil)
  z45Art = sprintf(nil "%s/%s_Z-CTRL_Z45_L01.art" "{out_posix}" (if abcGetLastResult("artwork_gen")->stem then abcGetLastResult("artwork_gen")->stem else ""))
  fprintf(p "GEN_OK\\t%L\\n" genOk)
  fprintf(p "Z45_ART_EXISTS\\t%L\\n" isFile(z45Art))
  fprintf(p "Z45_ART_LEN\\t%d\\n" (if isFile(z45Art) then fileLength(z45Art) else 0))

  ; Part B: Strip all remaining ^Z[0-9]+ Physical CSets and verify 0-match clean return
  foreach( net axlDBGetDesign()->nets
    when( net && net->prop && net->prop->PHYSICAL_CONSTRAINT_SET
      axlDBDeleteProp(net list("PHYSICAL_CONSTRAINT_SET"))
    )
    foreach( grp net->parentGroups
      when( grp && grp->prop && grp->prop->PHYSICAL_CONSTRAINT_SET
        axlDBDeleteProp(grp list("PHYSICAL_CONSTRAINT_SET"))
      )
    )
    when( net->bus && net->bus->prop && net->bus->prop->PHYSICAL_CONSTRAINT_SET
      axlDBDeleteProp(net->bus list("PHYSICAL_CONSTRAINT_SET"))
    )
    let( (ownNc)
      ownNc = axlNetClassGet(net 'physical t)
      when( ownNc && ownNc->prop && ownNc->prop->PHYSICAL_CONSTRAINT_SET
        axlDBDeleteProp(ownNc list("PHYSICAL_CONSTRAINT_SET"))
      )
    )
  )
  rZero = abcImpedanceControlRun()
  dZero = abcGetLastResult("impedance_control")
  fprintf(p "ZERO_CSET_RES\\t%L|%d|%d\\n" rZero length(dZero->details->matchedCsets) dZero->details->totalClinesCopied)
  close(p)
)
''',
                encoding="utf-8",
            )

            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "partial_zctrl")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(kv.get("INIT_OK"), "t,t", kv)
            partial_parts = kv.get("PARTIAL_OK", "").split("|")
            self.assertEqual(partial_parts[0], "t", kv)
            z80_before, z80_after = [int(x) for x in kv.get("Z80_CNT", "0->0").split("->")]
            self.assertGreater(z80_before, 0, kv)
            self.assertEqual(z80_after, 0, kv)
            if kv.get("Z80_LAYER_EXISTS") == "t":
                self.assertEqual(partial_parts[1], "warn", kv)
                self.assertGreater(int(partial_parts[2]), 0, kv)
                self.assertEqual(kv.get("Z80_STILL_IN_FILM"), "t", kv)
            else:
                self.assertEqual(partial_parts[1], "ok", kv)
                self.assertGreater(int(partial_parts[3]), 0, kv)
            self.assertEqual(kv.get("Z45_MEMBERS_EQ"), "t", kv)
            self.assertEqual(kv.get("Z45_HAS_LAYER"), "t", kv)
            z45_before, z45_after = [int(x) for x in kv.get("Z45_CNT", "0->0").split("->")]
            self.assertGreater(z45_before, 0, kv)
            self.assertEqual(z45_after, z45_before, kv)
            self.assertEqual(kv.get("GEN_OK"), "t", kv)
            self.assertEqual(kv.get("Z45_ART_EXISTS"), "t", kv)
            self.assertGreater(int(kv.get("Z45_ART_LEN", "0")), 100, kv)
            self.assertEqual(kv.get("ZERO_CSET_RES"), "t|0|0", kv)
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] partial_zctrl: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()

    def test_cli_batch_nogui_and_output_dir_ads_sdart_override(self) -> None:
        allegro_exe, src_brd, ref_dir, overrides = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("cli_outdir")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)

            fake_home = tmp_dir / "fake_home"
            pcbenv_dir = fake_home / "pcbenv"
            pcbenv_dir.mkdir(parents=True)
            custom_logs_dir = tmp_dir / "custom_logs"
            custom_logs_dir.mkdir(parents=True)
            custom_logs_posix = custom_logs_dir.as_posix()
            (pcbenv_dir / "env").write_text(
                f"source $TELENV\nset ads_sdart = should_not_go_here\nset ads_sdlog = {custom_logs_posix}\n",
                encoding="utf-8",
            )

            # Session 1: CLI batch/nogui on failing cases + invalid CLI args (must NOT hang on modals)
            rep1 = tmp_dir / "cli_fail_report.txt"
            scr1 = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                'abc_impedance_control batch',
                'skill let((r) r = abcGetLastResult("impedance_control") axlMsgPut("%s %L" "CLI_Z1:" r->ok))',
                'abc_impedance_control nogui',
                'skill let((r) r = abcGetLastResult("impedance_control") axlMsgPut("%s %L" "CLI_Z2:" r->ok))',
                'abc_impedance_control batch extra1',
                'skill let((r) r = abcGetLastResult("impedance_control") axlMsgPut("%s %L|%s" "CLI_IC_EXTRA:" r->ok r->status))',
                'abc_impedance_control bogus_arg',
                'skill let((r) r = abcGetLastResult("impedance_control") axlMsgPut("%s %L|%s" "CLI_IC_BAD:" r->ok r->status))',
                'abc_artwork_gen batch',
                'skill let((r) r = abcGetLastResult("artwork_gen") axlMsgPut("%s %L|%s" "CLI_AG_FAIL:" r->ok r->status))',
                'abc_pnp_export batch',
                'skill let((r) r = abcGetLastResult("pnp") axlMsgPut("%s %L|%s" "CLI_PNP_FAIL:" r->ok r->status))',
                'abc_artwork_gen bogus_unknown_arg',
                'skill let((r) r = abcGetLastResult("artwork_gen") axlMsgPut("%s %L|%s" "CLI_BAD_ARG:" r->ok r->status))',
                'abc_nc_gen batch - - extra1 extra2',
                'skill let((r) r = abcGetLastResult("nc_gen") axlMsgPut("%s %L|%s" "CLI_NC_TOO_MANY:" r->ok r->status))',
                f'skill let((p) p=outfile("{_skill_quote(rep1.as_posix())}" "w") fprintf(p "DONE\\t1\\n") close(p))',
                "exit",
            ]
            rc1, stdout1, stderr1, jrl1 = _run_allegro_script(
                allegro_exe, brd_copy, tmp_dir, scr1, "cli_fail"
            )
            diag1 = f"rc={rc1}\n--- stdout ---\n{stdout1}\n--- stderr ---\n{stderr1}\n--- jrl ---\n{jrl1[-3000:]}"
            self.assertEqual(rc1, 0, diag1)
            out1 = _non_echo_output(stdout1, jrl1)
            self.assertIn("CLI_Z1: t", out1, diag1)
            self.assertIn("CLI_Z2: t", out1, diag1)
            self.assertIn("CLI_IC_EXTRA: nil|error", out1, diag1)
            self.assertIn("CLI_IC_BAD: nil|error", out1, diag1)
            self.assertIn("CLI_AG_FAIL: nil|error", out1, diag1)
            self.assertIn("CLI_PNP_FAIL: nil|error", out1, diag1)
            self.assertIn("CLI_BAD_ARG: nil|error", out1, diag1)
            self.assertIn("CLI_NC_TOO_MANY: nil|error", out1, diag1)

            # Session 2: Prepare board + set HOME/pcbenv/env with ads_sdart & ads_sdlog + boolean t ads_sdart,
            # then run default (<brd_dir>/output), relative, and absolute outputDirs via CLI batch
            abs_out = tmp_dir / "abs_out_dir"
            rel_out = tmp_dir / "rel_out_dir"
            rep2 = tmp_dir / "cli_outdir_report.txt"
            helper_il = tmp_dir / "test_cli_outdir.il"
            ovr_il = "\n  ".join(self._pnp_override_il(overrides))
            helper_il.write_text(
                f'''
let( (p design drcs origHome)
  {ovr_il}
  axlDRCUpdate(nil)
  design = axlDBGetDesign()
  drcs = design->drcs
  when( drcs
    axlDRCWaive(t drcs "CLI outdir test")
  )
  origHome = getShellEnvVar("HOME")
  setShellEnvVar("HOME" "{_skill_quote(fake_home.as_posix())}")
  axlSetVariable("ads_sdlog" "{_skill_quote(custom_logs_posix)}")
  axlSetVariable("ads_sdart" t)
  p = outfile("{_skill_quote(rep2.as_posix())}" "w")
  fprintf(p "ENV_BOOL_T\\t%L\\n" _abcGetEnvString("ads_sdart"))
  fprintf(p "DEF_STEM\\t%s\\n" _abcResolveBaseStem(nil design))
  fprintf(p "ORIG_HOME_SAVED\\t%s\\n" (if stringp(origHome) then origHome else ""))
  close(p)
)
''',
                encoding="utf-8",
            )
            scr2 = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                'abc_artwork_setup batch',
                'skill let((r) r=abcGetLastResult("artwork_setup") axlMsgPut("%s %L|%s" "DEF_AS:" r->ok r->outputDir))',
                'abc_artwork_gen batch',
                'skill let((r) r=abcGetLastResult("artwork_gen") axlMsgPut("%s %L|%s|%s" "DEF_AG:" r->ok r->outputDir r->details->logPath))',
                'abc_nc_gen batch',
                'skill let((r) r=abcGetLastResult("nc_gen") axlMsgPut("%s %L|%s|%s" "DEF_NC:" r->ok r->outputDir r->details->drillLogPath))',
                'abc_pnp_export batch',
                'skill let((r) r=abcGetLastResult("pnp") axlMsgPut("%s %L|%s" "DEF_PNP:" r->ok r->outputDir))',
                'abc_artwork_setup nogui rel_out_dir REL_',
                'abc_artwork_gen nogui rel_out_dir REL_',
                'abc_nc_gen nogui rel_out_dir REL_',
                'abc_pnp_export nogui rel_out_dir REL_',
                f'abc_artwork_setup batch "{_skill_quote(abs_out.as_posix())}" ABS_',
                f'abc_artwork_gen batch "{_skill_quote(abs_out.as_posix())}" ABS_',
                f'abc_nc_gen batch "{_skill_quote(abs_out.as_posix())}" ABS_',
                f'abc_pnp_export batch "{_skill_quote(abs_out.as_posix())}" ABS_',
                'abc_artwork_setup batch - ""',
                'skill let((r) r=abcGetLastResult("artwork_setup") axlMsgPut("%s %L|%s|%s|%L" "CLI_AS_CLEAR_PFX:" r->ok r->status r->outputDir axlDBGetDesign()->prop->ARTWORK_PREFIX))',
                "exit",
            ]
            rc2, stdout2, stderr2, jrl2 = _run_allegro_script(
                allegro_exe, brd_copy, tmp_dir, scr2, "cli_outdir"
            )
            diag2 = f"rc={rc2}\n--- stdout ---\n{stdout2}\n--- stderr ---\n{stderr2}\n--- jrl ---\n{jrl2[-3500:]}"
            self.assertEqual(rc2, 0, diag2)
            out2 = _non_echo_output(stdout2, jrl2)

            kv2 = dict(line.split("\t", 1) for line in rep2.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(kv2.get("ENV_BOOL_T"), "nil", kv2)

            # ads_sdart ("should_not_go_here") must NOT be created
            self.assertFalse((tmp_dir / "should_not_go_here").exists(), "ads_sdart override failed!")
            default_out = tmp_dir / "output"
            self.assertIn(f"DEF_AS: t|{default_out.as_posix()}", out2, diag2)
            self.assertIn(f"DEF_AG: t|{default_out.as_posix()}|", out2, diag2)
            self.assertIn(f"DEF_NC: t|{default_out.as_posix()}|", out2, diag2)
            self.assertIn(f"DEF_PNP: t|{default_out.as_posix()}", out2, diag2)
            self.assertIn(f"CLI_AS_CLEAR_PFX: t|ok|{default_out.as_posix()}|nil", out2, diag2)
            self.assertIn("custom_logs/photoplot.log", out2, diag2)
            self.assertIn("custom_logs/ncdrill.log", out2, diag2)
            self.assertTrue((custom_logs_dir / "photoplot.log").is_file(), diag2)
            self.assertTrue((custom_logs_dir / "ncdrill.log").is_file(), diag2)

            def_stem = kv2.get("DEF_STEM", "")
            self.assertTrue(def_stem, kv2)
            design_name = src_brd.stem
            for fn in (f"{def_stem}_01_TOP.art", f"{def_stem}-1-8.drl", f"{def_stem}_1-8_plated.rou", f"{def_stem}_sm_top.txt"):
                self.assertTrue((default_out / fn).is_file(), f"Missing default output {fn}")
            for fn in ("REL_01_TOP.art", "REL-1-8.drl", "REL_1-8_plated.rou", "REL_sm_top.txt"):
                self.assertTrue((rel_out / fn).is_file(), f"Missing relative output {fn}")
            for fn in ("ABS_01_TOP.art", "ABS-1-8.drl", "ABS_1-8_plated.rou", "ABS_sm_top.txt"):
                self.assertTrue((abs_out / fn).is_file(), f"Missing absolute output {fn}")

            pnp_abs_cmp = compare_pnp.compare_directories(
                ref_dir,
                abs_out,
                design_name=design_name,
                file_stem="ABS",
                check_format=True,
            )
            self.assertTrue(pnp_abs_cmp.passed, pnp_abs_cmp.format_report())
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] cli_outdir: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()

    def test_option_a_prefix_matrix_and_special_chars(self) -> None:
        allegro_exe, src_brd, _, overrides = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("pfx_matrix")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "pfx_matrix_report.txt"
            helper_il = tmp_dir / "test_pfx_matrix.il"
            ovr_il = "\n  ".join(self._pnp_override_il(overrides))

            out_unset = tmp_dir / "out_unset"
            out_rev2 = tmp_dir / "out_rev2"
            out_dot = tmp_dir / "out_dot"
            out_pct = tmp_dir / "out_pct"

            helper_il.write_text(
                f'''
let( (p design drcs
      u1 u2 u3 u4
      rA rB rC rD rE rF
      q1 q2 q3 q4
      d1 d2 d3
      p1 p2 p3 p4)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  {ovr_il}
  axlDRCUpdate(nil)
  design = axlDBGetDesign()
  drcs = design->drcs
  when( drcs
    axlDRCWaive(t drcs "Prefix matrix test")
  )

  ; 1. Clear ARTWORK_PREFIX (and populate default <brd_dir>/output/art_param.txt) -> omitted prefix uses <designName>
  u1 = abcArtworkRun(?prefix "" ?interactive nil)
  u2 = abcArtworkGenRun(?outputDir "{_skill_quote(out_unset.as_posix())}" ?interactive nil)
  u3 = abcNcGenRun(?outputDir "{_skill_quote(out_unset.as_posix())}" ?interactive nil)
  u4 = abcPnpRun(?outputDir "{_skill_quote(out_unset.as_posix())}" ?interactive nil)
  fprintf(p "UNSET\\t%L,%L,%L,%L\\n" u1 u2 u3 u4)

  ; 2. Normalization of REV2, REV2_, REV2- -> "REV2"
  rA = abcArtworkGenRun(?outputDir "{_skill_quote(out_rev2.as_posix())}" ?prefix "REV2" ?interactive nil)
  rB = abcNcGenRun(?outputDir "{_skill_quote(out_rev2.as_posix())}" ?prefix "REV2_" ?interactive nil)
  rC = abcPnpRun(?outputDir "{_skill_quote(out_rev2.as_posix())}" ?prefix "REV2-" ?interactive nil)
  fprintf(p "REV2_NORM\\t%L,%L,%L\\n" rA rB rC)

  ; 3. Double-quote rejected cleanly across all 4 output tools
  q1 = abcArtworkRun(?prefix "BAD\\"PFX" ?outputDir "{_skill_quote(out_rev2.as_posix())}" ?interactive nil)
  q2 = abcArtworkGenRun(?prefix "BAD\\"PFX" ?outputDir "{_skill_quote(out_rev2.as_posix())}" ?interactive nil)
  q3 = abcNcGenRun(?prefix "BAD\\"PFX" ?outputDir "{_skill_quote(out_rev2.as_posix())}" ?interactive nil)
  q4 = abcPnpRun(?prefix "BAD\\"PFX" ?outputDir "{_skill_quote(out_rev2.as_posix())}" ?interactive nil)
  fprintf(p "QUOTE_REJ\\t%L,%L,%L,%L\\n" q1 q2 q3 q4)

  ; 4. Dot in stem ("REV1.2") safe for nctape .drl extension + ncroute + artwork + pnp
  d1 = abcArtworkGenRun(?prefix "REV1.2" ?outputDir "{_skill_quote(out_dot.as_posix())}" ?interactive nil)
  d2 = abcNcGenRun(?prefix "REV1.2" ?outputDir "{_skill_quote(out_dot.as_posix())}" ?interactive nil)
  d3 = abcPnpRun(?prefix "REV1.2" ?outputDir "{_skill_quote(out_dot.as_posix())}" ?interactive nil)
  fprintf(p "DOT_RES\\t%L,%L,%L\\n" d1 d2 d3)

  ; 5. Percent in stem ("100%TEST"): rejected in Artwork Setup, safe in Gen/NC/PnP
  p1 = abcArtworkRun(?prefix "100%TEST" ?outputDir "{_skill_quote(out_pct.as_posix())}" ?interactive nil)
  p2 = abcArtworkGenRun(?prefix "100%TEST" ?outputDir "{_skill_quote(out_pct.as_posix())}" ?interactive nil)
  p3 = abcNcGenRun(?prefix "100%TEST" ?outputDir "{_skill_quote(out_pct.as_posix())}" ?interactive nil)
  p4 = abcPnpRun(?prefix "100%TEST" ?outputDir "{_skill_quote(out_pct.as_posix())}" ?interactive nil)
  fprintf(p "PCT_RES\\t%L,%L,%L,%L\\n" p1 p2 p3 p4)
  close(p)
)
''',
                encoding="utf-8",
            )
            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "pfx_matrix")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(kv.get("UNSET"), "t,t,t,t", kv)
            self.assertEqual(kv.get("REV2_NORM"), "t,t,t", kv)
            self.assertEqual(kv.get("QUOTE_REJ"), "nil,nil,nil,nil", kv)
            self.assertEqual(kv.get("DOT_RES"), "t,t,t", kv)
            self.assertEqual(kv.get("PCT_RES"), "nil,t,t,t", kv)

            design_name = src_brd.stem
            for fn in (
                f"{design_name}_01_TOP.art",
                f"{design_name}-1-8.drl",
                f"{design_name}_1-8_plated.rou",
                f"{design_name}_sm_top.txt",
            ):
                self.assertTrue((out_unset / fn).is_file(), f"Missing unset-prefix file: {fn}")

            for fn in ("REV2_01_TOP.art", "REV2-1-8.drl", "REV2_1-8_plated.rou", "REV2_sm_top.txt"):
                self.assertTrue((out_rev2 / fn).is_file(), f"Missing REV2 normalized file: {fn}")

            for fn in ("REV1.2_01_TOP.art", "REV1.2-1-8.drl", "REV1.2-1-8-np.drl", "REV1.2_1-8_plated.rou", "REV1.2_sm_top.txt"):
                self.assertTrue((out_dot / fn).is_file(), f"Missing dot-safe file: {fn}")

            for fn in ("100%TEST_01_TOP.art", "100%TEST-1-8.drl", "100%TEST-1-8-np.drl", "100%TEST_1-8_plated.rou", "100%TEST_sm_top.txt"):
                self.assertTrue((out_pct / fn).is_file(), f"Missing percent-safe file: {fn}")

            pct_pnp_head = (out_pct / "100%TEST_sm_top.txt").read_text(encoding="utf-8")
            self.assertIn(f'* Design name is: "{design_name}"', pct_pnp_head)
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] pfx_matrix: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()

    def test_slotless_nc_route_failures_diagnostics_and_pnp_edges(self) -> None:
        allegro_exe, src_brd, _, overrides = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("slotless_diag")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "slotless_diag_report.txt"
            menu_dump_path = tmp_dir / "menu_dump.men"
            helper_il = tmp_dir / "test_slotless_diag.il"

            out_no_param = tmp_dir / "out_no_param"
            out_stale_art = tmp_dir / "out_stale_art"
            out_stale_nc = tmp_dir / "out_stale_nc"
            out_upper_ext = tmp_dir / "out_upper_ext"
            out_slotless_both = tmp_dir / "out_slotless_both"
            out_slotless_route = tmp_dir / "out_slotless_route"
            out_routepath = tmp_dir / "out_routepath"
            out_routepath_pct = tmp_dir / "out_routepath_pct"
            out_pnp_edge = tmp_dir / "out_pnp_edge"

            out_stale_art.mkdir(parents=True)
            out_stale_nc.mkdir(parents=True)

            ovr_il = "\n  ".join(self._pnp_override_il(overrides))
            helper_il.write_text(
                f'''
let( (p design defStem sp drcs menuFlat menuIns1 menuIns2 menuFindPnp menuFindNc
      rNoParam dNoParam rSetupClean rStaleArt dStaleArt
      rStaleNc dStaleNc ncDetKeysOk origExtDrill rUpperExt dUpperExt
      comp sym pin hasSlot delComps delSyms hasSlotsAfter hasRoutePathAfter
      rSlotBoth dSlotBoth rSlotOnly dSlotOnly rRoutePath dRoutePath rRoutePathPct dRoutePathPct
      sampleRef sampleRef2 rPnpBadMode dPnpBadMode rPnp1 dPnp1 ex1 c1 rPnp2 dPnp2 ex2 rPnp3 dPnp3 c3 xyNilRes dNameRes)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  design = axlDBGetDesign()
  defStem = _abcResolveBaseStem(nil design)
  fprintf(p "DEF_STEM\\t%s\\n" defStem)
  sp = outfile(sprintf(nil "%s/%s_01_TOP.art" "{_skill_quote(out_stale_art.as_posix())}" defStem) "w")
  when( sp fprintf(sp "STALE_ART\\n") close(sp) )
  sp = outfile(sprintf(nil "%s/%s-1-8.drl" "{_skill_quote(out_stale_nc.as_posix())}" defStem) "w")
  when( sp fprintf(sp "STALE_DRL\\n") close(sp) )
  sp = outfile(sprintf(nil "%s/%s_1-8_plated.rou" "{_skill_quote(out_stale_nc.as_posix())}" defStem) "w")
  when( sp fprintf(sp "KEEP_ROU\\n") close(sp) )

  ; 0. Live SKILL check: _abConsultMenuList must be flat, insertable, and idempotent
  menuFlat = (car(_abConsultMenuList) == '(popup "AB-Consult") &&
              cadr(_abConsultMenuList) == '(popup "Output") &&
              forall(elem _abConsultMenuList (atom(elem) || !listp(car(elem)))))
  fprintf(p "MENU_FLAT\\t%L\\n" menuFlat)
  menuIns1 = abConsultInsertMenu()
  menuIns2 = abConsultInsertMenu()
  menuFindPnp = fixp(axlUIMenuFind(nil "abc_pnp_export"))
  menuFindNc = fixp(axlUIMenuFind(nil "abc_nc_gen"))
  axlUIMenuDump("{_skill_quote(menu_dump_path.as_posix())}")
  fprintf(p "MENU_INSERT\\t%L|%L|%L|%L\\n" menuIns1 menuIns2 menuFindPnp menuFindNc)

  ; 1. Missing art_param.txt failure + diagnostic check
  rNoParam = abcArtworkGenRun(?outputDir "{_skill_quote(out_no_param.as_posix())}" ?interactive nil)
  dNoParam = abcGetLastResult("artwork_gen")
  fprintf(p "NO_PARAM\\t%L|%s|%d|%L\\n" rNoParam dNoParam->status length(dNoParam->errors) dNoParam->generatedFiles)

  ; 2. Post-preflight stale .art protection (pre-flight clean board: setup + DRC update/waive)
  rSetupClean = abcArtworkRun(?outputDir "{_skill_quote(out_stale_art.as_posix())}" ?interactive nil)
  axlDRCUpdate(nil)
  design = axlDBGetDesign()
  drcs = design->drcs
  when( drcs
    axlDRCWaive(t drcs "Stale art test waiver")
  )
  rStaleArt = abcArtworkGenRun(?outputDir "{_skill_quote(out_stale_art.as_posix())}" ?interactive nil)
  dStaleArt = abcGetLastResult("artwork_gen")
  fprintf(p "STALE_ART\\t%L|%L|%s|%d\\n" rSetupClean rStaleArt dStaleArt->status length(dStaleArt->generatedFiles))

  ; 3. Stale .drl must NOT mask nctape failure (formatInt=2) & pre-existing .rou MUST be preserved
  rStaleNc = abcNcGenRun(?formatInt 2 ?formatDec 4 ?outputDir "{_skill_quote(out_stale_nc.as_posix())}" ?runDrill t ?runRoute t ?interactive nil)
  dStaleNc = abcGetLastResult("nc_gen")
  ncDetKeysOk = (dStaleNc->details &&
                 memq('drillFiles dStaleNc->details) &&
                 memq('routeFiles dStaleNc->details) &&
                 memq('toolFiles dStaleNc->details) &&
                 null(dStaleNc->details->drillFiles) &&
                 null(dStaleNc->details->routeFiles) &&
                 null(dStaleNc->details->toolFiles))
  fprintf(p "STALE_NC\\t%L|%s|%d|%L|%L\\n" rStaleNc dStaleNc->status length(dStaleNc->errors) dStaleNc->generatedFiles (if ncDetKeysOk then t else nil))

  ; 3b. Uppercase ext_drill = "DRL" regression check
  origExtDrill = axlGetVariable("ext_drill")
  unwindProtect(
    progn(
      axlSetVariable("ext_drill" "DRL")
      rUpperExt = abcNcGenRun(?outputDir "{_skill_quote(out_upper_ext.as_posix())}" ?runDrill t ?runRoute nil ?interactive nil)
      dUpperExt = abcGetLastResult("nc_gen")
    )
    if( stringp(origExtDrill) then
      axlSetVariable("ext_drill" origExtDrill)
    else
      axlSetVariable("ext_drill" nil)
    )
  )
  fprintf(p "UPPER_EXT_DRILL\\t%L|%s|%d|%d\\n"
    rUpperExt dUpperExt->status dUpperExt->details->drillCount length(dUpperExt->details->drillFiles))

  ; 4. PnP edge cases: invalid originMode, axlDBRefreshId(nil), unplaced component exclusion, decoupled stem vs header
  ; Note: SPB 23.1 DB rejects duplicate comp->name and always sets axlCurrentDesign()/sym->xy on valid symbols.
  rPnpBadMode = abcPnpRun(?outputDir "{_skill_quote(out_pnp_edge.as_posix())}" ?originMode 'badMode ?interactive nil)
  dPnpBadMode = abcGetLastResult("pnp")
  fprintf(p "PNP_BAD_MODE\\t%L|%s\\n" rPnpBadMode dPnpBadMode->status)

  {ovr_il}
  sampleRef = nil
  sampleRef2 = nil
  foreach( comp design->components
    when( comp && comp->symbol && !comp->symbol->isMirrored && stringp(comp->name) && comp->name != ""
      let( (clsRes)
        clsRes = _abcPnpClassifyByPins(comp->symbol)
        when( car(clsRes) == "SM" && null(_abcPnpResolvePropType(comp comp->symbol))
          cond(
            (!sampleRef sampleRef = comp->name)
            (!sampleRef2 sampleRef2 = comp)
          )
        )
      )
    )
  )
  rPnp1 = abcPnpRun(?outputDir "{_skill_quote(out_pnp_edge.as_posix())}" ?prefix "EDGE_STEM_" ?interactive nil)
  dPnp1 = abcGetLastResult("pnp")
  ex1 = dPnp1->details->excludedCount
  c1 = dPnp1->details->rowCounts->sm_top

  when( sampleRef
    abcPnpSetPnpTypeByRefdes(sampleRef "NONE")
  )
  rPnp2 = abcPnpRun(?outputDir "{_skill_quote(out_pnp_edge.as_posix())}" ?prefix "EDGE_STEM_" ?interactive nil)
  dPnp2 = abcGetLastResult("pnp")
  ex2 = dPnp2->details->excludedCount

  ; Unplace sampleRef2 in-session and confirm abcPnpRun() refreshes DB and skips comp->symbol == nil cleanly
  when( sampleRef2
    axlDBDeleteProp(sampleRef2 list("FIXED"))
    when( sampleRef2->symbol
      axlDBDeleteProp(sampleRef2->symbol list("FIXED"))
      axlDeleteObject(sampleRef2->symbol)
    )
  )
  rPnp3 = abcPnpRun(?outputDir "{_skill_quote(out_pnp_edge.as_posix())}" ?prefix "EDGE_STEM_" ?interactive nil)
  dPnp3 = abcGetLastResult("pnp")
  c3 = dPnp3->details->rowCounts->sm_top

  xyNilRes = _abcPnpGetOriginXY(list(nil 'xy nil) 'symbol)
  dNameRes = _abcGetDesignName()
  fprintf(p "PNP_EDGE\\t%L,%L,%L|%s|%s|%d->%d|%d->%d|%L|%s\\n"
    rPnp1 rPnp2 rPnp3 dPnp1->stem dPnp1->details->headerDesign ex1 ex2 c1 c3 xyNilRes dNameRes)
  fprintf(p "PNP_SAMPLE_REF\\t%s\\n" (if sampleRef then sampleRef else ""))

  ; 5. Strip all slot-bearing symbols/vias & NCROUTE_PATH -> slotless NC route test
  delComps = nil
  foreach( comp design->components
    sym = comp->symbol
    when( sym && sym->pins
      hasSlot = nil
      foreach( pin sym->pins
        when( _abcNcPinOrViaHasSlot(pin)
          hasSlot = t
        )
      )
      when( hasSlot
        delComps = cons(comp delComps)
      )
    )
  )
  foreach( comp delComps
    axlDBDeleteProp(comp list("FIXED"))
    when( comp->symbol
      axlDBDeleteProp(comp->symbol list("FIXED"))
      axlDeleteObject(comp->symbol)
    )
  )
  delSyms = nil
  foreach( sym design->symbols
    when( sym && sym->pins
      hasSlot = nil
      foreach( pin sym->pins
        when( _abcNcPinOrViaHasSlot(pin)
          hasSlot = t
        )
      )
      when( hasSlot
        delSyms = cons(sym delSyms)
      )
    )
  )
  foreach( sym delSyms
    axlDBDeleteProp(sym list("FIXED"))
    axlDeleteObject(sym)
  )
  axlDBRefreshId(nil)
  hasSlotsAfter = _abcNcBoardHasSlotsOrRoutePaths(axlDBGetDesign())
  fprintf(p "HAS_SLOTS_AFTER\\t%L\\n" hasSlotsAfter)

  rSlotBoth = abcNcGenRun(?outputDir "{_skill_quote(out_slotless_both.as_posix())}" ?runDrill t ?runRoute t ?interactive nil)
  dSlotBoth = abcGetLastResult("nc_gen")
  fprintf(p "SLOTLESS_BOTH\\t%L|%s|%L|%d|%d\\n"
    rSlotBoth dSlotBoth->status dSlotBoth->details->slotless dSlotBoth->details->drillCount dSlotBoth->details->routeCount)

  rSlotOnly = abcNcGenRun(?outputDir "{_skill_quote(out_slotless_route.as_posix())}" ?runDrill nil ?runRoute t ?interactive nil)
  dSlotOnly = abcGetLastResult("nc_gen")
  fprintf(p "SLOTLESS_ROUTE\\t%L|%s|%L|%d|%d\\n"
    rSlotOnly dSlotOnly->status dSlotOnly->details->slotless dSlotOnly->details->drillCount dSlotOnly->details->routeCount)

  ; 6. NCROUTE_PATH-only board (<stem>_1-8.rou without _<type> suffix) + %-prefix rename
  axlDBCreateLine(list(list(10.0 10.0) list(20.0 10.0)) 1.0 "BOARD GEOMETRY/NCROUTE_PATH")
  axlDBRefreshId(nil)
  hasRoutePathAfter = _abcNcBoardHasSlotsOrRoutePaths(axlDBGetDesign())
  fprintf(p "HAS_ROUTEPATH_AFTER\\t%L\\n" hasRoutePathAfter)

  rRoutePath = abcNcGenRun(?outputDir "{_skill_quote(out_routepath.as_posix())}" ?runDrill nil ?runRoute t ?interactive nil)
  dRoutePath = abcGetLastResult("nc_gen")
  fprintf(p "ROUTEPATH_ONLY\\t%L|%s|%L|%d|%s\\n"
    rRoutePath dRoutePath->status dRoutePath->details->slotless dRoutePath->details->routeCount
    (if dRoutePath->details->routeFiles then buildString(dRoutePath->details->routeFiles ",") else ""))

  rRoutePathPct = abcNcGenRun(?outputDir "{_skill_quote(out_routepath_pct.as_posix())}" ?prefix "50%RP" ?runDrill nil ?runRoute t ?interactive nil)
  dRoutePathPct = abcGetLastResult("nc_gen")
  fprintf(p "ROUTEPATH_PCT\\t%L|%s|%d|%s\\n"
    rRoutePathPct dRoutePathPct->status dRoutePathPct->details->routeCount
    (if dRoutePathPct->details->routeFiles then buildString(dRoutePathPct->details->routeFiles ",") else ""))
  close(p)
)
''',
                encoding="utf-8",
            )
            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "slotless_diag")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(kv.get("MENU_FLAT"), "t", kv)
            self.assertEqual(kv.get("MENU_INSERT"), "t|t|t|t", kv)
            self.assertTrue(menu_dump_path.is_file(), f"Missing menu dump at {menu_dump_path}")
            menu_dump_text = menu_dump_path.read_text(encoding="utf-8", errors="replace")
            self.assertEqual(menu_dump_text.count('POPUP "AB-Consult"'), 1, menu_dump_text)
            ab_idx = menu_dump_text.find('POPUP "AB-Consult"')
            out_idx = menu_dump_text.find('POPUP "Output"', ab_idx)
            help_idx = menu_dump_text.find('POPUP "&Help"', ab_idx)
            self.assertGreater(out_idx, ab_idx)
            if help_idx != -1:
                self.assertLess(out_idx, help_idx)
                ab_block = menu_dump_text[ab_idx:help_idx]
            else:
                ab_block = menu_dump_text[ab_idx:]
            for cmd in (
                "abc_pnp_export",
                "abc_artwork_setup",
                "abc_impedance_control",
                "abc_artwork_gen",
                "abc_nc_gen",
                "abc_nc_legend",
                "abc_ipc356_gen",
                "abc_assembly_pdf",
            ):
                self.assertIn(f'"{cmd}"', ab_block)
            def_stem = kv.get("DEF_STEM", "")
            self.assertTrue(def_stem, kv)
            design_name = src_brd.stem
            self.assertEqual(kv.get("NO_PARAM", "").split("|")[:2], ["nil", "error"], kv)
            self.assertEqual(kv.get("NO_PARAM", "").split("|")[3], "nil", kv)
            self.assertIn(kv.get("STALE_ART"), ("t|t|ok|20", "t|t|warn|20"), kv)
            fresh_art = (out_stale_art / f"{def_stem}_01_TOP.art").read_text(encoding="utf-8", errors="replace")
            self.assertIn("%FSLAX35Y35*MOMM*%", fresh_art)
            self.assertNotIn("STALE_ART", fresh_art)
            self.assertEqual((out_stale_art / f"{def_stem}_01_TOP.art,1").read_text(encoding="utf-8"), "STALE_ART\n")

            self.assertEqual(kv.get("STALE_NC", "").split("|")[:2], ["nil", "error"], kv)
            self.assertEqual(kv.get("STALE_NC", "").split("|")[3:], ["nil", "t"], kv)
            self.assertEqual((out_stale_nc / f"{def_stem}-1-8.drl").read_text(encoding="utf-8"), "STALE_DRL\n")
            self.assertEqual((out_stale_nc / f"{def_stem}_1-8_plated.rou").read_text(encoding="utf-8"), "KEEP_ROU\n")
            self.assertEqual(list(out_stale_nc.glob("__abc_rou_prev_*.tmp")), [])

            self.assertEqual(kv.get("UPPER_EXT_DRILL"), "t|ok|2|2", kv)
            self.assertTrue((out_upper_ext / f"{def_stem}-1-8.drl").is_file())
            self.assertTrue((out_upper_ext / f"{def_stem}-1-8-np.drl").is_file())

            self.assertEqual(kv.get("PNP_BAD_MODE"), "nil|error", kv)
            pnp_parts = kv.get("PNP_EDGE", "").split("|")
            self.assertEqual(pnp_parts[0], "t,t,t", kv)
            self.assertEqual(pnp_parts[1], "EDGE_STEM", kv)
            self.assertEqual(pnp_parts[2], design_name, kv)
            self.assertEqual(pnp_parts[3], "0->1", kv)
            c1_str, c3_str = pnp_parts[4].split("->")
            self.assertEqual(int(c3_str), int(c1_str) - 2, kv)
            self.assertEqual(pnp_parts[5], "nil", kv)
            self.assertEqual(pnp_parts[6], design_name, kv)

            sample_ref = kv.get("PNP_SAMPLE_REF", "")
            self.assertTrue(sample_ref, kv)
            edge_sm_top = (out_pnp_edge / "EDGE_STEM_sm_top.txt").read_text(encoding="utf-8")
            self.assertIn(f'* Design name is: "{design_name}"', edge_sm_top)
            self.assertNotRegex(edge_sm_top, rf"(?m)^{re.escape(sample_ref)}\s+")

            self.assertEqual(kv.get("HAS_SLOTS_AFTER"), "nil", kv)
            self.assertEqual(kv.get("SLOTLESS_BOTH"), "t|warn|t|2|0", kv)
            self.assertEqual(kv.get("SLOTLESS_ROUTE"), "t|warn|t|0|0", kv)
            self.assertEqual(list(out_slotless_route.glob("*.rou")), [], "Expected 0 .rou files on slotless board")

            self.assertEqual(kv.get("HAS_ROUTEPATH_AFTER"), "t", kv)
            self.assertEqual(kv.get("ROUTEPATH_ONLY"), f"t|ok|nil|1|{def_stem}_1-8.rou", kv)
            self.assertTrue((out_routepath / f"{def_stem}_1-8.rou").is_file())
            self.assertGreater((out_routepath / f"{def_stem}_1-8.rou").stat().st_size, 0)
            self.assertEqual(kv.get("ROUTEPATH_PCT"), "t|ok|1|50%RP_1-8.rou", kv)
            self.assertTrue((out_routepath_pct / "50%RP_1-8.rou").is_file())
            self.assertGreater((out_routepath_pct / "50%RP_1-8.rou").stat().st_size, 0)
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] slotless_diag: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()


class TestNcLegendWiring(unittest.TestCase):
    def test_package_and_menu_wiring(self) -> None:
        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        self.assertIn("tools/abc_nc_legend.il", init_text)
        self.assertIn('"Prepare Drill / Route Legend"', menu_text)
        self.assertIn('"abc_nc_legend"', menu_text)
        self.assertNotIn("Drill & Route Legend", menu_text)

    def test_nc_legend_tool_exports_and_locked_settings(self) -> None:
        src = (REPO_ROOT / "tools" / "abc_nc_legend.il").read_text(encoding="utf-8")
        for token in (
            "procedure( abcNcLegendRun(",
            "procedure( abcNcLegendCmd(",
            'axlCmdRegister("abc_nc_legend"',
            'DRILL CHART: $lay_nams$',
            'BACKDRILL: $lay_nams$',
            'COUNTERBORE/COUNTERSINK: $lay_nams$',
            "FORM nc_drilllegend ascending YES",
            "FORM nc_drilllegend platedf YES",
            "FORM nc_drilllegend layer_pair_legends YES",
            "FORM nc_drilllegend backdrill_legends YES",
            "FORM nc_drilllegend counter_legends YES",
            "FORM nc_drilllegend cavity_legends NO",
            "FORM nc_drilllegend tolerance_drill YES",
            "FORM nc_drilllegend tolerance_travel YES",
            "FORM nc_drilllegend tool_size NO",
            "FORM nc_drilllegend rotation YES",
            "FORM nc_drilllegend non_standard YES",
            "FORM nc_drilllegend total_drill NO",
            "FORM nc_drilllegend separate_slot YES",
            "FORM nc_drilllegend suppress_tolerance YES",
            "FORM nc_drilllegend suppress_toolsize YES",
            "FORM nc_drilllegend suppress_rotation YES",
            '_abcRecordLastResult("nc_legend"',
        ):
            self.assertIn(token, src, f"Missing expected token in tools/abc_nc_legend.il: {token}")
        self.assertNotIn("axlSaveDesign", src)


class TestAllegroNcLegendFixtures(unittest.TestCase):
    def _skip_unless_ready(self) -> Tuple[str, pathlib.Path]:
        if _CONFIG.unit_only:
            self.skipTest("--unit-only specified")
        allegro_exe = resolve_allegro_exe(_CONFIG.allegro_exe)
        if not allegro_exe:
            self.skipTest("Allegro executable not found (pass --allegro or set ALLEGRO_EXE)")
        src_brd = _discover_primary_brd()
        if src_brd is None or not src_brd.is_file():
            self.skipTest("No local fixture .brd found under tests/fixtures")
        return allegro_exe, src_brd

    def _make_temp_dir(self, tag: str) -> Tuple[Optional[tempfile.TemporaryDirectory[str]], pathlib.Path]:
        if _CONFIG.keep_temp:
            return None, pathlib.Path(tempfile.mkdtemp(prefix=f"abc_ncleg_{tag}_"))
        mgr = tempfile.TemporaryDirectory(prefix=f"abc_ncleg_{tag}_")
        return mgr, pathlib.Path(mgr.name)

    def test_nc_legend_slotted_rerun_template_cli_and_artwork(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("slotted")
        other_mgr, other_cwd = self._make_temp_dir("othercwd")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            art_out = tmp_dir / "art_out"
            report_path = tmp_dir / "ncleg_report.txt"
            helper_il = tmp_dir / "test_ncleg_slotted.il"
            brd_dlt = tmp_dir / "drill_legend.dlt"
            explicit_dlt = tmp_dir / "custom_explicit.dlt"
            cds_root = pathlib.Path(allegro_exe).resolve().parents[2]
            default_dlt = cds_root / "share" / "pcb" / "text" / "nclegend" / "default-mm.dlt"
            self.assertTrue(default_dlt.is_file(), f"Missing Cadence default-mm.dlt: {default_dlt}")
            shutil.copy2(default_dlt, explicit_dlt)

            helper_il.write_text(
                f'''
procedure( _tCleanNcLegends()
  let( (mfg lay)
    mfg = axlGetParam("paramLayerGroup:MANUFACTURING")
    when( mfg && mfg->groupMembers
      foreach( m copy(mfg->groupMembers)
        when( pcreMatchp("^NCLEGEND" upperCase(m))
          lay = strcat("MANUFACTURING/" m)
          axlVisibleDesign(nil)
          axlVisibleLayer(lay t)
          axlClearSelSet()
          axlSetFindFilter(?enabled '("NOALL" "TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS") ?onButtons '("NOALL" "TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS"))
          axlAddSelectAll()
          when( axlGetSelSet() axlDeleteObject(axlGetSelSet()) )
          axlClearSelSet()
          axlDeleteObject(axlLayerGet(lay))
        )
      )
    )
    axlDBRefreshId(nil)
  )
)

procedure( _tGetLegendGroupBoxes()
  let( (out g)
    out = nil
    foreach( g axlDBGetDesign()->groups
      when( g && g->type == "DB_DRILL_LEGEND"
        out = cons(sprintf(nil "%s=%L:%d" g->name g->bBox length(g->groupMembers)) out)
      )
    )
    buildString(_abcSortNat(out) ";")
  )
)

procedure( _tFindTitleText(lay)
  let( (found texts tx)
    found = nil
    when( axlIsLayer(lay)
      axlVisibleDesign(nil)
      axlVisibleLayer(lay t)
      axlClearSelSet()
      axlSetFindFilter(?enabled '("NOALL" "TEXT") ?onButtons '("NOALL" "TEXT"))
      axlAddSelectAll()
      texts = axlGetSelSet()
      axlClearSelSet()
      foreach( tx texts
        when( !found && stringp(tx->text) && pcreMatchp("DRILL CHART:" upperCase(tx->text))
          found = tx->text
        )
      )
    )
    found
  )
)

let( (p rBadPos rMissingTpl cwdBefore r1 d1 cwdAfter visDrill visSlot visOutline visCutout boxes1 titleTxt
      r2 d2 boxes2 rBrdDlt dBrdDlt rExpDlt dExpDlt rBadCli rArt films)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  _tCleanNcLegends()

  ; Invalid args
  rBadPos = abcNcLegendRun(?position '(10.0) ?interactive nil)
  rMissingTpl = abcNcLegendRun(?templateFile "does_not_exist_xyz.dlt" ?interactive nil)
  fprintf(p "INVALID\\t%L,%L|%s\\n" rBadPos rMissingTpl abcGetLastResult("nc_legend")->status)

  ; First run (auto-place below DESIGN_OUTLINE) + unrelated visibility preservation
  axlVisibleLayer("BOARD GEOMETRY/DESIGN_OUTLINE" t)
  axlVisibleLayer("BOARD GEOMETRY/CUTOUT" nil)
  axlVisibleUpdate(t)
  changeWorkingDir("{_skill_quote(other_cwd.as_posix())}")
  cwdBefore = axlOSSlash(getWorkingDir())
  r1 = abcNcLegendRun(?interactive nil)
  d1 = abcGetLastResult("nc_legend")
  cwdAfter = axlOSSlash(getWorkingDir())
  visDrill = axlIsVisibleLayer("MANUFACTURING/NCLEGEND-1-8")
  visSlot = axlIsVisibleLayer("MANUFACTURING/NCLEGEND-SLOTS-1-8")
  visOutline = axlIsVisibleLayer("BOARD GEOMETRY/DESIGN_OUTLINE")
  visCutout = axlIsVisibleLayer("BOARD GEOMETRY/CUTOUT")
  boxes1 = _tGetLegendGroupBoxes()
  titleTxt = _tFindTitleText("MANUFACTURING/NCLEGEND-1-8")
  fprintf(p "RUN1\\t%L|%s|%L|%L|%L|%d|%s|%L\\n"
    r1 d1->status d1->details->hasHoles d1->details->hasSlots d1->details->slotLegendCreated
    d1->details->drillLegendCount d1->details->placementMode d1->details->updatedExisting)
  fprintf(p "RUN1_VIS\\t%L|%L|%L|%L\\n" visDrill visSlot visOutline visCutout)
  fprintf(p "RUN1_TPL\\t%s\\n" d1->details->templatePath)
  fprintf(p "RUN1_CWD\\t%s|%s\\n" cwdBefore cwdAfter)
  fprintf(p "RUN1_BOXES\\t%s\\n" boxes1)
  fprintf(p "RUN1_TITLE\\t%s\\n" (if titleTxt then titleTxt else ""))

  ; Second run (idempotent in-place update despite different ?position)
  r2 = abcNcLegendRun(?position '(99.0 99.0) ?interactive nil)
  d2 = abcGetLastResult("nc_legend")
  boxes2 = _tGetLegendGroupBoxes()
  fprintf(p "RUN2\\t%L|%s|%s|%L\\n" r2 d2->status d2->details->placementMode d2->details->updatedExisting)
  fprintf(p "RUN2_BOXES_EQ\\t%L\\n" (boxes1 == boxes2))
  fprintf(p "PAIR_CHECK\\t%L|%L\\n"
    _abcNcLegAllExpectedExist(axlDBGetDesign() '("1-8") '("1-8"))
    _abcNcLegAllExpectedExist(axlDBGetDesign() '("1-8" "1-2") '("1-8")))

  ; Board-local drill_legend.dlt precedence via CLI batch
  _abcCopyFile("{_skill_quote(explicit_dlt.as_posix())}" "{_skill_quote(brd_dlt.as_posix())}")
  rBrdDlt = abcNcLegendCmd("batch")
  dBrdDlt = abcGetLastResult("nc_legend")
  fprintf(p "BRD_DLT\\t%L|%s\\n" rBrdDlt dBrdDlt->details->templatePath)

  ; Explicit template via CLI nogui + invalid CLI arg
  rExpDlt = abcNcLegendCmd("nogui" "{_skill_quote(explicit_dlt.as_posix())}")
  dExpDlt = abcGetLastResult("nc_legend")
  rBadCli = abcNcLegendCmd("badarg")
  fprintf(p "EXP_DLT\\t%L|%s|%L\\n" rExpDlt dExpDlt->details->templatePath rBadCli)

  ; Downstream Artwork Setup pickup
  rArt = abcArtworkRun(?outputDir "{_skill_quote(art_out.as_posix())}" ?interactive nil)
  films = axlGetParam("artwork")->groupMembers
  fprintf(p "ARTWORK_PICKUP\\t%L|%L|%L\\n"
    rArt
    (member("NCLEGEND-1-8" films) != nil)
    (member("NCLEGEND-SLOTS-1-8" films) != nil))
  close(p)
)
''',
                encoding="utf-8",
            )
            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "ncleg_slotted")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)
            combined = _non_echo_output(stdout, jrl)
            self.assertNotIn("Form field label not found", combined, diag)
            self.assertNotIn("Value for field is not legal", combined, diag)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(kv.get("INVALID"), "nil,nil|error", kv)
            self.assertEqual(kv.get("RUN1"), "t|ok|t|t|t|1|auto|nil", kv)
            self.assertEqual(kv.get("RUN1_VIS"), "t|t|t|nil", kv)
            self.assertTrue(kv.get("RUN1_TPL", "").lower().endswith("default-mm.dlt"), kv)
            cwd_b, cwd_a = kv.get("RUN1_CWD", "|").split("|", 1)
            self.assertEqual(pathlib.Path(cwd_a).resolve(), pathlib.Path(cwd_b).resolve(), kv)
            self.assertIn("DRILL_LEGEND_1_8=", kv.get("RUN1_BOXES", ""), kv)
            self.assertIn("DRILL_LEGEND_SLOTS_1_8=", kv.get("RUN1_BOXES", ""), kv)
            self.assertIn("DRILL CHART:", kv.get("RUN1_TITLE", ""), kv)
            self.assertIn("TOP", kv.get("RUN1_TITLE", "").upper(), kv)
            self.assertEqual(kv.get("RUN2"), "t|ok|existing|t", kv)
            self.assertEqual(kv.get("RUN2_BOXES_EQ"), "t", kv)
            self.assertEqual(kv.get("PAIR_CHECK"), "t|nil", kv)
            self.assertEqual(kv.get("BRD_DLT", "").split("|", 1)[0], "t", kv)
            self.assertEqual(
                pathlib.Path(kv.get("BRD_DLT", "").split("|", 1)[1]).resolve(),
                brd_dlt.resolve(),
                kv,
            )
            exp_parts = kv.get("EXP_DLT", "").split("|")
            self.assertEqual(exp_parts[0], "t", kv)
            self.assertEqual(pathlib.Path(exp_parts[1]).resolve(), explicit_dlt.resolve(), kv)
            self.assertEqual(exp_parts[2], "nil", kv)
            self.assertEqual(kv.get("ARTWORK_PICKUP"), "t|t|t", kv)
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] ncleg_slotted: {tmp_dir}")
            else:
                if tmp_mgr is not None:
                    tmp_mgr.cleanup()
                if other_mgr is not None:
                    other_mgr.cleanup()

    def test_nc_legend_slotless_and_zero_holes(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("slotless")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "ncleg_slotless_report.txt"
            helper_il = tmp_dir / "test_ncleg_slotless.il"

            helper_il.write_text(
                f'''
procedure( _tCleanNcLegends2()
  let( (mfg lay)
    mfg = axlGetParam("paramLayerGroup:MANUFACTURING")
    when( mfg && mfg->groupMembers
      foreach( m copy(mfg->groupMembers)
        when( pcreMatchp("^NCLEGEND" upperCase(m))
          lay = strcat("MANUFACTURING/" m)
          axlVisibleDesign(nil)
          axlVisibleLayer(lay t)
          axlClearSelSet()
          axlSetFindFilter(?enabled '("NOALL" "TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS") ?onButtons '("NOALL" "TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS"))
          axlAddSelectAll()
          when( axlGetSelSet() axlDeleteObject(axlGetSelSet()) )
          axlClearSelSet()
          axlDeleteObject(axlLayerGet(lay))
        )
      )
    )
    axlDBRefreshId(nil)
  )
)

let( (p design delComps delSyms comp sym pin hasSlot rSlotless dSlotless rZero dZero subsZero)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  _tCleanNcLegends2()

  ; Strip slot-bearing components and symbols
  design = axlDBGetDesign()
  delComps = nil
  foreach( comp design->components
    sym = comp->symbol
    when( sym && sym->pins
      hasSlot = nil
      foreach( pin sym->pins
        when( _abcNcPinOrViaHasSlot(pin) hasSlot = t )
      )
      when( hasSlot delComps = cons(comp delComps) )
    )
  )
  foreach( comp delComps
    axlDBDeleteProp(comp list("FIXED"))
    when( comp->symbol
      axlDBDeleteProp(comp->symbol list("FIXED"))
      axlDeleteObject(comp->symbol)
    )
  )
  delSyms = nil
  foreach( sym design->symbols
    when( sym && sym->pins
      hasSlot = nil
      foreach( pin sym->pins
        when( _abcNcPinOrViaHasSlot(pin) hasSlot = t )
      )
      when( hasSlot delSyms = cons(sym delSyms) )
    )
  )
  foreach( sym delSyms
    axlDBDeleteProp(sym list("FIXED"))
    axlDeleteObject(sym)
  )
  axlDBRefreshId(nil)

  ; 1. Slotless board with explicit ?position + stale empty NCLEGEND-SLOTS-1-8 subclass
  axlLayerCreateNonConductor("MANUFACTURING/NCLEGEND-SLOTS-1-8")
  rSlotless = abcNcLegendRun(?position '(20.0 -20.0) ?interactive nil)
  dSlotless = abcGetLastResult("nc_legend")
  fprintf(p "SLOTLESS\\t%L|%s|%L|%L|%L|%d|%s|%s\\n"
    rSlotless dSlotless->status dSlotless->details->hasHoles dSlotless->details->hasSlots
    dSlotless->details->slotLegendCreated dSlotless->details->drillLegendCount
    dSlotless->details->placementMode
    (if dSlotless->details->subclasses then buildString(dSlotless->details->subclasses ",") else ""))

  ; 2. Strip all remaining symbols and vias -> zero-holes board
  _tCleanNcLegends2()
  axlDBControl('dynamicFillMode nil)
  design = axlDBGetDesign()
  foreach( comp design->components
    axlDBDeleteProp(comp list("FIXED"))
    when( comp->symbol
      axlDBDeleteProp(comp->symbol list("FIXED"))
    )
  )
  foreach( sym design->symbols
    axlDBDeleteProp(sym list("FIXED"))
  )
  axlVisibleDesign(t)
  axlClearSelSet()
  axlSetFindFilter(?enabled '("NOALL" "SYMBOLS" "VIAS") ?onButtons '("NOALL" "SYMBOLS" "VIAS"))
  axlAddSelectAll()
  when( axlGetSelSet() axlDeleteObject(axlGetSelSet()) )
  axlClearSelSet()
  axlDBRefreshId(nil)

  rZero = abcNcLegendRun(?interactive nil)
  dZero = abcGetLastResult("nc_legend")
  subsZero = _abcNcLegGetSubclasses()
  fprintf(p "ZERO_HOLES\\t%L|%s|%L|%s|%d\\n"
    rZero dZero->status dZero->details->hasHoles dZero->details->placementMode length(subsZero))
  close(p)
)
''',
                encoding="utf-8",
            )
            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "skill axlSaveDesign(?noConfirm t)",
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "ncleg_slotless")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)
            combined = _non_echo_output(stdout, jrl)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(kv.get("SLOTLESS"), "t|ok|t|nil|nil|1|explicit|NCLEGEND-1-8", kv)
            self.assertIn("no slotted holes found", combined, diag)
            self.assertEqual(kv.get("ZERO_HOLES"), "t|ok|nil|skipped|0", kv)
            self.assertIn("no drill holes, vias, or slots found", combined, diag)
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] ncleg_slotless: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()


class TestIpc356Wiring(unittest.TestCase):
    def test_package_and_menu_wiring(self) -> None:
        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        self.assertIn("tools/abc_ipc356_gen.il", init_text)
        self.assertIn('"Generate IPC-D-356A Netlist..."', menu_text)
        self.assertIn('"abc_ipc356_gen"', menu_text)

        src = (REPO_ROOT / "tools" / "abc_ipc356_gen.il").read_text(encoding="utf-8")
        for token in (
            "procedure( abcIpc356Run(",
            "procedure( abcIpc356Cmd(",
            "procedure( _abcIpcAuditDesign(",
            "procedure( _abcIpcVerifyOutputFile(",
            "procedure( _abcIpcParseLog(",
            'axlCmdRegister("abc_ipc356_gen"',
            "_abcRunInOutputDir(",
            "_abcBackupAndPlaceFile(",
            "_abcResolveLogPath(",
            '_abcRecordLastResult("ipc356"',
            "__abc_ipc_tmp__.ipc",
            "P  VER IPC-D-356A",
        ):
            self.assertIn(token, src, f"Missing expected token in tools/abc_ipc356_gen.il: {token}")
        self.assertNotIn("axlSaveDesign", src)


class TestAllegroIpc356Fixtures(unittest.TestCase):
    def _skip_unless_ready(self) -> Tuple[str, pathlib.Path]:
        if _CONFIG.unit_only:
            self.skipTest("--unit-only specified")
        allegro_exe = resolve_allegro_exe(_CONFIG.allegro_exe)
        if not allegro_exe:
            self.skipTest("Allegro executable not found (pass --allegro or set ALLEGRO_EXE)")
        src_brd = _discover_primary_brd()
        if src_brd is None or not src_brd.is_file():
            self.skipTest("No local fixture .brd found under tests/fixtures")
        return allegro_exe, src_brd

    def test_ipc356a_legacy_prefixes_and_cli(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr = None
        if _CONFIG.keep_temp:
            tmp_dir = pathlib.Path(tempfile.mkdtemp(prefix="abc_ipc356_"))
        else:
            tmp_mgr = tempfile.TemporaryDirectory(prefix="abc_ipc356_")
            tmp_dir = pathlib.Path(tmp_mgr.name)

        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "ipc356_report.txt"
            out_dot = tmp_dir / "out_dot"
            out_pct = tmp_dir / "out_pct"
            out_leg = tmp_dir / "out_legacy"
            out_cli = tmp_dir / "out_cli"
            out_nogui = tmp_dir / "out_nogui"

            helper_il = tmp_dir / "test_ipc356.il"
            helper_il.write_text(
                f'''let( (p cwd0 cwd1 r1 d1 r2 d2 rDot dDot rPct dPct rLeg dLeg
      rBadFmt dBadFmt rBadPfx dBadPfx rCli dCli rNogui dNogui rBadCli dBadCli)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  cwd0 = axlOSSlash(getWorkingDir())

  ; 1. Default IPC-D-356A export
  r1 = abcIpc356Run(?interactive nil)
  d1 = abcGetLastResult("ipc356")
  cwd1 = axlOSSlash(getWorkingDir())
  fprintf(p "DEF_356A\\t%L|%s|%s|%s|%d|%d|%d|%d|%d|%L\\n"
    r1 d1->status d1->stem d1->details->format
    d1->details->aliasedNetCount d1->details->pNnameCount
    d1->details->dataRecordCount length(d1->details->padstackCommentTruncations)
    d1->details->mechPinSkippedCount (cwd0 == cwd1))

  ; 2. Pass-2 idempotency (,1 backup)
  r2 = abcIpc356Run(?interactive nil)
  d2 = abcGetLastResult("ipc356")
  fprintf(p "PASS2\\t%L|%s\\n" r2 d2->status)

  ; 3. Dot and Percent prefix safety
  rDot = abcIpc356Run(?outputDir "{_skill_quote(out_dot.as_posix())}" ?prefix "REV1.2" ?interactive nil)
  dDot = abcGetLastResult("ipc356")
  fprintf(p "DOT\\t%L|%s|%s\\n" rDot dDot->status dDot->stem)

  rPct = abcIpc356Run(?outputDir "{_skill_quote(out_pct.as_posix())}" ?prefix "100%TEST" ?interactive nil)
  dPct = abcGetLastResult("ipc356")
  fprintf(p "PCT\\t%L|%s|%s\\n" rPct dPct->status dPct->stem)

  ; 4. Legacy IPC-D-356 mode (warns on >14-char nets)
  rLeg = abcIpc356Run(?outputDir "{_skill_quote(out_leg.as_posix())}" ?format "356" ?interactive nil)
  dLeg = abcGetLastResult("ipc356")
  fprintf(p "LEGACY\\t%L|%s|%s|%d|%d\\n"
    rLeg dLeg->status dLeg->details->format dLeg->details->pNnameCount length(dLeg->warnings))

  ; 5. Invalid format & invalid prefix
  rBadFmt = abcIpc356Run(?format "999" ?interactive nil)
  dBadFmt = abcGetLastResult("ipc356")
  rBadPfx = abcIpc356Run(?prefix "bad\\"stem" ?interactive nil)
  dBadPfx = abcGetLastResult("ipc356")
  fprintf(p "INVALID\\t%L|%s|%L|%s\\n" rBadFmt dBadFmt->status rBadPfx dBadPfx->status)

  ; 6. CLI batch / nogui / badflag
  rCli = abcIpc356Cmd("batch" "{_skill_quote(out_cli.as_posix())}" "CLI_STEM")
  dCli = abcGetLastResult("ipc356")
  rNogui = abcIpc356Cmd("nogui" "{_skill_quote(out_nogui.as_posix())}")
  dNogui = abcGetLastResult("ipc356")
  rBadCli = abcIpc356Cmd("unknown_flag")
  dBadCli = abcGetLastResult("ipc356")
  fprintf(p "CLI\\t%L|%s|%s|%L|%s|%L|%s\\n"
    rCli dCli->status dCli->stem rNogui dNogui->status rBadCli dBadCli->status)

  close(p)
)
''',
                encoding="utf-8",
            )
            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "ipc356_main")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            def_parts = kv.get("DEF_356A", "").split("|")
            self.assertEqual(def_parts[0], "t", kv)
            self.assertIn(def_parts[1], ("ok", "warn"), kv)
            stem = def_parts[2]
            self.assertTrue(stem, kv)
            self.assertEqual(def_parts[3], "356A", kv)
            self.assertGreaterEqual(int(def_parts[4]), 6, kv)  # aliasedNetCount
            self.assertGreaterEqual(int(def_parts[5]), 6, kv)  # pNnameCount
            self.assertGreater(int(def_parts[6]), 100, kv)     # dataRecordCount
            self.assertGreaterEqual(int(def_parts[7]), 1, kv)  # padstackCommentTruncations (info)
            self.assertGreaterEqual(int(def_parts[8]), 0, kv)  # mechPinSkippedCount (0 if ipc356_nomechpin_warnings set)
            self.assertEqual(def_parts[9], "t", kv)            # CWD restored

            default_ipc = tmp_dir / "output" / f"{stem}.ipc"
            default_bak = tmp_dir / "output" / f"{stem}.ipc,1"
            self.assertTrue(default_ipc.is_file(), diag)
            self.assertTrue(default_bak.is_file(), diag)
            self.assertFalse((tmp_dir / "output" / "__abc_ipc_tmp__.ipc").exists())
            ipc_text = default_ipc.read_text(encoding="utf-8", errors="replace")
            self.assertIn("P  VER IPC-D-356A", ipc_text)
            self.assertIn("P  NNAMEm0000", ipc_text)
            self.assertIn("\n999", ipc_text)

            self.assertEqual(kv.get("PASS2", "").split("|")[0], "t", kv)
            self.assertEqual(kv.get("DOT", "").split("|")[0], "t", kv)
            self.assertTrue((out_dot / "REV1.2.ipc").is_file())
            self.assertEqual(kv.get("PCT", "").split("|")[0], "t", kv)
            pct_ipc = out_pct / "100%TEST.ipc"
            self.assertTrue(pct_ipc.is_file())
            self.assertIn("P  VER IPC-D-356A", pct_ipc.read_text(encoding="utf-8", errors="replace"))
            self.assertFalse((out_pct / "__abc_ipc_tmp__.ipc").exists())

            leg_parts = kv.get("LEGACY", "").split("|")
            self.assertEqual(leg_parts[:4], ["t", "warn", "356", "0"], kv)
            self.assertGreaterEqual(int(leg_parts[4]), 1, kv)
            leg_text = (out_leg / f"{stem}.ipc").read_text(encoding="utf-8", errors="replace")
            self.assertNotIn("P  VER IPC-D-356A", leg_text)
            self.assertIn("C  NNAMEm0000", leg_text)

            self.assertEqual(kv.get("INVALID"), "nil|error|nil|error", kv)
            cli_parts = kv.get("CLI", "").split("|")
            self.assertEqual(cli_parts[0], "t", kv)
            self.assertEqual(cli_parts[2], "CLI_STEM", kv)
            self.assertEqual(cli_parts[3], "t", kv)
            self.assertEqual(cli_parts[5:], ["nil", "error"], kv)
            self.assertTrue((out_cli / "CLI_STEM.ipc").is_file())
            self.assertTrue((out_nogui / f"{stem}.ipc").is_file())
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] ipc356_main: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()

    def test_ipc356_truncation_audit_and_ads_sdart_override(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr = None
        if _CONFIG.keep_temp:
            tmp_dir = pathlib.Path(tempfile.mkdtemp(prefix="abc_ipc356_audit_"))
        else:
            tmp_mgr = tempfile.TemporaryDirectory(prefix="abc_ipc356_audit_")
            tmp_dir = pathlib.Path(tmp_mgr.name)

        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "ipc356_audit_report.txt"
            out_custom = tmp_dir / "custom_netlist"
            sdart_decoy = tmp_dir / "sdart_decoy"
            sdart_decoy.mkdir()

            helper_il = tmp_dir / "test_ipc356_audit.il"
            helper_il.write_text(
                f'''let( (p design placed c1 c2 r1 d1)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  axlSetVariable("ads_sdart" "{_skill_quote(sdart_decoy.as_posix())}")

  ; Rename two placed components to create a synthetic RefDes > 6 chars + 6-char collision
  design = axlDBGetDesign()
  placed = nil
  foreach( comp design->components
    when( comp && comp->symbol && stringp(comp->name) && strlen(comp->name) <= 4
      placed = cons(comp placed)
    )
  )
  c1 = car(placed)
  c2 = cadr(placed)
  when( c1 && c2
    axlDBDeleteProp(c1 list("FIXED"))
    axlDBDeleteProp(c1->symbol list("FIXED"))
    axlDBDeleteProp(c2 list("FIXED"))
    axlDBDeleteProp(c2->symbol list("FIXED"))
    axlRenameRefdes(c1 "CONN_A1")
    axlRenameRefdes(c2 "CONN_A2")
    axlDBRefreshId(nil)
  )

  r1 = abcIpc356Run(?outputDir "{_skill_quote(out_custom.as_posix())}" ?prefix "AUDIT_TEST" ?interactive nil)
  d1 = abcGetLastResult("ipc356")
  fprintf(p "AUDIT\\t%L|%s|%s|%s\\n"
    r1 d1->status
    (if d1->details->truncatedRefdes then buildString(d1->details->truncatedRefdes ",") else "")
    (if d1->details->refdesCollisions then buildString(d1->details->refdesCollisions ";") else ""))
  close(p)
)
''',
                encoding="utf-8",
            )
            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "skill axlSaveDesign(?noConfirm t)",
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "ipc356_audit")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            parts = kv.get("AUDIT", "").split("|")
            self.assertEqual(parts[0], "t", kv)
            self.assertEqual(parts[1], "warn", kv)
            self.assertIn("CONN_A1", parts[2], kv)
            self.assertIn("CONN_A2", parts[2], kv)
            self.assertIn("CONN_A1, CONN_A2 -> CONN_A", parts[3], kv)
            self.assertTrue((out_custom / "AUDIT_TEST.ipc").is_file(), diag)
            self.assertEqual(list(sdart_decoy.glob("*.ipc")), [], diag)
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] ipc356_audit: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()


def _pdf_page_count(pdf_path: pathlib.Path) -> int:
    data = pdf_path.read_bytes()
    return len(re.findall(rb"/Type\s*/Page\b(?!s)", data))


class TestAssemblyPdfWiring(unittest.TestCase):
    def test_package_and_menu_wiring(self) -> None:
        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        self.assertIn("tools/abc_assembly_pdf.il", init_text)
        self.assertIn('"Generate Assembly Drawing PDF..."', menu_text)
        self.assertIn('"abc_assembly_pdf"', menu_text)
        self.assertIn("(separator)", menu_text)

        src = (REPO_ROOT / "tools" / "abc_assembly_pdf.il").read_text(encoding="utf-8")
        for token in (
            "procedure( abcAssemblyPdfRun(",
            "procedure( abcAssemblyPdfCmd(",
            "procedure( _abcAsmPdfWriteConfig(",
            "procedure( _abcAsmPdfSnapshotFilm(",
            "procedure( _abcAsmPdfApplyFilmSnapshot(",
            "procedure( _abcAsmPdfVerifyOutputFile(",
            "procedure( _abcAsmPdfBuildTempOutline(",
            "procedure( _abcAsmPdfCleanupTempOutline(",
            "_abcAsmPdfTempOutlineLayer",
            '"BOARD GEOMETRY/ABC_PDF_OUTLINE"',
            '"BOARD GEOMETRY/CUTOUT"',
            "FIELD outline_width",
            '"outline_width_mm"',
            "(outlineWidthMm 0.1)",
            'axlCmdRegister("abc_assembly_pdf"',
            "_abcRunInOutputDir(",
            "_abcBackupAndPlaceFile(",
            '_abcRecordLastResult("assembly_pdf"',
            "axlPdfView(",
            "page_setup/unit=Millimeter",
            '"-a"',
        ):
            self.assertIn(token, src, f"Missing expected token in tools/abc_assembly_pdf.il: {token}")
        self.assertNotIn("axlSaveDesign", src)

        pkg_src = (REPO_ROOT / "tools" / "abc_production_package.il").read_text(encoding="utf-8")
        self.assertIn('"outline_width_mm"', pkg_src)
        self.assertIn("?outlineWidthMm", pkg_src)


class TestAllegroAssemblyPdfFixtures(unittest.TestCase):
    def _skip_unless_ready(self) -> Tuple[str, pathlib.Path]:
        if _CONFIG.unit_only:
            self.skipTest("--unit-only specified")
        allegro_exe = resolve_allegro_exe(_CONFIG.allegro_exe)
        if not allegro_exe:
            self.skipTest("Allegro executable not found (pass --allegro or set ALLEGRO_EXE)")
        src_brd = _discover_primary_brd()
        if src_brd is None or not src_brd.is_file():
            self.skipTest("No local fixture .brd found under tests/fixtures")
        return allegro_exe, src_brd

    def test_assembly_pdf_dual_side_mirroring_page_setup_and_cli(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr = None
        if _CONFIG.keep_temp:
            tmp_dir = pathlib.Path(tempfile.mkdtemp(prefix="abc_asmpdf_"))
        else:
            tmp_mgr = tempfile.TemporaryDirectory(prefix="abc_asmpdf_")
            tmp_dir = pathlib.Path(tmp_mgr.name)

        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "asmpdf_report.txt"
            out_a4 = tmp_dir / "out_a4"
            out_top = tmp_dir / "out_top"
            out_off = tmp_dir / "out_off"
            out_cut = tmp_dir / "out_cut"
            out_cli = tmp_dir / "out_cli"
            out_nogui = tmp_dir / "out_nogui"
            sdart_decoy = tmp_dir / "sdart_decoy"
            sdart_decoy.mkdir()

            helper_il = tmp_dir / "test_asmpdf.il"
            helper_il.write_text(
                f'''let( (p cwd0 cwd1 botMirBefore botMirAfter
      topLayersBefore topLayersAfter botLayersBefore botLayersAfter
      tmpExistsAfter1 tmpExistsAfterOff tmpExistsAfterCut
      cutPath cutRes
      r1 d1 r2 d2 rA4 dA4 rTop dTop rOff dOff rCut dCut
      rInv1 rInv2 rInv3 rInv4 rInv5 rInv6
      rCli dCli rNogui dNogui rBadCli dBadCli)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  abcArtworkRun(?interactive nil)
  botMirBefore = axlGetParam("artwork:Assembly_bot")->mirrored
  topLayersBefore = copy(axlGetParam("artwork:Assembly_top")->groupMembers)
  botLayersBefore = copy(axlGetParam("artwork:Assembly_bot")->groupMembers)
  cwd0 = axlOSSlash(getWorkingDir())

  ; 1. Default dual-side A3 Landscape, Scale 1.0, Outline 0.1 mm, explicit PCBA number
  r1 = abcAssemblyPdfRun(?pcbaNumber "PCBA-9901" ?interactive nil)
  d1 = abcGetLastResult("assembly_pdf")
  botMirAfter = axlGetParam("artwork:Assembly_bot")->mirrored
  topLayersAfter = copy(axlGetParam("artwork:Assembly_top")->groupMembers)
  botLayersAfter = copy(axlGetParam("artwork:Assembly_bot")->groupMembers)
  tmpExistsAfter1 = if( axlIsLayer("BOARD GEOMETRY/ABC_PDF_OUTLINE") then t else nil )
  cwd1 = axlOSSlash(getWorkingDir())
  fprintf(p "DUAL\\t%L|%s|%s|%s|%L|%s|%s|%s|%.1f|%L|%L|%L\\n"
    r1 d1->status d1->stem
    (if d1->details->films then buildString(d1->details->films ",") else "")
    d1->details->mirroredBot d1->details->paperSize d1->details->orientation
    d1->details->scaleMode (if d1->details->scaleFactor then d1->details->scaleFactor else 0.0)
    botMirBefore botMirAfter (cwd0 == cwd1))
  fprintf(p "OUTLINE_DEFAULT\\t%.2f|%d|%L|%L|%L\\n"
    (if d1->details->outlineWidthMm then d1->details->outlineWidthMm else -1.0)
    (if d1->details->outlineObjectCount then d1->details->outlineObjectCount else -1)
    tmpExistsAfter1
    (equal topLayersBefore topLayersAfter)
    (equal botLayersBefore botLayersAfter))

  ; 2. Pass-2 idempotency (,1 backup)
  r2 = abcAssemblyPdfRun(?pcbaNumber "PCBA-9901" ?interactive nil)
  d2 = abcGetLastResult("assembly_pdf")
  fprintf(p "PASS2\\t%L|%s\\n" r2 d2->status)

  ; 3. A4 Portrait + Fit to page + dot/percent stem safety + ads_sdart override
  axlSetVariable("ads_sdart" "{_skill_quote(sdart_decoy.as_posix())}")
  rA4 = abcAssemblyPdfRun(
    ?pcbaNumber "100%PCBA.R2"
    ?outputDir "{_skill_quote(out_a4.as_posix())}"
    ?paperSize "A4"
    ?orientation "portrait"
    ?scaleMode "fit"
    ?interactive nil
  )
  dA4 = abcGetLastResult("assembly_pdf")
  fprintf(p "A4_FIT\\t%L|%s|%s|%s|%s|%s\\n"
    rA4 dA4->status dA4->stem dA4->details->paperSize dA4->details->orientation dA4->details->scaleMode)

  ; 4. Top-only explicit selection with custom scaleFactor=2.0
  rTop = abcAssemblyPdfRun(
    ?pcbaNumber "TOP_ONLY"
    ?outputDir "{_skill_quote(out_top.as_posix())}"
    ?includeTop t
    ?includeBot nil
    ?scaleMode "scale"
    ?scaleFactor 2.0
    ?interactive nil
  )
  dTop = abcGetLastResult("assembly_pdf")
  fprintf(p "TOP_ONLY\\t%L|%s|%s|%L|%.1f\\n"
    rTop dTop->status
    (if dTop->details->films then buildString(dTop->details->films ",") else "")
    dTop->details->mirroredBot
    (if dTop->details->scaleFactor then dTop->details->scaleFactor else 0.0))

  ; 4b. Outline disabled (outlineWidthMm = 0.0)
  rOff = abcAssemblyPdfRun(
    ?pcbaNumber "OUTLINE_OFF"
    ?outputDir "{_skill_quote(out_off.as_posix())}"
    ?outlineWidthMm 0.0
    ?interactive nil
  )
  dOff = abcGetLastResult("assembly_pdf")
  tmpExistsAfterOff = if( axlIsLayer("BOARD GEOMETRY/ABC_PDF_OUTLINE") then t else nil )
  fprintf(p "OUTLINE_OFF\\t%L|%s|%.2f|%d|%L\\n"
    rOff dOff->status
    (if dOff->details->outlineWidthMm then dOff->details->outlineWidthMm else -1.0)
    (if dOff->details->outlineObjectCount then dOff->details->outlineObjectCount else -1)
    tmpExistsAfterOff)

  ; 4c. Synthetic BOARD GEOMETRY/CUTOUT shape included in stroked outline count
  cutPath = axlPathStart(list(list(10.0 10.0) list(15.0 10.0) list(15.0 15.0) list(10.0 15.0) list(10.0 10.0)))
  cutRes = axlDBCreateShape(cutPath nil "BOARD GEOMETRY/CUTOUT")
  rCut = abcAssemblyPdfRun(
    ?pcbaNumber "WITH_CUTOUT"
    ?outputDir "{_skill_quote(out_cut.as_posix())}"
    ?outlineWidthMm 0.15
    ?interactive nil
  )
  dCut = abcGetLastResult("assembly_pdf")
  tmpExistsAfterCut = if( axlIsLayer("BOARD GEOMETRY/ABC_PDF_OUTLINE") then t else nil )
  fprintf(p "OUTLINE_CUTOUT\\t%L|%s|%.2f|%d|%L|%L\\n"
    rCut dCut->status
    (if dCut->details->outlineWidthMm then dCut->details->outlineWidthMm else -1.0)
    (if dCut->details->outlineObjectCount then dCut->details->outlineObjectCount else -1)
    tmpExistsAfterCut
    (if cutRes && car(cutRes) then t else nil))

  ; 5. Invalid arguments
  rInv1 = abcAssemblyPdfRun(?paperSize "A5" ?interactive nil)
  rInv2 = abcAssemblyPdfRun(?orientation "diagonal" ?interactive nil)
  rInv3 = abcAssemblyPdfRun(?scaleMode "stretch" ?interactive nil)
  rInv4 = abcAssemblyPdfRun(?scaleMode "scale" ?scaleFactor 0.0 ?interactive nil)
  rInv5 = abcAssemblyPdfRun(?includeTop nil ?includeBot nil ?interactive nil)
  rInv6 = abcAssemblyPdfRun(?outlineWidthMm -0.1 ?interactive nil)
  fprintf(p "INVALID\\t%L,%L,%L,%L,%L,%L\\n" rInv1 rInv2 rInv3 rInv4 rInv5 rInv6)

  ; 6. CLI batch / nogui / badflag
  rCli = abcAssemblyPdfCmd("batch" "{_skill_quote(out_cli.as_posix())}" "CLI_PCBA")
  dCli = abcGetLastResult("assembly_pdf")
  rNogui = abcAssemblyPdfCmd("nogui" "{_skill_quote(out_nogui.as_posix())}")
  dNogui = abcGetLastResult("assembly_pdf")
  rBadCli = abcAssemblyPdfCmd("unknown_flag")
  dBadCli = abcGetLastResult("assembly_pdf")
  fprintf(p "CLI\\t%L|%s|%s|%L|%s|%s|%L|%s\\n"
    rCli dCli->status dCli->stem rNogui dNogui->status dNogui->stem rBadCli dBadCli->status)

  close(p)
)
''',
                encoding="utf-8",
            )
            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "asmpdf_main")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(
                kv.get("DUAL"),
                "t|ok|PCBA-9901|Assembly_top,Assembly_bot|t|A3|landscape|scale|1.0|nil|nil|t",
                f"{kv}\n{diag}",
            )
            out_def = kv.get("OUTLINE_DEFAULT", "").split("|")
            self.assertEqual(len(out_def), 5, kv)
            self.assertEqual(out_def[0], "0.10", kv)
            base_outline_cnt = int(out_def[1])
            self.assertGreaterEqual(base_outline_cnt, 1, f"Expected >= 1 stroked outline object: {kv}")
            self.assertEqual(out_def[2:], ["nil", "t", "t"], f"Temp outline layer or film layers not cleanly restored: {kv}")

            pdf_dual = tmp_dir / "output" / "PCBA-9901_assembly.pdf"
            pdf_bak = tmp_dir / "output" / "PCBA-9901_assembly.pdf,1"
            self.assertTrue(pdf_dual.is_file(), diag)
            self.assertTrue(pdf_bak.is_file(), diag)
            self.assertTrue(pdf_dual.read_bytes().startswith(b"%PDF-"))
            self.assertIn(b"%%EOF", pdf_dual.read_bytes()[-256:])
            self.assertEqual(_pdf_page_count(pdf_dual), 2, f"Expected 2 pages in {pdf_dual}")
            self.assertEqual(list((tmp_dir / "output").glob("__abc_asm_pdf_*")), [])

            self.assertEqual(kv.get("PASS2"), "t|ok", kv)
            self.assertEqual(kv.get("A4_FIT"), "t|ok|100%PCBA.R2|A4|portrait|fit", kv)
            pdf_a4 = out_a4 / "100%PCBA.R2_assembly.pdf"
            self.assertTrue(pdf_a4.is_file(), diag)
            self.assertEqual(_pdf_page_count(pdf_a4), 2)
            self.assertEqual(list(sdart_decoy.glob("*.pdf")), [])

            self.assertEqual(kv.get("TOP_ONLY"), "t|ok|Assembly_top|nil|2.0", kv)
            pdf_top = out_top / "TOP_ONLY_assembly.pdf"
            self.assertTrue(pdf_top.is_file(), diag)
            self.assertEqual(_pdf_page_count(pdf_top), 1)

            self.assertEqual(kv.get("OUTLINE_OFF"), "t|ok|0.00|0|nil", kv)
            self.assertTrue((out_off / "OUTLINE_OFF_assembly.pdf").is_file(), diag)

            out_cut_parts = kv.get("OUTLINE_CUTOUT", "").split("|")
            self.assertEqual(len(out_cut_parts), 6, kv)
            self.assertEqual(out_cut_parts[:3], ["t", "ok", "0.15"], kv)
            self.assertGreater(int(out_cut_parts[3]), base_outline_cnt, f"Cutout shape should increase outlineObjectCount: {kv}")
            self.assertEqual(out_cut_parts[4:], ["nil", "t"], kv)
            self.assertTrue((out_cut / "WITH_CUTOUT_assembly.pdf").is_file(), diag)

            self.assertEqual(kv.get("INVALID"), "nil,nil,nil,nil,nil,nil", kv)
            cli_parts = kv.get("CLI", "").split("|")
            self.assertEqual(cli_parts[:3], ["t", "ok", "CLI_PCBA"], kv)
            self.assertEqual(cli_parts[3:5], ["t", "ok"], kv)
            self.assertEqual(cli_parts[6:], ["nil", "error"], kv)
            self.assertTrue((out_cli / "CLI_PCBA_assembly.pdf").is_file())
            self.assertTrue((out_nogui / f"{cli_parts[5]}_assembly.pdf").is_file())
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] asmpdf_main: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()

    def test_assembly_pdf_single_side_and_missing_films(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr = None
        if _CONFIG.keep_temp:
            tmp_dir = pathlib.Path(tempfile.mkdtemp(prefix="abc_asmpdf_single_"))
        else:
            tmp_mgr = tempfile.TemporaryDirectory(prefix="abc_asmpdf_single_")
            tmp_dir = pathlib.Path(tmp_mgr.name)

        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "asmpdf_single_report.txt"
            out_single = tmp_dir / "out_single"
            out_missing = tmp_dir / "out_missing"

            helper_il = tmp_dir / "test_asmpdf_single.il"
            helper_il.write_text(
                f'''let( (p fBot fTop rSingle dSingle rMiss dMiss)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  abcArtworkRun(?interactive nil)

  ; Remove Assembly_bot -> single-side board should succeed with 1-page PDF
  fBot = axlGetParam("artwork:Assembly_bot")
  when( fBot axlDeleteObject(fBot) )
  rSingle = abcAssemblyPdfRun(?pcbaNumber "SINGLE_TOP" ?outputDir "{_skill_quote(out_single.as_posix())}" ?interactive nil)
  dSingle = abcGetLastResult("assembly_pdf")
  fprintf(p "SINGLE\\t%L|%s|%s|%L\\n"
    rSingle dSingle->status
    (if dSingle->details->films then buildString(dSingle->details->films ",") else "")
    dSingle->details->mirroredBot)

  ; Remove Assembly_top too -> neither exists, must fail cleanly
  fTop = axlGetParam("artwork:Assembly_top")
  when( fTop axlDeleteObject(fTop) )
  rMiss = abcAssemblyPdfRun(?pcbaNumber "NO_FILMS" ?outputDir "{_skill_quote(out_missing.as_posix())}" ?interactive nil)
  dMiss = abcGetLastResult("assembly_pdf")
  fprintf(p "MISSING\\t%L|%s\\n" rMiss dMiss->status)

  close(p)
)
''',
                encoding="utf-8",
            )
            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "asmpdf_single")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-3500:]}"
            self.assertEqual(rc, 0, diag)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            self.assertEqual(kv.get("SINGLE"), "t|ok|Assembly_top|nil", f"{kv}\n{diag}")
            pdf_single = out_single / "SINGLE_TOP_assembly.pdf"
            self.assertTrue(pdf_single.is_file(), diag)
            self.assertEqual(_pdf_page_count(pdf_single), 1)

            self.assertEqual(kv.get("MISSING"), "nil|error", kv)
            self.assertFalse((out_missing / "NO_FILMS_assembly.pdf").exists())
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] asmpdf_single: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()


class TestPreflightWiring(unittest.TestCase):
    def test_package_wiring_for_preflight(self) -> None:
        il_path = REPO_ROOT / "tools" / "abc_preflight.il"
        spec_path = REPO_ROOT / "specs" / "preflight.md"
        self.assertTrue(il_path.is_file(), f"Missing SKILL file: {il_path}")
        self.assertTrue(spec_path.is_file(), f"Missing spec file: {spec_path}")

        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        il_text = il_path.read_text(encoding="utf-8")

        self.assertIn("tools/abc_preflight.il", init_text)
        self.assertIn("abc_preflight", menu_text)
        self.assertIn("Pre-Flight Check", menu_text)
        self.assertIn("abcPreflightRun", il_text)
        self.assertIn("abcPreflightCmd", il_text)
        self.assertIn('axlCmdRegister("abc_preflight"', il_text)
        self.assertIn("dbdoctor -check_only -no_dyn_shape_update", il_text)
        self.assertNotIn("-regenerate_xnets", il_text)
        self.assertIn('_abcRecordLastResult("preflight"', il_text)


class TestProductionPackageWiring(unittest.TestCase):
    def test_package_wiring_and_three_button_standard(self) -> None:
        il_path = REPO_ROOT / "tools" / "abc_production_package.il"
        spec_path = REPO_ROOT / "specs" / "production_package.md"
        self.assertTrue(il_path.is_file(), f"Missing SKILL file: {il_path}")
        self.assertTrue(spec_path.is_file(), f"Missing spec file: {spec_path}")

        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        il_text = il_path.read_text(encoding="utf-8")

        self.assertIn("tools/abc_production_package.il", init_text)
        self.assertIn("abc_production_package", menu_text)
        self.assertIn("Production Package...", menu_text)
        self.assertIn("abcProductionPackageRun", il_text)
        self.assertIn("abcProductionPackageCmd", il_text)
        self.assertIn('axlCmdRegister("abc_production_package"', il_text)
        self.assertIn('_abcRecordLastResult("production_package"', il_text)
        self.assertIn("FIELD pcb_sn", il_text)
        self.assertIn("FIELD pcba_sn", il_text)
        self.assertIn("FIELD stop_on_error", il_text)
        self.assertIn("FIELD sel_all_btn", il_text)
        self.assertIn("FIELD sel_none_btn", il_text)

        for fname in (
            "abc_artwork_setup.il",
            "abc_artwork_gen.il",
            "abc_nc_gen.il",
            "abc_ipc356_gen.il",
            "abc_pnp_export.il",
            "abc_assembly_pdf.il",
            "abc_production_package.il",
        ):
            txt = (REPO_ROOT / "tools" / fname).read_text(encoding="utf-8")
            self.assertIn("cancel_btn", txt, f"{fname} missing cancel_btn")
            self.assertIn("save_btn", txt, f"{fname} missing save_btn")
            self.assertIn("save_run_btn", txt, f"{fname} missing save_run_btn")
            self.assertIn("_abcSetSectionSettings", txt, f"{fname} missing _abcSetSectionSettings")


class TestAllegroProductionPackageFixtures(unittest.TestCase):
    def _skip_unless_ready(self) -> Tuple[str, pathlib.Path, Dict[str, Any]]:
        if _CONFIG.unit_only:
            self.skipTest("--unit-only specified")
        allegro_exe = resolve_allegro_exe(_CONFIG.allegro_exe)
        if not allegro_exe:
            self.skipTest("Allegro executable not found (pass --allegro or set ALLEGRO_EXE)")
        src_brd = _discover_primary_brd()
        if src_brd is None or not src_brd.is_file():
            self.skipTest("No local fixture board found under tests/fixtures")
        ov_path = src_brd.parent / "pnp_overrides.json"
        overrides: Dict[str, Any] = json.loads(ov_path.read_text(encoding="utf-8")) if ov_path.is_file() else {}
        return allegro_exe, src_brd, overrides

    def _make_temp_dir(self, tag: str) -> Tuple[Optional[tempfile.TemporaryDirectory[str]], pathlib.Path]:
        if _CONFIG.keep_temp:
            return None, pathlib.Path(tempfile.mkdtemp(prefix=f"abc_prodpkg_{tag}_"))
        mgr = tempfile.TemporaryDirectory(prefix=f"abc_prodpkg_{tag}_")
        return mgr, pathlib.Path(mgr.name)

    def test_settings_preflight_and_production_package_pipeline(self) -> None:
        allegro_exe, src_brd, overrides = self._skip_unless_ready()
        tmp_mgr, tmp_dir = self._make_temp_dir("full")
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "prodpkg_report.txt"
            helper_il = tmp_dir / "test_prodpkg.il"
            out_named = tmp_dir / "rel_named"
            out_empty = tmp_dir / "rel_empty"
            out_manual_art = tmp_dir / "manual_art"

            override_lines = []
            for fp_name, pnp_type in overrides.get("by_footprint", {}).items():
                override_lines.append(
                    f'  abcPnpSetPnpTypeByFootprint("{_skill_quote(fp_name)}" "{_skill_quote(pnp_type)}")'
                )
            for refdes, pnp_type in overrides.get("by_refdes", {}).items():
                override_lines.append(
                    f'  abcPnpSetPnpTypeByRefdes("{_skill_quote(refdes)}" "{_skill_quote(pnp_type)}")'
                )
            overrides_skill = "\n".join(override_lines)

            helper_il.write_text(
                f'''
let( (p brdDir relCheck resStop rStop stepsStop resNamed rNamed resEmpty rEmpty
      printOk resetOk hasAttAfter designName)
  p = outfile("{_skill_quote(report_path.as_posix())}" "w")
  brdDir = _abcGetBrdDir()
  designName = _abcGetDesignName()
  fprintf(p "DESIGN_NAME\\t%s\\n" designName)

{overrides_skill}

  ; 1. Verify relative output dir + ABC_SETTINGS persistence + Print Settings
  relCheck = _abcToRelativeOutputDir("{_skill_quote(out_named.as_posix())}" brdDir)
  fprintf(p "REL_OUT\\t%s\\n" relCheck)
  _abcSetSectionSettings("package" list(
    list("pcb_sn" "PCB100")
    list("pcba_sn" "PCBA200")
    list("output_dir" relCheck)
    list("stop_on_error" t)
  ))
  _abcSetSectionSettings("nc_gen" list(
    list("format_int" 4)
    list("format_dec" 3)
  ))
  _abcSetSectionSettings("pnp" list(
    list("origin_mode" "bodyCenter")
  ))
  _abcSetSectionSettings("assembly_pdf" list(
    list("paper_size" "A4")
    list("orientation" "portrait")
  ))
  printOk = abcPrintSettingsRun(?interactive nil)
  fprintf(p "PRINT_OK\\t%L\\n" printOk)
  fprintf(p "SAVED_PCB\\t%s\\n" _abcGetSetting("package" "pcb_sn" ""))
  fprintf(p "SAVED_NC_INT\\t%d\\n" _abcGetIntSetting("nc_gen" "format_int" 3))

  ; 2. Stop-on-error with failing preflight (unmodified fixture has OOD/unwaived DRCs)
  resStop = abcProductionPackageRun(
    ?outputDir "{_skill_quote(out_named.as_posix())}"
    ?stopOnError t
    ?runPreflight t
    ?runNcLegend t
    ?runImpedance nil
    ?runArtworkSetup nil
    ?runArtworkGen nil
    ?runNcGen nil
    ?runIpc356 nil
    ?runPnp nil
    ?runAssemblyPdf nil
    ?interactive nil
  )
  rStop = abcGetLastResult("production_package")
  stepsStop = (and rStop rStop->details rStop->details->steps)
  fprintf(p "STOP_RES\\t%L|%s|%s\\n" resStop
    (if stepsStop then nth(0 stepsStop)->status else "none")
    (if (and stepsStop length(stepsStop) >= 2) then nth(1 stepsStop)->status else "none"))

  ; 3. Full named package run (twice to verify post-run cleanup removes *,1 backups & signoise.run)
  resNamed = abcProductionPackageRun(
    ?runPreflight nil
    ?runNcLegend t
    ?runImpedance t
    ?runArtworkSetup t
    ?runArtworkGen t
    ?runNcGen t
    ?runIpc356 t
    ?runPnp t
    ?runAssemblyPdf t
    ?interactive nil
  )
  resNamed = abcProductionPackageRun(
    ?runPreflight nil
    ?runNcLegend nil
    ?runImpedance nil
    ?runArtworkSetup nil
    ?runArtworkGen t
    ?runNcGen t
    ?runIpc356 t
    ?runPnp t
    ?runAssemblyPdf t
    ?interactive nil
  )
  rNamed = abcGetLastResult("production_package")
  fprintf(p "NAMED_RES\\t%L|%s|%d\\n" resNamed
    (if (and rNamed rNamed->status) then rNamed->status else "none")
    (if (and rNamed rNamed->generatedFiles) then length(rNamed->generatedFiles) else 0))

  ; 3b. Manual artwork run into 1-level-deep folder for full parity comparison
  _abcEnsureDir("{_skill_quote(out_manual_art.as_posix())}")
  _abcCopyFile("{_skill_quote((out_named / "gerbers" / "art_param.txt").as_posix())}" "{_skill_quote((out_manual_art / "art_param.txt").as_posix())}")
  abcArtworkGenRun(?prefix "PCB100" ?outputDir "{_skill_quote(out_manual_art.as_posix())}" ?interactive nil)

  ; 4. Empty prefix run (pcbSn="" and pcbaSn="")
  resEmpty = abcProductionPackageRun(
    ?outputDir "{_skill_quote(out_empty.as_posix())}"
    ?pcbSn ""
    ?pcbaSn ""
    ?runPreflight nil
    ?runNcLegend nil
    ?runImpedance nil
    ?runArtworkSetup t
    ?runArtworkGen t
    ?runNcGen t
    ?runIpc356 t
    ?runPnp t
    ?runAssemblyPdf t
    ?interactive nil
  )
  rEmpty = abcGetLastResult("production_package")
  fprintf(p "EMPTY_RES\\t%L|%s|%d\\n" resEmpty
    (if (and rEmpty rEmpty->status) then rEmpty->status else "none")
    (if (and rEmpty rEmpty->generatedFiles) then length(rEmpty->generatedFiles) else 0))

  ; 5. Reset settings clears ABC_SETTINGS attachment
  resetOk = abcResetSettingsRun(?interactive nil)
  hasAttAfter = if( axlGetAttachment("ABC_SETTINGS" 'string) then t else nil )
  fprintf(p "RESET_OK\\t%L|%L\\n" resetOk hasAttAfter)

  close(p)
)
''',
                encoding="utf-8",
            )

            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "exit",
            ]
            rc, stdout, stderr, jrl = _run_allegro_script(allegro_exe, brd_copy, tmp_dir, scr_lines, "prodpkg_full")
            diag = f"rc={rc}\n--- stdout ---\n{stdout}\n--- stderr ---\n{stderr}\n--- jrl ---\n{jrl[-4000:]}"
            self.assertEqual(rc, 0, diag)

            kv = dict(line.split("\t", 1) for line in report_path.read_text(encoding="utf-8").splitlines() if "\t" in line)
            design_name = kv.get("DESIGN_NAME", "")
            self.assertEqual(kv.get("REL_OUT"), "rel_named", kv)
            self.assertEqual(kv.get("PRINT_OK"), "t", kv)
            self.assertEqual(kv.get("SAVED_PCB"), "PCB100", kv)
            self.assertEqual(kv.get("SAVED_NC_INT"), "4", kv)
            self.assertEqual(kv.get("STOP_RES"), "nil|error|skipped", f"{kv}\n{diag}")

            self.assertTrue(kv.get("NAMED_RES", "").startswith("t|"), f"{kv}\n{diag}")
            self.assertTrue((out_named / "PCBA200_assembly.pdf").is_file(), diag)
            self.assertTrue((out_named / "gerbers" / "art_param.txt").is_file(), diag)
            self.assertFalse((out_named / "gerbers" / "nc_param.txt").exists(), "Staged nc_param.txt left in gerbers/")
            self.assertTrue(list((out_named / "gerbers").glob("PCB100_*.art")), diag)
            self.assertTrue(list((out_named / "gerbers" / "z-ctrl").glob("PCB100_Z-CTRL_*.art")), diag)
            self.assertFalse(list((out_named / "gerbers").glob("PCB100_Z-CTRL_*.art")), diag)

            # Verify full Gerber parity between nested Production Package gerbers/ and manual 1-level-deep run,
            # and verify NCLEGEND-SLOTS-* contains slot flashes inside the board outline (not legend-only).
            def _norm_gerber(path: pathlib.Path) -> str:
                return "\n".join(
                    ln for ln in path.read_text(encoding="utf-8", errors="replace").splitlines()
                    if not ln.startswith("G04 Origin Date:")
                )

            pkg_arts = sorted((out_named / "gerbers").glob("PCB100_*.art"))
            self.assertTrue(pkg_arts, diag)
            for pkg_art in pkg_arts:
                man_art = out_manual_art / pkg_art.name
                self.assertTrue(man_art.is_file(), f"Missing manual counterpart for {pkg_art.name}")
                self.assertEqual(
                    _norm_gerber(pkg_art),
                    _norm_gerber(man_art),
                    f"Gerber mismatch between production package and manual artwork for {pkg_art.name}",
                )

            slot_arts = list((out_named / "gerbers").glob("PCB100_NCLEGEND-SLOTS-*.art"))
            self.assertTrue(slot_arts, f"Expected NCLEGEND-SLOTS-*.art in {out_named / 'gerbers'}")
            for slot_art in slot_arts:
                cur_x = 0.0
                in_board_draws = 0
                for ln in slot_art.read_text(encoding="utf-8", errors="replace").splitlines():
                    mx = re.search(r"X(-?\d+)", ln)
                    if mx:
                        cur_x = int(mx.group(1)) / 1e5
                    if (ln.endswith("D01*") or ln.endswith("D03*")) and cur_x < 122.0:
                        in_board_draws += 1
                self.assertGreater(
                    in_board_draws,
                    0,
                    f"{slot_art.name} has zero draws inside board outline (slots missing, legend-only)",
                )
            nc_params = _parse_nc_param(out_named / "drill" / "nc_param.txt")
            self.assertEqual(nc_params.get("INTEGER-PLACES"), "4", nc_params)
            self.assertEqual(nc_params.get("DECIMAL-PLACES"), "3", nc_params)
            self.assertTrue(list((out_named / "drill").glob("PCB100-*.drl")), diag)
            self.assertTrue((out_named / "netlist" / "PCB100.ipc").is_file(), diag)
            self.assertTrue(list((out_named / "pnp").glob("PCBA200_*.txt")), diag)
            # Verify targeted cleanup left zero *,1 backups and zero signoise.run dirs
            self.assertEqual(list(out_named.rglob("*,1")), [], f"Leftover ,1 backups in {out_named}")
            self.assertFalse((out_named / "drill" / "signoise.run").exists(), "Leftover signoise.run in drill/")

            self.assertTrue(kv.get("EMPTY_RES", "").startswith("t|"), f"{kv}\n{diag}")
            self.assertTrue((out_empty / "assembly.pdf").is_file(), diag)
            self.assertTrue(list((out_empty / "gerbers").glob("01_*.art")), diag)
            self.assertTrue(list((out_empty / "gerbers" / "z-ctrl").glob("Z-CTRL_*.art")), diag)
            self.assertTrue(list((out_empty / "drill").glob("1-*.drl")), diag)
            self.assertTrue((out_empty / "netlist" / f"{design_name}.ipc").is_file(), diag)
            self.assertTrue((out_empty / "pnp" / "sm_top.txt").is_file(), diag)

            self.assertEqual(kv.get("RESET_OK"), "t|nil", kv)
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] prodpkg_full: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()


class TestAssemblyCheckWiring(unittest.TestCase):
    def test_package_wiring_for_assembly_check(self) -> None:
        il_path = REPO_ROOT / "tools" / "abc_assembly_check.il"
        spec_path = REPO_ROOT / "specs" / "assembly_check.md"
        self.assertTrue(il_path.is_file(), f"Missing SKILL file: {il_path}")
        self.assertTrue(spec_path.is_file(), f"Missing spec file: {spec_path}")

        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        il_text = il_path.read_text(encoding="utf-8")

        self.assertIn("tools/abc_assembly_check.il", init_text)
        self.assertIn("_abConsultToolsMenuItems", menu_text)
        self.assertIn("Assembly Drawing Check", menu_text)
        self.assertIn("abc_assembly_check", menu_text)
        self.assertIn("abcAssemblyCheckRun", il_text)
        self.assertIn("abcAssemblyCheckCmd", il_text)
        self.assertIn('axlCmdRegister("abc_assembly_check"', il_text)
        self.assertIn('_abcRecordLastResult("assembly_check"', il_text)
        # Native clickable HTML report viewer (no modal forms or confirmation popups)
        self.assertIn("axlUIViewFileCreate", il_text)
        self.assertIn("<HTML>", il_text)
        self.assertIn("xprobe:xy:", il_text)
        self.assertNotIn("axlUIConfirm", il_text)
        self.assertNotIn("axlFormCreate", il_text)


class TestAllegroAssemblyCheckFixtures(unittest.TestCase):
    def _skip_unless_ready(self) -> Tuple[str, pathlib.Path]:
        if _CONFIG.unit_only:
            self.skipTest("--unit-only specified")
        allegro_exe = resolve_allegro_exe(_CONFIG.allegro_exe)
        if not allegro_exe:
            self.skipTest("Allegro executable not found (pass --allegro or set ALLEGRO_EXE)")
        src_brd = _discover_primary_brd()
        if src_brd is None or not src_brd.is_file():
            self.skipTest("No local fixture board found under tests/fixtures")
        return allegro_exe, src_brd

    def test_assembly_check_rules_and_menu_order(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr = None if _CONFIG.keep_temp else tempfile.TemporaryDirectory(prefix="abc_asmchk_")
        tmp_dir = pathlib.Path(tempfile.mkdtemp(prefix="abc_asmchk_") if tmp_mgr is None else tmp_mgr.name)
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "asmchk_report.txt"
            menu_dump_path = tmp_dir / "asmchk_menu.men"
            helper_il = tmp_dir / "asmchk_test.il"
            scr_path = tmp_dir / "asmchk.scr"
            jrl_path = tmp_dir / "asmchk.jrl"

            helper_il.write_text(
                f"""procedure( abcTestAsmCheck()
  let( (p r1 d1 det1 lineErr1 shapeErr1 tbErr1 rotWarn1 rotErr1
        rotTests tbTests
        r2 d2 det2 lineErr2 shapeErr2
        badCmd menuIns1 menuIns2)
    p = outfile("{_skill_quote(report_path.as_posix())}" "w")

    ; 1. Baseline run on fixture board
    r1 = abcAssemblyCheckRun(?interactive nil)
    d1 = abcGetLastResult("assembly_check")
    det1 = d1->details
    lineErr1 = det1->lineErrorCount
    shapeErr1 = det1->shapeErrorCount
    tbErr1 = det1->textBlockErrorCount
    rotWarn1 = det1->rotWarnCount
    rotErr1 = det1->rotErrorCount
    fprintf(p "BASE_RUN\\t%L|%s|%d|%d|%d|%d|%d|%d\\n"
      r1 d1->status det1->lineCount lineErr1 shapeErr1 det1->refdesCount tbErr1 rotErr1)
    fprintf(p "BASE_LAYERS\\t%s||%s\\n"
      buildString(det1->geomLayers ",") buildString(det1->refdesLayers ","))

    ; 2. Rotation boundary unit tests
    rotTests = (
      _abcAsmClassifyRotation(0.0 nil) == 'ok &&
      _abcAsmClassifyRotation(45.0 nil) == 'ok &&
      _abcAsmClassifyRotation(90.0 nil) == 'ok &&
      _abcAsmClassifyRotation(90.5 nil) == 'warn &&
      _abcAsmClassifyRotation(135.0 nil) == 'warn &&
      _abcAsmClassifyRotation(135.5 nil) == 'error &&
      _abcAsmClassifyRotation(180.0 nil) == 'error &&
      _abcAsmClassifyRotation(270.0 nil) == 'error &&
      _abcAsmClassifyRotation(314.5 nil) == 'error &&
      _abcAsmClassifyRotation(315.0 nil) == 'warn &&
      _abcAsmClassifyRotation(359.0 nil) == 'warn &&
      _abcAsmClassifyRotation(0.0 t) == 'ok &&
      _abcAsmClassifyRotation(360.0 t) == 'ok &&
      _abcAsmClassifyRotation(270.0 t) == 'ok &&
      _abcAsmClassifyRotation(315.0 t) == 'ok &&
      _abcAsmClassifyRotation(269.5 t) == 'warn &&
      _abcAsmClassifyRotation(225.0 t) == 'warn &&
      _abcAsmClassifyRotation(25.0 t) == 'warn &&
      _abcAsmClassifyRotation(45.0 t) == 'warn &&
      _abcAsmClassifyRotation(45.5 t) == 'error &&
      _abcAsmClassifyRotation(224.5 t) == 'error &&
      _abcAsmClassifyRotation(90.0 t) == 'error &&
      _abcAsmClassifyRotation(180.0 t) == 'error
    )
    fprintf(p "ROT_TESTS\\t%L\\n" rotTests)

    ; 3. Text block name predicate tests (case-insensitive ASM_*)
    tbTests = (
      _abcAsmIsValidTextBlockName("Asm_12XX") &&
      _abcAsmIsValidTextBlockName("ASM_0402") &&
      _abcAsmIsValidTextBlockName("asm_small") &&
      !_abcAsmIsValidTextBlockName("Silk1") &&
      !_abcAsmIsValidTextBlockName("ASM") &&
      !_abcAsmIsValidTextBlockName("") &&
      _abcAsmFormatXY(list(1.25 3.5)) == "(1.25 3.50)" &&
      mapcar('cadddr _abcAsmSortEntries(list(
        list(1 "R2" "REF DES/ASSEMBLY_BOTTOM" "B_R2" "" nil)
        list(0 "R10" "REF DES/ASSEMBLY_TOP" "T_R10" "" nil)
        list(2 "<board>" "BOARD GEOMETRY/ASSEMBLY_NOTES" "O_BRD" "" nil)
        list(0 "R2" "REF DES/ASSEMBLY_TOP" "T_R2" "" nil)
        list(1 "R10" "REF DES/ASSEMBLY_BOTTOM" "B_R10" "" nil)
      ))) == '("T_R2" "T_R10" "B_R2" "B_R10" "O_BRD") &&
      _abcAsmHtmlProbeLink(list(12.4 45.1) "<board>") == "<a href=\\"xprobe:xy:12.40,45.10\\">&lt;board&gt;</a>"
    )
    fprintf(p "TB_TESTS\\t%L\\n" tbTests)

    ; 4. Synthetic geometry: tolerance lines (0.095, 0.105 pass; 0.120 fail) + 1 shape on ASSEMBLY_DETAIL
    axlDBCreateLine(list(list(1.0 1.0) list(5.0 1.0)) 0.095 "BOARD GEOMETRY/ASSEMBLY_NOTES")
    axlDBCreateLine(list(list(1.0 2.0) list(5.0 2.0)) 0.105 "BOARD GEOMETRY/ASSEMBLY_NOTES")
    axlDBCreateLine(list(list(1.0 3.0) list(5.0 3.0)) 0.120 "BOARD GEOMETRY/ASSEMBLY_NOTES")
    axlDBCreateRectangle(list(list(1.0 4.0) list(3.0 6.0)) t "BOARD GEOMETRY/ASSEMBLY_DETAIL")

    r2 = abcAssemblyCheckRun(?interactive nil)
    d2 = abcGetLastResult("assembly_check")
    det2 = d2->details
    lineErr2 = det2->lineErrorCount
    shapeErr2 = det2->shapeErrorCount
    fprintf(p "SYNTH_DELTA\\t%d|%d\\n" (lineErr2 - lineErr1) (shapeErr2 - shapeErr1))

    ; 5. Invalid CLI arg rejected
    badCmd = abcAssemblyCheckCmd("unexpected_arg")
    fprintf(p "BAD_CMD\\t%L\\n" badCmd)

    ; 6. Menu insertion, hot-reload rebuild, and Tools position
    menuIns1 = abConsultInsertMenu()
    menuIns2 = abConsultInsertMenu(t)
    axlUIMenuDump("{_skill_quote(menu_dump_path.as_posix())}")
    fprintf(p "MENU_OK\\t%L|%L|%L\\n" menuIns1 menuIns2 fixp(axlUIMenuFind(nil "abc_assembly_check")))

    close(p)
  )
)
""",
                encoding="utf-8",
            )
            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "skill abcTestAsmCheck()",
                "skill axlSaveDesign(?noConfirm t)",
                "exit",
            ]

            rc, stdout, _stderr, jrl_text = _run_allegro_script(
                allegro_exe,
                brd_copy,
                tmp_dir,
                scr_lines,
                "asmchk",
            )
            diag = f"rc={rc}\n--- STDOUT ---\n{stdout[-2500:]}\n--- JRL ---\n{jrl_text[-2500:]}"
            self.assertEqual(rc, 0, diag)
            self.assertTrue(report_path.is_file(), diag)

            kv: Dict[str, str] = {}
            for line in report_path.read_text(encoding="utf-8").splitlines():
                if "\t" in line:
                    k, v = line.split("\t", 1)
                    kv[k] = v

            base_parts = kv.get("BASE_RUN", "").split("|")
            self.assertEqual(len(base_parts), 8, kv)
            self.assertGreater(int(base_parts[2]), 0, kv)  # lineCount > 0
            self.assertGreater(int(base_parts[3]), 0, kv)  # lineErrorCount > 0 (e.g. FID5 0.05 mm)
            self.assertGreater(int(base_parts[5]), 0, kv)  # refdesCount > 0
            self.assertGreater(int(base_parts[6]), 0, kv)  # textBlockErrorCount > 0

            layers_str = kv.get("BASE_LAYERS", "")
            for expected_lay in (
                "PACKAGE GEOMETRY/ASSEMBLY_TOP",
                "PACKAGE GEOMETRY/ASSEMBLY_BOTTOM",
                "BOARD GEOMETRY/ASSEMBLY_DETAIL",
                "BOARD GEOMETRY/ASSEMBLY_NOTES",
                "REF DES/ASSEMBLY_TOP",
                "REF DES/ASSEMBLY_BOTTOM",
            ):
                self.assertIn(expected_lay, layers_str, layers_str)

            self.assertEqual(kv.get("ROT_TESTS"), "t", kv)
            self.assertEqual(kv.get("TB_TESTS"), "t", kv)
            self.assertEqual(kv.get("SYNTH_DELTA"), "1|1", kv)
            self.assertEqual(kv.get("BAD_CMD"), "nil", kv)
            self.assertEqual(kv.get("MENU_OK"), "t|t|t", kv)

            # Verify console output format
            combined = _non_echo_output(stdout, jrl_text)
            self.assertIn("AB-Consult Assembly Drawing Check:", combined)
            self.assertIn("[1/4] Assembly Line Widths", combined)
            self.assertIn("[2/4] Assembly Shapes", combined)
            self.assertIn("[3/4] Assembly RefDes Text Blocks", combined)
            self.assertIn("[4/4] Assembly RefDes Rotations", combined)
            self.assertIn("Summary:", combined)

            # Verify menu dump ordering: single AB-Consult, Output < Tools < Developer
            self.assertTrue(menu_dump_path.is_file(), diag)
            menu_dump = menu_dump_path.read_text(encoding="utf-8", errors="replace")
            self.assertEqual(menu_dump.count('POPUP "AB-Consult"'), 1, menu_dump[-1500:])
            idx_out = menu_dump.find('POPUP "Output"')
            idx_tools = menu_dump.find('POPUP "Tools"')
            idx_dev = menu_dump.find('POPUP "Developer"')
            self.assertNotEqual(idx_out, -1, menu_dump[-1000:])
            self.assertNotEqual(idx_tools, -1, menu_dump[-1000:])
            self.assertNotEqual(idx_dev, -1, menu_dump[-1000:])
            self.assertLess(idx_out, idx_tools)
            self.assertLess(idx_tools, idx_dev)
            self.assertIn("Assembly Drawing Check", menu_dump)
            self.assertIn("abc_assembly_check", menu_dump)
            self.assertIn("RefDes Tune", menu_dump)
            self.assertIn("abc_refdes_tune", menu_dump)
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] asmchk: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()


class TestRefdesTuneWiring(unittest.TestCase):
    def test_package_wiring_for_refdes_tune(self) -> None:
        il_path = REPO_ROOT / "tools" / "abc_refdes_tune.il"
        spec_path = REPO_ROOT / "specs" / "refdes_tune.md"
        self.assertTrue(il_path.is_file(), f"Missing SKILL file: {il_path}")
        self.assertTrue(spec_path.is_file(), f"Missing spec file: {spec_path}")

        init_text = (REPO_ROOT / "ab_consult_init.il").read_text(encoding="utf-8")
        menu_text = (REPO_ROOT / "ab_consult_menu.il").read_text(encoding="utf-8")
        il_text = il_path.read_text(encoding="utf-8")

        idx_common = init_text.find("tools/abc_common.il")
        idx_rdt = init_text.find("tools/abc_refdes_tune.il")
        self.assertNotEqual(idx_common, -1)
        self.assertNotEqual(idx_rdt, -1)
        self.assertLess(idx_common, idx_rdt)

        self.assertIn("_abConsultToolsMenuItems", menu_text)
        self.assertIn("RefDes Tune", menu_text)
        self.assertIn("abc_refdes_tune", menu_text)

        self.assertIn("procedure( abcRefdesTuneRun(", il_text)
        self.assertIn("procedure( abcRefdesTuneAutoSetupBlocks(", il_text)
        self.assertIn("procedure( abcRefdesTuneCmd(", il_text)
        self.assertIn('"abc_refdes_tune"', il_text)
        self.assertIn("axlCmdRegister(", il_text)
        self.assertIn("axlMiniStatusLoad(", il_text)
        self.assertIn('GROUP \\"Center / Fit\\"', il_text)
        self.assertIn('GROUP \\"Batch\\"', il_text)
        self.assertNotIn('GROUP \\"Target\\"', il_text)
        self.assertNotIn('GROUP \\"Mirror\\"', il_text)
        self.assertNotIn("mirror_mode", il_text)
        self.assertNotIn("clearance_mm", il_text)
        self.assertIn("FIELD auto_setup_btn", il_text)
        self.assertIn("FIELD opt_highlight", il_text)
        self.assertIn('MENUBUTTON \\"Save\\"', il_text)
        self.assertIn('MENUBUTTON \\"Done\\"', il_text)
        self.assertIn('_abcRecordLastResult("refdes_tune"', il_text)
        self.assertIn('_abcRdtSettingsSection = "refdes_tune"', il_text)

        for key in (
            "side_filter",
            "rotate",
            "center",
            "fit",
            "dx_mm",
            "dy_mm",
            "rot_mode",
            "top_horiz_deg",
            "top_vert_deg",
            "bot_horiz_deg",
            "bot_vert_deg",
            "offset_corr_mm",
            "tb_prefix",
            "tb_min_id",
            "tb_max_id",
            "margin_pct",
            "highlight_issues",
        ):
            self.assertIn(f'"{key}"', il_text, f"Missing [refdes_tune] setting key: {key}")


class TestAllegroRefdesTuneFixtures(unittest.TestCase):
    def _skip_unless_ready(self) -> Tuple[str, pathlib.Path]:
        if _CONFIG.unit_only:
            self.skipTest("--unit-only specified")
        allegro_exe = resolve_allegro_exe(_CONFIG.allegro_exe)
        if not allegro_exe:
            self.skipTest("Allegro executable not found (pass --allegro or set ALLEGRO_EXE)")
        src_brd = _discover_primary_brd()
        if src_brd is None or not src_brd.is_file():
            self.skipTest("No local fixture board found under tests/fixtures")
        return allegro_exe, src_brd

    def test_refdes_tune_end_to_end(self) -> None:
        allegro_exe, src_brd = self._skip_unless_ready()
        tmp_mgr = None if _CONFIG.keep_temp else tempfile.TemporaryDirectory(prefix="abc_rdt_")
        tmp_dir = pathlib.Path(tempfile.mkdtemp(prefix="abc_rdt_") if tmp_mgr is None else tmp_mgr.name)
        try:
            brd_copy = tmp_dir / src_brd.name
            shutil.copy2(src_brd, brd_copy)
            report_path = tmp_dir / "rdt_report.txt"
            menu_dump_path = tmp_dir / "rdt_menu.men"
            helper_il = tmp_dir / "rdt_test.il"

            helper_il.write_text(
                f"""procedure( _rdtTestFindRefText(sym)
  let( (lay found)
    lay = if( sym->isMirrored then "REF DES/ASSEMBLY_BOTTOM" else "REF DES/ASSEMBLY_TOP" )
    found = nil
    foreach( ch sym->children
      when( !found && ch->objType == "text" && stringp(ch->layer) && upperCase(ch->layer) == lay
        found = ch
      )
    )
    found
  )
)

procedure( abcTestRefdesTune()
  let( (p design id param sizes sz
        topHorizSym topVertSym botHorizSym botVertSym fixedSym
        sym obb isHoriz txt
        rNoMatch dNoMatch
        rAll dAll detAll rAsmChk dAsmChk detAsmChk
        rPass2 snap1 snap2 idemOk
        rOvr tTH tTV tBH tBV
        rPiv oldCtr newCtr pivOk
        symAngTests
        rCtr1 xy1 h1 rCtr2 xy2 dxOk dyOk offOk
        rFitSmall tbSmall rFitBig tbBig rClamp dClamp
        rFixSym fixSymOk rFixTxt dFixTxt fixTxtRotBefore fixTxtRotAfter fixTxtOk
        rSideTop dSideTop rSideBot dSideBot
        rMirNone mirNoneOk
        saveOk loadedCfg persistOk
        rBatch rBad1 rBad2
        menuIns1 menuIns2)
    p = outfile("{_skill_quote(report_path.as_posix())}" "w")
    design = axlDBGetDesign()

    ; 0. Provision ASM_AUTO_00..ASM_AUTO_10 (IDs 54..64) via abcRefdesTuneAutoSetupBlocks (0.10..1.00 mm Consolas-matched)
    let( (rAuto autoOk idx expName expH expW expCs expLs expPw actName)
      rAuto = abcRefdesTuneAutoSetupBlocks(?interactive nil)
      autoOk = rAuto
      for( idx 0 10
        id = 54 + idx
        param = axlGetParam(sprintf(nil "paramTextBlock:%d" id))
        expName = sprintf(nil "ASM_AUTO_%02d" idx)
        actName = _abcRdtResolveBlockName(id param)
        expH  = 0.10 * expt(1.00 / 0.10 float(idx) / 10.0)
        expW  = expH / 1.3
        expCs = expW / 8.0
        expLs = 1.3 * expH
        expPw = expW / 6.0
        unless( param && actName == expName &&
                abs(float(param->height) - expH) < 0.002 &&
                abs(float(param->width) - expW) < 0.002 &&
                abs(float(param->charSpace) - expCs) < 0.002 &&
                abs(float(param->lineSpace) - expLs) < 0.002 &&
                abs(float(param->photoWidth) - expPw) < 0.002
          autoOk = nil
        )
      )
      fprintf(p "AUTO_SETUP_OK\\t%L\\n" autoOk)
    )
    ; 0b. Planar minimal-face body detection (U20, SW1, D6 SOT-23, open-segment fallback) + outlineWidth deduction (C39)
    let( (u20Sym u20Obb sw1Sym sw1Obb d6Sym d6Obb openSym openObb
          mkLine mkUPath cands obbNoW obbWithW pickNoW pickWithW)
      mkLine = lambda((x1 y1 x2 y2 @optional (w 0.10))
        list(nil 'objType "path" 'layer "PACKAGE GEOMETRY/ASSEMBLY_TOP"
          'segments list(list(nil 'width w 'startEnd list(list(x1 y1) list(x2 y2))))))
      mkUPath = lambda((pts @optional (w 0.10))
        let( (segs cur)
          segs = nil
          cur = pts
          while( cdr(cur)
            segs = cons(list(nil 'width w 'startEnd list(car(cur) cadr(cur))) segs)
            cur = cdr(cur)
          )
          list(nil 'objType "path" 'layer "PACKAGE GEOMETRY/ASSEMBLY_TOP" 'segments reverse(segs))
        ))

      ; U20 pattern: 4 separate open body lines (10x6 mm centered at (5,3)) + Pin-1 circle (r=0.5 mm) inside corner
      u20Sym = list(nil 'xy list(0.0 0.0) 'rotation 0.0 'children list(
        funcall(mkLine 0.0 0.0 10.0 0.0)
        funcall(mkLine 10.0 0.0 10.0 6.0)
        funcall(mkLine 10.0 6.0 0.0 6.0)
        funcall(mkLine 0.0 6.0 0.0 0.0)
        list(nil 'objType "path" 'layer "PACKAGE GEOMETRY/ASSEMBLY_TOP"
          'segments list(list(nil 'isCircle t 'xy list(1.5 4.5) 'radius 0.5 'width 0.10)))
      ))
      u20Obb = _abcRdtComputeOutlineObb(u20Sym "PACKAGE GEOMETRY/ASSEMBLY_TOP")

      ; SW1 pattern: main switch body (6x6 mm at [-3..3, -3..3]) + T-junction top lever (1.5x8 mm) + T-junction bottom actuator (3.5x5 mm)
      sw1Sym = list(nil 'xy list(0.0 0.0) 'rotation 0.0 'children list(
        funcall(mkLine -3.0 -3.0 3.0 -3.0)
        funcall(mkLine 3.0 -3.0 3.0 3.0)
        funcall(mkLine 3.0 3.0 -3.0 3.0)
        funcall(mkLine -3.0 3.0 -3.0 -3.0)
        funcall(mkUPath list(list(-0.75 3.0) list(-0.75 11.0) list(0.75 11.0) list(0.75 3.0)))
        funcall(mkUPath list(list(-1.75 -3.0) list(-1.75 -8.0) list(1.75 -8.0) list(1.75 -3.0)))
      ))
      sw1Obb = _abcRdtComputeOutlineObb(sw1Sym "PACKAGE GEOMETRY/ASSEMBLY_TOP")

      ; D6 SOT-23 pattern: 2.9x1.3 mm body (4 separate open lines) + 3 protruding T-junction lead U-paths
      d6Sym = list(nil 'xy list(0.0 0.0) 'rotation 0.0 'children list(
        funcall(mkLine -1.45 -0.65 1.45 -0.65)
        funcall(mkLine 1.45 -0.65 1.45 0.65)
        funcall(mkLine 1.45 0.65 -1.45 0.65)
        funcall(mkLine -1.45 0.65 -1.45 -0.65)
        funcall(mkUPath list(list(-1.15 -0.65) list(-1.15 -1.25) list(-0.75 -1.25) list(-0.75 -0.65)))
        funcall(mkUPath list(list(0.75 -0.65) list(0.75 -1.25) list(1.15 -1.25) list(1.15 -0.65)))
        funcall(mkUPath list(list(-0.20 0.65) list(-0.20 1.25) list(0.20 1.25) list(0.20 0.65)))
      ))
      d6Obb = _abcRdtComputeOutlineObb(d6Sym "PACKAGE GEOMETRY/ASSEMBLY_TOP")

      ; Open-segment fallback (2 parallel open lines, zero bounded faces)
      openSym = list(nil 'xy list(0.0 0.0) 'rotation 0.0 'children list(
        funcall(mkLine 0.0 0.0 6.0 0.0)
        funcall(mkLine 0.0 3.0 6.0 3.0)
      ))
      openObb = _abcRdtComputeOutlineObb(openSym "PACKAGE GEOMETRY/ASSEMBLY_TOP")

      fprintf(p "PLANAR_FACES_OK\\t%L\\n"
        (u20Obb && sw1Obb && d6Obb && openObb &&
         abs(u20Obb->localW - 10.0) < 0.01 && abs(u20Obb->localH - 6.0) < 0.01 &&
         abs(car(u20Obb->center) - 5.0) < 0.01 && abs(cadr(u20Obb->center) - 3.0) < 0.01 &&
         abs(u20Obb->outlineWidth - 0.10) < 0.005 &&
         abs(sw1Obb->localW - 6.0) < 0.01 && abs(sw1Obb->localH - 6.0) < 0.01 &&
         abs(car(sw1Obb->center) - 0.0) < 0.01 && abs(cadr(sw1Obb->center) - 0.0) < 0.01 &&
         abs(d6Obb->localW - 2.9) < 0.01 && abs(d6Obb->localH - 1.3) < 0.01 &&
         abs(car(d6Obb->center) - 0.0) < 0.01 && abs(cadr(d6Obb->center) - 0.0) < 0.01 &&
         abs(openObb->localW - 6.0) < 0.01 && abs(openObb->localH - 3.0) < 0.01))

      ; C39 outline-width deduction: 0.10 mm outlineWidth reduces clearHt/clearLen before marginPct
      cands = _abcRdtCollectCandidateBlocks("ASM_AUTO_" 54 64)
      ; localH=0.38 => no width: availHt=0.266; outlineWidth=0.10 => clearHt=0.28, availHt=0.196 (steps down to smaller block)
      obbNoW   = list(nil 'center list(0.0 0.0) 'localW 2.0 'localH 0.38 'thetaDeg 0.0 'outlineWidth 0.0)
      obbWithW = list(nil 'center list(0.0 0.0) 'localW 2.0 'localH 0.38 'thetaDeg 0.0 'outlineWidth 0.10)
      pickNoW   = car(_abcRdtPickFittingBlock("C39" obbNoW   0.0 15.0 cands))
      pickWithW = car(_abcRdtPickFittingBlock("C39" obbWithW 0.0 15.0 cands))
      fprintf(p "OUTLINE_WIDTH_OK\\t%L\\n" (pickNoW && pickWithW && pickNoW->id > pickWithW->id))
    )
    ; Decoy block outside 54..64 with matching prefix
    when( isCallable('axlDBTextBlockSetName)
      axlDBTextBlockSetName(9 "ASM_AUTO_OUTSIDE")
    )

    ; 1. Zero-match prefix error check
    rNoMatch = abcRefdesTuneRun(?tbPrefix "NO_SUCH_PREFIX_" ?fit t ?interactive nil)
    dNoMatch = abcGetLastResult("refdes_tune")
    fprintf(p "NO_MATCH\\t%L|%L|%s\\n" rNoMatch dNoMatch->ok dNoMatch->status)

    ; 2. Locate representative Top/Bottom horizontal/vertical symbols and a FIXED symbol
    topHorizSym = nil
    topVertSym = nil
    botHorizSym = nil
    botVertSym = nil
    fixedSym = nil
    foreach( comp design->components
      sym = comp->symbol
      when( sym
        txt = _rdtTestFindRefText(sym)
        when( txt && !(txt->prop && txt->prop->FIXED)
          obb = _abcRdtComputeOutlineObb(sym (if sym->isMirrored then "PACKAGE GEOMETRY/ASSEMBLY_BOTTOM" else "PACKAGE GEOMETRY/ASSEMBLY_TOP"))
          when( obb && abs(obb->localW - obb->localH) > 0.2
            let( (longDeg longRad)
              longDeg = if( obb->localW > obb->localH then obb->thetaDeg else (obb->thetaDeg + 90.0) )
              longRad = longDeg * _abcRdtDegToRad
              isHoriz = (abs(cos(longRad)) >= abs(sin(longRad)))
              if( sym->isMirrored then
                when( !botHorizSym && isHoriz botHorizSym = sym )
                when( !botVertSym && !isHoriz && min(obb->localW obb->localH) < 1.5 botVertSym = sym )
              else
                when( !topHorizSym && isHoriz topHorizSym = sym )
                when( !topVertSym && !isHoriz && min(obb->localW obb->localH) < 1.5 topVertSym = sym )
              )
            )
          )
          when( !fixedSym && sym->prop && sym->prop->FIXED && obb
            fixedSym = sym
          )
        )
      )
    )
    fprintf(p "FOUND_SYMS\\t%L|%L|%L|%L|%L\\n"
      (and topHorizSym t) (and topVertSym t) (and botHorizSym t) (and botVertSym t) (and fixedSym t))

    ; 3. Full-board default run + Pass-2 idempotency + abc_assembly_check compatibility
    rAll = abcRefdesTuneRun(?sideFilter "both" ?rotate t ?center t ?fit t ?rotMode "longest_side" ?interactive nil)
    dAll = abcGetLastResult("refdes_tune")
    detAll = dAll->details
    fprintf(p "ALL_RUN\\t%L|%d|%d|%d|%d\\n"
      rAll detAll->processedCount detAll->updatedCount detAll->skippedCount length(detAll->candidateBlocks))

    ; Verify candidate blocks excluded decoy #9
    fprintf(p "NO_DECOY9\\t%L\\n" null(member("9:ASM_AUTO_OUTSIDE" detAll->candidateBlocks)))

    ; 3b. Auto-Nudge verification on J16, MH1, and MH3 (nudged with full clearance, inside body) vs U22/D6 (not nudged)
    let( (rNudge dNudge detNudge rClear dClear detClear nudgeGeomOk
          refName symN txtN obbN blkM nC tLen tHt rotR upX upY capX capY
          thetaR cosN sinN lPt lb padN uMm redI yelI)
      rNudge = abcRefdesTuneRun(?symbols '("J16" "MH1" "MH3") ?rotate t ?center t ?fit t ?interactive nil)
      dNudge = abcGetLastResult("refdes_tune")
      detNudge = dNudge->details
      uMm = float(axlMKSConvert(1.0 "mm"))
      nudgeGeomOk = (rNudge && detNudge->nudgedCount == 3 &&
                     member("J16" detNudge->nudgedRefdes) &&
                     member("MH1" detNudge->nudgedRefdes) &&
                     member("MH3" detNudge->nudgedRefdes) &&
                     detNudge->highlightedVerifyCount == 3)
      foreach( refName '("J16" "MH1" "MH3")
        symN = car(car(_abcRdtResolveSymbolList(design list(refName))))
        when( symN
          txtN = _rdtTestFindRefText(symN)
          obbN = _abcRdtComputeOutlineObb(symN (if symN->isMirrored then "PACKAGE GEOMETRY/ASSEMBLY_BOTTOM" else "PACKAGE GEOMETRY/ASSEMBLY_TOP"))
          when( txtN && obbN && obbN->localBounds
            blkM = _abcRdtGetBlockMetrics(txtN->textBlock)
            nC = max(1 strlen(txtN->text))
            tLen = float(nC) * blkM->width + float(max(0 (nC - 1))) * blkM->charSpace + blkM->photoWidth
            tHt  = blkM->height + blkM->photoWidth
            rotR = float(txtN->rotation) * _abcRdtDegToRad
            upX = -sin(rotR)
            upY =  cos(rotR)
            capX = float(car(txtN->xy))  + (blkM->height / 2.0) * upX
            capY = float(cadr(txtN->xy)) + (blkM->height / 2.0) * upY
            thetaR = obbN->thetaDeg * _abcRdtDegToRad
            cosN = cos(-thetaR)
            sinN = sin(-thetaR)
            lPt = _abcRdtBoardToLocal(list(capX capY) obbN->ox obbN->oy cosN sinN)
            lb = obbN->localBounds
            padN = (obbN->outlineWidth / 2.0) + max(0.10 * uMm (0.15 * tHt))
            unless( car(lPt) >= car(lb) && car(lPt) <= cadr(lb) &&
                    cadr(lPt) >= caddr(lb) && cadr(lPt) <= cadddr(lb) &&
                    !_abcRdtHasInternalOverlapP(car(lPt) cadr(lPt) tLen tHt (float(txtN->rotation) - obbN->thetaDeg) obbN padN)
              nudgeGeomOk = nil
            )
          )
        )
      )
      rClear = abcRefdesTuneRun(?symbols list("D6" topHorizSym) ?rotate t ?center t ?fit t ?interactive nil)
      dClear = abcGetLastResult("refdes_tune")
      detClear = dClear->details
      fprintf(p "NUDGE_OK\\t%L|%L|%d|%d\\n"
        (and nudgeGeomOk t)
        (and rClear detClear->nudgedCount == 0 detClear->overlapCount == 0)
        detAll->nudgedCount
        detAll->overlapCount)

      redI = _abcRdtFindClosestPaletteColor(255 0 0)
      yelI = _abcRdtFindClosestPaletteColor(255 255 0)
      fprintf(p "HIGHLIGHT_OK\\t%L|%d|%d\\n"
        (fixp(redI) && fixp(yelI) && redI >= 1 && yelI >= 1 && redI != yelI)
        detAll->highlightedSkippedCount
        detAll->highlightedVerifyCount)
    )

    ; Snapshot topHorizSym and botVertSym after Pass 1
    txt = _rdtTestFindRefText(topHorizSym)
    snap1 = list(txt->xy txt->rotation txt->isMirrored txt->textBlock txt->justify)
    rPass2 = abcRefdesTuneRun(?symbols list(topHorizSym botVertSym) ?sideFilter "both" ?rotate t ?center t ?fit t ?rotMode "longest_side" ?interactive nil)
    txt = _rdtTestFindRefText(topHorizSym)
    snap2 = list(txt->xy txt->rotation txt->isMirrored txt->textBlock txt->justify)
    idemOk = (
      rPass2 &&
      abs(car(car(snap1)) - car(car(snap2))) < 0.001 &&
      abs(cadr(car(snap1)) - cadr(car(snap2))) < 0.001 &&
      abs(cadr(snap1) - cadr(snap2)) < 0.001 &&
      caddr(snap1) == caddr(snap2) &&
      cadddr(snap1) == cadddr(snap2) &&
      nth(4 snap1) == nth(4 snap2)
    )
    fprintf(p "IDEM_OK\\t%L\\n" idemOk)

    ; Verify default orthogonal angles on Top/Bottom H/V and bottom mirroring
    tTH = _rdtTestFindRefText(topHorizSym)
    tTV = _rdtTestFindRefText(topVertSym)
    tBH = _rdtTestFindRefText(botHorizSym)
    tBV = _rdtTestFindRefText(botVertSym)
    fprintf(p "DEFAULT_ANGLES\\t%.1f|%.1f|%.1f|%.1f|%L|%L\\n"
      tTH->rotation tTV->rotation tBH->rotation tBV->rotation
      tTH->isMirrored tBH->isMirrored)

    ; Verify horizontal preference on large vertical parts (C35 / J6 / U13 / SW1 -> 0 deg at tb#16, narrow D14 -> 90 deg)
    let( (c35Sym j6Sym u13Sym sw1Sym d14Sym tC35 tJ6 tU13 tSw1 tD14)
      c35Sym = car(car(_abcRdtResolveSymbolList(design list("C35"))))
      j6Sym  = car(car(_abcRdtResolveSymbolList(design list("J6"))))
      u13Sym = car(car(_abcRdtResolveSymbolList(design list("U13"))))
      sw1Sym = car(car(_abcRdtResolveSymbolList(design list("SW1"))))
      d14Sym = car(car(_abcRdtResolveSymbolList(design list("D14"))))
      tC35 = (and c35Sym _rdtTestFindRefText(c35Sym))
      tJ6  = (and j6Sym  _rdtTestFindRefText(j6Sym))
      tU13 = (and u13Sym _rdtTestFindRefText(u13Sym))
      tSw1 = (and sw1Sym _rdtTestFindRefText(sw1Sym))
      tD14 = (and d14Sym _rdtTestFindRefText(d14Sym))
      fprintf(p "HORIZ_PREF_OK\\t%L\\n"
        (tC35 && tJ6 && tU13 && tSw1 && tD14 &&
         abs(tC35->rotation - 0.0) < 0.01 && atoi(tC35->textBlock) == 64 &&
         abs(tJ6->rotation  - 0.0) < 0.01 && atoi(tJ6->textBlock)  == 64 &&
         abs(tU13->rotation - 0.0) < 0.01 && atoi(tU13->textBlock) == 64 &&
         abs(tSw1->rotation - 0.0) < 0.01 && atoi(tSw1->textBlock) == 64 &&
         abs(tD14->rotation - 90.0) < 0.01))
    )

    ; Verify exact cap-height optical centering (baseline xy == outline center - (height/2)*up) on Top and Bottom
    obb = _abcRdtComputeOutlineObb(topHorizSym "PACKAGE GEOMETRY/ASSEMBLY_TOP")
    let( (hTop botObb hBot)
      hTop = _abcRdtGetBlockHeight(tTH->textBlock)
      botObb = _abcRdtComputeOutlineObb(botVertSym "PACKAGE GEOMETRY/ASSEMBLY_BOTTOM")
      hBot = _abcRdtGetBlockHeight(tBV->textBlock)
      ; Top horizontal (rot=0): up=(0, 1) -> xy = (cx, cy - hTop/2)
      ; Bottom vertical (rot=270): up=(1, 0) -> xy = (cx - hBot/2, cy)
      fprintf(p "CENTER_CHECK\\t%L\\n"
        (botObb &&
         abs(car(tTH->xy) - car(obb->center)) < 0.01 &&
         abs(cadr(tTH->xy) - (cadr(obb->center) - hTop / 2.0)) < 0.01 &&
         tTH->justify == "CENTER" &&
         abs(car(tBV->xy) - (car(botObb->center) - hBot / 2.0)) < 0.01 &&
         abs(cadr(tBV->xy) - cadr(botObb->center)) < 0.01 &&
         tBV->justify == "CENTER"))
    )

    ; Verify abc_assembly_check compatibility on tuned RefDes (Rules #3 and #4)
    rAsmChk = abcAssemblyCheckRun(?interactive nil)
    dAsmChk = abcGetLastResult("assembly_check")
    detAsmChk = dAsmChk->details
    fprintf(p "ASM_COMPAT\\t%d|%d|%d\\n"
      detAsmChk->textBlockErrorCount detAsmChk->rotErrorCount detAsmChk->rotWarnCount)

    ; 4. Custom orthogonal angle overrides
    rOvr = abcRefdesTuneRun(
      ?symbols list(topHorizSym topVertSym botHorizSym botVertSym)
      ?rotMode "longest_side"
      ?topHorizDeg 180 ?topVertDeg 270 ?botHorizDeg 180 ?botVertDeg 90
      ?rotate t ?center t ?fit nil ?interactive nil
    )
    tTH = _rdtTestFindRefText(topHorizSym)
    tTV = _rdtTestFindRefText(topVertSym)
    tBH = _rdtTestFindRefText(botHorizSym)
    tBV = _rdtTestFindRefText(botVertSym)
    fprintf(p "OVR_ANGLES\\t%L|%.1f|%.1f|%.1f|%.1f\\n"
      rOvr tTH->rotation tTV->rotation tBH->rotation tBV->rotation)

    ; 5. In-place pivot around visual center when center=nil
    oldCtr = _abcRdtBBoxCenter(tTH->bBox)
    rPiv = abcRefdesTuneRun(
      ?symbols list(topHorizSym)
      ?topHorizDeg 0 ?rotate t ?center nil ?fit nil ?interactive nil
    )
    tTH = _rdtTestFindRefText(topHorizSym)
    newCtr = _abcRdtBBoxCenter(tTH->bBox)
    pivOk = (rPiv && oldCtr && newCtr &&
      abs(car(oldCtr) - car(newCtr)) < 0.02 &&
      abs(cadr(oldCtr) - cadr(newCtr)) < 0.02 &&
      abs(tTH->rotation - 0.0) < 0.01)
    fprintf(p "PIVOT_OK\\t%L\\n" pivOk)

    ; 6. sym_angle non-orthogonal readability tests (Top & Bottom)
    symAngTests = (
      abs(_abcRdtComputeSymAngleRot(0.0 nil) - 0.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(45.0 nil) - 45.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(90.0 nil) - 90.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(135.0 nil) - 135.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(150.0 nil) - 330.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(210.0 nil) - 30.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(315.0 nil) - 135.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(0.0 t) - 0.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(45.0 t) - 225.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(90.0 t) - 270.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(135.0 t) - 315.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(150.0 t) - 330.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(210.0 t) - 30.0) < 0.01 &&
      abs(_abcRdtComputeSymAngleRot(315.0 t) - 315.0) < 0.01
    )
    fprintf(p "SYM_ANGLE_OK\\t%L\\n" symAngTests)

    ; 7. Center offsets: dxMm, dyMm, offsetCorrMm
    rCtr1 = abcRefdesTuneRun(?symbols list(topHorizSym) ?topHorizDeg 0 ?rotate t ?center t ?fit nil ?dxMm 0.0 ?dyMm 0.0 ?offsetCorrMm 0.0 ?interactive nil)
    xy1 = _rdtTestFindRefText(topHorizSym)->xy
    rCtr2 = abcRefdesTuneRun(?symbols list(topHorizSym) ?topHorizDeg 0 ?rotate t ?center t ?fit nil ?dxMm 1.25 ?dyMm -0.75 ?offsetCorrMm 0.30 ?interactive nil)
    xy2 = _rdtTestFindRefText(topHorizSym)->xy
    dxOk = abs((car(xy2) - car(xy1)) - 1.25) < 0.01
    dyOk = abs((cadr(xy2) - cadr(xy1)) - (-0.75 + 0.30)) < 0.01
    fprintf(p "OFFSETS_OK\\t%L\\n" (rCtr1 && rCtr2 && dxOk && dyOk))

    ; 8. Fit proportional marginPct & small-outline clamping fallback
    let( (smallSym)
      smallSym = nil
      foreach( comp design->components
        sym = comp->symbol
        when( !smallSym && sym && !sym->isMirrored && _rdtTestFindRefText(sym)
          obb = _abcRdtComputeOutlineObb(sym "PACKAGE GEOMETRY/ASSEMBLY_TOP")
          when( obb && obb->localW > 0.3 && obb->localH > 0.3 && min(obb->localW obb->localH) <= 1.2
            smallSym = sym
          )
        )
      )
      unless( smallSym smallSym = topHorizSym )
      rFitSmall = abcRefdesTuneRun(?symbols list(smallSym) ?rotate t ?center t ?fit t ?marginPct 10.0 ?interactive nil)
      tbSmall = atoi(_rdtTestFindRefText(smallSym)->textBlock)
      rClamp = abcRefdesTuneRun(?symbols list(smallSym) ?rotate t ?center t ?fit t ?marginPct 45.0 ?interactive nil)
      dClamp = abcGetLastResult("refdes_tune")
      tbBig = atoi(_rdtTestFindRefText(smallSym)->textBlock)
      fprintf(p "FIT_CLAMP\\t%L|%d|%d|%d|%d\\n"
        (rFitSmall && rClamp) tbSmall tbBig dClamp->details->clampedCount length(dClamp->details->clampedRefdes))
    )

    ; 9. FIXED symbol allowed vs FIXED text skipped (full abcRefdesTuneRun path on real DB symbol)
    rFixSym = abcRefdesTuneRun(?symbols list(fixedSym) ?topHorizDeg 180 ?topVertDeg 270 ?botHorizDeg 180 ?botVertDeg 90 ?rotate t ?center t ?fit t ?interactive nil)
    fixSymOk = (rFixSym && abcGetLastResult("refdes_tune")->details->updatedCount >= 1)

    let( (origFixFn fixXyBefore fixXyAfter addedProp)
      tTH = _rdtTestFindRefText(topHorizSym)
      fixTxtRotBefore = tTH->rotation
      fixXyBefore = tTH->xy
      ; SPB 23.1 built-in FIXED dict omits "text", so try native axlDBAddProp first and fall back
      ; to simulating FIXED on this specific text DBID inside unwindProtect to test the full skip path.
      addedProp = axlDBAddProp(tTH list("FIXED" t))
      origFixFn = getd('_abcRdtIsTextFixed)
      unwindProtect(
        progn(
          unless( _abcRdtIsTextFixed(tTH)
            putd('_abcRdtIsTextFixed lambda((obj) (obj == tTH || funcall(origFixFn obj))))
          )
          rFixTxt = abcRefdesTuneRun(?symbols list(topHorizSym) ?topHorizDeg 180 ?rotate t ?center t ?dxMm 2.0 ?fit nil ?interactive nil)
          dFixTxt = abcGetLastResult("refdes_tune")
        )
        progn(
          putd('_abcRdtIsTextFixed origFixFn)
          when( addedProp
            axlDBDeleteProp(tTH list("FIXED"))
          )
        )
      )
      tTH = _rdtTestFindRefText(topHorizSym)
      fixTxtRotAfter = tTH->rotation
      fixXyAfter = tTH->xy
      fixTxtOk = (
        !_abcRdtIsTextFixed(tTH) &&
        _abcRdtIsTextFixed(list(nil 'prop list(nil 'FIXED t))) &&
        rFixTxt &&
        dFixTxt->details->updatedCount == 0 &&
        dFixTxt->details->skippedCount == 1 &&
        abs(fixTxtRotBefore - fixTxtRotAfter) < 0.01 &&
        abs(car(fixXyBefore) - car(fixXyAfter)) < 0.01 &&
        abs(cadr(fixXyBefore) - cadr(fixXyAfter)) < 0.01 &&
        length(dFixTxt->warnings) >= 1
      )
    )
    fprintf(p "FIXED_OK\\t%L|%L\\n" fixSymOk fixTxtOk)

    ; 10. Side filter & Always-mirror-bottom policy (side-filtered symbols must NOT be red-highlighted!)
    rSideTop = abcRefdesTuneRun(?symbols list(topHorizSym botHorizSym) ?sideFilter "top" ?rotate t ?center nil ?fit nil ?highlightIssues t ?interactive nil)
    dSideTop = abcGetLastResult("refdes_tune")
    rSideBot = abcRefdesTuneRun(?symbols list(topHorizSym botHorizSym) ?sideFilter "bottom" ?rotate t ?center nil ?fit nil ?highlightIssues t ?interactive nil)
    dSideBot = abcGetLastResult("refdes_tune")
    mirNoneOk = (!_rdtTestFindRefText(topHorizSym)->isMirrored && _rdtTestFindRefText(botHorizSym)->isMirrored &&
                 dSideTop->details->highlightedSkippedCount == 0 &&
                 dSideBot->details->highlightedSkippedCount == 0)
    fprintf(p "SIDE_MIR_OK\\t%L|%d|%d|%d|%d|%L\\n"
      (rSideTop && rSideBot)
      dSideTop->details->updatedCount dSideTop->details->skippedCount
      dSideBot->details->updatedCount dSideBot->details->skippedCount
      mirNoneOk)

    ; 11. Settings persistence round-trip & CLI batch / invalid args
    saveOk = _abcRdtSaveSettings(list(nil
      'sideFilter "top"
      'rotate t
      'center nil
      'fit t
      'dxMm 0.25
      'dyMm -0.50
      'rotMode "sym_angle"
      'topHorizDeg 180
      'topVertDeg 270
      'botHorizDeg 180
      'botVertDeg 90
      'offsetCorrMm 0.15
      'tbPrefix "ASM_AUTO_"
      'tbMinId 55
      'tbMaxId 63
      'marginPct 22.5
      'highlightIssues nil
    ))
    loadedCfg = _abcRdtLoadSavedSettings()
    persistOk = (
      saveOk &&
      loadedCfg->sideFilter == "top" &&
      loadedCfg->rotate == t &&
      loadedCfg->center == nil &&
      loadedCfg->fit == t &&
      abs(loadedCfg->dxMm - 0.25) < 0.001 &&
      abs(loadedCfg->dyMm - (-0.50)) < 0.001 &&
      loadedCfg->rotMode == "sym_angle" &&
      loadedCfg->topHorizDeg == 180 &&
      loadedCfg->topVertDeg == 270 &&
      loadedCfg->botHorizDeg == 180 &&
      loadedCfg->botVertDeg == 90 &&
      abs(loadedCfg->offsetCorrMm - 0.15) < 0.001 &&
      loadedCfg->tbPrefix == "ASM_AUTO_" &&
      loadedCfg->tbMinId == 55 &&
      loadedCfg->tbMaxId == 63 &&
      abs(loadedCfg->marginPct - 22.5) < 0.001 &&
      loadedCfg->highlightIssues == nil
    )
    rBatch = abcRefdesTuneCmd("batch")
    rBad1 = abcRefdesTuneCmd("invalid_arg")
    rBad2 = abcRefdesTuneCmd("batch" "extra")
    fprintf(p "PERSIST_CLI\\t%L|%L|%L|%L\\n" persistOk rBatch rBad1 rBad2)

    ; 11b. Interactive Save Settings survives Oops and Cancel rollback
    let( (savedForTxn afterOops afterCancel)
      savedForTxn = _abcRdtDefaultSettings()
      savedForTxn->sideFilter = "bottom"
      savedForTxn->marginPct = 20.0
      _abcRdtTxnMark = axlDBTransactionStart()
      axlDBTransactionMark(_abcRdtTxnMark)
      _abcRdtSaveSettings(savedForTxn)
      _abcRdtSavedCfgThisSession = savedForTxn
      _abcRdtInteractiveOops()
      afterOops = _abcRdtLoadSavedSettings()
      axlDBTransactionRollback(_abcRdtTxnMark)
      _abcRdtTxnMark = nil
      when( _abcRdtSavedCfgThisSession
        _abcRdtSaveSettings(_abcRdtSavedCfgThisSession)
      )
      afterCancel = _abcRdtLoadSavedSettings()
      _abcRdtSavedCfgThisSession = nil
      fprintf(p "TXN_SAVE_OK\\t%L\\n"
        (afterOops->sideFilter == "bottom" && abs(afterOops->marginPct - 20.0) < 0.001 &&
         afterCancel->sideFilter == "bottom" && abs(afterCancel->marginPct - 20.0) < 0.001))
    )

    ; 12. Menu verification
    menuIns1 = abConsultInsertMenu()
    menuIns2 = abConsultInsertMenu(t)
    axlUIMenuDump("{_skill_quote(menu_dump_path.as_posix())}")
    fprintf(p "MENU_OK\\t%L|%L|%L\\n" menuIns1 menuIns2 fixp(axlUIMenuFind(nil "abc_refdes_tune")))

    close(p)
  )
)
""",
                encoding="utf-8",
            )

            scr_lines = [
                f'skill load("{_skill_quote(INIT_SKILL_PATH)}")',
                f'skill load("{_skill_quote(helper_il.as_posix())}")',
                "skill abcTestRefdesTune()",
                "skill axlSaveDesign(?noConfirm t)",
                "exit",
            ]

            rc, stdout, _stderr, jrl_text = _run_allegro_script(
                allegro_exe,
                brd_copy,
                tmp_dir,
                scr_lines,
                "rdt",
            )
            diag = f"rc={rc}\n--- STDOUT ---\n{stdout[-2500:]}\n--- JRL ---\n{jrl_text[-2500:]}"
            self.assertEqual(rc, 0, diag)
            self.assertTrue(report_path.is_file(), diag)

            kv: Dict[str, str] = {}
            for line in report_path.read_text(encoding="utf-8").splitlines():
                if "\t" in line:
                    k, v = line.split("\t", 1)
                    kv[k] = v

            self.assertEqual(kv.get("AUTO_SETUP_OK"), "t", kv)
            self.assertEqual(kv.get("PLANAR_FACES_OK"), "t", kv)
            self.assertEqual(kv.get("OUTLINE_WIDTH_OK"), "t", kv)
            self.assertEqual(kv.get("NO_MATCH"), "nil|nil|error", kv)
            self.assertEqual(kv.get("FOUND_SYMS"), "t|t|t|t|t", kv)

            all_parts = kv.get("ALL_RUN", "").split("|")
            self.assertEqual(len(all_parts), 5, kv)
            self.assertEqual(all_parts[0], "t", kv)
            self.assertGreater(int(all_parts[1]), 0, kv)  # processedCount > 0
            self.assertGreater(int(all_parts[2]), 0, kv)  # updatedCount > 0
            self.assertEqual(int(all_parts[4]), 11, kv)   # 11 candidate blocks (54..64)

            self.assertEqual(kv.get("NO_DECOY9"), "t", kv)
            nudge_parts = kv.get("NUDGE_OK", "").split("|")
            self.assertEqual(len(nudge_parts), 4, kv)
            self.assertEqual(nudge_parts[0], "t", kv)
            self.assertEqual(nudge_parts[1], "t", kv)
            self.assertGreaterEqual(int(nudge_parts[2]), 3, kv)
            hi_parts = kv.get("HIGHLIGHT_OK", "").split("|")
            self.assertEqual(len(hi_parts), 3, kv)
            self.assertEqual(hi_parts[0], "t", kv)
            self.assertGreater(int(hi_parts[1]), 0, kv)
            self.assertGreaterEqual(int(hi_parts[2]), 3, kv)
            self.assertEqual(kv.get("IDEM_OK"), "t", kv)
            self.assertEqual(kv.get("DEFAULT_ANGLES"), "0.0|90.0|0.0|270.0|nil|t", kv)
            self.assertEqual(kv.get("HORIZ_PREF_OK"), "t", kv)
            self.assertEqual(kv.get("CENTER_CHECK"), "t", kv)
            self.assertEqual(kv.get("ASM_COMPAT"), "0|0|0", kv)
            self.assertEqual(kv.get("OVR_ANGLES"), "t|180.0|270.0|180.0|90.0", kv)
            self.assertEqual(kv.get("PIVOT_OK"), "t", kv)
            self.assertEqual(kv.get("SYM_ANGLE_OK"), "t", kv)
            self.assertEqual(kv.get("OFFSETS_OK"), "t", kv)

            fit_parts = kv.get("FIT_CLAMP", "").split("|")
            self.assertEqual(len(fit_parts), 5, kv)
            self.assertEqual(fit_parts[0], "t", kv)
            self.assertGreaterEqual(int(fit_parts[1]), int(fit_parts[2]), kv)
            self.assertEqual(int(fit_parts[2]), 54, kv)   # clamped to smallest candidate (#54)
            self.assertEqual(int(fit_parts[3]), 1, kv)    # clampedCount == 1
            self.assertEqual(int(fit_parts[4]), 1, kv)    # clampedRefdes len == 1

            self.assertEqual(kv.get("FIXED_OK"), "t|t", kv)
            self.assertEqual(kv.get("SIDE_MIR_OK"), "t|1|1|1|1|t", kv)
            self.assertEqual(kv.get("PERSIST_CLI"), "t|t|nil|nil", kv)
            self.assertEqual(kv.get("TXN_SAVE_OK"), "t", kv)
            self.assertEqual(kv.get("MENU_OK"), "t|t|t", kv)

            self.assertTrue(menu_dump_path.is_file(), diag)
            menu_dump = menu_dump_path.read_text(encoding="utf-8", errors="replace")
            self.assertEqual(menu_dump.count('POPUP "AB-Consult"'), 1, menu_dump[-1500:])
            self.assertIn("RefDes Tune", menu_dump)
            self.assertIn("abc_refdes_tune", menu_dump)
        finally:
            if _CONFIG.keep_temp:
                print(f"[keep-temp] rdt: {tmp_dir}")
            elif tmp_mgr is not None:
                tmp_mgr.cleanup()


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Run AB-Consult unit and headless Allegro 23.1 batch tests.")
    parser.add_argument("--unit-only", action="store_true", help="Run only pure-Python unit and wiring tests (no Allegro license needed)")
    parser.add_argument("--fixture", default=None, help="Run only the named fixture folder")
    parser.add_argument("--allegro", default=None, help="Path to allegro.exe")
    parser.add_argument(
        "--product",
        default=_CONFIG.product,
        help=f"Cadence -product tier (default: {DEFAULT_PRODUCT})",
    )
    parser.add_argument("--orcad", action="store_true", help="Pass -orcad instead of -product")
    parser.add_argument("--keep-temp", action="store_true", help="Keep temporary test directories")
    parser.add_argument("--timeout", type=int, default=120, help="Allegro timeout in seconds")
    args = parser.parse_args(argv)

    _CONFIG.unit_only = args.unit_only
    _CONFIG.fixture_filter = args.fixture
    _CONFIG.allegro_exe = args.allegro
    _CONFIG.product = None if args.orcad else args.product
    _CONFIG.use_orcad = args.orcad
    _CONFIG.keep_temp = args.keep_temp
    _CONFIG.timeout = args.timeout

    runner = unittest.TextTestRunner(verbosity=2)
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    result = runner.run(suite)
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    raise SystemExit(main())
