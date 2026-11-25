# Drill / Route Legend — Specification

## 1. Overview
A Cadence PCB Editor (Allegro / OrCAD X) **23.1** SKILL tool that generates or updates native **NC Drill** and **NC Slot (Route)** legends (`MANUFACTURING/NCLEGEND-*` and `MANUFACTURING/NCLEGEND-SLOTS-<l1>-<l2>`) using Cadence's built-in `ncdrill legend` engine with standardized, code-locked legend settings.

This tool is part of the **AB-Consult** SKILL package (auto-detecting its package root directory via `abConsultRoot` and sharing common helpers from `tools/abc_common.il`), organized with decoupled core APIs and modular menus.

- **No modal settings UI**: One-click execution directly from the PCB Editor menu (`abc_nc_legend`) or command line (`abc_nc_legend batch` / `nogui`). In interactive mode, it prompts on the canvas for placement **only** when no legend exists on the board yet; subsequent runs update existing legends in place with zero prompts.
- **Board preparation only**: Modifies `MANUFACTURING/NCLEGEND-*` in the open board in memory without touching padstack drill figures, without modifying Artwork Setup / Film Control records, and without auto-saving the `.brd` file.

---

## 2. Package Structure & Menu Integration

### Package Layout
```text
<package_root>\
├── ab_consult_init.il              # Entry point; loads tools/abc_common.il first
├── ab_consult_menu.il              # Adds "Drill / Route Legend" under AB-Consult -> Output
├── config\
│   ├── artwork_films.cfg           # Editable Artwork film & class/subclass mapping
│   └── (optional) drill_legend.dlt # Optional package-level custom drill legend template
├── specs\
│   ├── pick_n_place.md
│   ├── artwork_setup.md
│   ├── impedance_control.md
│   ├── artwork_generator.md
│   ├── nc_drill_route.md
│   ├── nc_legend.md                # This specification
│   └── production_package.md
├── tests\
│   ├── compare_pnp.py
│   └── run_batch_tests.py          # Unit tests + headless Allegro batch fixture tests
└── tools\
    ├── abc_common.il               # Shared helpers, Option A naming, state guards & diagnostics
    ├── abc_pnp_export.il
    ├── abc_artwork_setup.il
    ├── abc_impedance_control.il
    ├── abc_artwork_gen.il
    ├── abc_nc_gen.il
    └── abc_nc_legend.il            # Drill / Route Legend tool (abcNcLegendRun + abc_nc_legend)
```

### PCB Editor Menu Placement & Reload
- Registered under **AB-Consult → Output → Drill / Route Legend** (`abc_nc_legend`), using `/` rather than `&` because Allegro parses `&` as a menu mnemonic accelerator.
- Automatically skips Symbol Editor and `-nographic`; reloaded with `abc_reload` alongside all package files.

---

## 3. Template (`.dlt`) Resolution

Allegro's native `ncdrill legend` engine requires a `.dlt` template for visual styling not exposed on the Drill Legend form (text blocks `?TitleTextBlock` / `?ColumnTitleTextBlock` / `?DataTextBlock`, line width, row height expansion, column widths/headers/justifications, slot title, and notes).

Every run resolves the template file at execution time in the following priority order (no custom `.dlt` is shipped in `config/` by default):
1. **Explicit `?templateFile` argument**: fails cleanly (`nil`) if specified and missing on disk.
2. **Board-local override**: `<brd_dir>/drill_legend.dlt`.
3. **Package-level override**: `<abConsultRoot>/config/drill_legend.dlt`.
4. **Cadence built-in unit default**: `<CDSROOT>/share/pcb/text/nclegend/default-<unit>.dlt` matching the active board's design units:
   - `millimeters` → `default-mm.dlt`
   - `inches` → `default-in.dlt`
   - `mils` → `default-mil.dlt`
   - `centimeters` → `default-cm.dlt`
   - `microns` → `default-um.dlt`

---

## 4. Standardized Code-Locked Legend Settings

All functional legend options are explicitly enforced in SKILL code on every run (driving native `ncdrill legend` / `nc_drilllegend.form`) rather than relying on template or user-session defaults:

