# Cadence SPB 23.1 Database & Runtime Reference

## Local Documentation Index (`C:\Cadence\SPB_23.1\doc\algroskill\`)

| File | Topics |
|---|---|
| `02dbdesc.html` | Object attributes (`component`, `compdef`, `symbol`, `pin`, `padstack`, `netclass`, `xnet`, `diffpair`, `bus`, `path`, `line`) |
| `03dbcre8.html` | `axlDBCreatePropDictEntry`, `axlDBAddProp`, `axlDB2Path`, `axlDBCreatePath`, `axlPathStart`, `axlPathArcCenter` |
| `04parmgt.html` | `axlFilmCreate`, `axlIsLayer`, `axlLayerGet`, `axlLayerCreateNonConductor`, `axlVisibleGet`, `axlVisibleSet`, `axlVisibleLayer`, `axlIsVisibleLayer`, `axlExportXmlDBRecords`, `axlSubclasses` |
| `06intedt.html` | `axlDBAltOrigin` (`'center`, `'origin`, `'pin1`), `axlDBDeleteProp`, `axlDeleteObject` |
| `07dbaccs.html` | `axlDBGetDesignUnits`, `axlDBGetDrillPlating`, `axlDBGetPropDictEntry`, `axlDBRefreshId` |
| `10usrint.html` | Menus (`axlUIMenu*`), `axlUIWBlock`, `axlUIConfirm` |
| `11frmint.html` | `axlFormCreate`, `axlFormSetFieldEditable`, `axlFormListAddItem` |
| `13msghnd.html` | `axlMsgPut` |
| `14dsnctl.html` | `axlGetDrawingName`, `axlTriggerSet`, `axlSaveDesign` |
| `15dbgrp.html` | `axlNetClassCreate`, `axlNetClassAdd`, `axlNetClassRemove`, `axlNetClassGet`, `axlDBCreateGroup` |
| `18consmgt.html` | `axlCNSCreate`, `axlCnsList`, `axlCnsNetFlattened` |
| `19cmdctl.html` | `axlCmdRegister` |
| `21filacc.html` | `axlDMDirectoryBrowse`, `axlDMFileParts`, `axlOSSlash`, `createDir` |
| `23utils.html` | `axlStrcmpAlpNum`, `axlMKSConvert` |
| `24mthutl.html` | `axlMKSConvert` |
| `25dbmisc.html` | `axlDBGetSymbolBodyExtent`, `axlDeleteByLayer` |
| `26logacc.html` | `axlDiffPair` |

