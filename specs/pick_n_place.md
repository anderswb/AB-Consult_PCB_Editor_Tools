# Pick n Place Export — Specification

## 1. Overview
A Cadence PCB Editor (Allegro / OrCAD X) **23.1** SKILL tool that exports Pick and Place files split by mount technology (**SMD** / **THR**) and board side (**Top** / **Bottom**), using either **Symbol Origin** or **Body Center** coordinates.

This tool is part of the **AB-Consult** SKILL package (auto-detecting its package root directory via `abConsultRoot` and sharing common helpers from `tools/abc_common.il`), organized with decoupled core APIs and modular menus so additional tools and submenus can be added cleanly over time.

---

## 2. Package Structure & Menu Integration

### Package Layout
```text
<package_root>\
├── AGENTS.md                    # Always-on workspace rules & local SPB 23.1 environment
├── README.md                    # Package overview, installation, and extension guide
├── ab_consult_init.il           # Entry point loaded from allegro.ilinit (+ abc_reload)
├── ab_consult_menu.il           # Registers the "AB-Consult" menu and submenus
├── .agents\skills\              # SPB 23.1 SKILL & headless testing runbooks + validator
├── config\
│   └── artwork_films.cfg        # Editable Artwork film & class/subclass mapping
├── specs\
│   ├── pick_n_place.md          # This specification
│   ├── artwork_setup.md         # Artwork Setup specification
│   ├── impedance_control.md     # Impedance Control Layers specification
│   ├── artwork_generator.md     # Artwork Generator specification
│   └── nc_drill_route.md        # Drill / Route Generator specification
├── tests\
│   ├── compare_pnp.py           # Format validator & reference comparison CLI/module
│   ├── run_batch_tests.py       # Unit tests + headless Allegro batch fixture runner
│   └── fixtures\                # Test designs (.brd + reference outputs + overrides)
│       └── <case_name>\
│           ├── <board>.brd
│           ├── pnp_overrides.json   # Optional test PNP_TYPE overrides & negative checks
│           └── reference\           # Flat *_sm_top.txt/... or symbol origin/ & body center/
└── tools\
    ├── abc_common.il            # Shared helpers, Option A naming, output dir & diagnostics
    ├── abc_pnp_export.il        # Pick n Place export tool (modal UI + abcPnpRun API)
    ├── abc_artwork_setup.il     # Artwork Setup tool (modal UI + abcArtworkRun API)
    ├── abc_impedance_control.il # Impedance Control tool (abcImpedanceControlRun API)
    ├── abc_artwork_gen.il       # Artwork Generator tool (modal UI + abcArtworkGenRun API)
    └── abc_nc_gen.il            # Drill / Route Generator tool (modal UI + abcNcGenRun API)
```

### PCB Editor Menu Placement
- Top-level menu: **AB-Consult** (inserted before **Help** via `axlTriggerSet('menu 'abConsultMenuTrigger)` and `axlUIMenuInsert`)
  - Submenu: **Output**
    - **Pick n Place** (`abc_pnp_export`)
    - **Artwork Setup** (`abc_artwork_setup`)
    - **Impedance Control** (`abc_impedance_control`)
    - **Artwork Generator** (`abc_artwork_gen`)
    - **Drill / Route Generator** (`abc_nc_gen`)
- Startup menu registration runs via `axlTriggerSet('menu 'abConsultMenuTrigger)` (which Allegro skips automatically in `-nographic`), `_abConsultCanEditMenu()` skips Symbol Editor (`axlIsSymbolEditor()` / `axlDesignType(nil) == "SYMBOL"` when a design is open) and verifies `fixp(axlUIMenuFind(nil -1))` (accepting valid 0-based menu handle `0`), and `abc_reload` calls `abConsultEnsureMenu()` without duplicating menus or items.

### Loading & Development Hook
- Loaded from the user's `allegro.ilinit` via:
  ```skill
  load("<path_to_repo>/ab_consult_init.il")
  ```
- Running `abc_reload` at the PCB Editor command line reloads all files listed in `abConsultToolFiles` (`tools/abc_common.il` first) plus `ab_consult_menu.il`, returning `t` only when all files exist and load without error, and calling `abConsultEnsureMenu()`.

---

## 3. User Interface, CLI `batch`, & Programmatic API

### Interactive Modal Dialog (`abc_pnp_export`)
Invoking **AB-Consult → Output → Generate Pick n Place** (or typing `abc_pnp_export` with no arguments) checks `axlDBGetDesign()` first and opens an inline modal `axlUIWBlock` dialog pre-populated from `[pnp]` in the board's `"ABC_SETTINGS"` attachment:

1. **Prefix** (`prefix` / `design_name`):
   - Text input initialized from `[pnp].prefix` → `[package].pcba_sn` → `ARTWORK_PREFIX` → `""`.
   - May be left empty (`""`) to produce separator-free filenames (`sm_top.txt`, `sm_bot.txt`, `th_top.txt`, `th_bot.txt`). Non-empty values are validated against illegal filename characters (`"`, `/`, `\`, `:`, `*`, `?`, `<`, `>`, `|`, control chars); invalid input shows an error dialog and keeps the form open.
2. **Coordinate Origin** (radio buttons):
   - **Symbol Origin** *(selected by default, enabled)* — exports `sym->xy`.
   - **Body Center** *(enabled)* — exports `axlDBAltOrigin('center sym)` (falling back to `sym->xy` if `nil`).
3. **Output Directory** (`output_dir` + `browse_btn`):
   - Text input initialized from `[pnp].output_dir` (resolved relative to `<brd_dir>`, default `<brd_dir>/output`, **ignoring `ads_sdart`**). Saved as a relative path.
   - **Browse…** button opens `axlDMDirectoryBrowse(startDir t ?title "Select Output Directory")` to pick an alternate directory.
   - Missing directories (including intermediate folders) are created automatically before writing files.
4. **Actions (3-Button Standard)**:
   - **Cancel** *(or closing the window)*: closes the dialog without saving settings, modifying the board, or writing files and returns `nil`.
   - **Save**: validates inputs, saves `[pnp]` settings into `"ABC_SETTINGS"` in memory (no `.brd` auto-save), closes the dialog without running, and returns `t`.
   - **Save & Run**: validates inputs, saves `[pnp]` settings into `"ABC_SETTINGS"` in memory, closes the dialog, runs `abcPnpRun(?outputDir oDir ?prefix pfx ?originMode oMode ?interactive t)`, and returns `t`/`nil`.

### Non-Interactive CLI (`abc_pnp_export batch [<outputDir> [<prefix>]]`)
- Accepts `batch`, `-batch`, `nogui`, `t`, or `true` (case-insensitive, or SKILL `t`) with optional `[<outputDir> [<prefix>]]` (pass `"-"` to leave either omitted).
- Always executes `abcPnpRun(... ?interactive nil)` — never opens `axlUIWBlock` or `axlUIConfirm`.
- Unknown flags or more than 2 trailing arguments fail cleanly (`nil`) and record an error in `abcGetLastResult("pnp")`.

### Programmatic / Headless API (`abcPnpRun`)
```skill
abcPnpRun(@key (outputDir nil) (designName nil) (prefix nil) (originMode 'symbol) (interactive nil))
```

- `outputDir`: Target folder string; `nil` resolves saved `[pnp].output_dir` else `<brd_dir>/output` (ignoring `ads_sdart`). Relative paths resolve against `<brd_dir>`.
- `prefix` / `designName`: Optional filename prefix override (`prefix` takes precedence over legacy `designName`). Explicit `""` produces separator-free filenames (`sm_top.txt`, etc.). When `nil`, resolves from `[pnp].prefix` → `[package].pcba_sn` → `ARTWORK_PREFIX` → `_abcGetDesignName()`. Does **not** alter header line 5 (`* Design name is: "<_abcGetDesignName()>"`).
- `originMode`: `'symbol` (default) or `'bodyCenter`. Unsupported values log an error and return `nil`.
- `interactive`: `t` enables modal prompts for ambiguous footprints; `nil` runs headlessly without any modal dialogs.
  - In **headless mode** (`interactive = nil`), if any ambiguous footprints lack `PNP_TYPE`, `abcPnpRun` logs every unresolved footprint name, pin composition reason, count, and affected `REFDES` list via `axlMsgPut` and returns `nil` without writing partial files.
- Return value: `t` on successful export, `nil` on error, unresolved headless ambiguity, or user cancellation.
- **Diagnostics**: Every invocation resets and records `abcGetLastResult("pnp")` (`tool="pnp"`, `ok`, `status`, `outputDir`, `stem`, `generatedFiles`, `warnings`, `errors`, `details` including `'headerDesign`, `'originMode`, `'excludedCount`, `'attachedCount`, `'rowCounts`).

### Batch-Test Override Helpers
Intended for automated fixture runs on temporary board copies:
- `abcPnpSetPnpTypeByFootprint(fpName pnpType)` — trims `fpName`, ensures `PNP_TYPE` dictionary entry (`pcreMatchp`), attaches `"SM"`, `"TH"`, or `"NONE"`, calls `axlDBRefreshId(comp)`, and logs a warning if 0 placed components match.
- `abcPnpSetPnpTypeByRefdes(refdes pnpType)` — trims `refdes`, ensures `PNP_TYPE` dictionary entry, attaches `"SM"`, `"TH"`, or `"NONE"`, calls `axlDBRefreshId(comp)`, and logs a warning if 0 placed components match.

---

## 4. Component Selection & Classification

### Included Components & Resilience Guards
- Calls `axlDBRefreshId(nil)` at the start of `abcPnpRun` so in-session placement and property edits are reflected immediately.
- Iterates `axlDBGetDesign()->components` and includes every placed component (`comp->symbol` non-nil) that has a non-empty trimmed `REFDES` (`comp->name`, falling back to `sym->refdes`).
  - Covers both `PACKAGE` symbols and component-backed `MECHANICAL` symbols (such as fiducials `FID*` and labels `LABEL*`).
  - Unplaced components (`comp->symbol == nil`) and standalone non-component symbols without a `REFDES` are ignored.
- Side is determined from symbol placement:
  - **Top**: not mirrored (`!sym->isMirrored`)
  - **Bottom**: mirrored (`sym->isMirrored`)
- **Guards**:
  - `nil` `sym->xy` (missing origin coordinates): logs a warning (`warnings`), skips the component cleanly instead of crashing `float(nil)`.
  - Duplicate `REFDES`: tracks seen `REFDES` in `seenRefs`; logs a warning, retains the first entry, and skips duplicates rather than overwriting or emitting duplicate rows.
  - Empty `axlCurrentDesign()`: `_abcGetDesignName()` falls back to the `.brd` base filename via `axlDMFileParts(axlGetDrawingName())`, then `"design"`.

### Mount Type Classification (`PNP_TYPE`)
The user property **`PNP_TYPE`** controls explicit classification and exclusion. Values are read case-insensitively (trimmed and uppercased) and written uppercase (`SM`, `TH`, `NONE`).

#### Resolution Order
1. **Property Lookup**:
   - Checks `PNP_TYPE` on the **component** (`comp->prop->PNP_TYPE`) first, then **symbol instance** (`sym->prop->PNP_TYPE`), then **symbol definition** (`sym->definition->prop->PNP_TYPE`).
   - Valid values (`SM`, `TH`, `NONE`) are used directly without prompting. Unrecognized non-empty values log a warning and fall through as unset.
2. **Automatic Pin Classification** (when `PNP_TYPE` is unset):
   Inspects **all** pins on `sym->pins` using `pin->isThrough` and drill plating:
   - **SM**: SMD pins only, SMD + NPTH only, or 0 pins.
   - **TH**: PTH pins only, or PTH + NPTH.
   - **Ambiguous**: Mixed SMD + PTH (`"SMD + PTH"`) or NPTH only (`"NPTH only"`).
3. **Ambiguous Footprint Prompt** (`interactive = t`):
   - Groups unresolved ambiguous components by footprint name (`_abcSortNat`), prompts per footprint (`SM`, `TH`, `Exclude`, `Cancel`), aborts cleanly without DB edits if cancelled, ensures the `PNP_TYPE` dictionary entry using `pcreMatchp("^(COMPONENT|SYMBOL)" upperCase(o))` (fallback `t`), and attaches `PNP_TYPE` + calls `axlDBRefreshId(comp)` only on unresolved components.

---

## 5. Output Files

### Prefix File Naming & Decoupled Header
Written to `resolvedDir` using the resolved prefix (in the Production Package orchestrator, driven by **PCBA SN**):

| Category | With Non-Empty Prefix (`<stem>`) | With Empty Prefix (`""`) | Header Layer/Type Line |
|---|---|---|---|
| SMD, Top | `<stem>_sm_top.txt` | `sm_top.txt` | `Pick and place data for SMD on Top Layer` |
| SMD, Bottom | `<stem>_sm_bot.txt` | `sm_bot.txt` | `Pick and place data for SMD on Bottom Layer` |
| THR, Top | `<stem>_th_top.txt` | `th_top.txt` | `Pick and place data for THR on Top Layer` |
| THR, Bottom | `<stem>_th_bot.txt` | `th_bot.txt` | `Pick and place data for THR on Bottom Layer` |

- **Header line 5 decoupling**: Always emits `* Design name is: "<_abcGetDesignName()>"` (`axlCurrentDesign()`), even when `<stem>` comes from `ARTWORK_PREFIX` or an explicit `?prefix`.
- **Empty categories**: Categories with 0 components are skipped (no file is created).
- **File handle safety**: Output ports are wrapped in `unwindProtect(..., close(port))`.
- **Line endings**: Windows CRLF (`\r\n`, emitted via `\n` on Windows text-mode `outfile`).

---

## 6. File Format

### Header (Standardized Across All 4 Files)
```text
***************************************************************************
*
* Pick and place data for <SMD|THR> on <Top|Bottom> Layer
*
* Design name is: "<axlCurrentDesign()>"
*
* Date: <DD Mon YYYY>
*
* Data units = <board_units> and Data are space separated
* Coordinate origin = <Symbol Origin|Body Center>
*
***************************************************************************
REFDES  X        Y        ROT      FOOTPRINT                        VALUE
---------------------------------------------------------------------------
```

- `*` border and `-` divider are 75 characters wide.
- `<board_units>` comes from `car(axlDBGetDesignUnits())` (e.g., `millimeters`, `mils`, `inches`).
- `<Symbol Origin|Body Center>` reflects the active `originMode` (`'symbol` → `Symbol Origin`, `'bodyCenter` → `Body Center`).
- `<DD Mon YYYY>` is formatted from `getCurrentTime()`.
- No trailing blank lines or footer at the end of the file.

### Columns & Sorting
- Fixed-width space-padded columns (`REFDES` width 8 max 7, `X`/`Y`/`ROT` `%.3f` width 9 with `-0.000` normalized to `0.000`, `FOOTPRINT` width 33 max 32, `VALUE` untruncated).
- Sorted ascending by `REFDES` using `_abcSortNat` (segment-aware natural alphanumeric comparator in `tools/abc_common.il`).

---

## 7. Post-Export Feedback
After export completes, `axlMsgPut` logs origin mode, `<stem>`, resolved output directory, written files with counts, skipped categories, excluded count, and a `.brd` save reminder when `PNP_TYPE` was newly attached.

---

## 8. Verification, Fixtures & Batch Test Suite

### Test Fixtures (`tests\fixtures\`)
- Each test case lives in `tests\fixtures\<case_name>\` with a `.brd`, `reference\` (`symbol origin\` and/or `body center\`), and optional `pnp_overrides.json`.
- Batch tests always copy the `.brd` into `$env:TEMP` before launching Allegro so fixture `.brd` files are never modified or locked.

### Comparison Script (`tests\compare_pnp.py`)
- **Input**: `compare_pnp.py <reference_dir> <new_dir> [--design <design>] [--stem <stem>] [--tolerance 0.001] [--skip-format-check]`
- **Decoupled stem vs. design**: `--design` identifies the reference prefix and expected `* Design name is: "<design>"` header line 5, while `--stem` overrides the Option A filename stem in `new_dir` (`<stem>_<cat>.txt`).
- **Strict format & stale-file checks**: Rejects bare LF, CRCRLF, missing trailing CRLF (`raw.endswith(b"\r\n")`), missing 75-char borders/dividers, and unexpected/stale `.txt` files in `new_dir` (while permitting sibling AB-Consult pipeline files `art_param.txt`, `nc_param.txt`, `nc_tools_auto.txt`, `ncroutebits_auto.txt`).
- **Order-independent row matching**: Matches rows by `REFDES`, checking duplicate, missing, extra, misclassified `REFDES`, and `X`/`Y`/`ROT`/`FOOTPRINT`/`VALUE` mismatches.

### Batch Test Runner (`tests\run_batch_tests.py`)
- **Unit tests (`--unit-only`)**: `TestComparePnp` (including duplicate `REFDES`, missing divider, malformed rows, trailing CRLF, unexpected stale `.txt`, decoupled `--stem` vs `--design`), `TestPnpWiring`, and `TestCommonWiring`.
- **Live Allegro 23.1 tests**: `TestAllegroFixtures` (validating Option A default stems against the board's `<designName>` header + references and negative ambiguity failure) and `TestAllegroR2R4Integration` (5-tool pipeline, Pass-2 idempotency, CLI `batch`/`nogui`, `?outputDir` + `ads_sdart` override, prefix matrix `"`, `.`, `%`, `axlDBRefreshId(nil)` freshness, and decoupled header checks).
