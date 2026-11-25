# Impedance Control Layers — Specification

## 1. Overview
A Cadence PCB Editor (Allegro / OrCAD X) **23.1** SKILL tool that scans all nets in the active board and generates non-conductor `MANUFACTURING/Z-CTRL_*` subclasses containing geometry copies of routed clines on nets whose effective applied **Physical Constraint Set (`PHYSICAL_CONSTRAINT_SET`)** matches `^Z[0-9]+`, ready for downstream Gerber export for PCB fabrication.

This tool is part of the **AB-Consult** SKILL package (auto-detecting its package root directory via `abConsultRoot` and sharing common helpers from `tools/abc_common.il`).

- **No UI**: One-click execution directly from the PCB Editor menu or command line (`abc_impedance_control` or `abc_impedance_control batch` / `nogui`) without dialogs or modal popups.
- **Subclasses only & Partial Re-Run Safe**: Updates `MANUFACTURING/Z-CTRL_*` subclasses in place without modifying Artwork Setup (`config/artwork_films.cfg`), Film Control records, or General Parameters, and without auto-saving the `.brd` file. Existing `Z-CTRL_*` Artwork Films retain their `MANUFACTURING/Z-CTRL_*` layer membership across partial re-runs of `abcImpedanceControlRun()`.

---

## 2. Package Structure & Menu Integration

### Package Layout
```text
<package_root>\
├── ab_consult_init.il              # Entry point; loads tools/abc_common.il first
├── ab_consult_menu.il              # Adds "Impedance Control" under AB-Consult -> Output
├── config\
│   └── artwork_films.cfg           # Editable Artwork film & class/subclass mapping
├── specs\
│   ├── pick_n_place.md
│   ├── artwork_setup.md
│   ├── impedance_control.md        # This specification
│   ├── artwork_generator.md
│   └── nc_drill_route.md
├── tests\
│   ├── compare_pnp.py
│   └── run_batch_tests.py          # Unit tests + headless Allegro batch fixture tests
└── tools\
    ├── abc_common.il               # Shared helpers, Option A naming, state guards & diagnostics
    ├── abc_pnp_export.il
    ├── abc_artwork_setup.il
    ├── abc_impedance_control.il    # Impedance Control tool (abcImpedanceControlRun + abc_impedance_control)
    ├── abc_artwork_gen.il
    └── abc_nc_gen.il
```

### PCB Editor Menu Placement & Reload
- Registered under **AB-Consult → Output → Impedance Control** (`abc_impedance_control`), skipping Symbol Editor and `-nographic`.
- Reloaded with `abc_reload` alongside all package files.

---

## 3. Physical CSet Discovery & Inheritance Resolution

### Net Traversal & Inheritance Precedence
1. **Source**: Iterates all real nets in `axlDBGetDesign()->nets` (`objType == "net"` with non-empty `net->name`).
2. **Effective Physical CSet Resolution**: Resolves each net's applied `PHYSICAL_CONSTRAINT_SET` property following Constraint Manager object inheritance precedence (most specific wins, stopping on the first explicit non-empty assignment — including an explicit `"DEFAULT"` override):
   1. **Net** (`net->prop->PHYSICAL_CONSTRAINT_SET`)
   2. **XNet** (multi-net XNet ancestor)
   3. **Differential Pair** (`DIFF_PAIR` ancestor, including `xnet->diffpair` hops)
   4. **Bus** (`BUS` ancestor, including `net->bus` / `xnet->bus` hops)
   5. **Net Group** (`NET_GROUP` ancestors, innermost → outermost)
   6. **Physical NetClass** (`NETCLASS` ancestor with `nc->physical` non-nil, plus `axlNetClassGet(net 'physical t)` fallback)
   7. Otherwise implicit `DEFAULT` (excluded)
3. **Scope Boundaries**: Only Physical CSets matching case-sensitive `^Z[0-9]+` are selected (Spacing CSets, Regions, and non-matching NetClass names are ignored).
4. **Ordering**: Matched Physical CSets are sorted naturally ascending via `_abcSortNat` (`tools/abc_common.il`).

---

## 4. Stackup Layer Numbering & Subclass Naming

- Queries etch stackup order via `_abcGetEtchLayers()` (`axlGetParam("paramLayerGroup:ETCH")->groupMembers`, fallback `axlSubclassRoute()`).
- Assigns 1-based zero-padded stackup indices (`L01`, `L02`, ..., `L08`, ...).
- Target subclass: `MANUFACTURING/Z-CTRL_<CSET_NAME>_L<NN>`.
- **Sanitization & Collision Safety**: Uppercases `<CSET_NAME>` and maps characters outside `[A-Z0-9_-]` to `_`. Computes the full target plan (`targetPlan` / `targetSubSet`) **before modifying any existing layer**; if two distinct matched CSets collide onto the same sanitized token, logs an error and aborts cleanly with `nil` before touching existing subclasses.
- **Empty Layer Handling**: Layers with zero clines for a matched CSet are omitted from `targetPlan`.

---

## 5. Partial Re-Run Safety, Cleanup & Visibility Handling

