# Cadence SPB 23.1 Dynamic Menus & Inline Modal Forms

Reference implementations shipped with SPB 23.1:
- Menus: `C:\Cadence\SPB_23.1\share\pcb\examples\skill\ui\menu.il`
- Inline forms: `C:\Cadence\SPB_23.1\share\pcb\examples\skill\form\basic\finline.il`
- Form controls & `LIST` fields: `C:\Cadence\SPB_23.1\share\pcb\examples\skill\form\basic\axlform.il`, `axlform.form`
- Native Allegro form definitions (e.g. `INTFILLIN`, `TABSET`, Artwork fields): `C:\Cadence\SPB_23.1\share\pcb\text\forms\film_control.form`

---

## Dynamic Menu Integration

1. Register a 1-argument menu trigger once (guarded with a global flag so reloading doesn't stack triggers):
   ```skill
   unless( boundp('_abConsultMenuTriggerSet) && _abConsultMenuTriggerSet
     axlTriggerSet('menu 'abConsultMenuTrigger)
     _abConsultMenuTriggerSet = t
   )
   ```
   - **Startup trigger vs. `abc_reload`**: Do **not** call `abConsultEnsureMenu()` during startup `abConsultLoadAll()` (`10usrint.html` warns against editing menus outside a `'menu` trigger); let `axlTriggerSet('menu 'abConsultMenuTrigger)` handle GUI startup (Allegro skips `'menu` in `-nographic`), and call `abConsultEnsureMenu()` only inside `abc_reload`.
2. Inside `_abConsultCanEditMenu()` and `abConsultInsertMenu()`:
   - **`axlUIMenuFind` returns `0` on success**: `axlUIMenuFind(nil ...)` returns integer `0` on every fresh successful lookup (0-based menu stack slot) and `nil` when not found. **Always check `fixp(id)`** — never test `id != 0`!
   - **Never use `'displayText` to check top-level popup presence**: `axlUIMenuFind(nil "AB-Consult" 'displayText)` returns `0` in SPB 23.1 even when `"AB-Consult"` does not exist. Check registered command strings (`fixp(axlUIMenuFind(nil cmd))`) across `_abConsultMenuItems` instead.
   - **Do not require `axlDBGetDesign()` or `axlOKToProceed()`**: During startup `'menu` triggers a board may not be open yet (`axlDBGetDesign() == nil`). Check `axlIsSymbolEditor()` first, check `axlDesignType(nil) == "SYMBOL"` only when `axlDBGetDesign()` is non-nil, and verify `fixp(axlUIMenuFind(nil -1))`.
   - **Guard duplicates and support live `abc_reload` menu rebuilds**:
     - For adding items within an existing submenu, `bottomId = axlUIMenuFind(nil existingCmd 'bottom)` appends to that submenu. Do **not** use a submenu command's `'bottom` handle to insert a new sibling popup (it nests inside that submenu instead of under `AB-Consult`).
     - On `abc_reload` (`abConsultInsertMenu(t)`), locate the 0-based top-level `POPUP "AB-Consult"` menu-bar index via `axlUIMenuDump` tracking `BEGIN`/`END` nesting depth (`depth == 1` — note that top-level `POPUP` lines in `axlUIMenuDump` are indented 4 spaces, so never match `^POPUP "`). Delete all existing `AB-Consult` entries via `axlUIMenuDelete(axlUIMenuFind(nil idx))` and re-insert `_abConsultMenuList` once at `firstIdx`. Always verify `menu_dump.count('POPUP "AB-Consult"') == 1` in automated tests.
   - **Never put `&` in menu labels**: Allegro parses `&` in menu item strings as a keyboard mnemonic accelerator (e.g. `"&File"`), stripping the `&` from the visible label; use `/` or `and` instead (e.g., `"Drill / Route Generator"`).
3. Menu list format (`examples/skill/ui/menu.il`, verifiable via `axlUIMenuDump`):
   - Build `_abConsultMenuList` as a **flat** list (never wrap nested `(popup "Output")` inside a sublist) with each submenu (`Output`, `Tools`, `Developer`) closed by `'(end)` and a final `'(end)` closing `"AB-Consult"`:
   ```skill
   _abConsultMenuList = append(
       list('(popup "AB-Consult"))
       append(
         append(list('(popup "Output")) append(_abConsultOutputMenuItems list('(end))))
         append(
           append(list('(popup "Tools")) append(_abConsultToolsMenuItems list('(end))))
           append(
             append(list('(popup "Developer")) append(_abConsultDevMenuItems list('(end))))
             list('(end))
           )
         )
       )
   )
   axlUIMenuInsert(anchorId _abConsultMenuList)
   ```

---

## Clickable Report Windows (`axlUIViewFileCreate`)

- Allegro's Command Window (console) is plain text and does not support clickable links.
- For lightweight click-to-zoom reports (without building a modal form), write a temp file to `TEMP` and open it natively via:
  ```skill
  axlUIViewFileCreate(reportPath "Window Title" t)
  ```
  Allegro reuses an existing non-pinned viewer window and auto-deletes the temp file on close when `g_deleteFile = t`. Always gate `axlUIViewFileCreate` behind `when( interactive ... )` so headless/batch runs (`?interactive nil`) remain console-only with zero UI windows.
- **Plain-text mode (`.txt`)**: Space-separated `(X Y)` coordinates (no comma — e.g. `(2.60 24.73)`) are auto-linked for click-to-zoom.
- **HTML mode (`.html`)**: Start the file with `<HTML>` so Allegro's built-in Qt HTML viewer renders styled tables and badges natively (no external browser needed). Use `<a href="xprobe:xy:<x>,<y>">...</a>` (comma-separated inside the `href`, per `axlReportRegister.txt`) to make any label (RefDes, owner, or `(X Y)`) click-to-zoom.
- **Qt viewer zoom rule**: Allegro's `QTextBrowser` zooms by scaling the root default font size. **Never set absolute `px` or `pt` `font-size` on `body` or `th, td`** — that locks those elements against Ctrl+Scroll zooming. Omit `font-size` on `body`/`th`/`td` and use relative `%` sizes (`135%`, `112%`, `92%`, `85%`) only for headings/badges so the entire report zooms smoothly like native Quick Reports.

---

## Inline Modal Form Rules

1. **Inline definition syntax (`finline.il`)**:
   - Pass `list("form_name" list(formDefString))` (or `list("form_name" _var)` where `_var = '("...")`) as the second argument to `axlFormCreate`.
   - Every non-blank line in `formDefString` **must contain at least one tab character (`\t`)**.
   - Escape embedded double quotes as `\"`.
   - Escape parentheses as `\(` `\)` or omit parentheses from form strings entirely.
   - For **dynamically built inline forms** (`list("name" list(formStr))` constructed at runtime), every non-blank generated line must still include `\t` and no unescaped `(` or `)`, user-supplied labels (e.g., from `.cfg` files) must be sanitized for `"`, `(`, `)`, and control characters, and automated tests should validate the generated `formStr` since `check_skill.py` only inspects static `= '("...")` literals.
2. **Blocking behavior (`axlUIWBlock`)**:
   - `axlUIWBlock(fw)` is **incompatible** with `g_nonBlock = nil`.
   - Pass `g_nonBlock = t` and include `"block"` in `lt_placement`: `'("center" "block" "msglines" 0)`.
   - Allocate a fresh global symbol per form open (`formSym = gensym(...)`, `set(formSym nil)`), because `axlFormCreate` returns `nil` if the handle symbol already holds an active form DBID.
   - Sequence: `fw = axlFormCreate(...)` → populate fields → `axlFormDisplay(fw)` → `axlUIWBlock(fw)` → read results → `set(formSym nil)`.
3. **Reading values safely on close**:
   - Store captured inputs or choice flags on the form handle (`fw->abcAction`, `fw->abcChoice`, etc.) inside the callback **before** calling `axlFormClose(fw)`.
   - Check `fw->doneState != 0` so clicking the window `[X]` button behaves cleanly as Cancel.
4. **Controls**:
   - `LIST`: populate in one call via `axlFormSetField(fw "refdes_list" refdesList)` (`axlform.il` optimal pattern). Omit `OPTIONS sort` on the `LIST` field to preserve natural `REFDES` ordering.
   - Radio buttons: `CHECKLIST "Label" "group_name"`; toggle editability via `axlFormSetFieldEditable(fw "field" t/nil)`.
   - Directory picker: `axlDMDirectoryBrowse(startDir t ?title "Select Output Directory")`.
   - Dynamic text readout: `TEXT` + `INFO field_name width` + `ENDTEXT`, updated with `axlFormSetField`.
5. **Command registration & CLI arguments**:
   - `?cmdType "interactive"` for commands that open or modify DB-affecting forms (`abc_pnp_export`, `abc_artwork_setup`).
   - `?cmdType "general"` for utility and one-click no-dialog commands (`abc_reload`, `abc_impedance_control`).
   - **Interactive shell nesting (`axlShell` vs. `axlShellPost`)**: Do not call `axlShell` to launch interactive Allegro commands (e.g., `"artwork"`) inside a `?cmdType "interactive"` command — Allegro rejects nested interactive commands (`Can't find window; form.film_control`). Use `axlShellPost("cmd1; _cmd2; ...")` (deferred after SKILL returns, prefixing chained commands with `_`) or register as `?cmdType "general"` if synchronous `axlShell` is needed.
   - Extra arguments passed on the Allegro command line arrive unparsed as strings (e.g., `abc_artwork_setup batch` → `"batch"`), whereas direct SKILL calls may pass `t` or symbols; trim/lowercase and handle both.
