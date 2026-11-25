# Drill / Route Generator — Specification

## 1. Overview
A Cadence PCB Editor (Allegro / OrCAD X) **23.1** SKILL tool that configures standardized metric **NC Parameters** (`nc_param.txt`) and generates **NC Drill** (`.drl` + `nc_tools_auto.txt`) and **NC Route** (`.rou` + `ncroutebits_auto.txt`) fabrication files in **Enhanced Excellon** format.

This tool is part of the **AB-Consult** SKILL package (auto-detecting its package root directory via `abConsultRoot` and sharing common helpers from `tools/abc_common.il`), organized with decoupled core APIs and modular menus.

---

## 2. Package Structure & Menu Integration

### Package Layout
```text
<package_root>\
├── ab_consult_init.il            # Entry point; loads tools/abc_common.il first
├── ab_consult_menu.il            # Adds "Drill / Route Generator" under AB-Consult -> Output
├── config\
│   └── artwork_films.cfg
├── specs\
│   ├── pick_n_place.md
│   ├── artwork_setup.md
│   ├── impedance_control.md
│   ├── artwork_generator.md
│   └── nc_drill_route.md         # This specification
├── tests\
│   ├── compare_pnp.py
│   └── run_batch_tests.py        # Unit tests + headless Allegro batch fixture tests
└── tools\
    ├── abc_common.il             # Shared helpers, Option A naming, output dir & diagnostics
    ├── abc_pnp_export.il
    ├── abc_artwork_setup.il
    ├── abc_impedance_control.il
    ├── abc_artwork_gen.il
    └── abc_nc_gen.il             # Drill / Route Generator tool (modal UI + abcNcGenRun API)
```

### PCB Editor Menu Placement & Reload
- Registered under **AB-Consult → Output → Drill / Route Generator** (`abc_nc_gen`), using `/` rather than `&` because Allegro parses `&` as a menu mnemonic accelerator.
- Automatically skips Symbol Editor and `-nographic`; reloaded with `abc_reload`.

---

## 3. Standardized NC Parameters (`nc_param.txt`)

Every run writes `nc_param.txt` with standardized metric Enhanced Excellon settings (`3.5` default, `INTEGER-PLACES 1..9`, `DECIMAL-PLACES 1..9`, `OUTPUT-UNITS METRIC`, `ENHANCED_EXCELLON YES`, `COORDINATES ABSOLUTE`, `X-OFFSET 0.000000`, `Y-OFFSET 0.000000`, `SUPPRESS-LEAD-ZEROES NO`, `SUPPRESS-TRAIL-ZEROES NO`, `SUPPRESS-EQUAL NO`, `HEADER none`, `LEADER 12`, `CODE ASCII`, `TOOL-ORDER INCREASING`, `TOOL-SELECT YES`, omitting `NCROUTE-AUTO-BIT`, `SEPARATE YES`, `SEPARATE-ROUTING YES`, `DRILLING LAYER-PAIR`, `BACKDRILL NO`, `CAVITY NO`, `COUNTER NO`, `FEEDRATE <feedrate>`).

### `nc_param.txt` Location & Preserved Keys
- **Output directory (`outDir`)**: resolved via `_abcResolveOutputDir(outputDir brdDir)` — defaults to `<brd_dir>/output` when omitted/blank (**ignoring `ads_sdart`**).
- Writes `<outDir>/nc_param.txt`, and if `<brd_dir>/nc_param.txt` already exists and differs, updates it as well (logging a warning if the secondary write fails).
- Preserves the 10 Drill Legend keys (`TOLERANCE_DRILL`, `TOLERANCE_TRAVEL`, `TOOL_SIZE`, `ROTATION`, `NON_STANDARD`, `TOTAL_DRILL`, `SEPARATE_SLOT`, `SUPPRESS_TOLERANCE`, `SUPPRESS_TOOLSIZE`, `SUPPRESS_ROTATION`), defaulting missing keys to `NO`.
- Intentionally omits `TAPE-FILE` and `ROUTE-FILE`; all file ports are wrapped in `unwindProtect`.

---

## 4. Option A Naming, Special-Character Protection, `ads_sdart` Override & Slotless Handling

