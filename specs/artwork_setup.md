# Artwork Setup — Specification

## 1. Overview
A Cadence PCB Editor (Allegro / OrCAD X) **23.1** SKILL tool that configures **Artwork General Parameters** (Gerber RS274X) and **Film Control Records** (`axlFilmCreate`) from an easily editable external configuration file.

This tool is part of the **AB-Consult** SKILL package (auto-detecting its package root directory via `abConsultRoot` and sharing common helpers from `tools/abc_common.il`), organized with decoupled core APIs and modular menus.

- **Setup only**: configures General Parameters (`art_param.txt`, optional `ARTWORK_PREFIX`) and Film Control records on the open board without invoking Gerber generation (`artwork`) and without auto-saving the `.brd` file.

---

## 2. Package Structure & Menu Integration

### Package Layout
```text
<package_root>\
├── ab_consult_init.il           # Entry point; loads tool files & ab_consult_menu.il
├── ab_consult_menu.il           # Registers "AB-Consult" -> "Output" menu items
├── config\
│   └── artwork_films.cfg        # Default editable film & class/subclass mapping
├── specs\
│   ├── pick_n_place.md
│   ├── artwork_setup.md         # This specification
│   ├── impedance_control.md
│   ├── artwork_generator.md
│   └── nc_drill_route.md
├── tests\
│   ├── compare_pnp.py
│   └── run_batch_tests.py       # Unit tests + headless Allegro batch fixture tests
└── tools\
    ├── abc_common.il            # Shared helpers, Option A naming, output dir & diagnostics
    ├── abc_pnp_export.il
    ├── abc_artwork_setup.il     # Artwork Setup tool (config parser, modal UI + abcArtworkRun API)
    ├── abc_impedance_control.il
    ├── abc_artwork_gen.il
    └── abc_nc_gen.il
```

### PCB Editor Menu Placement
- Top-level menu: **AB-Consult** (inserted before **Help** via `axlTriggerSet('menu 'abConsultMenuTrigger)` and `axlUIMenuInsert`)
  - Submenu: **Output**
    - **Pick n Place** (`abc_pnp_export`)
    - **Artwork Setup** (`abc_artwork_setup`)
    - **Impedance Control** (`abc_impedance_control`)
    - **Artwork Generator** (`abc_artwork_gen`)
    - **Drill / Route Generator** (`abc_nc_gen`)
- Menu registration checks `axlDBGetDesign()` first, skips Symbol Editor and `-nographic` sessions cleanly, and avoids duplicate menu items when reloaded.

### Loading & Development Hook
- Loaded from `allegro.ilinit` via `load("<path_to_repo>/ab_consult_init.il")`.
- `abc_reload` reloads all files in `abConsultToolFiles` (`tools/abc_common.il` first) plus `ab_consult_menu.il`, returning `t` only when all succeed, and refreshes the menu via `abConsultEnsureMenu()`.

---

## 3. External Configuration File (`artwork_films.cfg`)

### Resolution Order
Every run reads the film configuration from disk at execution time:
1. **Explicit `?configFile` argument**: fails cleanly (`nil`) if missing.
2. **Board-local override**: `<brd_dir>/artwork_films.cfg`.
3. **Package default**: `<abConsultRoot>/config/artwork_films.cfg`.

### File Format & Validation
INI-style format with `#`/` ;` comments and `[SectionName]` headers (section order defines creation order and Film sequence numbering `1..N`):
- **Duplicate `[Section]` rejection**: Duplicate section names (case-insensitive) fail parsing and return `nil`.
- **Supported keys**: `type` (`static`, `etch`, `nclegend`, `zctrl`), `enabled`, `silk`, `line_width_mm`, `layers`, `layer`, `vector_based_pad`, `shape_bounding_box_mm`, `mirrored`, `suppress_unconnect_pads`, `full_contact`, `rotation` (`0`/`90`/`180`/`270`), `x_offset`, `y_offset`, `domains`.
- Invalid `x_offset`/`y_offset` values or unknown keys log explicit warnings via `axlMsgPut`.
- File handles are wrapped in `unwindProtect(..., close(port))`.

---

## 4. Artwork General Parameters & `ARTWORK_PREFIX`

The tool configures Artwork General Parameters for **Gerber RS274X**:

