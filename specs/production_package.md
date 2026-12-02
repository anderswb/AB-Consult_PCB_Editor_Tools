# Production Package Generator — Specification

## 1. Overview
The **Production Package Generator** is the unified Cadence PCB Editor (Allegro / OrCAD X) **23.1** orchestrator for the **AB-Consult** SKILL package. It coordinates pre-flight verification, board preparation, and manufacturing/assembly output generation into a single structured release directory from one modal UI—or headlessly via CLI `batch` / programmatic API.

The package is engineered in two layers:
1. **Standalone Tool Scripts (`tools/abc_<tool>.il`)** — Each verification, preparation, and export step works independently via its own menu item under **AB-Consult → Output**, its own programmatic `*Run` API (`?interactive nil`), CLI `batch`/`nogui`, and `abcGetLastResult(toolKey)`.
2. **Unified Production Package Orchestrator (`tools/abc_production_package.il`)** — One modal dialog that manages shared release identifiers (**PCB SN**, **PCBA SN**), a shared relative **Output Directory**, a **Stop on error** toggle, and per-step checkboxes—invoking each enabled tool's `*Run` API in strict dependency order while honoring each tool's saved in-`.brd` settings.

---

## 2. Tool Inventory & Menu Structure

### Tool Inventory
| # | Stage | Tool | Script / API | Spec |
|---|---|---|---|---|
| 1 | Verify | **Pre-Flight Check** | `tools/abc_preflight.il` (`abcPreflightRun`) | [preflight.md](preflight.md) |
| 2 | Board Prep | **Drill / Route Legend** | `tools/abc_nc_legend.il` (`abcNcLegendRun`) | [nc_legend.md](nc_legend.md) |
| 3 | Board Prep | **Impedance Control** | `tools/abc_impedance_control.il` (`abcImpedanceControlRun`) | [impedance_control.md](impedance_control.md) |
| 4 | Board Prep | **Artwork Setup** | `tools/abc_artwork_setup.il` (`abcArtworkRun`) | [artwork_setup.md](artwork_setup.md) |
| 5 | Output | **Artwork Generator** (Gerber RS274X) | `tools/abc_artwork_gen.il` (`abcArtworkGenRun`) | [artwork_generator.md](artwork_generator.md) |
| 6 | Output | **Drill / Route Generator** (Excellon) | `tools/abc_nc_gen.il` (`abcNcGenRun`) | [nc_drill_route.md](nc_drill_route.md) |
| 7 | Output | **IPC-D-356(A) Netlist** | `tools/abc_ipc356_gen.il` (`abcIpc356Run`) | [ipc356.md](ipc356.md) |
| 8 | Output | **Pick n Place** | `tools/abc_pnp_export.il` (`abcPnpRun`) | [pick_n_place.md](pick_n_place.md) |
| 9 | Output | **Assembly PDF** | `tools/abc_assembly_pdf.il` (`abcAssemblyPdfRun`) | [assembly_pdf.md](assembly_pdf.md) |
| 10 | Orchestrator | **Production Package** | `tools/abc_production_package.il` (`abcProductionPackageRun`) | This document |

### PCB Editor Menu Layout (`ab_consult_menu.il`)
Inserted before **Help** (skipping Symbol Editor and `-nographic`):
- **AB-Consult**
  - **Output**
    - **Production Package...** (`abc_production_package`)
    - *(separator)*
    - **Pre-Flight Check** (`abc_preflight`)
    - *(separator)*
    - **Prepare Drill / Route Legend** (`abc_nc_legend`)
    - **Prepare Impedance Control Layers** (`abc_impedance_control`)
    - **Prepare Artwork Setup...** (`abc_artwork_setup`)
    - *(separator)*
    - **Generate Artwork (Gerbers)...** (`abc_artwork_gen`)
    - **Generate Drill / Route...** (`abc_nc_gen`)
    - **Generate IPC-D-356A Netlist...** (`abc_ipc356_gen`)
    - **Generate Pick n Place...** (`abc_pnp_export`)
    - **Generate Assembly Drawing PDF...** (`abc_assembly_pdf`)
  - **Tools**
    - **Assembly Drawing Check** (`abc_assembly_check`)
    - **RefDes Tune** (`abc_refdes_tune`)
  - **Developer**
    - **Print Settings** (`abc_print_settings`)
    - **Reset Settings** (`abc_reset_settings`)
    - *(separator)*
    - **Reload Package** (`abc_reload`)

---

## 3. In-`.brd` Settings Persistence (`ABC_SETTINGS`)

