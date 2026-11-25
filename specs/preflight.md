# Pre-Flight Check — Specification

## 1. Overview
A Cadence PCB Editor (Allegro / OrCAD X) **23.1** SKILL tool that performs a comprehensive, strictly read-only release-readiness verification of the active board prior to generating manufacturing and assembly outputs.

This tool is part of the **AB-Consult** SKILL package (auto-detecting its package root directory via `abConsultRoot` and sharing common helpers from `tools/abc_common.il`), and serves as **Step 1** of the unified **Production Package Generator** (`specs/production_package.md`).

- **No modal settings UI**: One-click execution directly from **AB-Consult → Output → Pre-Flight Check** (`abc_preflight`) or via CLI (`abc_preflight batch` / `nogui`) and programmatic API (`abcPreflightRun`).
- **Verify-only, zero side effects**: Never modifies the open board, never auto-updates dynamic/degassing shapes or DRCs, never regenerates Xnets, and **never auto-saves `.brd`**.
- **Single-pass evaluation**: Evaluates all 6 checks in one pass before returning so the designer sees every failing check at once rather than fixing them one by one.

---

## 2. Package Structure & Menu Integration

### Package Layout
```text
<package_root>\
├── ab_consult_init.il            # Entry point; loads tools/abc_common.il first
├── ab_consult_menu.il            # Registers AB-Consult -> Output & Developer menus
├── specs\
│   ├── preflight.md              # This specification
│   └── production_package.md     # Unified orchestrator (runs Pre-Flight as Step 1)
├── tests\
│   └── run_batch_tests.py        # Unit tests + headless Allegro batch fixture tests
└── tools\
    ├── abc_common.il             # Shared helpers, ABC_SETTINGS storage & diagnostics
    └── abc_preflight.il          # Pre-Flight Check tool (abcPreflightRun + abc_preflight)
```

### PCB Editor Menu Placement & Reload
- Registered under **AB-Consult → Output → Pre-Flight Check** (`abc_preflight`).
- Automatically skips Symbol Editor and `-nographic`; reloaded with `abc_reload`.

---

## 3. Pre-Flight Verification Rules

At the start of `abcPreflightRun`, the tool refreshes the SKILL database cache (`axlDBRefreshId(nil)`) and evaluates all 6 checks:

| # | Check | Mechanism (SPB 23.1) | Pass Condition | Failure Classification |
|---|---|---|---|---|
| 1 | **Database Integrity (`dbdoctor`)** | `axlRunBatchDBProgram("dbdoctor" "dbdoctor -check_only -no_dyn_shape_update %s" ...)` (omitting `-regenerate_xnets`) executed in an isolated temp directory inside `unwindProtect` | Exit status `0` and 0 database errors reported in `dbdoctor.log` | **Fail** |
| 2 | **Dynamic & Degassing Shapes** | `axlDBDynamicShapes(nil)` and (when callable) `axlShapeGetDegasOutOfDateCount()` | `0` out-of-date dynamic shapes and `0` out-of-date degassing shapes | **Fail** |
| 3 | **Component Placement** | Iterates `design->components` checking `null(comp->symbol)` | `0` unplaced components | **Fail** |
| 4 | **Unrouted Nets / Connections** | Inspects unrouted pin-pair / ratsnest count across design nets | `0` unrouted connections (catches unrouted nets even if unrouted-net DRC is disabled) | **Fail** |
| 5 | **DRCs Up to Date & Unwaived** | `design->drcState == t` and `axlDRCGetCount() == 0` | `drcState == t` and `0` unwaived DRCs (`axlDRCWaiveGetCount() > 0` is **allowed** and logged as an informational note) | **Fail** |
| 6 | **Board Outline Present** | Inspects geometry on `BOARD GEOMETRY/DESIGN_OUTLINE` (fallback `BOARD GEOMETRY/OUTLINE`) | At least one valid outline object present | **Fail** |

### Read-Only Guarantee
- `dbdoctor` is **always** invoked with `-check_only -no_dyn_shape_update` and **never** with `-regenerate_xnets`, `-drc`, `-shape_update`, or repair flags. Because `axlRunBatchDBProgram` operates on a temporary snapshot of the in-memory database, the open `.brd` is never altered or saved.
- Temporary `dbdoctor` working files/logs are cleaned up in `unwindProtect` (leaving no stray files in `<brd_dir>`).
- Existing layer visibility, find-filter state, and working directory are preserved inside `unwindProtect`.

---

## 4. Reporting & Failure Handling

- **Console Checklist**: Logs a full `[PASS]` / `[FAIL]` line for each of the 6 checks via `axlMsgPut` (including counts and preview lists, e.g., up to 8 unplaced RefDes or unrouted net names, plus waived DRC count note when `> 0`).
- **Interactive Feedback (`?interactive t`)**:
  - On pass: displays a concise confirmation (`axlUIConfirm(... 'info)`).
  - On failure: displays the list of failing checks (`axlUIConfirm(... 'error)`).
- **Headless / Orchestrator Mode (`?interactive nil`)**: Zero modal dialogs; returns `t` (all 6 checks passed) or `nil` (one or more checks failed).

---

## 5. Command, Programmatic API & Diagnostics

### Interactive & CLI Command (`abc_preflight`)
- Registered via `axlCmdRegister("abc_preflight" 'abcPreflightCmd ?cmdType "general")`.
- `abcPreflightCmd(@rest args)`:
  - **No args**: Runs `abcPreflightRun(?interactive t)`.
  - **Batch / non-interactive**: `abc_preflight batch` (also accepts `-batch`, `nogui`, `t`, or `true`) → runs `abcPreflightRun(?interactive nil)` with zero modal dialogs.
  - **Unknown or excess arguments**: Logs an explicit error, records failure in `abcGetLastResult("preflight")`, and returns `nil`.

### Programmatic / Headless API (`abcPreflightRun`)
```skill
abcPreflightRun(@key (interactive nil))
```
- `interactive`: `nil` (default, headless-safe) or `t` (shows `axlUIConfirm` summary).
- **Return value**: `t` only when all 6 checks pass; `nil` on missing design or any failed check.
- **Diagnostics**: records `abcGetLastResult("preflight")` (`tool="preflight"`, `ok`, `status`, `outputDir=nil`, `stem=nil`, `generatedFiles=nil`, `warnings`, `errors`, `details` including `dbCheckOk`, `dbCheckStatus`, `dbCheckErrors`, `oodDynamicShapes`, `oodDegasShapes`, `unplacedCount`, `unplacedRefdes`, `unroutedCount`, `unroutedNets`, `drcState`, `drcCount`, `waivedCount`, `outlinePresent`).

---

## 6. Verification & Automated Test Suite

- **Static validator**: `python .agents/skills/cadence-skill-23-1/scripts/check_skill.py`
- **Unit tests (`--unit-only`)**: `TestPreflightWiring` (init/menu registration, API & CLI wiring).
- **Live Allegro 23.1 tests (`TestAllegroPreflightFixtures`)**:
  - Clean board passes all 6 checks (`t`, `status="ok"`) with `dbdoctor -check_only -no_dyn_shape_update` verified and `.brd` untouched.
  - Individual failure isolation: out-of-date dynamic shapes, unplaced components, unrouted nets, `drcState=nil`, unwaived DRCs, and missing board outline each fail cleanly (`nil`) and populate `abcGetLastResult("preflight")->details`.
  - Waived DRCs allowed and recorded in `details->waivedCount`.
  - `abcPreflightCmd("batch")` / `nogui` runs with zero modal dialogs and restores `CWD` and visibility state.
