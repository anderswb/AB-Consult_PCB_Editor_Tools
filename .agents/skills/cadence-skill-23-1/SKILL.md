---
name: cadence-skill-23-1
description: >-
  Use this skill when writing, editing, debugging, or reviewing Cadence Allegro
  or OrCAD X PCB Editor 23.1 SKILL (.il) scripts, dynamic menus, inline modal
  forms, or board database and property queries in this repository.
---

# Cadence SPB 23.1 SKILL Development Guide

All behaviors below were verified directly against `C:\Cadence\SPB_23.1\doc\algroskill\`, `C:\Cadence\SPB_23.1\share\pcb\examples\skill\`, and live OrCAD X PCB Professional 23.1 (`23.1 S007`).

## Critical SPB 23.1 Checklist

1. **Placed components vs. symbol types**: Fiducials (`FID*`) and labels (`LABEL*`) can have `sym->type == "MECHANICAL"` while still attached to a schematic component with a `REFDES`. Iterate `axlDBGetDesign()->components` requiring `comp->symbol` and non-empty `comp->name` (fallback `sym->refdes`), rather than filtering strictly on `sym->type == "PACKAGE"`.
2. **`VALUE` lookup**: `comp->prop->VALUE` is often `nil` while `comp->compdef->prop->VALUE` holds the schematic value. Always check `comp->prop->VALUE` first and fall back to `comp->compdef->prop->VALUE`.
3. **Pin & plating checks**: Inspect `sym->pins` (not `comp->pins`, which omits unnumbered mechanical pins). Check `pin->isThrough`; resolve drill plating via `pin->definition->plating` → `pin->definition->definition->plating` → `axlDBGetDrillPlating(pin->name)`, uppercasing and matching `"NON"`.
4. **Body Center coordinates**: Call `axlDBAltOrigin('center sym)` (falling back to `sym->xy` if `nil`); Symbol Origin is `sym->xy`.
5. **Custom properties (`PNP_TYPE`)**: Define dictionary entries first using lowercase valid object names from `axlDBGetPropDictEntry(nil)` (e.g., `axlDBCreatePropDictEntry("PNP_TYPE" "STRING" '("components" "symbols"))`), and attach with a 2-element list: `axlDBAddProp(comp list("PNP_TYPE" val))`.
6. **Natural alphanumeric sort (`axlStrcmpAlpNum`)**: Returns boolean `t` (`s1 < s2`) / `nil` (`s1 >= s2`) in 23.1 — **not** `-1/0/1`. Pass `'axlStrcmpAlpNum` directly to `sort(copy(strList) 'axlStrcmpAlpNum)` (always `copy()` because `sort` is destructive). **Gotcha**: `axlStrcmpAlpNum` only compares a **trailing** numeric suffix numerically (`"Z45"` < `"Z100"`), falling back to ASCII order on embedded numbers (`"Z-CTRL_Z100_L01"` < `"Z-CTRL_Z45_L03"`); use a segment-aware comparator (`_abcArtNatLessP`) when sorting strings with embedded numbers.
7. **Windows `outfile` line endings**: `outfile(path "w")` uses Windows CRT text mode — `fprintf(p "...\n")` emits exact `\r\n`, while writing `"\r\n"` emits `\r\r\n`. Always write `"\n"` only.
8. **Console & journal output**: `axlMsgPut` writes to both stdout/command window and `.jrl`. Do not pair it with `printf` for the same message or every line prints twice.
9. **Inline modal forms (`finline.il` rules)**:
   - Pass `list("name" list(formStr))` to `axlFormCreate`.
   - Every non-blank line inside `formStr` **must contain a tab character (`\t`)**; escape quotes with `\"`; avoid or escape `()`.
   - `axlUIWBlock(fw)` requires `g_nonBlock = t` and `"block"` in `lt_placement` (incompatible with `g_nonBlock = nil`), plus a fresh symbol handle via `gensym()` initialized to `nil`.
   - Capture field values/choices onto `fw` **before** `axlFormClose(fw)`, and handle `fw->doneState != 0` as Cancel.
10. **`listp(nil)` is `t` in SKILL**: `nil` is the empty list `'()`. To check for an optional non-empty list argument (e.g., `@key (films nil)`), always test `arg && listp(arg)` (or `pairp(arg)`), never bare `listp(arg)`.
11. **`rexMatchp` vs. `pcreMatchp`**: `rexMatchp` uses basic regex and fails on extended quantifiers/alternations (e.g., `^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)$` returns `nil` for `"0.25"`). Use `pcreMatchp` for extended regex / numeric validation.
12. **Artwork General Parameters (`art_param.txt` & `ARTWORK_PREFIX`)**: General Parameters live in `art_param.txt` (under `<outDir>/art_param.txt`, defaulting to `<brd_dir>/output`), NOT in `axlExportXmlDBRecords` XML. SPB 23.1 expects `OUTPUT-UNITS MM` (not `MILLIMETERS`) or `INCHES`. Global film filename prefix is a native design property `ARTWORK_PREFIX` on `axlDBGetDesign()` (`axlDBAddProp` / `axlDBDeleteProp(design list("ARTWORK_PREFIX"))` + `axlDBRefreshId(design)` to refresh cached `design->prop`). **Gotcha**: `axlDBAddProp` returns `(nil nil)` (truthy in SKILL!) on illegal characters (`"`, `%`, `ERROR(SPMHUT-1)`) — always validate stems upfront and check `res && car(res)`.
13. **Artwork Films (`axlFilmCreate`), Units & Views Refresh**: Validate `CLASS/SUBCLASS` with `axlIsLayer` before creating films; always convert mm values (`undefineLineWidth`, `shapeBoundingBox`) with `axlMKSConvert(valMm "mm")` in both UI and headless modes; when replacing all existing films, create the temporary placeholder with `?domains '(artwork)` (keeping it out of `visibility`), delete old films, create new films, delete the placeholder, and call `axlVisibleUpdate(t)` afterward so the Visibility pane's **Views** dropdown (`form.vf_vis` `colorview_list`) removes deleted films and shows new ones immediately without changing active layer visibility.
14. **`axlUIConfirm` severity symbols**: Valid levels are default (info), `'warn` (not `'warning`), and `'error`.
15. **Stale SKILL DB cache (`axlDBRefreshId(nil)`)**: `branch->children` stays cached across etch edits in the same session, and `axlDBRefreshId(net)` alone does not refresh `branch->children`; call `axlDBRefreshId(nil)` (then re-fetch `axlDBGetDesign()`) before scanning net branches after DB changes.
16. **Physical CSet (`PHYSICAL_CONSTRAINT_SET`) inheritance**: `axlCnsNetFlattened(net "PHYSICAL_CONSTRAINT_SET")` returns `nil` when inherited from a NetClass, and `net->parentGroups` is only 1 hop deep. Traverse upward via BFS over `parentGroups` + `bus` + `diffpair` in Constraint Manager precedence (`Net` → `XNet` → `DIFF_PAIR` → `BUS` → innermost→outermost `NET_GROUP` → `Physical NETCLASS` + `axlNetClassGet(net 'physical t)` fallback), stopping on the first explicit non-empty value (including `"DEFAULT"` overrides). Create CSets via `axlCNSCreate('physical name nil)` (3rd arg required).
17. **Non-conductor subclasses, cline copies & `Z-CTRL_*` partial re-runs**: Create via `axlLayerCreateNonConductor`, copy clines via `axlDB2Path(cline)` → `axlDBCreatePath(rPath targetLayer 'line)` (preserves straight/arc segments and per-segment widths; returns `((dbid) t)`). Since `axlDeleteObject(axlLayerGet(lay))` strips a subclass from referencing Artwork Films in SPB 23.1, compute the target `Z-CTRL_*` set first, clear repopulated subclasses in place via `axlDeleteByLayer(lay 'fixed)`, and delete only truly obsolete unreferenced subclasses; strip deleted subclasses from `axlVisibleGet()` before `axlVisibleSet()`.
18. **Nesting interactive Allegro commands (`axlShell` vs. `axlShellPost`)**: Calling `axlShell(...)` with an interactive Allegro command (such as `"artwork"`) from inside a SKILL command registered with `?cmdType "interactive"` fails because Allegro does not support nested interactive commands. Use `axlShellPost("cmd1; _cmd2; ...")` (runs after SKILL returns, with `_` on subsequent commands) or register as `?cmdType "general"` when synchronous `axlShell` is required.
19. **Batch DB programs (`axlRunBatchDBProgram`), `%`, `ads_sdart` & `ads_sdlog`**: With `?warnProgram t`, returns `t` or `0` on clean success, **`1` on warnings** (normal for `artwork`, `nctape`, `ncroute` — do not treat `1` as failure), and `nil` or `>= 2` on error.
   - `axlRunBatchDBProgram` parses its command string like `printf` — double all `%` (`%%`) in non-`%s` arguments.
   - Child programs (`artwork`, `nctape`, `ncroute`) read `ads_sdart` from `$HOME/pcbenv/env` (ignoring session-only `set`/`axlUnsetVariable`); override via a temporary `$TEMP` `HOME/pcbenv/env` with `unset ads_sdart` + `changeWorkingDir(outDir)` inside `unwindProtect` (`_abcRunInOutputDir`).
   - Guard `axlGetVariable(...)` with `stringp` (`_abcGetEnvString`) — valueless flags return symbol `t` which otherwise turns into literal `"t"`; resolve log path hints via `_abcGetEnvString("ads_sdlog")` first.
20. **NC Parameters (`nc_param.txt`) & `nctape`/`ncroute` edge cases**: Written under `<outDir>/nc_param.txt` (default `<brd_dir>/output`, syncing any pre-existing `<brd_dir>/nc_param.txt` to avoid `NCDPATH` conflicts). **Omit `NCROUTE-AUTO-BIT`** (`nc_tools_auto.txt` & `ncroutebits_auto.txt`) and omit `TAPE-FILE`/`ROUTE-FILE`; preserve the 10 Drill Legend keys (`TOLERANCE_DRILL`..`SUPPRESS_ROTATION`).
   - `nctape -n` splits at the first `.` (corrupting `.drl` extensions) and crashes on `%%` — always pass a dotless/`%`-free temp `-n` token and rename generated files afterward; lowercase both temp token and `ext_drill` when matching against `lowerCase(fn)`.
   - `NCROUTE_PATH`-only boards without slots emit `<stem>_<l1>-<l2>.rou` (no `_<type>` suffix); slotless boards with no `NCROUTE_PATH` legitimately emit 0 `.rou` files.
21. **Pre-flight board checks & film domains**: Verify shapes read-only via `axlDBDynamicShapes(nil)` + `axlShapeGetDegasOutOfDateCount()`; unplaced parts via `null(comp->symbol)` on `design->components` after `axlDBRefreshId(nil)`; DRCs via `design->drcState == t` (`nil`/`'batch` = out of date), `axlDRCGetCount()` (unwaived only), and `axlDRCWaiveGetCount()` (waived). `axlGetParam("artwork:<name>")->domains` returns **strings** (e.g. `"artwork"`), not symbols — check `null(doms) || member("artwork" doms) || member('artwork doms)`.
22. **Menu label `&` mnemonic trap**: Allegro parses `&` in menu item labels as a keyboard accelerator mnemonic (`"&File"`), hiding the `&`. Never put `&` in `axlUIMenuInsert` labels (use `/` or `and`, e.g., `"Drill / Route Generator"`).
23. **`axlUIMenuFind` return value `0`, menu triggers & safe `abc_reload` rebuild**:
   - `axlUIMenuFind(nil ...)` returns integer `0` on **success** (0-based stack handle) and `nil` on failure — **never** test `id != 0` (use `fixp(id)`).
   - Never rely on `axlUIMenuFind(nil "<label>" 'displayText)` (returns `0` even when absent); check registered command names instead.
   - Register startup menus solely via `axlTriggerSet('menu ...)` (not during `abConsultLoadAll()`); do not gate menu insertion on `axlDBGetDesign()` or `axlOKToProceed()`.
   - When rebuilding top-level popups on `abc_reload` (e.g., adding/reordering sibling submenus like `Tools` between `Output` and `Developer`), do not anchor to a submenu command (`'bottom` inserts inside that submenu) and do not match `^POPUP "` in `axlUIMenuDump` (top-level `POPUP` lines are indented 4 spaces inside `BEGIN ... END`). Track `BEGIN`/`END` depth (`depth == 1`) to find the 0-based menu-bar index, delete existing `AB-Consult` entries, and re-insert once; assert `count('POPUP "AB-Consult"') == 1` in tests.
24. **Native `ncdrill legend` (`nc_drilllegend.form`), padstack drills & native placement handoff**:
   - `FORM nc_drilllegend output_unit` requires the **POPUP display label** (`Millimeter`, `Inch`, `Mils`, `Centimeter`, `Microns`), not the internal value (`millimeters` → `Value for field is not legal`).
   - Gate `#ifdef _ALLEGRO_MINI_OK` fields (`cavity_legends`) with `axlGetVariable("_ALLEGRO_MINI_OK")` to avoid `Form field label not found` on OrCAD X Professional.
   - `ncdrill legend` still expects a `pick` after `FORM nc_drilllegend done` on in-place re-runs (`pick 0.0000 0.0000` updates existing `DB_DRILL_LEGEND` groups in place); for interactive placement (first run or any missing active `startEnd` drill/slot pair), hand off directly to native `ncdrill legend` via `axlShellPost` without `; pick ...` rather than building custom `axlEnterPoint` + `axlShell("move; ...; done")` wrappers (which abort subsequent `axlEnterPoint` calls, invalidate cached group `dbid`s, and risk extents overflow). Clamp unattended auto-placement to `axlDBGetDesignExtents()`.
   - On padstack definitions, `drillSize` is a `string` (drill name), while `drillDiameter` is the `float` diameter; check slot padstacks via `pcreMatchp("slot" lowerCase(ht))` on `pad->definition->holeType` (fallback `->definition->holeType`).
25. **`ipc356_out` (IPC-D-356 / IPC-D-356A) quirks & truncation rules**:
   - Always pass `-A` by default: legacy IPC-D-356 writes > 14-char net aliases as `C  NNAMEm0000` comments (often ignored by CAM tools), whereas `-A` emits formal `P  VER IPC-D-356A` and `P  NNAMEm0000 <full_name>` parameter records (lossless up to 63 chars; > 63 chars truncate).
   - `ipc356_out` rejects `%` in the output filename with exit code `2` (`Illegal character '%'`). Always stage via a dotless/`%`-free temp file (`__abc_ipc_tmp__.ipc`) inside `outDir`, verify `P  ` header + `999` terminator, and place via `_abcBackupAndPlaceFile` inside `unwindProtect`.
   - `ipc356_out` exits with status `1` on warnings (normal for long padstack names or drill-less mechanical pins); treat `0`/`1` as non-fatal and `nil`/`>= 2` as failure.
   - `Warning: String <padstack> exceeds record length on line N at column 4` is cosmetic (`C  PADSTACK INFORMATION` 20-char header table only; electrical records `317`/`327`/`367`/`017` encode pad geometry, not padstack names). In contrast, RefDes (> 6 chars, cols 21–26) and Pin Numbers (> 4 chars, cols 28–31) have no alias record and truncate silently—audit and warn on truncations/prefix collisions. Never enable `ipc356_truncate_large` in production.
26. **Native `pdf_out` batch PDF export gotchas**:
    - **Mirroring**: `pdf_out` has no CLI `--mirror` flag, but natively honors the Artwork Film Control `Mirrored` flag (`?mirrored t`). Snapshot the film (`axlGetParam("artwork:<name>")`), temporarily set `?mirrored t` via `axlFilmCreate`, and restore the original record in `unwindProtect`.
    - **Paper size & orientation**: `page_setup/paper_size_width` and `page_setup/paper_size_height` expect **portrait** dimensions (e.g., `297.000` × `420.000` mm for A3, `210.000` × `297.000` mm for A4) paired with `page_setup/orientation=landscape|portrait`.
    - **Global affix interaction (`-o`)**: When `ARTWORK_PREFIX`/`ARTWORK_SUFFIX` is set, `pdf_out -o <tmpBase>` may emit `<affix><tmpBase>*.pdf`; locate the generated temp PDF by case-insensitive `<tmpBase>` match in `outDir` before renaming via `_abcBackupAndPlaceFile`.
    - **Header/footer quirks**: `pdf_out` scales header/footer text with `scale_factor`/`fit_page`, draws it inside the same margin boundary as `fit_page` (causing board/text overlap), and ties header and footer into one `HeaderFooterOC` layer (no header-only disable). Pass `-a` to suppress header/footer cleanly.
27. **Named text blocks & clickable report windows (`axlUIViewFileCreate`)**:
    - `text->textBlock` returns the numeric block ID string (e.g., `"50"`), not the user-defined name (`"Asm_12XX"`). Resolve names via `axlGetParam(strcat("paramTextBlock:" tbStr))->userDefined` (fallback `axlDBTextBlockGetName(atoi(tbStr))`); `axlGetParam("paramTextBlock")` has no `groupMembers` (iterate `1..axlDBGetTextBlockCount()`).
    - Allegro's Command Window is non-clickable; for lightweight click-to-zoom reports, open a temp file via `axlUIViewFileCreate(path title t)` (gated behind `interactive` so batch runs stay headless): plain `.txt` auto-links space-separated `(X Y)` coordinates, while `.html` starting with `<HTML>` renders styled tables and `<a href="xprobe:xy:<x>,<y>">...</a>` links natively. Omit absolute `px`/`pt` `font-size` on `body`/`th`/`td` (use relative `%` sizes on headings/badges only) so Allegro's Qt viewer zoom scales all text.

## Detailed References

- Database attributes, plating, `axlDBAltOrigin`, properties, sorting, paths, units, dates: [db_and_runtime.md](./references/db_and_runtime.md)
- Dynamic menu triggers and inline modal form patterns: [ui_and_menus.md](./references/ui_and_menus.md)

## Validation

Run the static SKILL syntax and inline-form validator after any `.il` edit:

```powershell
python .agents/skills/cadence-skill-23-1/scripts/check_skill.py
```

Pass explicit paths to validate specific `.il` files, or omit arguments to check `ab_consult_init.il`, `ab_consult_menu.il`, and `tools/*.il`.
