# Assembly Drawing Checker — Specification

## 1. Overview
A Cadence PCB Editor (Allegro / OrCAD X) **23.1** SKILL tool that performs a strictly read-only audit of assembly drawing geometry and RefDes text formatting, printing a structured summary to the Allegro console and opening a clickable HTML report window on interactive runs.

This tool is part of the **AB-Consult** SKILL package (auto-detecting its package root directory via `abConsultRoot` and sharing common helpers from `tools/abc_common.il`). Because it is a layout-hygiene checker rather than a manufacturing export generator, it lives under a dedicated **AB-Consult → Tools** submenu (positioned below `Output` and above `Developer`).

- **No modal settings UI**: One-click execution directly from **AB-Consult → Tools → Assembly Drawing Check** (`abc_assembly_check`) or via CLI (`abc_assembly_check batch` / `nogui`) and programmatic API (`abcAssemblyCheckRun`).
- **Verify-only, zero side effects**: Never modifies the open board, preserves layer visibility and find-filter state inside `_abcWithSavedState`, and **never auto-saves `.brd`**.
- **Single-pass evaluation**: Evaluates all 4 checks in one pass so the designer sees every error and warning at once.

---

## 2. Package Structure & Menu Integration

### Package Layout
```text
<package_root>\
├── ab_consult_init.il            # Entry point; loads tools/abc_common.il first and tools/abc_assembly_check.il
├── ab_consult_menu.il            # Registers AB-Consult -> Output, Tools, and Developer submenus
├── specs\
│   └── assembly_check.md         # This specification
├── tests\
│   └── run_batch_tests.py        # Unit tests + headless Allegro batch fixture tests
└── tools\
    ├── abc_common.il             # Shared helpers, natural sorting, visibility save/restore & diagnostics
    └── abc_assembly_check.il     # Assembly Drawing Checker (abcAssemblyCheckRun + abc_assembly_check)
```

### PCB Editor Menu Placement & Reload
- Registered under **AB-Consult → Tools → Assembly Drawing Check** (`abc_assembly_check`), with `Tools` placed below `Output` and above `Developer`.
- Automatically skips Symbol Editor and `-nographic`.
- Reloaded via `abc_reload`, which rebuilds the top-level `AB-Consult` popup in place (tracking `BEGIN`/`END` depth in `axlUIMenuDump` to prevent duplicate menus).

---

## 3. Verification Rules

At the start of `abcAssemblyCheckRun`, the tool refreshes the SKILL database cache (`axlDBRefreshId(nil)`) and evaluates all 4 rules in a single pass:

| # | Check | Target Layers | Pass Condition | Severity |
|---|---|---|---|---|
| 1 | **Assembly Line Widths** | All existing `PACKAGE GEOMETRY/ASSEMBLY*` and `BOARD GEOMETRY/ASSEMBLY*` subclasses (e.g., `ASSEMBLY_TOP`, `ASSEMBLY_BOTTOM`, `ASSEMBLY_NOTES`, `ASSEMBLY_DETAIL`) | Every line segment width is `0.100 mm ± 0.005 mm` (`0.095..0.105 mm`), converted cleanly across any active board design units (`axlMKSConvert(1.0 "mm")`) | **Error** |
| 2 | **Assembly Shapes** | Same `PACKAGE GEOMETRY/ASSEMBLY*` and `BOARD GEOMETRY/ASSEMBLY*` subclasses | `0` shapes (`objType == "shape"`) | **Error** |
| 3 | **RefDes Text Blocks** | `REF DES/ASSEMBLY_TOP` and `REF DES/ASSEMBLY_BOTTOM` | Text block has a user-defined name (`paramTextBlock:<id>->userDefined`, with `axlDBTextBlockGetName(atoi(id))` fallback) starting with `ASM_` (case-insensitive, e.g., `Asm_0201`..`Asm_12XX`) | **Error** |
| 4 | **RefDes Rotation** | `REF DES/ASSEMBLY_TOP` and `REF DES/ASSEMBLY_BOTTOM` | **Top**: `0°..90°` = OK, `>90°..135°` or `315°..<360°` = Warning, else Error.<br>**Bottom**: `270°..360°` (including normalized `0°`) = OK, `225°..<270°` or `>0°..45°` = Warning, else Error. *(Full `180°` upright readable half-plane on each side.)* | **Warning** / **Error** |

### Rule Implementation Details
- **Dynamic layer discovery**: Geometry layers are collected from `paramLayerGroup:PACKAGE GEOMETRY` and `paramLayerGroup:BOARD GEOMETRY` matching the `"ASSEMBLY"` prefix (verified via `axlIsLayer`), automatically covering `ASSEMBLY_TOP`, `ASSEMBLY_BOTTOM`, `ASSEMBLY_NOTES`, `ASSEMBLY_DETAIL`, and any custom `ASSEMBLY_*` subclasses present on the board.
- **Per-path line width reporting**: All segments of each `path` object are inspected against `0.100 mm ± 0.005 mm` (with a `0.00001 mm` float-rounding epsilon). Failing paths are reported once with their deduplicated out-of-spec width(s) in mm, owner (`parent->refdes` → `parent->name` → `<board>`), and first failing segment coordinate.
- **Rotation normalization**: Raw angles are normalized into `[0.0, 360.0)` with a `0.001°` boundary epsilon so `360.0°` and `-0.0°` normalize cleanly to `0.0°` (valid on both Top and Bottom) and exact boundaries (`90°`, `135°`, `225°`, `270°`) classify deterministically.
- **Read-only guarantee**: All selection queries run inside `_abcWithSavedState`, restoring layer visibility, find-filter state, and selection set inside `unwindProtect`.

