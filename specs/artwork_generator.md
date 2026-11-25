# Artwork Generator — Specification

## 1. Overview
A Cadence PCB Editor (Allegro / OrCAD X) **23.1** SKILL tool that invokes Cadence `artwork` to generate Gerber RS274X film files (`.art`) for all configured Artwork Film Control records.

This tool is part of the **AB-Consult** SKILL package (auto-detecting its package root directory via `abConsultRoot` and sharing common helpers from `tools/abc_common.il`), organized with decoupled core APIs and modular menus.

- **Artwork generation only**: Board-wide release verification (database check, shapes, unplaced components, unrouted nets, DRCs, outline) is handled by the dedicated **Pre-Flight Check** tool ([preflight.md](preflight.md)), not by `abc_artwork_gen`.
- **Interactive UI + Non-Interactive Batch**: Invoking `abc_artwork_gen` with no arguments opens a 3-button modal dialog (**Cancel** / **Save** / **Save & Run**) backed by the board's `"ABC_SETTINGS"` attachment; `abc_artwork_gen batch` / `nogui` and `abcArtworkGenRun()` execute non-interactively with zero modal dialogs.
- **Never auto-saves `.brd`**: Restores temporary `ARTWORK_PREFIX` changes and working directory in `unwindProtect`.

---

## 2. Package Structure & Menu Integration

### PCB Editor Menu Placement & Reload
- Registered under **AB-Consult → Output → Generate Artwork (Gerbers)** (`abc_artwork_gen`), skipping Symbol Editor and `-nographic`.
- Reloaded with `abc_reload` alongside all package files.

---

## 3. Artwork Prerequisites

Before invoking `artwork`, `abcArtworkGenRun` refreshes the SKILL database cache (`axlDBRefreshId(nil)`) and checks artwork prerequisites:
1. **Configured Films**: At least 1 `artwork`-domain film configured (`axlGetParam("artwork")->groupMembers`).
2. **Output Directory & `art_param.txt`**: resolves `outDir = _abcResolveOutputDir(outputDir brdDir)` (defaulting to saved `[artwork_gen].output_dir` or `<brd_dir>/output`, **ignoring `ads_sdart`**). Searches for `art_param.txt` at `<outDir>/art_param.txt`, then `<brdDir>/output/art_param.txt`, then `<brdDir>/art_param.txt`. If found at a fallback location, copies it into `<outDir>/art_param.txt` before running `artwork`; if missing everywhere, fails cleanly (`nil`, 0 `.art` files written).

---

## 4. Prefix Naming, `Z-CTRL_*` Subfolder Routing, `ads_sdart` Override & Gerber Verification

1. **Unified Prefix & Empty-Prefix Handling**:
   - **Explicit non-empty `?prefix`**: normalizes trailing `_`/`-` via `_abcNormalizeBaseStem`, validates via `_abcValidateStem(stem ?allowDot t ?allowPercent t)`, and produces `<stem>_<film><suffix>.art`.
   - **Explicit empty `?prefix ""`**: produces separator-free filenames `<film><suffix>.art` (no leading `_`), temporarily clearing `ARTWORK_PREFIX` during `artwork` execution and restoring the board's original `ARTWORK_PREFIX` in `unwindProtect`.
   - **Omitted `?prefix nil`**: resolves from `[artwork_gen].prefix` → `[package].pcb_sn` → `ARTWORK_PREFIX` → `_abcGetDesignName()`.
   - Film names passed via `-f "<film>"` are escaped with `_abcEscapePercent` (`%` → `%%`) before passing `cmdFmt` to `axlRunBatchDBProgram`.
   - When `%` is present in a non-empty `stem`, temporarily uses `"__abc_art_tmp__"` for `ARTWORK_PREFIX` (since `axlDBAddProp` rejects `%`) and renames `__abc_art_tmp__<film><suffix>.art` → `<stem>_<film><suffix>.art` afterward.
2. **Optional `Z-CTRL_*` Subfolder Routing (`?zctrlSubdir`)**:
   - When `?zctrlSubdir` is `nil` (standalone default), all `.art` files are written directly into `outDir`.
   - When `?zctrlSubdir` is a non-empty subfolder name (e.g., `"z-ctrl"`, used by the Production Package orchestrator), any generated `Z-CTRL_*` film files are routed into `<outDir>/<zctrlSubdir>/` (creating the subfolder only when at least one `Z-CTRL_*` film is generated) with full stale-file stashing, `,1` backup promotion, and non-empty verification.
3. **Output Directory Isolation (`_abcRunInOutputDir`)**:
   - Executes `axlRunBatchDBProgram("artwork" ...)` inside `_abcRunInOutputDir(brdDir outDir ...)`, which creates a temporary `$TEMP` `pcbenv/env` (`unset ads_sdart`), switches `HOME` and `changeWorkingDir(outDir)`, and restores both `CWD` and `HOME` in `unwindProtect`.
