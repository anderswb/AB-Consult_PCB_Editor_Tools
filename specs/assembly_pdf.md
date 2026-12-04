# Assembly PDF Generator — Specification

## 1. Overview
A Cadence PCB Editor (Allegro / OrCAD X) **23.1** SKILL tool that exports a single merged, print-ready **Assembly PDF** (`<pcbaStem>_assembly.pdf`) via Cadence's native `pdf_out` batch utility (`axlRunBatchDBProgram`), eliminating manual Plot Setup toggling, Print-to-PDF dialogs, and external PDF merging.

Key design principles:
- **PCBA Number Stem**: Unlike bare-board fabrication outputs (Gerbers, NC Drill/Route, IPC-D-356) that use the PCB number stem, assembly drawings are identified by the **PCBA number**. The tool provides a dedicated **PCBA Number** input that drives the output filename (`<pcbaStem>_assembly.pdf`).
- **Native Single-Pass Merge & Automatic Bottom Mirroring**: Uses `pdf_out` to produce a single merged PDF containing `Assembly_top` (page 1, unmirrored) and `Assembly_bot` (page 2, **mirrored**). Because `pdf_out` honors the Artwork Film Control `Mirrored` flag, the tool temporarily sets `Assembly_bot` to mirrored in memory during export and restores its exact original film definition immediately afterward in `unwindProtect`—leaving Gerber films untouched and **never auto-saving `.brd`**.
- **Interactive UI + Non-Interactive Batch**: Invoking `abc_assembly_pdf` with no arguments opens an inline modal dialog (with an **Open PDF after export** checkbox defaulting to ON); `abc_assembly_pdf batch` / `nogui` and `abcAssemblyPdfRun(?interactive nil)` execute headlessly with zero modal dialogs and without launching an external viewer.

This tool is part of the **AB-Consult** SKILL package (auto-detecting its package root via `abConsultRoot` and sharing common helpers from `tools/abc_common.il`), designed to plug cleanly into the unified **Production Package Generator** (`specs/production_package.md`).

---

## 2. Package Structure & Menu Integration

### Package Layout
```text
<package_root>\
├── ab_consult_init.il            # Entry point; loads tools/abc_common.il first
├── ab_consult_menu.il            # Adds "Assembly PDF" under AB-Consult -> Output
├── specs\
│   ├── production_package.md     # Unified orchestrator roadmap (routes to <outputDir>/<pcbaStem>_assembly.pdf)
│   └── assembly_pdf.md           # This specification
├── tests\
│   └── run_batch_tests.py        # Unit tests + headless Allegro batch fixture tests
└── tools\
    ├── abc_common.il             # Shared helpers, stem validation, output dir & diagnostics
    └── abc_assembly_pdf.il       # Assembly PDF tool (modal UI + abcAssemblyPdfRun API)
```

### PCB Editor Menu Placement & Reload
- Registered under **AB-Consult → Output → Assembly PDF** (`abc_assembly_pdf`).
- Automatically skips Symbol Editor and `-nographic`; reloaded with `abc_reload`.

---

## 3. Film Selection, Availability & Temporary Mirroring

### Target Films
| Film Name | Page Order | Orientation in PDF | Default Selection |
|---|---|---|---|
| `Assembly_top` | Page 1 | Unmirrored (as-is) | Selected when present |
| `Assembly_bot` | Page 2 | **Mirrored** | Selected when present |

### Missing-Film Policy
- **Neither `Assembly_top` nor `Assembly_bot` exists**: **Fail cleanly (`nil`)** with an explicit error message instructing the user to run **Artwork Setup** first (`status = "error"`). The tool does not fabricate temporary films.
- **Only one film exists** (e.g., single-sided board with only `Assembly_top`, or only `Assembly_bot`): **Succeed** and export a **single-side (1-page) PDF**.
  - In interactive mode, the missing film's checkbox is unchecked and disabled; the available film is checked.
  - In programmatic / batch mode, when both `includeTop` and `includeBot` default to `t`, any missing film is skipped with an informational note as long as at least one film exists. If a caller explicitly requests only a film that does not exist (e.g. `?includeTop t ?includeBot nil` when `Assembly_top` is absent), fail cleanly (`nil`).
- **Both films exist**: Both are selected by default, and the user may uncheck either one to export a single-side PDF. At least one film must be selected before export.

