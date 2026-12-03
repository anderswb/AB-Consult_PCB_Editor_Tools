# RefDes Tune — Specification

## 1. Overview
A Cadence PCB Editor (Allegro / OrCAD X) **23.1** SKILL tool that automates post-placement cleanup of **Assembly Reference Designators** (`REF DES/ASSEMBLY_TOP` and `REF DES/ASSEMBLY_BOTTOM`) relative to their component **Assembly Outlines** (`PACKAGE GEOMETRY/ASSEMBLY_TOP` and `PACKAGE GEOMETRY/ASSEMBLY_BOTTOM`).

**RefDes Tune** lets the designer rotate, center, mirror, and auto-fit assembly RefDes text in a single click, drag-box selection, or full-board pass—while staying 100% self-contained in native SPB 23.1 SKILL and integrating seamlessly with the **AB-Consult** package:

- **Menu location**: **AB-Consult → Tools → RefDes Tune** (`abc_refdes_tune`), directly alongside **Assembly Drawing Check** (`abc_assembly_check`).
- **Interactive workflow**: Native interactive Allegro command with a docked **Options** side panel (`axlMiniStatusLoad`), side filter (`Both` / `Top` / `Bottom`), single-click component pick, drag-box multi-component selection, **Apply to All**, and full per-action Undo/Oops support.
- **Headless / batch API**: Decoupled `abcRefdesTuneRun` API (`?interactive nil`) and CLI `abc_refdes_tune batch` for automated scripts and regression testing.
- **Settings persistence**: Persists all user preferences in the board's `"ABC_SETTINGS"` DB attachment under `[refdes_tune]` via `tools/abc_common.il`. **Never auto-saves `.brd`.**

---

## 2. Package Structure & Menu Integration

### Package Layout
```text
<package_root>\
├── ab_consult_init.il            # Loads tools/abc_common.il first and tools/abc_refdes_tune.il
├── ab_consult_menu.il            # Adds "RefDes Tune" under AB-Consult -> Tools
├── specs\
│   └── refdes_tune.md            # This specification
├── tests\
│   └── run_batch_tests.py        # Unit wiring tests + live headless Allegro 23.1 fixture tests
└── tools\
    ├── abc_common.il             # Shared helpers, ABC_SETTINGS persistence, visibility save/restore & diagnostics
    └── abc_refdes_tune.il        # RefDes Tune (abcRefdesTuneRun + abc_refdes_tune interactive command)
```

### PCB Editor Menu Placement & Reload
- Registered under **AB-Consult → Tools**:
  - **Assembly Drawing Check** (`abc_assembly_check`)
  - **RefDes Tune** (`abc_refdes_tune`)
- Automatically skips Symbol Editor and `-nographic`.
- Reloaded cleanly via `abc_reload` (`abConsultEnsureMenu()`).

---

## 3. Target Scope & Geometry Rules

### Fixed Layer Mapping (Assembly Only)
| Component Side | Reference Outline Subclass | Target RefDes Subclass |
|---|---|---|
| **TOP** (`sym->isMirrored == nil`) | `PACKAGE GEOMETRY/ASSEMBLY_TOP` | `REF DES/ASSEMBLY_TOP` |
| **BOTTOM** (`sym->isMirrored == t`) | `PACKAGE GEOMETRY/ASSEMBLY_BOTTOM` | `REF DES/ASSEMBLY_BOTTOM` |