| Setting | Value |
|---|---|
| **Output Units** | Follows active board design units (`millimeters`, `inches`, `mils`, `centimeters`, `microns`) |
| **Drill Title** | `DRILL CHART: $lay_nams$` |
| **Backdrill Title** | `BACKDRILL: $lay_nams$` |
| **C-Bore Title** | `COUNTERBORE/COUNTERSINK: $lay_nams$` |
| **Sort by Hole Size** | **Ascending** |
| **Sort by Plating Status** | **Plated first** |
| **Legends** | **Layer pair** (`ON`), **Include backdrill** (`ON`), **Include C-Bore** (`ON`), **Include cavity** (`OFF`) |
| **Columns — Enabled** | **Tolerance drill** (`ON`), **Tolerance travel** (`ON`), **Rotation** (`ON`), **Non-standard type** (`ON`) |
| **Columns — Disabled** | **Tool size** (`OFF`) |
| **Display Total Slot/Drill Count** | **OFF** (`TOTAL_DRILL = NO`) |
| **Separate Slots from Drills** | **ON** (`SEPARATE_SLOT = YES`) — generates separate `MANUFACTURING/NCLEGEND-SLOTS-<l1>-<l2>` legend when slotted holes exist |
| **Auto-Suppress Empty/Zero Columns** | **Suppress tolerance if all 0's** (`ON`), **Suppress tool size if all empty** (`ON`), **Suppress rotation if all 0's** (`ON`) |
| **Padstack Drill Figures** | Left **untouched** (does not run Drill Customization / Auto generate symbols) |

> **License guard**: In SPB 23.1, `nc_drilllegend.form` gates `backdrill_title` / `backdrill_legends` behind `#ifdef _backdrill_ok` and `cavity_legends` behind `#ifdef _ALLEGRO_MINI_OK`. If the active product license does not expose those fields, the tool handles that gracefully without failing the run.

---

## 5. Placement, Re-Run Behavior, Visibility & Edge Cases

### Existing Legend Detection & Re-Run Idempotency
- Before invoking `ncdrill legend`, the tool checks whether any existing legend already exists on the board (existing `DB_DRILL_LEGEND` groups such as `DRILL_LEGEND_*` / `DRILL_LEGEND_SLOTS_*`, or graphics on `MANUFACTURING/NCLEGEND*`).
- **Existing legend present**: Updates existing legend(s) in place at their previous location with **zero user prompts**.
- **First run (no existing legend)**:
  - **Explicit `?position '(x y)`**: Uses the supplied coordinate (in active design units) directly without prompting.
  - **Interactive (`?interactive t` and `?position nil`)**: Hands off directly to Allegro's native `ncdrill legend` canvas placement (`axlShellPost` without a scripted `pick`), giving the native live bounding-box preview on the cursor. (If you want the slot legend in a separate location, move it once with Allegro's `Move` → `Groups` and future re-runs will remember both positions.)
  - **Unattended (`?interactive nil` — CLI `batch`, automated tests, or Production Package orchestrator)**: Places below `BOARD GEOMETRY/DESIGN_OUTLINE` (left-aligned with `minX`, offset 10 mm equivalent below `minY`, falling back to `(0 0)` if no `DESIGN_OUTLINE` exists), clamped inside `axlDBGetDesignExtents()` so tight drawing extents do not cause out-of-extents errors.

### Edge Cases
- **Board with zero holes/vias/slots**: Detects that the design has no drillable/slotted holes, logs an informational message via `axlMsgPut`, does **not** place a legend, and returns `t` (`status = "ok"`, `hasHoles = nil`).
- **Slotless board (holes present, zero slotted holes)**: Generates the drill legend subclass(es) (`MANUFACTURING/NCLEGEND-<l1>-<l2>`), logs an informational note that no slotted holes were found (so `NCLEGEND-SLOTS-<l1>-<l2>` was not created), and returns `t` (`status = "ok"`, `hasSlots = nil`, `slotLegendCreated = nil`).