### Non-Destructive Bottom Film Mirroring & Temporary Stroked Outline/Cutout Subclass
Because Gerber `Assembly_bot` films are typically stored unmirrored in Artwork Film Control while bottom assembly drawings must be read mirrored (looking at the bottom side of the board), and because `pdf_out -U` strokes unfilled shape boundaries (`BOARD GEOMETRY/DESIGN_OUTLINE`, `BOARD GEOMETRY/CUTOUT`) as thin hairlines:
1. When `outlineWidthMm > 0` (default `0.1` mm), read all shapes on `BOARD GEOMETRY/DESIGN_OUTLINE` (falling back to legacy `BOARD GEOMETRY/OUTLINE` if absent) and `BOARD GEOMETRY/CUTOUT`—including any voids inside them—and trace their line, arc, and circle segments at `outlineWidthMm` onto a temporary non-conductor subclass `BOARD GEOMETRY/ABC_PDF_OUTLINE` (`axlLayerCreateNonConductor` + `axlDBCreatePath`).
2. Snapshot each selected film (`Assembly_top`, `Assembly_bot`) before export.
3. Temporarily update each selected film in memory to append `BOARD GEOMETRY/ABC_PDF_OUTLINE` (when outline stroking is active) and set `?mirrored t` on `Assembly_bot` (preserving all other film flags, offsets, and layer lists).
4. Wrap `pdf_out` execution in `unwindProtect` so every modified film is **always** restored to its exact pre-run snapshot, all temporary outline paths are deleted, and `BOARD GEOMETRY/ABC_PDF_OUTLINE` is removed (if created by the run)—even if `pdf_out` fails or is interrupted.
5. Never auto-save the `.brd` database.

---

## 4. Standardized `pdf_out` Parameters & Page Setup

### Command Invocation
Executed via `axlRunBatchDBProgram("pdf_out" ...)` inside `_abcRunInOutputDir(brdDir outDir ...)` (isolating `ads_sdart` via temporary `$TEMP` `pcbenv/env`, switching `CWD` to `outDir`, and restoring both `CWD` and `HOME` in `unwindProtect`).

### Export Flags
| Option / Setting | Value | `pdf_out` Flag | Notes |
|---|---|---|---|
| Non-interactive | Always | `-$` | Prevents CLI prompting |
| Films | Selected (`Assembly_top`, `Assembly_bot`) | `-f <film>` | Ordered Top first, Bottom second |
| Export board/symbol outlines & RefDes if pins exported | **Yes** | `-r` | Included |
| Filled pads | **No** | *(omit `-p`)* | Unfilled pads |
| Filled shapes | **No** | `-U` | No shape fill |
| Filter holes | **No** | *(omit `-h`)* | Keep holes |
| Filter traces | **No** | *(omit `-t`)* | Keep traces |
| Filter drawing origin | **Yes** | `-g` | Hide drawing origin |
| Filter header/footer | **Yes** | `-a` | Suppressed (see design note below) |
| Property options | **Comp Tree only** | `-m` | Omit `-n`, `-T`, `-i`, `-v`, `-e`, `-S` |
| Display component by RefDes without package name | **Yes** | `-C` | Flat RefDes listing in Comp Tree |
| Color mode | **Black & White** | `-B` | Monochrome output |
| Merged vs. separate PDF | **Always one merged PDF** | *(omit `-s`)* | Single multi-page PDF |
| Print-optimized mode | **No** | *(omit `-P`)* | Retains intelligent Comp Tree |
| Security / Passwords | **None** | *(omit `-u`, `-w`)* | Unencrypted PDF |
| Property Parameters | **None** | *(none in `-c`)* | No extra `Component/...` or `Net/...` attributes |

### Page Setup (`-c <config_file>`)
Generated into a temporary config file inside `outDir` (deleted in `unwindProtect`):

| Setting | Default | Selectable Options | Config Key / Behavior |
|---|---|---|---|
| **Unit** | `Millimeter` | Fixed | `page_setup/unit=Millimeter` |
| **Paper Size** | **A3** (`297 × 420 mm`) | `A3`, `A4` (`210 × 297 mm`) | `page_setup/paper_size_width`, `page_setup/paper_size_height` *(verified against live SPB 23.1 `pdf_out` orientation convention)* |
| **Orientation** | **Landscape** | `landscape`, `portrait` | `page_setup/orientation=landscape` \| `portrait` |
| **Margins** | **20 mm** (all sides) | Fixed | `page_setup/margin_left/right/top/bottom=20.000` |
| **Scaling** | **Scale factor `1.0`** | Numeric scale factor (`> 0`) or **Fit to page** | `page_setup/scale_factor=<value>` or `page_setup/scale_factor=fit_page` |

> **Design Note — Why Header/Footer Is Disabled (`-a`)**:
> Cadence SPB 23.1 `pdf_out` renders its header and footer in board coordinates *before* applying the page scale transform (causing header/footer text to grow or shrink with `scale_factor` and `fit_page`), places them inside the same `20 mm` page margin boundary as the fitted board (causing text/board overlap under `fit_page`), and provides no native switch to disable only the header or set independent header/footer margins. Rather than introducing external PDF post-processing utilities, header/footer output is intentionally disabled via `-a` so the tool stays 100% self-contained in SKILL + Cadence `pdf_out` with zero overlap at any scale.