### Component Eligibility & Safety Rules
- Operates on placed symbol instances (resolved from a clicked/boxed `symbol` or `text` object's `->parent`, or from `axlDBGetDesign()->components` with non-nil `comp->symbol` during **Apply to All** / batch runs).
- **Side Filter (`side_filter`)**: `"both"` (default), `"top"`, or `"bottom"`. Applies **only** to **Batch** operations (**Apply to All** in the Options panel, CLI `abc_refdes_tune batch`, and headless `abcRefdesTuneRun` when `symbols == nil`). Interactive single-click and drag-box canvas picks always tune the selected component(s) regardless of `Side`.
- **`FIXED` Property Policy**:
  - **Allows tuning RefDes text on `FIXED` symbols** (many boards lock placed symbols with `FIXED` to prevent accidental component movement; tuning only modifies the assembly RefDes text, not the symbol placement).
  - **Skips individual `REF DES/ASSEMBLY_*` text objects that have `FIXED` set directly on the text object**, logging a non-fatal warning.
- **Skip conditions** (counted and reported, never fatal):
  - Symbol is on a side excluded by `side_filter`.
  - Symbol has no `REF DES/ASSEMBLY_*` text child (if a symbol has multiple non-fixed `REF DES/ASSEMBLY_*` text children, each is tuned).
  - Symbol has no `PACKAGE GEOMETRY/ASSEMBLY_*` outline geometry (lines/arcs/shapes) when `Center Text`, `Fit Text`, or `Calculate longest side` is enabled.
  - Target RefDes text object itself is `FIXED`.
- **Outline Bounding Box Computation (Planar Minimal-Face Body Detection)**:
  - Collects all `PACKAGE GEOMETRY/ASSEMBLY_*` segments (straight lines, arcs sampled into chords, circles) belonging to the symbol in the symbol's unrotated local frame (`-sym->rotation`), recording the typical outline stroke width (`outlineWidth`).
  - Splits straight/chord edges wherever another segment's endpoint lands on the interior of an edge (**T-junction splitting**, handling leads and levers attached to a body edge, e.g., SOT-23/SOIC leads and slide/toggle switch levers) and snaps coincident vertices within `0.01 mm`.
  - Traces all **bounded minimal faces** (planar cycles via directed half-edge left-turn traversal) alongside closed circles, computes each bounded face's signed polygon area (excluding the unbounded outer face and zero-area degenerate spurs), and selects the **largest-area bounded face** as the component body outline—automatically ignoring protruding leads, switch levers, and smaller Pin-1 circles even when the body rectangle is drawn as 4 separate open line segments.
  - Falls back to the union bounding box of all `PACKAGE GEOMETRY/ASSEMBLY_*` geometry only when zero bounded faces exist.
  - Transforms the selected body face's local center and width/height axes back to board coordinates, deducting `outlineWidth` (half stroke width on each side) from the inner clear span before applying `Margin %`.
- **Database Integrity Invariants**:
  - Preserves the exact RefDes string (`text->text`), parent symbol attachment (`sym`), and `REF DES/ASSEMBLY_TOP|BOTTOM` subclass.
  - Restores layer visibility and find-filter state cleanly outside interactive selection, and wraps each interactive pick / drag-box / **Apply to All** action in a database transaction so native Allegro **Undo** / **Oops** reverts cleanly.

---

## 4. Optimization Operations

All three optimization modes (**Rotate Text**, **Center Text**, **Fit Text**) are independently toggleable and may be combined in one pass.

### 4.1 Mirroring Policy
Applied automatically whenever a RefDes text object is updated:
- Always mirrors text on the **Bottom** side (`isMirrored = t` for Bottom components, `isMirrored = nil` for Top components). No UI toggle is exposed.

### 4.2 Rotate Text (`rotate`, default `t`)
Two rotation strategies (mutually exclusive radio choice, with **`Follow angle`** listed first as the default):

1. **`Follow angle (non-orthogonal)`** (`"sym_angle"`, **default**):
   - Designed for both orthogonal and angled/radially placed components (e.g., `30°`, `45°`, `120°`, `170°`, `210°`).
   - Computes the component's longest outline axis angle in board coordinates, aligned with `abc_assembly_check`'s full `180°` upright readable half-plane so every label is upright and produces `0` rotation errors:
     - **TOP**: normalizes axis angle modulo `180°` into `[0°, 180°)`. Angles in `[0°, 135°]` stay as-is (`0°..90°` = OK, `>90°..135°` = WARN); `(135°, 180°)` flips by `+180°` to `(315°, 360°)` (`-45°..0°` = WARN, upright).
     - **BOTTOM**: mirror-image — normalizes modulo `180°` into `[180°, 360°)` (treating `0°` as `360°`). Angles in `[225°, 360°]` (and `0°`) stay as-is (`270°..360°/0°` = OK, `225°..<270°` = WARN); `(180°, 225°)` flips by `-180°` to `(0°, 45°)` (`WARN`, upright when viewed from the bottom).

2. **`Longest side (orthogonal)`** (`"longest_side"`):
   - Uses the symbol-local oriented `PACKAGE GEOMETRY/ASSEMBLY_*` bounding box width/height transformed into board coordinates to determine whether the component's longest side runs predominantly **horizontal** or **vertical** (for square/circular outlines where `|W - H| <= 0.01 mm`, defaults to **horizontal**).
   - Assigns the configured orthogonal angle:
     | Side & Orientation | Default | Allowed Options |
     |---|---|---|
     | **TOP horizontal** | `0°` | `0°`, `180°` |
     | **TOP vertical** | `90°` | `90°`, `270°` |
     | **BOTTOM horizontal** | `0°` | `0°`, `180°` |
     | **BOTTOM vertical** | `270°` | `90°`, `270°` |
   - *Alignment with `abc_assembly_check`*: Default angles (`Top: 0° / 90°`, `Bottom: 0° / 270°`) fall inside `abc_assembly_check`'s **OK** rotation ranges (`Top: 0°..90°`, `Bottom: 270°..360° / 0°`).

- **Horizontal preference on large parts** (applies to `Longest side` and to **orthogonal** `0°/90°/180°/270°` symbols within `0.1°` in `Follow angle` mode):
  - **Priority 1 = largest size**: finds the largest fitting candidate block at the initial angle.
  - **Priority 2 = horizontal (`0°`) if equally clean**: when the initial angle is non-horizontal and the **exact same largest block** also fits cleanly at the horizontal angle (`top_horiz_deg` / `bot_horiz_deg`, i.e., `0°`) without clamping or introducing internal-line overlap, prefers the horizontal angle (e.g., `C34`, `C35`, `J10`, `J6`, `U13`, `SW1`). Non-orthogonal angled components (e.g., `C64` at `170°`) stay aligned with their component body in `Follow angle` mode.

- **Pivot behavior when `Center Text` is unchecked**:
  - When `Rotate Text` (or `Fit Text`) runs with `Center Text` **disabled**, the tool pivots around the **current visual center of the text** (midpoint of `text->bBox`) rather than the text's bottom-baseline `xy` origin, so labels rotate and resize cleanly in place without swinging away from their current position.

### 4.3 Center Text (`center`, default `t`)
- Computes the geometric center `(cx, cy)` of the symbol's oriented `PACKAGE GEOMETRY/ASSEMBLY_*` bounding box in board coordinates.
- Sets text justification to `"CENTER"` (horizontally centered).
- **True visual vertical centering**: Because Allegro's text origin `(x, y)` sits at the **bottom baseline** even when `justify == "CENTER"`, the tool shifts the placement anchor along the text's local up-vector by `-textHeight / 2.0` so the glyph body is optically centered inside the outline.
- Applies optional fine-tuning offsets (entered in **mm**, converted to active board units via `axlMKSConvert`):
  - **`Dx` / `Dy`** (default `0.00 mm` / `0.00 mm`): board-coordinate X/Y nudge added to `(cx, cy)`.
  - **`Offset correction`** (default `0.00 mm`): additional nudge along the text's local up-vector for fine visual baseline tuning across custom fonts.
- **Internal-Line Overlap Avoidance (Auto-Nudge)**:
  - After computing the centered placement, checks whether the text's cap-height box (padded by `outlineWidth / 2 + max(0.10 mm, 0.15 * textHt)` for crisp visual clearance) intersects any `PACKAGE GEOMETRY/ASSEMBLY_*` segment or circle stroke of the symbol (e.g., connector pin boxes on `J16` or inner hole cutouts on `MH1`/`MH3`).
  - If the center is clear (typical for ~95% of components), placement is unchanged.
  - If an internal line/circle stroke overlaps the centered text, searches a local interior grid inside the body OBB (sorted closest-to-center first, stepping down candidate text blocks when `Fit Text` is enabled if needed) and moves the label to the nearest overlap-free spot inside the body.
  - Prints skipped components and manual-verification (nudged / still-overlapping) components **one per line** to the Command Window (naturally sorted, with reason) and records `nudgedRefdes` / `overlapRefdes` in `abcGetLastResult("refdes_tune")`.
  - **Optional Visual Highlighting (`highlight_issues`, default `t`)**: When enabled, first clears all currently highlighted / custom-colored symbols and components (`axlDehighlightObject` + `axlClearObjectCustomColor`), then highlights skipped symbols in **Red** and manual-check (nudged / overlapping) symbols in **Yellow** using native Allegro object coloring (`axlCustomColorObject`), toggleable via the **`Highlight skipped / verify`** checkbox in the Options panel.

### 4.4 Fit Text (`fit`, default `t`)
Automatically selects the **largest** allowed Allegro text block that fits inside the component's `PACKAGE GEOMETRY/ASSEMBLY_*` outline while respecting a configurable boundary margin.

#### Candidate Text Block Selection (`ASM_AUTO_*` & ID Range)
- Enumerates board text blocks `1..axlDBGetTextBlockCount()` and resolves each block's user-defined name via `axlGetParam(strcat("paramTextBlock:" idStr))->userDefined` (with `axlDBTextBlockGetName(id)` fallback).
- Filters candidates by **both**:
  1. **Name prefix** (`tb_prefix`, default `"ASM_AUTO_"`, case-insensitive; if empty `""`, matches any block in the ID range). Because `ASM_AUTO_*` starts with `ASM_`, all tuned labels automatically satisfy [assembly_check.md](assembly_check.md) Rule #3 with no changes required to `abc_assembly_check`.
  2. **Numeric ID range** (`tb_min_id`..`tb_max_id`, default `54`..`64`).
- Reads each candidate block's metrics from `paramTextBlock:<id>` (`width`, `height`, `charSpace`, `photoWidth`) and sorts candidates from **largest to smallest**.
- If **zero** candidate blocks match the configured prefix + ID range, the tool logs an explicit error explaining which prefix/ID range was expected and aborts the `Fit Text` step (without modifying text blocks).

#### Auto Setup Text Blocks (`Auto Setup` button / `abcRefdesTuneAutoSetupBlocks`)
- Provides a one-click **Auto Setup** button in the Options panel (and headless API `abcRefdesTuneAutoSetupBlocks`) that populates the configured `tb_min_id..tb_max_id` range (default `54..64`, 11 steps) with zero-padded names `<tb_prefix>00`, `<tb_prefix>01`, ..., `<tb_prefix>nn` (e.g., `ASM_AUTO_00`..`ASM_AUTO_10`), where `00` is the smallest and `nn` is the largest.
- **Consolas-matched geometric sizing** (spanning `0.10 mm` to `1.00 mm` height by default, converted to active design units via `axlMKSConvert`):
  - For $N$ blocks ($i = 0 \dots N-1$; if $N = 1$, $H_0 = 0.10\text{ mm}$):
    - `height` ($H_i$): $0.10 \times (1.00 / 0.10)^{i / (N - 1)}\text{ mm}$ *(~1.26× step across 11 blocks: `0.100..1.000 mm`)*
    - `width` ($W_i$): $H_i / 1.3$ *(Consolas uppercase aspect)*
    - `charSpace`: $W_i / 8$ *(total character pitch $0.865 \times H_i$, matching Consolas's $0.862 \times H_i$ advance ratio so Allegro vector previews and Consolas PDF exports match closely)*
    - `lineSpace`: $1.3 \times H_i$
    - `photoWidth`: $W_i / 6$ *(~0.128 × $H_i$, matching Consolas Regular stroke weight)*
- In interactive mode, prompts for confirmation (`axlUIYesNo`) before overwriting the ID range, participates in the active interactive transaction (so **Oops** and **Cancel** revert it cleanly), and never auto-saves `.brd`.

#### Fit Calculation & Proportional Margin (`Margin %`)
- Computes the available interior span of the component body's oriented `PACKAGE GEOMETRY/ASSEMBLY_*` outline along the target text axis (`availLen`) and perpendicular to it (`availHt`), first deducting the outline stroke width (`outlineWidth`, half on each side) and then subtracting **`margin_pct`** (default **`15.0%`**, valid `0.0..45.0%`) on each side:
  - `clearLen = max(0.0, outlineSpanAlongText - outlineWidth)`
  - `clearHt  = max(0.0, outlineSpanPerpText  - outlineWidth)`
  - `availLen = clearLen * (1.0 - 2.0 * marginPct / 100.0)`
  - `availHt  = clearHt  * (1.0 - 2.0 * marginPct / 100.0)`
- Estimates rendered string dimensions for `N = strlen(refdes)` characters:
  - `textLen = N * charWidth + max(0, N - 1) * charSpace + photoWidth`
  - `textHt  = charHeight + photoWidth`
- Selects the **largest** candidate block where `textLen <= availLen` and `textHt <= availHt`.
- **Small-outline fallback**: If even the smallest candidate block exceeds `availLen` or `availHt` (e.g., 0201/0402 passives or large clearance), the tool assigns the **smallest** candidate block, centers it on the outline (when `Center Text` is enabled), and records a non-fatal warning (`clampedCount++`, RefDes listed in diagnostics).

---

## 5. Interactive UI & Workflow (`abc_refdes_tune`)

### Interactive Allegro Command + Options Side Panel
Launching **AB-Consult → Tools → RefDes Tune** (or typing `abc_refdes_tune` in the Command Window) activates an interactive Allegro command (`?cmdType "interactive"`):
- Loads the **RefDes Tune** inline Options panel into Allegro's docked **Options** tab via `axlMiniStatusLoad`.
- Sets the Find filter to **Symbols** and **Text** (restored cleanly on exit).
- Initializes all controls from `"ABC_SETTINGS"` `[refdes_tune]` (or factory defaults if not yet saved).

### Options Panel Controls
| Group | Control | Type | Default |
|---|---|---|---|
| **Mode** | `Rotate Text` | Checkbox | Checked (`t`) |
| | `Center Text` | Checkbox | Checked (`t`) |
| | `Dx mm` / `Dy` | Float inputs (enabled when `Center Text` checked) | `0.00` / `0.00` |
| | `Fit Text` | Checkbox | Checked (`t`) |
| **Rotation** | `Follow angle` / `Longest side` | Radio | `Follow angle` |
| | `Top H` / `Top V` | Dropdowns (enabled when `Longest side`) | `0` / `90` |
| | `Bot H` / `Bot V` | Dropdowns (enabled when `Longest side`) | `0` / `270` |
| **Center / Fit** | `Offset mm` | Float input | `0.00` |
| | `Prefix` | String input | `ASM_AUTO_` |
| | `ID min` / `max` | Integer inputs | `54` / `64` |
| | **Auto Setup** | Button | Populates `min..max` with Consolas-matched `<prefix>00..nn` (`0.10..1.00 mm`) |
| | `Margin %` | Float input (`0..45`) | `15.0` |
| **Batch** | `Side` (`Both` / `Top` / `Bottom`) | Dropdown | `Both` *(applies to Apply to All / batch only)* |
| | `Highlight skipped / verify` | Checkbox | Checked (`t`) *(Red = skipped, Yellow = manual check)* |
| | **Apply to All** | Button | Tunes all eligible placed components matching `Side` in one undoable transaction |
| **Actions** | **Save** | Button | Validates & writes `[refdes_tune]` into `"ABC_SETTINGS"` in memory |
| | **Done** | Button (also RMB → Done) | Exits interactive mode cleanly |

### Canvas Interaction
- **Single-click** any component (symbol or its assembly RefDes text): immediately applies the active Options settings to that component (ignoring `Batch → Side`) and prints a one-line status update to the Command Window.
- **Drag-box** over an area: immediately applies the active Options settings to all enclosed eligible components (ignoring `Batch → Side`) in one undoable transaction and prints a summary (`updated`, `skipped`, `clamped`).
- **Right-click popup**: provides `Done`, `Oops` (reverts last pick/box/Apply-to-All), and `Cancel`.
- Changing any option in the Options panel takes effect immediately for the next click, drag-box, or **Apply to All** press.

---

## 6. Settings Persistence (`ABC_SETTINGS`)

Stored inside the `.brd` `"ABC_SETTINGS"` DB attachment under `[refdes_tune]`:

| Key | Type | Default | Description |
|---|---|---|---|
| `side_filter` | string | `"both"` | `"both"`, `"top"`, or `"bottom"` *(Batch / Apply to All only)* |
| `rotate` | bool | `t` | Enable Rotate Text |
| `center` | bool | `t` | Enable Center Text |
| `fit` | bool | `t` | Enable Fit Text |
| `dx_mm` | float | `0.0` | Board X center offset (mm) |
| `dy_mm` | float | `0.0` | Board Y center offset (mm) |
| `rot_mode` | string | `"sym_angle"` | `"sym_angle"` (`Follow angle`) or `"longest_side"` (`Longest side`) |
| `top_horiz_deg` | int | `0` | Top horizontal angle (`0` or `180`) |
| `top_vert_deg` | int | `90` | Top vertical angle (`90` or `270`) |
| `bot_horiz_deg` | int | `0` | Bottom horizontal angle (`0` or `180`) |
| `bot_vert_deg` | int | `270` | Bottom vertical angle (`90` or `270`) |
| `offset_corr_mm` | float | `0.0` | Local vertical baseline offset correction (mm) |
| `tb_prefix` | string | `"ASM_AUTO_"` | Case-insensitive text block name prefix filter (empty = any name) |
| `tb_min_id` | int | `54` | Minimum candidate text block ID (inclusive) |
| `tb_max_id` | int | `64` | Maximum candidate text block ID (inclusive) |
| `margin_pct` | float | `15.0` | Proportional per-side margin inside assembly outline (`0.0..45.0` %) |
| `highlight_issues` | bool | `t` | Highlight skipped (Red) and manual-check (Yellow) symbols |

Inspectable via **AB-Consult → Developer → Print Settings** (`abc_print_settings`) and resettable via **AB-Consult → Developer → Reset Settings** (`abc_reset_settings`).

---

## 7. CLI `batch` & Programmatic API

### CLI Command (`abc_refdes_tune`)
- `abc_refdes_tune` *(no args)*: launches interactive mode with the Options side panel.
- `abc_refdes_tune batch` *(also accepts `-batch`, `nogui`, `t`, `true`)*: runs `abcRefdesTuneRun(?interactive nil)` on all placed components matching saved `side_filter` using saved `[refdes_tune]` settings (zero UI).
- Unknown or excess arguments: logs an explicit error, records failure in `abcGetLastResult("refdes_tune")`, and returns `nil`.

### Programmatic / Headless API (`abcRefdesTuneRun`)
```skill
abcRefdesTuneRun(
  @key (symbols nil)           ; nil = all placed components, or list of symbol dbids / refdes strings
       (sideFilter nil)        ; "both" | "top" | "bottom" (nil = saved setting)
       (rotate 'saved)         ; t | nil | 'saved
       (center 'saved)         ; t | nil | 'saved
       (fit 'saved)            ; t | nil | 'saved
       (dxMm nil)              ; float in mm (nil = saved)
       (dyMm nil)              ; float in mm (nil = saved)
       (rotMode nil)           ; "longest_side" | "sym_angle" (nil = saved)
       (topHorizDeg nil)       ; 0 | 180 (nil = saved)
       (topVertDeg nil)        ; 90 | 270 (nil = saved)
       (botHorizDeg nil)       ; 0 | 180 (nil = saved)
       (botVertDeg nil)        ; 90 | 270 (nil = saved)
       (offsetCorrMm nil)      ; float in mm (nil = saved)
       (tbPrefix nil)          ; string (nil = saved; "" = no prefix filter)
       (tbMinId nil)           ; int (nil = saved)
       (tbMaxId nil)           ; int (nil = saved)
       (marginPct nil)         ; float 0.0..45.0 % per side (nil = saved)
       (highlightIssues 'saved); t | nil | 'saved
       (interactive nil)       ; nil = headless/console only
)
```
- **Return value**: `t` on success (including warnings such as clamped or skipped symbols); `nil` on missing design, invalid arguments, or zero matching candidate text blocks when `fit` is enabled.
- **Diagnostics**: records `abcGetLastResult("refdes_tune")` (`tool="refdes_tune"`, `ok`, `status`, `outputDir=nil`, `stem=nil`, `generatedFiles=nil`, `warnings`, `errors`, `details` including `processedCount`, `updatedCount`, `skippedCount`, `clampedCount`, `nudgedCount`, `overlapCount`, `highlightedSkippedCount`, `highlightedVerifyCount`, `candidateBlocks`, `skippedRefdes`, `clampedRefdes`, `nudgedRefdes`, `overlapRefdes`).

---

## 8. Verification & Automated Test Plan

- **Static validator**: `python .agents/skills/cadence-skill-23-1/scripts/check_skill.py`
- **Unit & wiring tests (`--unit-only`)**:
  - `TestRefdesTuneWiring`: verifies `ab_consult_init.il` load order, `AB-Consult → Tools → RefDes Tune` menu registration, `specs/refdes_tune.md`, `[refdes_tune]` settings keys, Options panel controls (`GROUP "Center / Fit"`, `GROUP "Batch"`, `auto_setup_btn`, `opt_highlight`, `Save` / `Done`), and `abc_refdes_tune` CLI registration.
- **Live Allegro 23.1 fixture tests (`TestAllegroRefdesTuneFixtures`)**:
  - **Auto Setup**: runs `abcRefdesTuneAutoSetupBlocks(?interactive nil)` and verifies `ASM_AUTO_00..10` (IDs `54..64`, `0.10..1.00 mm`) Consolas-matched metrics (`height`, `width`, `charSpace`, `lineSpace`, `photoWidth`).
  - **Planar face detection & outline-width deduction**: verifies `U20` (4 open lines + Pin-1 circle), `SW1` (body + T-junction levers), `D6` (4 open body lines + T-junction leads), open-path fallback, and `outlineWidth` deduction (`C39`).
  - **Rotate (`longest_side`, `sym_angle`, & horizontal preference)**: verifies orthogonal Top/Bottom angles, custom overrides, in-place visual-center pivot when `center=nil`, non-orthogonal readability (`0°/45°/90°/135°/150°/210°/315°`), horizontal preference on large vertical parts (`C35`, `J6`, `U13`, `SW1` → `0°` at `tb#64`, narrow `D14` → `90°`), and angled component alignment (`C64` → `350°`).
  - **Center & Auto-Nudge**: verifies cap-height optical centering (`xy == obb->center - (H/2)*up`) on Top and Bottom, `dxMm`/`dyMm`/`offsetCorrMm`, and internal-line overlap avoidance on `J16`, `MH1`, and `MH3` while clear-center parts stay untouched.
  - **Fit & Highlighting**: verifies largest fitting `ASM_AUTO_*` block respecting `marginPct`, small-outline clamping (`marginPct=45.0`), decoy block exclusion (`#9`), Red/Yellow `axlCustomColorObject` highlighting (excluding side-filtered symbols), and clearing prior symbol/component highlights.
  - **`FIXED` handling**: verifies RefDes text on a `FIXED` symbol **is** tuned, while a `FIXED` RefDes text object **is** skipped with a warning.
  - **Compatibility with `abc_assembly_check`**: verifies tuned Top/Bottom RefDes labels pass `abcAssemblyCheckRun(?interactive nil)` for Rules #3 (`ASM_*` block name) and #4 (rotation).
  - **Persistence & Idempotency**: verifies `[refdes_tune]` round-trip in `"ABC_SETTINGS"`, `Save` survival across `Oops` / `Cancel`, invalid CLI rejection, and Pass-2 re-run idempotency.

---

## 9. Explicitly Out of Scope (v1)
- Silkscreen (`REF DES/SILKSCREEN_*`) and Place Bound (`PACKAGE GEOMETRY/PLACE_BOUND_*`) layers (may be added as optional presets in a future revision).
- Collision avoidance against vias, pads, or neighboring component outlines outside the component's own `PACKAGE GEOMETRY/ASSEMBLY_*` boundary.