| Parameter | Setting / Rule |
|---|---|
| **Device Type** | Always **Gerber RS274X** (`GERBER_RS274X`) |
| **Output Units** | Selectable **`Millimeters`** or **`Inches`** (default follows active design units) |
| **Format** | Integer places **`0–5`** (default **`3`**) and Decimal places **`0–6`** (default **`5`**) → **`3.5`** default |
| **Suppress Leading Zeroes / Equal Coords** | **`YES`** (`SUPPRESS-TRAIL-ZEROES NO`) |
| **Abort on Error / Undef Apt Cont** | **`NO`** |
| **Scale Factor** | **`1`** |
| **Film Size Limits** | Preserves existing valid 2-numeric-token `FILM-SIZE`, else `2400000 1600000` |
| **Output Directory (`art_param.txt`)** | Written to `<outDir>/art_param.txt` where `outDir` defaults to `<brd_dir>/output` (ignoring `ads_sdart`). If `<brd_dir>/art_param.txt` already exists and differs from `outDir`, updates it as well (logging a warning if secondary write fails). |

### Option A `ARTWORK_PREFIX` Preservation vs. Clear
- **`?prefix nil` (omitted)**: **preserves** any existing `ARTWORK_PREFIX` property on the board untouched (whether set or unset).
- **`?prefix ""` (or whitespace-only)**: **explicitly deletes** `ARTWORK_PREFIX` (`axlDBDeleteProp(design list("ARTWORK_PREFIX"))` + `axlDBRefreshId(design)`).
- **Non-empty `?prefix`**: normalizes trailing `_`/`-` via `_abcNormalizeBaseStem`, validates via `_abcValidateStem(normStem ?allowDot t ?allowPercent nil)` (rejecting `"`, `%`, `/ \ : * ? < > |`, control chars), sets `ARTWORK_PREFIX` to `strcat(normStem "_")` via `axlDBAddProp`, refreshes design ID, and verifies `car(addRes)` is non-nil (failing cleanly with `nil` if `axlDBAddProp` rejects it).

---

## 5. Film Control Records & Rollback Protection

### Existing Film Handling (`replaceExisting`)
- **`t` (Replace all existing films)**:
  - Verifies at least one film resolves before touching existing films (`null(plannedFilms)` aborts with `nil` and leaves existing films untouched).
  - Snapshots all existing films (`_abcArtSnapshotFilms`) and wraps temporary placeholder creation (`__abc_tmp_film__`), deletion of old films, creation of new films, and placeholder removal inside `unwindProtect`. If `axlFilmCreate` fails mid-run, `_abcArtRestoreFilmSnapshots` rolls back to the pre-run films cleanly.
- **`nil` (Merge / update selected only)**: preserves unrelated existing films and creates/updates selected films only.
- Calls `axlVisibleUpdate(t)` afterward so the Visibility pane's **Views** dropdown (`vf_vis`) stays synchronized.

### Default Film Definitions & Subclasses
- **`[Etch]`**: `01_<LAYER>`, `02_<LAYER>`, ... (`?negative nil` positive), `VIA CLASS/<LAYER>`, `PIN/<LAYER>`, `ETCH/<LAYER>`.
- **`[NCLegend]`**: `<SUBCLASS>` (`MANUFACTURING/NCLEGEND*`).
- **`Board_outline`**, **`Soldermask_top/bot`**, **`Solderpaste_top/bot`**, **`Silkscreen_top/bot`** (`0.15 mm` default), **`Assembly_top/bot`**, **`Masterdrawing`**.
- **`[Impedance_Control]`** (`type = zctrl`): discovers `MANUFACTURING/Z-CTRL_*` sorted naturally via `_abcSortNat`, splits non-empty vs. empty subclasses inside `_abcWithSavedState` (`unwindProtect`), and creates one film per non-empty `Z-CTRL_*` subclass (`MANUFACTURING/<SUBCLASS>`, `BOARD GEOMETRY/DESIGN_OUTLINE`, `BOARD GEOMETRY/CUTOUT`).
- **Missing subclasses / `NCLEGEND`**: omits missing subclasses with log notes; when `NCLEGEND` is missing and `interactive == t`, pops `axlUIConfirm(... 'warn)`; when `interactive == nil`, logs warning only.

---

## 6. User Interface, CLI `batch`, & Programmatic API