---

## 5. Prefix Naming, Temp-File Staging & Output Verification

### Prefix & Output Path
- **Prefix Resolution** (driven by **PCBA SN** when invoked from the Production Package orchestrator):
  - **Explicit non-empty `?prefix`** (or legacy `?pcbaNumber`): normalized via `_abcNormalizeBaseStem` and validated via `_abcValidateStem(stem ?allowDot t ?allowPercent t)` → **`<outDir>/<stem>_assembly.pdf`**.
  - **Explicit empty `?prefix ""`**: omits the prefix and leading underscore → **`<outDir>/assembly.pdf`**.
  - **Omitted (`nil`)**: resolves from `[assembly_pdf].prefix` in `"ABC_SETTINGS"` → `[package].pcba_sn` → `ARTWORK_PREFIX` → `_abcGetDesignName()`.
- **Output Directory**: `_abcResolveOutputDir(outputDir brdDir)` — defaults to saved `[assembly_pdf].output_dir` or `<brd_dir>/output` (**ignoring `ads_sdart`**). In the Production Package Generator, Assembly PDF is placed directly in the package root `<outputDir>/`.
- **Target File**: **`<outDir>/<stem>_assembly.pdf`** (or **`<outDir>/assembly.pdf`** when prefix is empty).

### Temp-File Staging & Stale-File Protection
To protect against filename special characters (`%`, `.`, spaces), `pdf_out` affix interactions, and stale-file masking on failure:
1. Write the temporary page-setup config to `__abc_asm_pdf_cfg__.txt` inside `outDir`.
2. Invoke `pdf_out` targeting a temporary output basename `__abc_asm_pdf_tmp__` inside `outDir`.
3. Verify the freshly generated `__abc_asm_pdf_tmp__.pdf` before touching any pre-existing `<pcbaStem>_assembly.pdf`:
   - `pdf_out` exit status is `0` (or acceptable warning code verified on SPB 23.1).
   - File exists and size is `> 0` bytes.
   - Structural sanity check: file header starts with `%PDF-` and trailer contains `%%EOF`.
4. On verification pass, atomically place `__abc_asm_pdf_tmp__.pdf` as `<outDir>/<pcbaStem>_assembly.pdf` via `_abcBackupAndPlaceFile` (promoting any pre-existing file to `<pcbaStem>_assembly.pdf,1`).
5. Always delete `__abc_asm_pdf_tmp__.pdf` and `__abc_asm_pdf_cfg__.txt` in `unwindProtect` cleanup. On failure, any pre-existing `<pcbaStem>_assembly.pdf` is left untouched and `abcAssemblyPdfRun` returns `nil`.

---

## 6. User Interface, CLI `batch`, & Programmatic API

### Interactive Modal Dialog (`abc_assembly_pdf`)
Invoking `abc_assembly_pdf` with no arguments checks `axlDBGetDesign()` and verifies that at least one of `Assembly_top` or `Assembly_bot` exists before opening an inline modal `axlUIWBlock` dialog (obeying `finline.il` rules), pre-populated from `[assembly_pdf]` in the board's `"ABC_SETTINGS"` attachment:

1. **Output Options**:
   - **Prefix** (`prefix`): editable `STRFILLIN`, initialized from `[assembly_pdf].prefix` → `[package].pcba_sn` → `ARTWORK_PREFIX` → `""`. May be left empty for `assembly.pdf`.
   - **Output Directory** (`output_dir` + `browse_btn`): editable `STRFILLIN` initialized from `[assembly_pdf].output_dir` (resolved relative to `<brd_dir>`, default `<brd_dir>/output`, saved as a relative path) + **Browse…** (`axlDMDirectoryBrowse`).
2. **Assembly Films**:
   - **`Assembly_top`** (`inc_top`): checkbox, default ON if film exists (disabled/unchecked if missing).
   - **`Assembly_bot` (Mirrored)** (`inc_bot`): checkbox, default ON if film exists (disabled/unchecked if missing).
3. **Page Setup** *(mm, 20 mm margins, B/W, Comp Tree)*:
   - **Paper Size**: `A3` *(default)* / `A4`
   - **Orientation**: `Landscape` *(default)* / `Portrait`
   - **Scaling**:
     - **Scale Factor** *(default)* + numeric `STRFILLIN` initialized to `1.0`
     - **Fit to Page**
   - **Outline Width mm** (`outline_width`): numeric `STRFILLIN` initialized from `[assembly_pdf].outline_width_mm` (default `0.1`; `0` disables temporary outline/cutout stroking).