4. **Stale-File Protection & Strict Output Verification**:
   - Stashes pre-existing target `.art` files before running `artwork` (`_abcArtGenStashTargets`).
   - Verifies every expected `.art` target exists and has `fileLength(artFile) > 0` before finalizing stashes (promoting stashed previous files to `,1` backups on success, or restoring them on failure).
   - **Never returns `t`** when `batchRes` fails (`nil` or `>= 2`), `missingFiles` is non-empty, `emptyFiles` is non-empty, or `generatedFiles` is empty.
5. **`ads_sdlog`-Aware Log Hint**:
   - Resolves `photoplot.log` path via `_abcResolveLogPath(brdDir "photoplot.log" outDir)` for error/warning messages and `details->logPath`.

---

## 5. User Interface, In-`.brd` Settings, CLI `batch`, & Programmatic API

### Interactive Modal Dialog (`abc_artwork_gen`)
Invoking `abc_artwork_gen` with no arguments checks `axlDBGetDesign()` and opens an inline modal `axlUIWBlock` form (`_abcArtGenMainFormDefn`, obeying `finline.il` rules):
- **Prefix** (`prefix`): initialized from `[artwork_gen].prefix` in `"ABC_SETTINGS"` → else `[package].pcb_sn` → else `ARTWORK_PREFIX` → else `""`. May be left empty for `<film>.art` output.
- **Output Directory** (`output_dir` + `Browse...`): initialized from `[artwork_gen].output_dir` (resolved relative to `<brd_dir>`, default `<brd_dir>/output`). Saved as a relative path.
- **Actions (3-Button Standard)**:
  - **Cancel** — closes without saving or running, returns `nil`.
  - **Save** — validates inputs, saves `[artwork_gen]` settings into `"ABC_SETTINGS"` in memory (no `.brd` auto-save), closes dialog, returns `t`.
  - **Save & Run** — validates inputs, saves `[artwork_gen]` settings into `"ABC_SETTINGS"` in memory, closes dialog, and calls `abcArtworkGenRun(?outputDir oDir ?prefix pfx ?interactive t)`.

### Non-Interactive CLI (`abc_artwork_gen batch [<outputDir> [<prefix>]]`)
- Accepts `batch`, `-batch`, `nogui`, `t`, or `true` with optional `<outputDir>` and `<prefix>` (`"-"` to omit, `""` for empty prefix).
- Runs `abcArtworkGenRun(?outputDir ... ?prefix ... ?interactive nil)` with zero modal popups.
- Rejects unknown flags or excess arguments cleanly with `nil`.

### Programmatic / Headless API (`abcArtworkGenRun`)
```skill
abcArtworkGenRun(
  @key (outputDir nil)
       (prefix nil)
       (zctrlSubdir nil)
       (interactive nil)
)
```
- `outputDir`: target directory (`nil` resolves saved `[artwork_gen].output_dir` else `<brd_dir>/output`, ignoring `ads_sdart`).
- `prefix`: optional prefix override (`""` produces `<film>.art`; `nil` resolves saved prefix → `ARTWORK_PREFIX` → `_abcGetDesignName()`).
- `zctrlSubdir`: optional subfolder name (e.g. `"z-ctrl"`) for routing `Z-CTRL_*` Gerber films.
- `interactive`: `nil` (default, headless-safe) or `t` (shows `axlUIConfirm` on failure).
- **Return value**: `t` only when prerequisites pass, `artwork` exits `0`/`1`, and all expected `.art` files are freshly verified and non-empty; `nil` otherwise.
- **Diagnostics**: records `abcGetLastResult("artwork_gen")` (`tool`, `ok`, `status`, `outputDir`, `stem`, `generatedFiles`, `warnings`, `errors`, `details` including `filmCount`, `zctrlSubdir`, `missingFiles`, `emptyFiles`, `logPath`, `batchStatus`).

---

## 6. Verification & Automated Test Suite

- **Static validator**: `python .agents/skills/cadence-skill-23-1/scripts/check_skill.py`
- **Unit tests (`--unit-only`)**: `TestArtworkGeneratorWiring`, `TestCommonWiring`.
- **Live Allegro 23.1 tests**:
  - `TestAllegroArtworkGeneratorFixtures`: prerequisite checks (missing `art_param.txt`, 0 films), `CWD` restoration, RS274X `.art` generation (`%FSLAX35Y35*MOMM*%`), empty prefix (`<film>.art`), `?zctrlSubdir "z-ctrl"` routing, `"ABC_SETTINGS"` persistence, and `abcArtworkGenCmd("batch")`.
  - `TestAllegroR2R4Integration`: pipeline integration, Pass-2 `,1` idempotency, CLI `batch`/`nogui`, `?outputDir` + `ads_sdart` override, `ads_sdlog` log path, prefix matrix (`""`, `"`, `.`, `%`), stale/missing `.art` failure returning `nil`, and `abcGetLastResult("artwork_gen")`.