---

## 4. Reporting, Sorting & Clickable HTML Viewer

### Grouping & Sorting
- Every non-empty check group is split into side buckets in fixed order:
  1. **TOP** (`*_TOP` layers)
  2. **BOTTOM** (`*_BOTTOM` layers)
  3. **BOARD / OTHER** (side-neutral layers such as `BOARD GEOMETRY/ASSEMBLY_NOTES`, `BOARD GEOMETRY/ASSEMBLY_DETAIL`)
- Within each side bucket, items are sorted naturally by **RefDes / owner** (`_abcNatLessP`, e.g., `R2` before `R10`), then by layer name.

### Console Output (Always)
- Prints the full structured plain-text checklist and summary footer via `axlMsgPut` with space-separated `(X Y)` coordinates.

### Interactive HTML Report Window (`?interactive t`)
- Writes a self-contained `<HTML>` report to a temporary file under `TEMP` (`abc_assembly_check_<design>_<id>.html`) and opens it natively in PCB Editor via `axlUIViewFileCreate(reportPath title t)` (auto-deleted on window close; no external browser required).
- Includes styled summary banner, `PASS`/`WARN`/`ERROR` badges, and TOP/BOTTOM/OTHER tables with clickable `<a href="xprobe:xy:<x>,<y>">...</a>` zoom-center links on both the **RefDes / Owner** and **(X Y) Location** columns.
- Uses relative `%` CSS font sizes (omitting fixed `px`/`pt` `font-size` on `body` and `th, td`) so Allegro's Qt viewer Ctrl+Scroll zoom scales all text smoothly like native Quick Reports.
- **Headless / Batch Mode (`?interactive nil`)**: Prints to console only and opens zero UI windows.

---

## 5. Command, Programmatic API & Diagnostics

### Interactive & CLI Command (`abc_assembly_check`)
- Registered via `axlCmdRegister("abc_assembly_check" 'abcAssemblyCheckCmd ?cmdType "general")`.
- `abcAssemblyCheckCmd(@rest args)`:
  - **No args**: Runs `abcAssemblyCheckRun(?interactive t)` (console output + clickable HTML report window).
  - **Batch / non-interactive**: `abc_assembly_check batch` (also accepts `-batch`, `nogui`, `t`, or `true`) → runs `abcAssemblyCheckRun(?interactive nil)` (console-only, zero UI windows).
  - **Unknown or excess arguments**: Logs an explicit error, records failure in `abcGetLastResult("assembly_check")`, and returns `nil`.

### Programmatic / Headless API (`abcAssemblyCheckRun`)
```skill
abcAssemblyCheckRun(@key (interactive nil))
```
- `interactive`: `nil` (default, headless-safe) or `t` (opens the native HTML report window via `axlUIViewFileCreate`).
- **Return value**: `t` when `errorCount == 0` (warnings alone do not fail the check); `nil` on missing design or when `errorCount > 0`.
- **Diagnostics**: Records `abcGetLastResult("assembly_check")` (`tool="assembly_check"`, `ok`, `status`, `outputDir=nil`, `stem=nil`, `generatedFiles=nil`, `warnings`, `errors`, `details` including `geomLayers`, `refdesLayers`, `lineCount`, `lineErrorCount`, `shapeErrorCount`, `refdesCount`, `textBlockErrorCount`, `rotWarnCount`, `rotErrorCount`, `errorCount`, `warningCount`).

---

## 6. Verification & Automated Test Suite

- **Static validator**: `python .agents/skills/cadence-skill-23-1/scripts/check_skill.py`
- **Unit & wiring tests (`--unit-only`)**:
  - `TestCommonWiring`: verifies `AB-Consult` → `Output` → `Tools` → `Developer` menu ordering in `ab_consult_menu.il`.
  - `TestAssemblyCheckWiring`: verifies `ab_consult_init.il`, `ab_consult_menu.il`, `specs/assembly_check.md`, `abc_assembly_check` registration, `axlUIViewFileCreate` / `<HTML>` / `xprobe:xy:` wiring, and absence of modal forms/popups.
- **Live Allegro 23.1 tests (`TestAllegroAssemblyCheckFixtures`)**:
  - Runs `abcAssemblyCheckRun(?interactive nil)` on a temp copy of the fixture board and verifies all 6 assembly layers, baseline line-width & text-block violations, and console report structure.
  - Verifies all Top/Bottom rotation boundary conditions (`0°`, `45°`, `90°`, `90.5°`, `135°`, `135.5°`, `180°`, `224.5°`, `225°`, `269.5°`, `270°`, `315°`, `359°`, `360°`), case-insensitive `ASM_*` text-block matching, TOP/BOTTOM/OTHER natural RefDes sorting, and HTML `xprobe:xy:` escaping.
  - Synthesizes `0.095 mm` (pass), `0.105 mm` (pass), and `0.120 mm` (fail) lines on `BOARD GEOMETRY/ASSEMBLY_NOTES` plus a shape on `BOARD GEOMETRY/ASSEMBLY_DETAIL` and verifies exact error deltas (`+1` line error, `+1` shape error).
  - Verifies invalid CLI argument rejection and `abConsultInsertMenu()` + `abConsultInsertMenu(t)` hot-reload idempotency (`POPUP "AB-Consult"` count == `1`, `Output` < `Tools` < `Developer`).