4. **Post-Export**:
   - **Open PDF after export** (`open_pdf`): checkbox, **default ON** (`t`). When checked, opens the generated PDF via `axlPdfView(outPdfPath)` after verified export (always suppressed during Production Package / headless runs).
5. **Actions (3-Button Standard)**:
   - **Cancel** *(or window close)*: closes without saving or running and returns `nil`.
   - **Save**: validates inputs, saves `[assembly_pdf]` settings into `"ABC_SETTINGS"` in memory (no `.brd` auto-save), closes dialog, returns `t`.
   - **Save & Run**: validates inputs, saves `[assembly_pdf]` settings into `"ABC_SETTINGS"` in memory, closes the dialog, and calls `abcAssemblyPdfRun(... ?interactive t)`.

### Non-Interactive CLI (`abc_assembly_pdf batch [<outputDir> [<prefix>]]`)
- Accepts `batch`, `-batch`, `nogui`, `t`, or `true` with optional `<outputDir>` and `<prefix>` (`"-"` to omit, `""` for empty prefix).
- Always executes `abcAssemblyPdfRun(?outputDir ... ?prefix ... ?openAfter nil ?interactive nil)` with **zero modal dialogs** and **never launches a PDF viewer**.
- Rejects unknown flags or excess arguments cleanly with `nil`.

### Programmatic / Headless API (`abcAssemblyPdfRun`)
```skill
abcAssemblyPdfRun(
  @key (prefix nil)
       (pcbaNumber nil)
       (outputDir nil)
       (includeTop t)
       (includeBot t)
       (paperSize "A3")
       (orientation "landscape")
       (scaleMode "scale")
       (scaleFactor 1.0)
       (outlineWidthMm 0.1)
       (openAfter nil)
       (interactive nil)
)
```
- `prefix` / `pcbaNumber`: filename prefix override (`prefix` takes precedence over legacy `pcbaNumber`; `""` produces `assembly.pdf`; `nil` resolves saved prefix → `[package].pcba_sn` → `ARTWORK_PREFIX` → `_abcGetDesignName()`).
- `paperSize`: `"A3"` (default) or `"A4"` (case-insensitive); invalid values fail cleanly with `nil`.
- `orientation`: `"landscape"` (default) or `"portrait"` (case-insensitive); invalid values fail cleanly with `nil`.
- `scaleMode`: `"scale"` (default) or `"fit"` (case-insensitive); when `"scale"`, `scaleFactor` must be a positive number (`> 0`, default `1.0`).
- `outlineWidthMm`: stroke width in mm (`>= 0`, default `0.1`) used to render `BOARD GEOMETRY/DESIGN_OUTLINE` + `BOARD GEOMETRY/CUTOUT` (and voids) onto the temporary `BOARD GEOMETRY/ABC_PDF_OUTLINE` subclass during PDF export; `0` disables temporary outline stroking; negative or non-numeric values fail cleanly with `nil`.
- `openAfter`: only honored when `interactive` is non-nil (never launches a viewer when `?interactive nil`).
- **Return value**: `t` on verified export; `nil` on missing design, missing both assembly films, invalid arguments, `pdf_out` error, or missing/empty/malformed PDF output.
- **Diagnostics**: records `abcGetLastResult("assembly_pdf")` (`tool`, `ok`, `status`, `outputDir`, `stem`, `generatedFiles`, `warnings`, `errors`, `details` including `films`, `mirroredBot`, `paperSize`, `orientation`, `scaleMode`, `scaleFactor`, `outlineWidthMm`, `outlineObjectCount`, `batchStatus`, `logPath`, `pdfBytes`).

---

## 7. Verification & Automated Test Suite
- **Static validator**: `python .agents/skills/cadence-skill-23-1/scripts/check_skill.py`
- **Unit tests (`--unit-only`)**: `TestAssemblyPdfWiring` (init/menu registration, API & CLI wiring, `finline.il` form rules).
- **Live Allegro 23.1 tests**:
  - `TestAllegroAssemblyPdfFixtures`:
    - Dual-side export (`Assembly_top` + `Assembly_bot`): verifies `<pcbaStem>_assembly.pdf` is created, valid `%PDF-...%%EOF`, contains 2 pages, `Assembly_bot` is mirrored in the exported PDF, and the board's `Assembly_bot` film record is restored to unmirrored afterward.
    - Single-side board (only one of `Assembly_top` / `Assembly_bot` present): succeeds with a 1-page PDF.
    - Missing both films: fails cleanly with `nil` and leaves no partial output.
    - Page setup options (`A3`/`A4`, `landscape`/`portrait`, `scale` `1.0` vs `fit`), PCBA number stem & header/footer prefix, dot/percent filename safety, Pass-2 `,1` backup idempotency, `ads_sdart` override, `CWD` restoration, CLI `batch`/`nogui`, and `abcGetLastResult("assembly_pdf")`.