### Prefix & Empty-Prefix Filenames
- **Explicit non-empty `?prefix`**: normalizes trailing `_`/`-` via `_abcNormalizeBaseStem` and validates via `_abcValidateStem(stem ?allowDot t ?allowPercent t)`:
  - **Drill outputs** (respecting `_abcGetEnvString("ext_drill")`, default `drl`): `<stem>-<l1>-<l2>.drl` (plated), `<stem>-<l1>-<l2>-np.drl` (non-plated), plus `nc_tools_auto.txt`.
  - **Route outputs**: `<stem>_<l1>-<l2>_plated.rou` (and/or `<stem>_<l1>-<l2>.rou` / `<stem>.rou`), plus `ncroutebits_auto.txt`.
- **Explicit empty `?prefix ""`**: omits the prefix and leading separator:
  - **Drill outputs**: `<l1>-<l2>.drl`, `<l1>-<l2>-np.drl`, plus `nc_tools_auto.txt`.
  - **Route outputs**: `<l1>-<l2>_plated.rou` (and/or `<l1>-<l2>.rou`), plus `ncroutebits_auto.txt`.
- **Omitted `?prefix nil`**: resolves from `[nc_gen].prefix` in `"ABC_SETTINGS"` → `[package].pcb_sn` → `ARTWORK_PREFIX` → `_abcGetDesignName()`.

### Dot (`.`) & Percent (`%`) Protection
- Live SPB 23.1 `nctape -n` truncates at the first `.`, corrupts `.drl` extensions on multiple dots, and crashes on `%%` (and `ncroute` fails/hangs on `%`).
- **NC Drill (`nctape`)**: Always invokes `nctape -$ -q -o -n "__abc_nc_tmp__.brd" %s` inside `_abcRunInOutputDir`, then renames freshly generated `__abc_nc_tmp__*.<ext>` files to `<stem>-...<ext>` (promoting any existing target to `,1` backup via `_abcBackupAndPlaceFile`) and cleans up temp files in `unwindProtect`.
- **NC Route (`ncroute`)**: Uses `routeTmp = "__abc_nc_tmp__"` when `%` is in `stem` (and `altDesign = "__abc_nc_tmp__"` when `%` is in `designName`), escapes all non-`%s` format arguments via `_abcEscapePercent`, and renames temp `.rou` outputs to `<stem>...rou`.

### `ads_sdart` Override & Strict Output Validation
- Runs `nctape` and `ncroute` inside `_abcRunInOutputDir(brdDir outDir ...)` (temp `$TEMP` `pcbenv/env` with `unset ads_sdart` + `changeWorkingDir(outDir)` inside `unwindProtect`).
- **Drill (`runDrill == t`)**: Fails (`nil`) if `nctape` returns error (`nil` or `>= 2`), produces 0 `.drl` files, or any `.drl` file is 0 bytes.
- **Route (`runRoute == t`) & Slotless-Board Rule**:
  - Stashes pre-existing `<stem>*.rou` targets before running `ncroute` (`_abcNcStashExistingRouteFiles`) to prevent stale-file masking.
  - Inspects `_abcNcBoardHasSlotsOrRoutePaths(design)` (slot `holeType` on component pins, standalone symbol pins, or vias, plus objects on `BOARD GEOMETRY/NCROUTE_PATH`):
    - `ncroute` error (`nil` or `>= 2`) → fail (`nil`).
    - `ncroute` succeeds with valid non-empty `.rou` file(s) → succeed (promoting stashed previous `.rou` to `,1`).
    - `ncroute` succeeds with 0 `.rou` files and `!hasSlots` (**slotless board**) → succeed with **warning** (`status = "warn"`, `details->slotless = t`).
    - `ncroute` succeeds with 0 `.rou` files and `hasSlots == t` → **fail (`nil`)** and restore stashed `.rou` if any.
- Uses `_abcResolveLogPath(brdDir "ncdrill.log" outDir)` and `"ncroute.log"` (`ads_sdlog`-aware) in error/warning hints.

---

## 5. User Interface, CLI `batch`, & Programmatic API