All AB-Consult tool and package settings are persisted **inside the `.brd` file itself** using Cadence's native **Database Attachment** API (`axlCreateAttachment` / `axlGetAttachment` / `axlSetAttachment` / `axlDeleteAttachment`), managed by shared helpers in `tools/abc_common.il`.

### Attachment Format & Rules
- **Attachment ID**: `"ABC_SETTINGS"` (`passwd = nil`, `revision = 1`, `dataFormat = 'string`).
- **Payload**: Human-readable plain-text INI-style format (`[section]` headers + `key=value` lines) so it can be inspected directly via **AB-Consult → Developer → Print Settings**.
- **Never auto-saves `.brd`**: Saving settings updates the `"ABC_SETTINGS"` attachment in the open board database in memory; it persists to disk when the designer saves the `.brd` normally.
- **No external sidecar files**: Settings travel with the `.brd` across machines and users without polluting `Setup → Property Definitions`, `Show Element`, or netlists.

### Settings Schema
| Section | Stored Keys | Notes |
|---|---|---|
| `[package]` | `pcb_sn`, `pcba_sn`, `output_dir`, `stop_on_error` | `output_dir` stored relative to `<brd_dir>` (default `"output"`). `stop_on_error` defaults to `t`. |
| `[artwork_setup]` | `prefix`, `output_dir`, `units`, `format_int`, `format_dec`, `default_lw`, `silk_lw`, `replace_existing`, `films` | Honored by both standalone `abc_artwork_setup` and Production Package. |
| `[artwork_gen]` | `prefix`, `output_dir` | Standalone overrides. |
| `[nc_gen]` | `prefix`, `output_dir`, `format_int`, `format_dec`, `run_drill`, `run_route` | Format & drill/route toggles honored by Production Package. |
| `[ipc356]` | `prefix`, `output_dir`, `format`, `ignore_backdrill`, `ignore_wirebond`, `export_embedded` | Format & flags honored by Production Package. |
| `[pnp]` | `prefix`, `output_dir`, `origin_mode` | `origin_mode` (`symbol` / `bodyCenter`) honored by Production Package. |
| `[assembly_pdf]` | `prefix`, `output_dir`, `include_top`, `include_bot`, `paper_size`, `orientation`, `scale_mode`, `scale_factor`, `open_after` | Page setup & side selection honored by Production Package (`open_after` is always suppressed during orchestrated runs). |
| `[refdes_tune]` | `side_filter`, `rotate`, `center`, `fit`, `dx_mm`, `dy_mm`, `rot_mode`, `top_horiz_deg`, `top_vert_deg`, `bot_horiz_deg`, `bot_vert_deg`, `offset_corr_mm`, `tb_prefix`, `tb_min_id`, `tb_max_id`, `margin_pct`, `highlight_issues` | Standalone interactive/batch settings for **AB-Consult → Tools → RefDes Tune** ([refdes_tune.md](refdes_tune.md)). |

### Relative Output Directory Normalization
- Whenever `output_dir` is saved in `"ABC_SETTINGS"`, `_abcToRelativeOutputDir(dirPath brdDir)` converts it to a forward-slash path relative to `<brd_dir>` (e.g., `"output"`, `"release/revA"`, `"../outputs"`).
- If the path lies on a different Windows drive where no relative path exists, the normalized path is stored as-is with a log note.
- On load, `_abcResolveOutputDir(savedDir brdDir)` resolves relative paths against `<brd_dir>` (defaulting to `<brd_dir>/output`, always ignoring `ads_sdart`).

### Standard 3-Button Modal Dialog Contract
Every AB-Consult tool with a modal dialog (`abc_artwork_setup`, `abc_artwork_gen`, `abc_nc_gen`, `abc_ipc356_gen`, `abc_pnp_export`, `abc_assembly_pdf`, and `abc_production_package`) provides three action buttons:
- **Cancel** *(or window close)* — discards UI edits, closes the dialog, returns `nil`.
- **Save** — validates inputs, writes the tool's settings into `"ABC_SETTINGS"` in memory (without running the tool or auto-saving `.brd`), closes the dialog, returns `t`.
- **Save & Run** — validates inputs, writes the tool's settings into `"ABC_SETTINGS"` in memory, closes the dialog, and executes the tool immediately.

### Developer Submenu Utilities
- **`abc_print_settings`** (**AB-Consult → Developer → Print Settings**): Reads `"ABC_SETTINGS"` from the active board and prints its formatted contents to the Allegro command window (and opens a read-only viewer via `axlUIViewFile` when run interactively). Reports clearly if no `"ABC_SETTINGS"` attachment exists yet.
- **`abc_reset_settings`** (**AB-Consult → Developer → Reset Settings**): Deletes the `"ABC_SETTINGS"` attachment from the open board in memory (with an interactive confirmation prompt) so all tools revert to factory defaults.
- **`abc_reload`** (**AB-Consult → Developer → Reload Package**): Reloads all package SKILL files and refreshes the menu.