### Interactive Dialog (`abc_artwork_setup`)
Opens an inline modal `axlUIWBlock` dialog built dynamically from `artwork_films.cfg`, pre-populated from `[artwork_setup]` in the board's `"ABC_SETTINGS"` attachment (falling back to defaults):
- **General Parameters**: Output Units (`Millimeters`/`Inches`), Format (`fmt_int` `0..5`, `fmt_dec` `0..6`), **Prefix** (`prefix`, initialized from `[artwork_setup].prefix` → `[package].pcb_sn` → current `ARTWORK_PREFIX` → `""`), and **Output Dir** (`output_dir` + `Browse...`, initialized from `[artwork_setup].output_dir` resolved relative to `<brd_dir>`, default `<brd_dir>/output`, saved as a relative path).
- **Initial `ARTWORK_PREFIX` tracking**: if `ARTWORK_PREFIX` was set when the form opened and the user clears `prefix` to `""`, passes `?prefix ""` (explicit clear); if `ARTWORK_PREFIX` was unset and `prefix` remains `""`, passes `?prefix nil` (keep unset).
- **Undefined Line Width (mm)**: `def_lw` (`0.10`), `silk_lw` (`0.15`).
- **Films**: `Select All`, `Select None`, per-section checkboxes, `Replace all existing films`, and `cfg_info` (width 52).
- **Actions (3-Button Standard)**:
  - **Cancel** — closes without saving or running, returns `nil`.
  - **Save** — validates inputs (including `_abcValidateStem` when non-empty and `_abcValidateOutputDir`), saves `[artwork_setup]` settings into `"ABC_SETTINGS"` in memory (no `.brd` auto-save), closes dialog, returns `t`.
  - **Save & Run** — validates inputs, saves `[artwork_setup]` settings into `"ABC_SETTINGS"` in memory, closes dialog, and runs `abcArtworkRun(... ?interactive t)`.

### Non-Interactive CLI (`abc_artwork_setup batch [<outputDir> [<prefix>]]`)
- Accepts `batch`, `-batch`, `nogui`, `t`, or `true` (with optional `<outputDir>` and `<prefix>`, `"-"` to omit, `""` for explicit clear).
- Always executes `abcArtworkRun(?outputDir ... ?prefix ... ?interactive nil)` — **never** opens modal dialogs (`axlUIWBlock` or `axlUIConfirm`).
- Rejects unknown flags or excess arguments cleanly with `nil` and records an error.

### Programmatic / Headless API (`abcArtworkRun`)
```skill
abcArtworkRun(
  @key (defaultLineWidth 0.1)
       (silkLineWidth 0.15)
       (units nil)
       (formatInt 3)
       (formatDec 5)
       (prefix nil)
       (replaceExisting t)
       (films nil)
       (configFile nil)
       (outputDir nil)
       (interactive nil)
)
```
- `films`: must be `nil`, `'none`, or a `list` of section names; non-list non-`'none` values fail cleanly with an explicit error and `nil` return.
- `outputDir`: target directory for `art_param.txt`; `nil`/blank defaults to `<brd_dir>/output` (ignoring `ads_sdart`).
- `prefix`: `nil` preserves `ARTWORK_PREFIX`; `""` clears it; non-empty normalizes & validates (`?allowPercent nil`) and sets `<stem>_`.
- **Return value**: `t` on success; `nil` on error or rollback.
- **Diagnostics**: records `abcGetLastResult("artwork_setup")` (`tool`, `ok`, `status`, `outputDir`, `stem`, `generatedFiles` = `(artParamPath)`, `warnings`, `errors`, `details` including `filmCount`, `films`, `replacedCount`, `preservedCount`, `missingSubclasses`, `skippedEmptyFilms`, `missingNcLegend`, `artParamPath`).

---

## 7. Verification & Automated Test Suite

- **Static validator**: `python .agents/skills/cadence-skill-23-1/scripts/check_skill.py`
- **Unit tests (`--unit-only`)**: `TestArtworkConfig`, `TestCommonWiring`.
- **Live Allegro 23.1 tests**:
  - `TestAllegroArtworkFixtures`: default setup preserving `ARTWORK_PREFIX` when `?prefix` is omitted, explicit `?prefix ""` clear, `<brd_dir>/output/art_param.txt` ignoring `ads_sdart`, merge mode, local `artwork_films.cfg` override, non-blocking missing `NCLEGEND`, `Z-CTRL_*` films, `vf_vis` dropdown refresh, and dynamic inline form `finline.il` validation.
  - `TestAllegroR2R4Integration`: 5-tool pipeline, Pass-2 idempotency, CLI `batch`/`nogui`, `?outputDir` + `ads_sdart` override, special characters (`"`, `%`), and `abcGetLastResult("artwork_setup")`.