### Visibility & State Hygiene
- Turns **ON** visibility for all generated/updated `MANUFACTURING/NCLEGEND-*` subclasses (`axlVisibleLayer(layerName t)`) and calls `axlVisibleUpdate(t)` so the result is immediately visible on canvas.
- Preserves existing unrelated layer visibility, find-filter state, and working directory inside `unwindProtect`, and avoids polluting `<brd_dir>` with stray temporary files.
- Never auto-saves the `.brd` file.

---

## 6. Command, Programmatic API & Diagnostics

### Interactive & CLI Command (`abc_nc_legend`)
- Registered via `axlCmdRegister("abc_nc_legend" 'abcNcLegendCmd ?cmdType "general")`.
- `abcNcLegendCmd(@rest args)`:
  - **No args**: Runs `abcNcLegendRun(?interactive t)` (prompts for canvas placement only if no legend exists yet).
  - **Batch / non-interactive**: `abc_nc_legend batch [<templateFile>]` (also accepts `-batch`, `nogui`, `t`, or `true`; optional `<templateFile>`, `"-"` to omit) → runs `abcNcLegendRun(?templateFile ... ?interactive nil)` with **zero prompts or modal dialogs**.
  - **Invalid / excess arguments**: Logs an explicit error, records failure in `abcGetLastResult("nc_legend")`, and returns `nil`.

### Programmatic / Headless API (`abcNcLegendRun`)
```skill
abcNcLegendRun(
  @key (templateFile nil)
       (position nil)
       (interactive nil)
)
```
- `templateFile`: optional explicit path to a `.dlt` template; `nil`/blank uses the resolution order in Section 3.
- `position`: optional explicit `'(x y)` list of two numbers in active design units; overrides interactive prompt and auto-placement.
- `interactive`: `t` enables canvas pick on first run (when no legend exists and `position` is `nil`); `nil` (default) guarantees non-interactive execution for batch scripts, tests, and the Production Package orchestrator.
- **Return value**: `t` on success (including zero-hole and slotless boards); `nil` on missing design, invalid arguments, missing explicit `templateFile`, user cancel on interactive pick, or `ncdrill legend` execution failure.
- **Diagnostics**: records `abcGetLastResult("nc_legend")` with:
  - `tool = "nc_legend"`, `ok`, `status` (`"ok"` or `"error"`), `outputDir = nil`, `stem = nil`, `generatedFiles = nil`, `warnings`, `errors`
  - `details`: `subclasses`, `drillLegendCount`, `slotLegendCreated`, `hasHoles`, `hasSlots`, `units`, `templatePath`, `placementMode` (`"existing"`, `"interactive"`, `"explicit"`, `"auto"`, or `"skipped"`), `position`, `updatedExisting`.

---

## 7. Verification & Automated Test Suite

- **Static validator**: `python .agents/skills/cadence-skill-23-1/scripts/check_skill.py`
- **Unit tests (`--unit-only`)**: `TestNcLegendWiring`, `TestCommonWiring`.
- **Live Allegro 23.1 tests**:
  - `TestAllegroNcLegendFixtures`:
    - Slotted board fixture: verifies both drill legend (`MANUFACTURING/NCLEGEND-1-N`) and separate slot legend (`MANUFACTURING/NCLEGEND-SLOTS-1-N`) are created, visible (`axlIsVisibleLayer`), and populated with graphics.
    - Slotless board fixture: verifies drill legend is created, `NCLEGEND-SLOTS` is not created, info note is logged, and `abcGetLastResult("nc_legend")` reports `status = "ok"`, `hasSlots = nil`, `slotLegendCreated = nil`.
    - Idempotent re-run: verifies second run updates in place (`updatedExisting = t`, `placementMode = "existing"`) without duplicating graphics or shifting legend position.
    - Custom `.dlt` override: verifies `<brd_dir>/drill_legend.dlt` and explicit `?templateFile` precedence, plus clean `nil` failure on missing explicit `?templateFile`.
    - CLI `batch` / `nogui` and downstream pipeline integration (`abcNcLegendRun` → `abcArtworkRun` → `abcArtworkGenRun` verifying `NCLegend` / `NCLEGEND-SLOTS` films are picked up automatically).