---

## 4. Unified Prefix Model (`PCB SN` / `PCBA SN`) & Output Layout

### Prefix Assignment
- **Standalone tools**: Each tool dialog exposes a single **Prefix** field (`prefix`), initialized from its saved `[tool]` setting → else `[package].pcb_sn` (for fab tools) or `[package].pcba_sn` (for PnP & Assembly PDF) → else `ARTWORK_PREFIX` (normalized) → else `""`.
- **Production Package UI**: Exposes two text fields:
  - **PCB SN** (`pcb_sn`) → passed as `?prefix` to **Artwork Setup**, **Artwork Generator**, **Drill / Route**, and **IPC-D-356A**.
  - **PCBA SN** (`pcba_sn`) → passed as `?prefix` to **Pick n Place** and **Assembly PDF**.
- **Empty Prefix Policy**: Leaving `PCB SN` or `PCBA SN` (or a standalone tool's **Prefix**) empty (`""`) is valid and produces clean, separator-free filenames for the corresponding outputs:

| Deliverable | With Non-Empty Prefix (`<pfx>`) | With Empty Prefix (`""`) | Output Location in Package |
|---|---|---|---|
| **Gerbers (standard)** | `<pfx>_<film>.art` | `<film>.art` | `<outputDir>/gerbers/` |
| **Gerbers (`Z-CTRL_*`)** | `<pfx>_Z-CTRL_*.art` | `Z-CTRL_*.art` | `<outputDir>/gerbers/z-ctrl/` |
| **NC Drill** | `<pfx>-<l1>-<l2>.drl` (+ `-np.drl`) | `<l1>-<l2>.drl` (+ `-np.drl`) | `<outputDir>/drill/` |
| **NC Route** | `<pfx>_<l1>-<l2>_plated.rou` | `<l1>-<l2>_plated.rou` | `<outputDir>/drill/` |
| **IPC-D-356(A)** | `<pfx>.ipc` | `<designName>.ipc` | `<outputDir>/netlist/` |
| **Pick n Place** | `<pfx>_sm_top.txt` (etc.) | `sm_top.txt` (etc.) | `<outputDir>/pnp/` |
| **Assembly PDF** | `<pfx>_assembly.pdf` | `assembly.pdf` | `<outputDir>/` *(package root)* |

### Target Output Directory Structure
```text
<outputDir>/
├── <pcbaPrefix>_assembly.pdf          # or assembly.pdf when PCBA SN is empty
├── gerbers/
│   ├── art_param.txt
│   ├── <pcbPrefix>_<film>.art         # or <film>.art
│   └── z-ctrl/                        # created only when Z-CTRL_* films are generated
│       └── <pcbPrefix>_Z-CTRL_*.art   # or Z-CTRL_*.art
├── drill/
│   ├── nc_param.txt
│   ├── <pcbPrefix>-<l1>-<l2>.drl      # + -np.drl, nc_tools_auto.txt
│   └── <pcbPrefix>_<l1>-<l2>_plated.rou # + ncroutebits_auto.txt (if slotted)
├── netlist/
│   └── <pcbPrefix>.ipc                # or <designName>.ipc
└── pnp/
    ├── <pcbaPrefix>_sm_top.txt        # or sm_top.txt
    ├── <pcbaPrefix>_sm_bot.txt
    ├── <pcbaPrefix>_th_top.txt
    └── <pcbaPrefix>_th_bot.txt
```

### Routing & Post-Run Cleanup Contract
- Each standalone tool continues to accept `?outputDir` (defaulting to its saved relative dir or `<brd_dir>/output`).
- The orchestrator passes the target subfolder (`<outputDir>/gerbers`, `<outputDir>/drill`, `<outputDir>/netlist`, `<outputDir>/pnp`, or `<outputDir>` for root PDFs) and instructs `abcArtworkGenRun` (via `?zctrlSubdir "z-ctrl"`) to route `Z-CTRL_*` Gerber films into `<outputDir>/gerbers/z-ctrl/` with full stale-file stashing and verification.
- **Targeted post-run cleanup**: At the end of a Production Package run, the orchestrator cleans only known Cadence/AB-Consult clutter from the managed output directories (`<outputDir>`, `gerbers/`, `gerbers/z-ctrl/`, `drill/`, `netlist/`, `pnp/`):
  - Versioned backup files (`*,1`, `*,2`, …)
  - Cadence `signoise.run/` temp folders
  - Stray `__abc_*` temp files
  - Batch logs (`photoplot.log`, `ncdrill.log`, `ncroute.log`, `ipc356_out.log`, `pdf_out.log`) when the run succeeds (preserved on failure for debugging)
  - User-placed files (BOMs, fab notes, STEP files, READMEs, etc.) are never touched.

---

## 5. Pipeline Execution Order & Error Policy

Enabled steps always execute in fixed dependency order (all with `?interactive nil` and honoring each tool's saved `"ABC_SETTINGS"`):

1. **Pre-Flight Check** (`abcPreflightRun(?interactive nil)`) — read-only 6-check verification (`dbdoctor -check_only -no_dyn_shape_update`, shapes, unplaced, unrouted, DRCs, outline).
2. **Prepare Drill / Route Legend** (`abcNcLegendRun(?interactive nil)`) — updates existing legends in place, or auto-places below `DESIGN_OUTLINE` if none exist yet.
3. **Prepare Impedance Control Layers** (`abcImpedanceControlRun()`) — populates `MANUFACTURING/Z-CTRL_*` subclasses.
4. **Prepare Artwork Setup** (`abcArtworkRun(?prefix pcbSn ?outputDir "<outputDir>/gerbers" ... ?interactive nil)`) — builds/updates Film Control records and writes `art_param.txt` into `<outputDir>/gerbers/`.
5. **Generate Artwork (Gerbers)** (`abcArtworkGenRun(?prefix pcbSn ?outputDir "<outputDir>/gerbers" ?zctrlSubdir "z-ctrl" ?interactive nil)`) — generates standard `.art` files into `gerbers/` and `Z-CTRL_*` `.art` files into `gerbers/z-ctrl/`.
6. **Generate Drill / Route** (`abcNcGenRun(?prefix pcbSn ?outputDir "<outputDir>/drill" ... ?interactive nil)`).
7. **Generate IPC-D-356A Netlist** (`abcIpc356Run(?prefix pcbSn ?outputDir "<outputDir>/netlist" ... ?interactive nil)`).
8. **Generate Pick n Place** (`abcPnpRun(?prefix pcbaSn ?outputDir "<outputDir>/pnp" ... ?interactive interactive)`) — passes `interactive` through so attended UI runs prompt to classify any unresolved ambiguous footprints (`SM` / `TH` / `Exclude`), while headless `batch` runs (`?interactive nil`) fail cleanly with zero dialogs.
9. **Generate Assembly Drawing PDF** (`abcAssemblyPdfRun(?prefix pcbaSn ?outputDir "<outputDir>" ... ?openAfter nil ?interactive nil)`).

### `Stop on error` Policy
- **`stopOnError = t` (default)**: Aborts the pipeline immediately after the first step that returns `nil`; remaining steps are recorded as `"skipped"`.
- **`stopOnError = nil`**: Continues executing all remaining selected steps even if an earlier step fails, collecting every step's `abcGetLastResult(toolKey)` so the designer sees all errors/warnings in one report.
- **Overall return value**: `t` only when every enabled step succeeds (including `"warn"` status); `nil` if any enabled step fails or if zero steps were selected.

### Aggregated Summary
- Collects `abcGetLastResult(toolKey)` for every executed step.
- Logs a structured per-step table (`[PASS]` / `[WARN]` / `[FAIL]` / `[SKIP]`, generated file counts, warnings, and errors) via `axlMsgPut`.
- In interactive mode (`?interactive t`), shows a consolidated summary dialog (`axlUIConfirm` or `axlUIViewFile` report when detailed warnings/errors are present).

---

## 6. User Interface, CLI `batch`, & Programmatic API

### Interactive Modal Dialog (`abc_production_package`)
Inline modal `axlUIWBlock` form (obeying `finline.il` rules):
1. **Release Settings**:
   - **PCB SN** (`pcb_sn`): editable `STRFILLIN`, loaded from `[package].pcb_sn` (fallback `ARTWORK_PREFIX`, else `""`). May be empty.
   - **PCBA SN** (`pcba_sn`): editable `STRFILLIN`, loaded from `[package].pcba_sn` (else `""`). May be empty.
   - **Output Directory** (`output_dir` + `browse_btn`): editable `STRFILLIN`, loaded from `[package].output_dir` resolved against `<brd_dir>` (default `<brd_dir>/output`) + **Browse…** (`axlDMDirectoryBrowse`). Saved as a relative path.
   - **Stop on error** (`stop_on_error`): checkbox, loaded from `[package].stop_on_error` (default `t`).
2. **Pipeline Steps** *(all checkboxes **unchecked** by default on dialog open)*:
   - **Select All** / **Unselect All** buttons.
   - 9 checkboxes in execution order:
     - `step_preflight` — Pre-Flight Check
     - `step_nc_legend` — Prepare Drill / Route Legend
     - `step_impedance` — Prepare Impedance Control Layers
     - `step_artwork_setup` — Prepare Artwork Setup
     - `step_artwork_gen` — Generate Artwork (Gerbers)
     - `step_nc_gen` — Generate Drill / Route
     - `step_ipc356` — Generate IPC-D-356A Netlist
     - `step_pnp` — Generate Pick n Place
     - `step_assembly_pdf` — Generate Assembly Drawing PDF
3. **Actions (3-Button Standard)**:
   - **Cancel** — discards changes, closes dialog, returns `nil`.
   - **Save** — validates `pcb_sn`, `pcba_sn`, and `output_dir`, saves `[package]` settings into `"ABC_SETTINGS"` in memory, closes dialog without running, returns `t`.
   - **Save & Run** — validates inputs and ensures at least 1 step is checked, saves `[package]` settings into `"ABC_SETTINGS"` in memory, closes dialog, and calls `abcProductionPackageRun(... ?interactive t)`.

### Non-Interactive CLI (`abc_production_package batch [<outputDir> [<pcbSn> [<pcbaSn>]]]`)
- Accepts `batch`, `-batch`, `nogui`, `t`, or `true` with optional `<outputDir>`, `<pcbSn>`, and `<pcbaSn>` (`"-"` to omit / use saved setting, `""` for explicit empty prefix).
- Runs all 9 steps headlessly (`?interactive nil`) using saved `"ABC_SETTINGS"` with zero modal dialogs.
- Rejects unknown flags or excess arguments cleanly with `nil`.

### Programmatic / Headless API (`abcProductionPackageRun`)
```skill
abcProductionPackageRun(
  @key (outputDir nil)
       (pcbSn nil)
       (pcbaSn nil)
       (stopOnError t)
       (runPreflight t)
       (runNcLegend t)
       (runImpedance t)
       (runArtworkSetup t)
       (runArtworkGen t)
       (runNcGen t)
       (runIpc356 t)
       (runPnp t)
       (runAssemblyPdf t)
       (interactive nil)
)
```
- When `outputDir`, `pcbSn`, or `pcbaSn` is `nil`, reads the saved value from `[package]` in `"ABC_SETTINGS"` (falling back to `<brd_dir>/output` / `ARTWORK_PREFIX` / `""`). Passing `""` explicitly overrides with an empty prefix.
- **Diagnostics**: records `abcGetLastResult("production_package")` (`tool="production_package"`, `ok`, `status`, `outputDir`, `stem` = `pcbSn`, `generatedFiles` = aggregated file list, `warnings`, `errors`, `details` including `pcbSn`, `pcbaSn`, `stopOnError`, `steps` per-step summary alist).

---

## 7. Verification & Automated Test Suite

- **Static validator**: `python .agents/skills/cadence-skill-23-1/scripts/check_skill.py`
- **Unit tests (`--unit-only`)**: `TestSettingsStorageWiring`, `TestProductionPackageWiring`, `TestPreflightWiring`, `TestCommonWiring`.
- **Live Allegro 23.1 tests (`TestAllegroProductionPackageFixtures`)**:
  - Full 9-step run verifying the exact folder tree (`gerbers/`, `gerbers/z-ctrl/`, `drill/`, `netlist/`, `pnp/`, root `<pcbaSn>_assembly.pdf`) and distinct `PCB SN` vs. `PCBA SN` prefixes.
  - Empty `PCB SN` / `PCBA SN` run verifying separator-free filenames (`<film>.art`, `<l1>-<l2>.drl`, `<designName>.ipc`, `sm_top.txt`, `assembly.pdf`).
  - `"ABC_SETTINGS"` round-trip: save customized tool settings (e.g., `pnp` `bodyCenter`, `assembly_pdf` `A4`/`portrait`, `nc_gen` `4.3`, relative `output_dir`) → verify Production Package honors them → verify `abc_print_settings` and `abc_reset_settings`.
  - `stopOnError = t` vs. `stopOnError = nil` when Step 1 (`Pre-Flight`) fails.
  - Partial step selection and Pass-2 re-run idempotency.

---

## 8. Explicitly Out of Scope
The following deliverables are **not** part of this package's target scope:
- **ODB++** export
- **IPC-2581** export
- **3D STEP** export
- **BOM (Bill of Materials)** generation (handled outside PCB Editor)
- **Fabrication / manufacturing specification documents**