Constraint Manager hierarchy, precedence, and CM SKILL APIs are documented under `C:\Cadence\SPB_23.1\doc\cmug\`, `C:\Cadence\SPB_23.1\doc\cmref\`, and `C:\Cadence\SPB_23.1\doc\cmskill\`.

---

## Board Database & Geometry Details

### Component & Symbol Traversal
- `axlDBGetDesign()->components` yields component instances (`comp->name`, `comp->symbol`, `comp->compdef`, `comp->prop`).
- Placed component designs commonly include both `sym->type == "PACKAGE"` parts and schematic-attached `FID*`/`LABEL*` parts (`sym->type == "MECHANICAL"` with non-nil `comp->symbol`).
- Side: `sym->isMirrored` (`t` = Bottom, `nil` = Top).
- Rotation: `sym->rotation` (default `0.0` if `nil`).

### `VALUE` Resolution
- Check `comp->prop->VALUE` first (board-level override), then fall back to `comp->compdef->prop->VALUE`.
- On many Cadence boards, `comp->prop->VALUE` is `nil` on components while `comp->compdef->prop->VALUE` holds all schematic values.

### Pin & Plating Classification (`sym->pins`)
- Use `sym->pins`, **not** `comp->pins` (mechanical pins without pin numbers are present on `sym->pins` and omitted from `comp->pins`).
- `pin->isThrough`: `nil` for SMD pins, `t` for drilled pins.
- Drill plating lookup order:
  1. `pin->definition->plating` (values like `"Plated"`, `"Non-Plated"`, `"PLATED"`, `"NON_PLATED"`)
  2. `pin->definition->definition->plating` (for padstack references where `pin->definition->isPadRef == t`)
  3. `axlDBGetDrillPlating(pin->name)` (returns `"PLATED"` or `"NON PLATED"`)
- Uppercase the result and test `rexMatchp("NON" upperCase(plating))` to cover `"NON_PLATED"`, `"NON PLATED"`, and `"Non-Plated"`.

### Body Center (`axlDBAltOrigin`)
`axlDBAltOrigin('center sym)` implements Allegro's native Move → Body Center rule order:
1. Origin of text on `PACKAGE_GEOMETRY/BODY_CENTER`
2. Center of extent box union across `PACKAGE_GEOMETRY` (`PLACE_BOUND_TOP`, `PLACE_BOUND_BOTTOM`, `DFA_BOUND_TOP`, `DFA_BOUND_BOTTOM`) and `EMBEDDED_GEOMETRY` (`PLACE_BOUND`, `DFA_BOUND`)
3. Center of symbol `bBox`

Fall back to `sym->xy` if `axlDBAltOrigin('center sym)` returns `nil`.

### Property Dictionary & `PNP_TYPE`
- Query valid object types dynamically via `axlDBGetPropDictEntry(nil)` → in SPB 23.1 returns lowercase names (`"nets"`, `"components"`, `"symbols"`, `"pins"`, `"compdefs"`, etc.).
- Ensure entry exists before attaching:
  ```skill
  unless( axlDBGetPropDictEntry("PNP_TYPE")
    axlDBCreatePropDictEntry("PNP_TYPE" "STRING" '("components" "symbols"))
  )
  ```
  (Fallback object spec `t` allows all supported objects.)
- Attach property with a 2-element list: `axlDBAddProp(comp list("PNP_TYPE" "SM"))`.
- Read order `comp->prop->PNP_TYPE` → `sym->prop->PNP_TYPE` → `sym->definition->prop->PNP_TYPE` supports `.dra` defaults while letting component-level overrides survive *Update Symbols*.

### Named Text Blocks (`paramTextBlock`)
- On text DB objects (`objType == "text"`), `txt->textBlock` returns the numeric text block ID as a string (e.g., `"50"`), **not** the user-defined block name (`"Asm_12XX"`).
- `axlGetParam("paramTextBlock")` does **not** expose `groupMembers`; to enumerate all text blocks, iterate `1..axlDBGetTextBlockCount()`.
- Resolve a block's user-defined name via `axlGetParam(strcat("paramTextBlock:" tbStr))->userDefined` (returns `nil` for unnamed blocks), falling back to `axlDBTextBlockGetName(atoi(tbStr))` when callable.
- User-defined names are often mixed-case (e.g., `Asm_0201`, `Asm_12XX`); normalize with `upperCase` when matching prefixes such as `"ASM_"`.

### Artwork Films, General Parameters & Design Properties
- **`art_param.txt` (General Parameters)**: Artwork General Parameters are persisted in `art_param.txt`, NOT in `axlExportXmlDBRecords` XML (`"Artwork"` XML only holds `<artwork_film>` records).
  - Write `<outDir>/art_param.txt` (default `<brd_dir>/output`, syncing any pre-existing `<brd_dir>/art_param.txt`); preserve existing valid 2-numeric-token `FILM-SIZE` (default `"2400000 1600000"`).
  - Exact SPB 23.1 RS274X keys: `DEVICE-TYPE GERBER_RS274X`, `OUTPUT-UNITS MM` (not `MILLIMETERS`) or `INCHES`, `FILM-SIZE <w> <h>`, `FORMAT <int>.<dec>`, `ABORT-ON-ERROR NO`, `SCALE 1`, `SUPPRESS-LEAD-ZEROES YES`, `SUPPRESS-TRAIL-ZEROES NO`, `SUPPRESS-EQUAL YES`, `UNDEF-APT-CONT NO`.
- **Global film filename prefix (`ARTWORK_PREFIX`)**: Stored as native property `ARTWORK_PREFIX` on `axlDBGetDesign()`.
  - Set with `axlDBAddProp(design list("ARTWORK_PREFIX" prefix))` and clear with `axlDBDeleteProp(design list("ARTWORK_PREFIX"))`.
  - **`axlDBAddProp` failure trap**: `axlDBAddProp` returns `(nil nil)` (truthy in SKILL!) when rejecting illegal characters (`"`, `%`, `ERROR(SPMHUT-1)`). Always validate stems upfront and check `res && car(res)`.
  - Always call `axlDBRefreshId(design)` after modifying design properties — an unrefreshed `design` handle continues returning stale `design->prop->ARTWORK_PREFIX` in the same session.
- **Film Control (`axlFilmCreate`)**:
  - Check `CLASS/SUBCLASS` existence with `axlIsLayer` (and `paramLayerGroup:<CLASS>` for whole-class entries) before calling `axlFilmCreate`.
  - Always convert millimeter parameters (`?undefineLineWidth`, `?shapeBoundingBox`) via `axlMKSConvert(valMm "mm")` to active design units.
  - Supports `?negative`, `?undefineLineWidth`, `?sequence` (`1..255`), `?rotation`, `?xOffset`, `?yOffset`, `?shapeBoundingBox`, `?mirrored`, `?fullContact`, `?suppressUnconnectPads`, `?drawMissingPadApertures`, `?useApertureRotation`, `?suppressShapeFill`, `?vectorBasedPad`, `?drawHolesOnly`, `?domains`, `?ipc2581`, `?layers`.
  - Allegro requires at least one film record in the database at all times: to replace all films, create a temporary placeholder film (`axlFilmCreate(tmpName ?layers nil ?domains '(artwork))`) first, delete all pre-existing films via `axlDeleteObject(axlGetParam(strcat("artwork:" f)))`, create new films, then delete the placeholder.
  - `axlDeleteObject(axlGetParam("artwork:<name>"))` and `axlFilmCreate` do not automatically refresh the Visibility pane's **Views** dropdown (`form.vf_vis` `colorview_list` / `<CVIEW>`). Calling `axlVisibleUpdate(t)` refreshes it immediately without changing layer visibility (unlike `axlUIWUpdate(nil)` and `axlFlushDisplay()`, which leave stale entries), and `form.vf_vis` is available even in `-nographic` for automated verification. Avoid opening/closing `film_control` as a refresh workaround: `FORM film_control ok` rewrites `art_param.txt` and leaves a backup `art_param.txt,1` (while `cancel` does not, and neither is needed when `axlVisibleUpdate(t)` is called).

### Physical CSets, Constraint Hierarchy & Non-Conductor Subclasses
- **`PHYSICAL_CONSTRAINT_SET` inheritance**: `axlCnsNetFlattened(net "PHYSICAL_CONSTRAINT_SET")` returns `nil` when inherited from a Physical NetClass, and `net->parentGroups` only reports immediate 1-hop parents (e.g., `net` → `XNET` → `DIFF_PAIR` → `NET_GROUP` → `NETCLASS`). Resolve effective Physical CSet via BFS over `parentGroups` + `bus` + `diffpair` in Constraint Manager precedence (`Net` → `XNet` → `DIFF_PAIR` → `BUS` → innermost→outermost `NET_GROUP` → `Physical NETCLASS`, plus `axlNetClassGet(net 'physical t)` fallback), stopping on the first non-empty value (including an explicit `"DEFAULT"` override).
- **`XNET` & `DIFF_PAIR` member types**: Single-net entries in `design->xnet` and members of `DIFF_PAIR->groupMembers` can be `objType == "net"` directly; multi-net XNets are `objType == "group"` with `type == "XNET"`.
- **Creating & assigning Physical CSets**: `axlCNSCreate('physical name nil)` requires the 3rd template argument (`nil` copies from `DEFAULT`); attach or clear via `axlDBAddProp(obj list("PHYSICAL_CONSTRAINT_SET" cset))` and `axlDBDeleteProp(obj list("PHYSICAL_CONSTRAINT_SET"))`. `axlDiffPair` returns `dbid:removed` when passed power rails such as `3V3` or `GND` — use clean signal nets.
- **Refreshing `branch->children` (`axlDBRefreshId(nil)`)**: Once `net->branches` / `branch->children` are read in SKILL, Allegro caches them across etch edits; `axlDBRefreshId(net)` or `axlDBRefreshId(branch)` does not refresh `branch->children`. Call `axlDBRefreshId(nil)` and re-fetch `axlDBGetDesign()` before scanning branches after DB edits.
- **Non-conductor subclasses, cline copies & `Z-CTRL_*` partial re-runs**:
  - Create subclasses with `axlLayerCreateNonConductor("MANUFACTURING/...")` (returns `t` when created or already existing).
  - Copy clines via `axlDB2Path(cline)` → `axlDBCreatePath(rPath targetLayer 'line)`; preserves straight and curved arc segments and per-segment widths (`'line` prevents electrical connectivity/DRCs and returns `((dbid) t)`).
  - In SPB 23.1, `axlDeleteObject(axlLayerGet(lay))` deletes a subclass even when referenced by an Artwork Film, silently stripping it from that film. For partial re-run safety, compute the target `Z-CTRL_*` subclass set first (aborting on sanitized token collisions), clear repopulated existing subclasses **in place** via `axlDeleteByLayer(fullLayer 'fixed)` (plus selection-delete fallback), and only delete truly obsolete unreferenced subclasses via `axlDeleteObject(axlLayerGet(fullLayer))` (clearing referenced obsolete subclasses in place with a warning).
  - Capture visibility and find-filter state inside `unwindProtect` (`_abcWithSavedState`), sanitize deleted subclasses out of `savedVis`, and explicitly keep generated `Z-CTRL_*` subclasses hidden (`axlVisibleLayer(lay nil)` + `axlVisibleUpdate(t)`).

### Batch Manufacturing Programs (`axlRunBatchDBProgram`, `artwork`, `nctape`, `ncroute`) & `nc_param.txt`
- **Invocations (`?warnProgram t` + `?noLogview t` + `?reloadDB nil`)**:
  - Gerber export: `artwork -$ -f "<film1>" -f "<film2>" ... %s` (pass every artwork-domain film; `?logfile "photoplot"`).
  - NC Drill: `nctape -$ -q -o -n "__abc_nc_tmp__.brd" %s` (`-o` optimizes drill head travel; omit `-l` for Layer Pair, `-b` for no backdrill, `-c` for no counterdrill; `?logfile "ncdrill"`).
  - NC Route: `ncroute -$ -o "<outDir>/<routeTmp>.rou" -q -n "<altDesign>.brd" %s` (`-o` sets `.rou` target; `?logfile "ncroute"`).
- **Return codes (`?warnProgram t`)**: Returns `t` or `0` for clean success, `1` when warnings occurred (common on `artwork`, `nctape`, and `ncroute` — e.g. missing `nc_tools.txt` / `ncroutebits.txt`), and `nil` or `>= 2` on failure.
- **`printf`-style `%%` escaping**: `axlRunBatchDBProgram` formats `t_cmdFmt` using `printf`-style `%s` substitution; always double `%` → `%%` (`_abcEscapePercent`) in all non-`%s` arguments (film names, `ncroute -o`, `ncroute -n`), and use `%`-free temp tokens (`"__abc_art_tmp__"`, `"__abc_nc_tmp__"`) when stems or design names contain `%`.
- **Controlling output directory (`_abcRunInOutputDir` `HOME/pcbenv/env` + `CWD` isolation)**: Child processes (`artwork`, `nctape`, `ncroute`) read `ads_sdart` from `$HOME/pcbenv/env` (ignoring session-only `set ads_sdart` / `axlUnsetVariable`). Create a temporary `$TEMP/abc_home_.../pcbenv/env` sourcing `$TELENV` + the user's `pcbenv/env` (if present, preserving `ads_sdlog`/`ncdpath`/`artpath`) followed by `unset ads_sdart`, switch `HOME` and `changeWorkingDir(outDir)` inside `unwindProtect`, and restore `CWD`, `HOME`, and delete the temp `HOME` in cleanup.
- **`axlGetVariable` `stringp` guard & `ads_sdlog`**: Valueless variables (`set ads_sdart`) return symbol `t`, which string-trim helpers coerce into literal `"t"`! Always use `_abcGetEnvString(varName)` (`stringp` check). Resolve log file path hints via `_abcGetEnvString("ads_sdlog")` (falling back to `brdDir`).
- **Dot/case/route/slotless `nctape` & `ncroute` behaviors**:
  - `nctape -n` truncates at the first `.` and corrupts `.drl` extensions on multiple dots (and crashes on `%%`). Always pass `"__abc_nc_tmp__.brd"` and rename generated `__abc_nc_tmp__-*.<ext>` outputs to `<stem>-...<ext>`.
  - `axlGetVariable("ext_drill")` preserves uppercase (e.g. `"DRL"`); lowercase both `tmpToken` and `drillExt` when matching against `lowerCase(fn)`.
  - `NCROUTE_PATH`-only boards without slot padstacks emit `<stem>_<l1>-<l2>.rou` (no `_<type>` suffix); slotless boards with neither slots nor `NCROUTE_PATH` legitimately emit `0` `.rou` files (`status = "warn"`, `details->slotless = t`).
  - Stash pre-existing `.art` / `.rou` targets inside `unwindProtect` (`_abcArtGenStashTargets`, `_abcNcStashExistingRouteFiles`) before running batch programs so aborted runs never pass via stale files (restoring stashed files if the batch step fails or is skipped, e.g., restoring `.rou` when `nctape` fails, and promoting to `,1` on success).
- **`nc_param.txt` schema & gotchas**:
  - Write `<outDir>/nc_param.txt` (default `<brd_dir>/output`, syncing any pre-existing `<brd_dir>/nc_param.txt` to avoid `NCDPATH` conflicts).
  - Verified metric Enhanced Excellon keys: `INTEGER-PLACES`, `DECIMAL-PLACES`, `X-OFFSET 0.000000`, `Y-OFFSET 0.000000`, `FEEDRATE`, `COORDINATES ABSOLUTE`, `OUTPUT-UNITS METRIC`, `TOOL-ORDER INCREASING`, `REPEAT-CODES YES`, `SUPPRESS-LEAD-ZEROES NO`, `SUPPRESS-TRAIL-ZEROES NO`, `SUPPRESS-EQUAL NO`, `TOOL-SELECT YES`, `OPTIMIZE_DRILLING YES`, `ENHANCED_EXCELLON YES`, `HEADER none`, `LEADER 12`, `CODE ASCII`, `SEPARATE YES`, `SEPARATE-ROUTING YES`, `DRILLING LAYER-PAIR`, `BACKDRILL NO`, `CAVITY NO`, `COUNTER NO`.
  - **Omit `NCROUTE-AUTO-BIT`** to match Allegro's *"When Auto tool is selected in NC Drill, create text file of all drills used"* checkbox (`auto_tool_select = YES`, auto-generating `nc_tools_auto.txt` & `ncroutebits_auto.txt`); setting `NCROUTE-AUTO-BIT NO` suppresses `ncroutebits_auto.txt`.
  - **Omit `TAPE-FILE` and `ROUTE-FILE`** when controlling filenames on the CLI, otherwise `TAPE-FILE` overrides `-n`.
  - Preserve the 10 Drill Legend keys (`TOLERANCE_DRILL`, `TOLERANCE_TRAVEL`, `TOOL_SIZE`, `ROTATION`, `NON_STANDARD`, `TOTAL_DRILL`, `SEPARATE_SLOT`, `SUPPRESS_TOLERANCE`, `SUPPRESS_TOOLSIZE`, `SUPPRESS_ROTATION`, defaulting to `"NO"`).
  - **Metric `INTEGER-PLACES` overflow**: `nctape` exits with status `2` if `INTEGER-PLACES` cannot hold the board's max metric coordinate (e.g., `2.4` overflows a `120 mm` board).

### Native Drill / Route Legends (`ncdrill legend` & `DB_DRILL_LEGEND`)
- **Form enum & `#ifdef` guards (`nc_drilllegend.form`)**:
  - `FORM nc_drilllegend output_unit` expects the POPUP display label (`Millimeter`, `Inch`, `Mils`, `Centimeter`, `Microns`), not `millimeters`/`inches`.
  - `backdrill_title` / `backdrill_legends` (`#ifdef _backdrill_ok`) are present on OrCAD X Professional; `cavity_legends` (`#ifdef _ALLEGRO_MINI_OK`) is not — guard with `axlGetVariable("_ALLEGRO_MINI_OK")` to avoid `Form field label not found`.
- **Groups, subclasses & stale empty layers**:
  - `separate_slot YES` creates `MANUFACTURING/NCLEGEND-SLOTS-<l1>-<l2>` and `DB_DRILL_LEGEND` group `DRILL_LEGEND_SLOTS_<l1>_<l2>` alongside `NCLEGEND-<l1>-<l2>` / `DRILL_LEGEND_<l1>_<l2>`.
  - Filter `NCLEGEND*` subclasses to those actually containing graphics (`axlAddSelectAll`) so empty leftover subclasses do not inflate counts or mask `ncdrill legend` failures, and test `!(shellOk && car(shellOk))` on `errset(axlShell(cmd) t)`.
- **Placement & re-run behavior**:
  - Native `ncdrill legend` always prompts for `pick` after `FORM nc_drilllegend done`, even when updating existing legends in place; passing `pick 0.0000 0.0000` preserves each existing `DB_DRILL_LEGEND` group's independent position when all active (`startEnd`) drill and slot pairs already exist.
  - When any active drill/slot pair is missing in interactive mode, post the `ncdrill legend` command via `axlShellPost` **without** `; pick ...` so Allegro's native dynamic bounding-box cursor handles placement cleanly without pre-placement extents overflow (`ERROR(SPMHA1-73)`).
  - Avoid interleaving `axlShell("move; ...; done")` with `axlEnterPoint`: `done` terminates the interactive input state for subsequent `axlEnterPoint` calls, and `move` invalidates cached `DB_DRILL_LEGEND` `dbid`s (requiring re-lookup by group name after `axlDBRefreshId(nil)`).
  - For unattended auto-placement, clamp coordinates inside `axlDBGetDesignExtents()`.

### Pre-Flight Verification & Artwork Film Domains
- **Read-only shape check**: `axlDBDynamicShapes(nil)` returns out-of-date dynamic shape count without updating; `axlShapeGetDegasOutOfDateCount()` returns out-of-date nondeferred degas shapes (`isCallable` guard).
- **Unplaced parts**: After `axlDBRefreshId(nil)`, scan `axlDBGetDesign()->components` for `null(comp->symbol)`.
- **DRCs**: `axlDBGetDesign()->drcState == t` (`nil` or `'batch` means out of date), `axlDRCGetCount()` returns unwaived DRCs only, and `axlDRCWaiveGetCount()` returns waived DRCs.
- **Film domains (`axlGetParam("artwork:<name>")->domains`)**: Returns a list of **strings** (e.g. `("ipc2581" "pdf" "artwork" "visibility")`), not symbols — check `null(doms) || member("artwork" doms) || member('artwork doms)`.

---

## SKILL Language & Windows Runtime Behaviors

- **`let` bindings**: SKILL `let((a b) ...)` binds bare symbol names initialized to `nil`; Scheme-style initializers like `let(((a 0)) ...)` are syntax errors.

- **`listp(nil)` is `t`**: In SKILL, `nil` is `'()`. Guard optional list arguments with `arg && listp(arg)` (or `pairp(arg)`), never bare `listp(arg)`.
- **`pcreMatchp` vs. `rexMatchp` & `atof`**: Use `pcreMatchp` for extended regex (`+`, `?`, `|`, `()`), since `rexMatchp` treats them as basic-regex literals. `atof("abc")` returns `nil`.
- **`axlUIConfirm` severity levels**: Valid `s_level` symbols are omitted (info), `'warn` (not `'warning`), and `'error`.

- **`axlStrcmpAlpNum`**:
  - `axlStrcmpAlpNum("U2" "U10")` → `t`
  - `axlStrcmpAlpNum("U10" "U2")` → `nil`
  - `axlStrcmpAlpNum("U2" "U2")` → `nil`
  - Use `sort(copy(items) 'axlStrcmpAlpNum)` directly.
  - **Embedded-number limitation**: `axlStrcmpAlpNum` only parses a **trailing** numeric suffix numerically (`axlStrcmpAlpNum("Z45" "Z100")` → `t`), falling back to ASCII comparison when digits are followed by non-digits (`axlStrcmpAlpNum("Z-CTRL_Z45_L03" "Z-CTRL_Z100_L01")` → `nil`). Use a segment-aware comparator (such as `_abcArtNatLessP` in `tools/abc_artwork_setup.il`) for multi-segment names with embedded numbers.
- **File I/O & CRLF**: `outfile(path "w")` on Windows uses text mode; `\n` writes `\r\n` (`b'\r\n'`), whereas `\r\n` writes `\r\r\n`.
- **Paths & directories**:
  - `axlCurrentDesign()` → design name only; `axlGetDrawingName()` → full `.brd` path.
  - `axlDMFileParts(path)` → `(dir name nameWithExt ext)`.
  - `axlOSSlash(path)` → converts `\` to `/`.
  - `createDir(path)` creates one directory level; walk segments checking `isDir` to create nested paths.
- **Units & timestamps**:
  - `axlDBGetDesignUnits()` → `(units accuracy dbuPerUU)`, e.g. `("millimeters" 4 10000)`.
  - `getCurrentTime()` → `"Mon DD HH:MM:SS YYYY"` (e.g. `"Nov 23 19:40:04 2026"`).
- **Formatting**:
  - `substring(str 1 len)` is 1-based.
  - Normalize `when(abs(v) < 0.0005 v = 0.0)` before `sprintf(nil "%.3f" v)` to prevent `-0.000`.
  - String trimming via `substring(s i 1)` avoids SKILL character-literal quoting subtleties (`'\ `).