### Non-Destructive In-Place Update (`axlDeleteByLayer`)
To ensure partial re-runs (`abcImpedanceControlRun()` followed by `abcArtworkGenRun()` without re-running `abcArtworkRun()`) never strip `MANUFACTURING/Z-CTRL_*` from existing `Z-CTRL_*` Artwork Films:
1. **Plan First**: Computes `targetPlan` and `targetSubSet` before touching existing `Z-CTRL_*` subclasses.
2. **Update Target Subclasses In Place**: Inside `_abcWithSavedState` (`unwindProtect`):
   - If `MANUFACTURING/Z-CTRL_<CSET>_L<NN>` already exists, clears its existing geometry in place via `axlDeleteByLayer(targetLayer 'fixed)` + `_abcZCtrlForceSelectDeleteLayer(targetLayer)` (preserving `axlGetParam("artwork:<film>")->groupMembers` intact) and repopulates fresh clines.
   - If it does not exist yet, creates it via `axlLayerCreateNonConductor(targetLayer)` and populates clines.
3. **Remove Obsolete Subclasses Only**:
   - Iterates existing `MANUFACTURING/Z-CTRL_*` subclasses **not** in `targetSubSet`.
   - Clears geometry and deletes the subclass via `axlDeleteObject(axlLayerGet(fullLayer))`.
   - **Artwork-Referenced Safeguard**: If an existing Artwork Film prevents deletion of an obsolete subclass, leaves the cleared empty subclass in place and records a warning (`undeletableLayers`) without failing.
4. **Non-Interference**: Unrelated `MANUFACTURING/*` subclasses (`NCLEGEND*`, `STACKUP_FIGURE`) and existing Artwork Film Control records are never modified or deleted.

### Canvas Visibility & Find-Filter Restoration
- `_abcWithSavedState` (`unwindProtect`) captures and restores both `axlVisibleGet()` (via `_abcSanitizeVisList`) and find-filter settings (`axlGetFindFilter(nil)` / `axlGetFindFilter(t)`), even on error.
- Explicitly sets every created or retained `MANUFACTURING/Z-CTRL_*` subclass **OFF (hidden)** via `axlVisibleLayer(layerName nil)` and calls `axlVisibleUpdate(t)`.

---

## 6. Cline Selection & Geometry Copy Rules

- Walks `net->branches` → `branch->children`, selecting `objType == "path"` with `isEtch == t` on `ETCH/*` layers (excluding pins, vias, shapes, tees, non-etch lines), deduplicated per `(csetName, layerIdx)`.
- Copies geometry via `axlDB2Path(cline)` → `axlDBCreatePath(r_path targetLayer 'line)`, preserving vertex coordinates, straight/arc segments, and per-segment widths with zero electrical connectivity (`isEtch == nil`).

---

## 7. Command, Programmatic API & Diagnostics

### Interactive / CLI Command (`abc_impedance_control`)
- Registered via `axlCmdRegister("abc_impedance_control" 'abcImpedanceControlCmd ?cmdType "general")`.
- `abcImpedanceControlCmd(@rest args)`:
  - No args or `batch` / `-batch` / `nogui` / `t` / `true`: runs `abcImpedanceControlRun()` with zero modal UI or arg-count errors.
  - Unknown arguments or excess arguments: logs an explicit error, records failure in `abcGetLastResult("impedance_control")`, and returns `nil`.

### Programmatic / Headless API (`abcImpedanceControlRun`)
```skill
abcImpedanceControlRun()
```
- Refreshes session cache (`axlDBRefreshId(nil)`), never opens modal dialogs, and never auto-saves `.brd`.
- **Return value**: `t` on completion (including when 0 `^Z[0-9]+` CSets match after obsolete cleanup); `nil` on missing design, missing ETCH stackup, token collision, or layer/copy failure.
- **Diagnostics**: records `abcGetLastResult("impedance_control")` (`tool="impedance_control"`, `ok`, `status`, `outputDir=nil`, `stem=nil`, `generatedFiles=nil`, `warnings`, `errors`, `details` including `'matchedCsets`, `'createdSubclasses`, `'totalClinesCopied`, `'deletedLayers`, `'undeletableLayers`).

---

## 8. Verification & Automated Test Suite

- **Static validator**: `python .agents/skills/cadence-skill-23-1/scripts/check_skill.py`
- **Unit tests (`--unit-only`)**: `TestImpedanceControlWiring`, `TestCommonWiring`.
- **Live Allegro 23.1 tests**:
  - `TestAllegroImpedanceControlFixtures`: Physical CSet matching/filtering, inheritance precedence (`Net` → `XNet` → `DIFF_PAIR` → `BUS` → `NET_GROUP` → `NETCLASS`), stackup numbering, arc/width geometry fidelity, visibility/find-filter preservation, and obsolete cleanup.
  - `TestAllegroR2R4Integration`: partial re-run (`ImpedanceControl` → `ArtworkSetup` → net/CSet edit → `ImpedanceControl` → `ArtworkGen`) verifying `Z-CTRL_*` Artwork Film membership preservation, obsolete film-referenced warning, 0 matching CSets, CLI `batch`/`nogui`, and `abcGetLastResult("impedance_control")`.