### Interactive Modal Dialog (`abc_nc_gen`)
Invoking `abc_nc_gen` with no arguments opens an inline modal `axlUIWBlock` dialog obeying `finline.il` rules, pre-populated from `[nc_gen]` in the board's `"ABC_SETTINGS"` attachment:
1. **Output Options**:
   - **Prefix** (`prefix`): editable `STRFILLIN`, initialized from `[nc_gen].prefix` → `[package].pcb_sn` → `ARTWORK_PREFIX` → `""`. May be left empty for `<l1>-<l2>.drl` / `<l1>-<l2>_plated.rou`.
   - **Output Directory** (`output_dir` + `browse_btn`): editable `STRFILLIN` initialized from `[nc_gen].output_dir` (resolved relative to `<brd_dir>`, default `<brd_dir>/output`, saved as a relative path) + **Browse…** (`axlDMDirectoryBrowse`).
   - **Excellon Format**: `Int` (`1..9`, default `3`) `.` `Dec` (`1..9`, default `5`).
   - **Generate NC Drill** (`run_drill`, default `t`) and **Generate NC Route** (`run_route`, default `t`).
2. **Applied NC Settings - Fixed**: read-only summary group.
3. **Actions (3-Button Standard)**:
   - **Cancel** *(or window close)*: closes without saving or running and returns `nil`.
   - **Save**: validates inputs, saves `[nc_gen]` settings into `"ABC_SETTINGS"` in memory (no `.brd` auto-save), closes dialog, returns `t`.
   - **Save & Run**: validates inputs, saves `[nc_gen]` settings into `"ABC_SETTINGS"` in memory, closes dialog, and returns `abcNcGenRun(... ?interactive t)`.

### Non-Interactive CLI (`abc_nc_gen batch [<outputDir> [<prefix>]]`)
- Accepts `batch`, `-batch`, `nogui`, `t`, or `true` with optional `<outputDir>` and `<prefix>` (`"-"` to omit).
- Always executes `abcNcGenRun(?outputDir ... ?prefix ... ?interactive nil)` with **zero modal dialogs**.
- Rejects unknown flags or excess arguments cleanly with `nil`.

### Programmatic / Headless API (`abcNcGenRun`)
```skill
abcNcGenRun(
  @key (formatInt 3)
       (formatDec 5)
       (prefix nil)
       (outputDir nil)
       (runDrill t)
       (runRoute t)
       (feedrate 1)
       (interactive nil)
)
```
- **Return value**: `t` on success (including slotless-board warning case); `nil` on missing design, invalid arguments, `nc_param.txt` write error, `nctape`/`ncroute` failure, missing `.drl`, missing `.rou` on slotted board, or 0-byte outputs.
- **Diagnostics**: records `abcGetLastResult("nc_gen")` (`tool`, `ok`, `status`, `outputDir`, `stem`, `generatedFiles`, `warnings`, `errors`, `details` including `drillCount`, `routeCount`, `drillFiles`, `routeFiles`, `toolFiles`, `slotless`, `hasSlots`, `drillLogPath`, `routeLogPath`).

---

## 6. Verification & Automated Test Suite

- **Static validator**: `python .agents/skills/cadence-skill-23-1/scripts/check_skill.py`
- **Unit tests (`--unit-only`)**: `TestNcGeneratorWiring`, `TestCommonWiring`.
- **Live Allegro 23.1 tests**:
  - `TestAllegroNcGeneratorFixtures`: default `3.5` metric Enhanced Excellon outputs with Option A default stem (board `ARTWORK_PREFIX` / `<designName>`), custom `4.3` format + `REV2_` Option A (`REV2-1-8.drl`, `REV2_1-8_plated.rou`), selective drill-only / route-only, legend key preservation, `CWD` restoration, and `abcNcGenCmd("batch")`.
  - `TestAllegroR2R4Integration`: 5-tool pipeline, Pass-2 `,1` idempotency, CLI `batch`/`nogui`, `?outputDir` + `ads_sdart` override, `ads_sdlog` log path, dot (`REV1.2`) & percent (`100%TEST`) safety, `"` rejection, slotless-board route handling (`status="warn"`, `slotless=t`), stale `.drl` overflow failure returning `nil`, and `abcGetLastResult("nc_gen")`.
