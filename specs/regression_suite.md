# Multi-Board Regression Test Suite — Specification

## 1. Overview
A public, multi-board regression testing architecture for the **AB-Consult** Cadence PCB Editor **23.1** SKILL package. It replaces the single-proprietary-board blind spot with a small matrix of **4 purpose-built, lightweight public `.brd` fixtures** combined with **in-memory SKILL mutations** for negative and edge-case testing.

Design goals:
- **Public-safe & self-contained**: All public `.brd` fixtures are original, minimal designs containing zero proprietary IP and zero copyrighted Cadence sample files, tracked safely in Git under `tests/fixtures_public/`.
- **Coexists with private local boards**: `tests/fixtures/` remains gitignored for proprietary local boards; the runner discovers and executes both suites seamlessly.
- **Real Allegro DB fidelity**: Structural features (Cross-Section stackups, Padstack Editor drills/slots/BBVs, packaged `.psm` footprints, Constraint Manager inheritance) live in real `.brd` files created in PCB Editor.
- **Zero binary bloat for negative tests**: Failure isolation, corrupted states, special-character prefixes, and missing-layer scenarios are injected via in-memory SKILL mutations on temporary copies in `$env:TEMP`.
- **Fast headless execution**: One batched `allegro.exe -nographic` session per fixture runs the full pipeline and writes structured diagnostics for Python verification.

---

## 2. Repository Layout & `.gitignore` Policy

```text
<package_root>\
├── .gitignore                        # Keeps tests/fixtures/* and root *.brd ignored; allows tests/fixtures_public/**
├── specs\
│   └── regression_suite.md           # This specification
└── tests\
    ├── compare_pnp.py                # PnP format & reference comparator
    ├── run_batch_tests.py            # Unit tests + multi-board headless regression runner
    ├── fixtures\                     # GITIGNORED — local proprietary boards (unchanged)
    │   └── README.md
    └── fixtures_public\              # TRACKED IN GIT — public synthetic regression boards
        ├── README.md
        ├── 2L_minimal_mm\
        │   ├── 2L_minimal_mm.brd
        │   ├── manifest.json
        │   └── reference\            # Optional PnP reference files (symbol origin / body center)
        ├── 6L_full_prod_mm\
        │   ├── 6L_full_prod_mm.brd
        │   ├── manifest.json
        │   ├── pnp_overrides.json    # Optional (e.g. mixed-pin connector override)
        │   └── reference\
        ├── 4L_hdi_bbv_mm\
        │   ├── 4L_hdi_bbv_mm.brd
        │   └── manifest.json
        └── 2L_imperial_edge\
            ├── 2L_imperial_edge.brd
            ├── manifest.json
            └── reference\
```

### `.gitignore` Exception
Keep the existing global `*.brd` and `tests/fixtures/*` safety rules intact, and add a narrow tracked exception only for `tests/fixtures_public/`:
```gitignore
!tests/fixtures_public/
!tests/fixtures_public/**
!tests/fixtures_public/**/*.brd
```

---

## 3. Public Fixture Matrix (4 Base `.brd` Designs)

All 4 base boards MUST be **100% Pre-Flight clean** when saved in PCB Editor 23.1:
- `dbdoctor` reports `0` errors
- `0` unplaced components
- `0` unrouted nets / connections
- `0` out-of-date dynamic or degassing shapes
- `0` unwaived DRCs (`drcState == t`; waived DRCs allowed only where explicitly specified)
- Valid `BOARD GEOMETRY/DESIGN_OUTLINE` closed polygon
- No pre-existing `ABC_SETTINGS` attachment (unless a specific fixture tests saved settings)

---

### Fixture 1: `2L_minimal_mm` — Baseline, Fallbacks & Slotless
**Purpose**: Minimal 2-layer metric board verifying clean baseline operation, `<designName>` stem fallback, slotless NC Route warning, zero impedance layers, and single-sided assembly.

| Attribute | Requirement |
|---|---|
| **File name** | `2L_minimal_mm.brd` |
| **Units / Accuracy** | `Millimeters` (2–4 decimal places) |
| **Stackup (2 ETCH layers)** | `TOP` (Conductor), `BOTTOM` (Conductor) |
| **Board Outline** | ~50 × 40 mm rectangle on `BOARD GEOMETRY/DESIGN_OUTLINE`, lower-left at `(0, 0)` |
| **Design Properties** | **No** `ARTWORK_PREFIX` property set |
| **Dynamic Shapes** | None |
| **Constraint Manager** | Default only — **no** `Z*` Physical CSets |
| **Slots / Cutouts** | None (no slot padstacks, no `BOARD GEOMETRY/CUTOUT`, no `BOARD GEOMETRY/NCROUTE_PATH`) |
| **Components (~5, TOP only)** | `R1`, `C1` (SMD 0402/0603 with standard values e.g. `10k`, `100nF`), `J1` (2-pin plated TH header), `FID1` (fiducial with blank value), `MH1` (non-plated mounting hole) |
| **Bottom Side** | Zero components placed on Bottom |
| **Routing** | All pins on `R1`, `C1`, `J1` routed cleanly with through vias if needed (`0` unrouted) |

**Tools & Branches Covered**:
- `preflight`: clean pass on simple board
- `nc_legend`: single through-hole legend (`NCLEGEND-1-2`), no slot legend (`hasSlots = nil`), `default-mm.dlt`
- `impedance_control`: 0 matched CSets → clean `t` with 0 `Z-CTRL_*` subclasses
- `artwork_setup` / `artwork_gen`: 2 etch films (`01_TOP`, `02_BOTTOM`), `<designName>` fallback stem, no `gerbers/z-ctrl/` folder
- `nc_gen`: plated + non-plated `.drl` (`2L_minimal_mm-1-2.drl`, `2L_minimal_mm-1-2-np.drl`), slotless `ncroute` warning (`status = "warn"`, `slotless = t`)
- `ipc356`: clean IPC-D-356A export with 0 audit warnings
- `pnp`: `sm_top` + `th_top` only (empty bottom categories handled cleanly), blank value (`FID1`)
- `assembly_pdf`: 2-page merged PDF (Top populated, Bottom outline-only) or 1-page when `Assembly_bot` omitted

---

### Fixture 2: `6L_full_prod_mm` — Multi-Layer Production, CM Impedance, Slots & Mixed PnP
**Purpose**: Realistic 6-layer production board exercising planes, CM Physical CSet inheritance, plated slots, board cutouts, mixed-pin PnP ambiguity, and waived DRCs.

| Attribute | Requirement |
|---|---|
| **File name** | `6L_full_prod_mm.brd` |
| **Units / Accuracy** | `Millimeters` |
| **Stackup (6 ETCH layers)** | `TOP` (Conductor), `GND1` (Plane), `IN1` (Conductor), `IN2` (Conductor), `PWR1` (Plane), `BOTTOM` (Conductor) |
| **Board Outline & Cutout** | ~80 × 60 mm on `BOARD GEOMETRY/DESIGN_OUTLINE` + 1 internal cutout (~10 × 6 mm) on `BOARD GEOMETRY/CUTOUT` (and/or `BOARD GEOMETRY/NCROUTE_PATH`) |
| **Design Properties** | `ARTWORK_PREFIX` set to `ABC-6L-100_` (trailing `_` tests normalization) |
| **Stackup Figure** | Optional `MANUFACTURING/STACKUP_FIGURE` (cross-section chart) so `Masterdrawing` has real graphics |
| **Dynamic Shapes** | Up-to-date dynamic copper pours on `GND1` (`GND`) and `PWR1` (`VCC_3V3`) |
| **Components (~10–12, TOP + BOTTOM)** | • **Top SMD**: `U1` (e.g. SOIC-8 or QFN-16), `R1`, `R2`, `C1` <br>• **Bottom SMD**: `R3`, `C2` <br>• **Top TH**: `J1` (connector with **plated slot** pins, e.g. barrel jack or USB shell) <br>• **Bottom TH**: `J2` (simple 2-pin TH header on Bottom) <br>• **Mixed-pin (Ambiguous) part**: `J3` (SMD signal pins + TH mounting/shield legs — tests PnP ambiguity detection + `PNP_TYPE` override) <br>• **Mechanical / Special values**: `MECH1` with multi-word value `"M2 STANDOFF 5.80H"`, `FID1` with blank value, `MH1` non-plated hole |
| **Constraint Manager (`Z*` Impedance)** | • Physical CSet `Z50` assigned to a **Physical NetClass** containing 2 routed nets on `TOP` and `IN1` (include at least **1 arc segment** on a routed cline) <br>• **1 additional net inside that same `Z50` NetClass explicitly overridden to `DEFAULT`** at the Net level (verifies CM inheritance precedence!) <br>• Physical CSet `Z90_DIFF` assigned to a **Differential Pair** routed on `TOP` + `IN2` <br>• Physical CSet `Z100` assigned to a **Net Group** or direct **Net** routed on `IN1` <br>• 1 non-matching Physical CSet (e.g. `PWR_20MIL`) on `VCC_3V3` (verifies `^Z[0-9]+` filter excludes it) |
| **Long Net Name (IPC-D-356A)** | At least 1 routed net with a 15–40 character name (e.g. `SPI_SENSOR_DATA_MOSI_3V3`) to exercise `P  NNAME` aliasing in IPC-D-356A |
| **Waived DRC** | 1 intentionally waived DRC (0 unwaived DRCs) so Pre-Flight verifies `waivedCount == 1` still passes |

**Tools & Branches Covered**:
- `preflight`: clean pass with dynamic shapes up-to-date + `waivedCount == 1`
- `nc_legend`: drill legend + separate slot legend (`MANUFACTURING/NCLEGEND-SLOTS-1-6`)
- `impedance_control`: full CM hierarchy (`Net` override > `DiffPair` > `NetGroup` > `NetClass`), `^Z[0-9]+` filter, arc cline copy, multi-layer `Z-CTRL_*` subclasses
- `artwork_setup` / `artwork_gen`: 6 etch films + `Z-CTRL_*` routed to `gerbers/z-ctrl/`, `ARTWORK_PREFIX` normalization
- `nc_gen`: plated/non-plated `.drl` + plated `.rou` (`hasSlots = t`, `routeCount >= 1`)
- `ipc356`: `P  NNAME` aliasing for >14-char net
- `pnp`: all 4 categories (`sm_top`, `sm_bot`, `th_top`, `th_bot`), multi-word value, blank value, mixed-pin ambiguity (fails headlessly without override, passes with `pnp_overrides.json`)
- `assembly_pdf`: 2-page merged PDF with `Assembly_bot` temporarily mirrored and restored

---

### Fixture 3: `4L_hdi_bbv_mm` — Blind / Buried Vias & Multi-Pair Drills
**Purpose**: Exercises multi-layer-pair drilling, multi-chart NC legends, and IPC-D-356 via records on an HDI stackup.

| Attribute | Requirement |
|---|---|
| **File name** | `4L_hdi_bbv_mm.brd` |
| **Units / Accuracy** | `Millimeters` |
| **Stackup (4 ETCH layers)** | `TOP`, `IN1`, `IN2`, `BOTTOM` |
| **Board Outline** | ~50 × 40 mm on `BOARD GEOMETRY/DESIGN_OUTLINE` |
| **Drill / Via Pairs** | • Through vias (`TOP`–`BOTTOM`, e.g. 0.30 mm drill) <br>• Blind vias Top (`TOP`–`IN1`, e.g. 0.15 mm microvia) <br>• Buried vias (`IN1`–`IN2`, e.g. 0.20 mm drill) <br>• Blind vias Bottom (`IN2`–`BOTTOM`, e.g. 0.15 mm microvia) |
| **Components (~5–6, TOP + BOTTOM)** | Small SMD parts (`U1`, `R1`, `R2`, `C1`) + 1 TH header (`J1`), routed across all 4 layers so every via pair is actually used on real nets |

**Tools & Branches Covered**:
- `nc_gen`: 4 separate layer-pair `.drl` files (`1-2`, `2-3`, `3-4`, `1-4`) + `nc_tools_auto.txt`
- `nc_legend`: 4 separate `MANUFACTURING/NCLEGEND-*` subclasses (`1-2`, `2-3`, `3-4`, `1-4`)
- `artwork_setup` / `artwork_gen`: `[NCLegend]` expands all 4 legend subclasses into separate films
- `ipc356`: blind/buried/through via records in `.ipc`

---

### Fixture 4: `2L_imperial_edge` — Imperial Units, Negative Origin, Rotations & Audit Limits
**Purpose**: Catches unit conversion bugs (`mils`), negative coordinates, non-rectangular geometry, arbitrary rotations, symbol-origin vs body-center differences, and IPC-D-356A / PnP field-width limits.

| Attribute | Requirement |
|---|---|
| **File name** | `2L_imperial_edge.brd` |
| **Units / Accuracy** | **`Mils`** (e.g., 2 decimal places) |
| **Origin & Outline** | Origin `(0, 0)` placed near the **center** of the board (~2000 × 1500 mils, spanning roughly `-1000..+1000` X and `-750..+750` Y); **non-rectangular** `DESIGN_OUTLINE` (L-shape or chamfered corner + at least 1 arc edge) |
| **Non-Plated Slot (optional but recommended)** | 1 non-plated slot padstack (e.g. `SLOT1` mechanical alignment slot) to complement `6L_full_prod_mm`'s plated slot |
| **Components (~7–8, TOP + BOTTOM)** | • Components placed in **all 4 quadrants** (positive & negative X/Y) <br>• Rotations covering `0°`, `45°`, `90°`, `135°`, `180°`, `270°`, and a non-cardinal angle like `37.5°` <br>• **Asymmetric footprint** whose **Symbol Origin != Body Center** (e.g., origin on Pin 1 instead of package center) so PnP `symbol` vs `bodyCenter` outputs measurably differ <br>• **Long Footprint name** (>25 chars, e.g. `CONN_HDR_VERT_2X04_P254MM_LONG`) <br>• **Long Padstack name** (>20 chars, e.g. `PAD_SMD_RECT_120X060_LONGNAME`) to trigger cosmetic `ipc356_out.log` padstack warning <br>• **RefDes > 6 chars with 6-char collision**: e.g. `CONN_A1` and `CONN_A2` (both truncate to `CONN_A` in IPC-D-356A → triggers RefDes collision audit warning) <br>• **Pin > 4 chars with 4-char collision** (on one connector): pins named `SHIELD1` and `SHIELD2` (both truncate to `SHIE` → triggers Pin collision audit warning) |

**Tools & Branches Covered**:
- `nc_legend`: imperial template resolution (`default-mil.dlt`) + non-plated slot legend
- `artwork_setup` / `artwork_gen`: `Inches` output units default when board is imperial
- `nc_gen`: metric Excellon conversion from an imperial board + non-plated `.rou`
- `ipc356`: RefDes >6-char collision warning, Pin >4-char collision warning, cosmetic >20-char padstack comment filtering
- `pnp`: negative coordinates, arbitrary rotations, long RefDes/footprint column formatting, `symbol` vs `bodyCenter` coordinate delta
- `assembly_pdf`: non-rectangular outline + negative coordinates centering/scaling (`fit_page` & `scale_factor`)

---

## 4. In-Memory SKILL Mutation Suite (Zero Extra `.brd` Files)

Instead of maintaining fragile "broken" `.brd` files, `run_batch_tests.py` copies a clean public fixture (`2L_minimal_mm.brd` or `6L_full_prod_mm.brd`) to `$env:TEMP` and injects targeted mutations in SKILL before invoking each tool:

| Mutation Category | Mutated Conditions Tested |
|---|---|
| **Pre-Flight Failure Isolation** | Unplaced component, unrouted net, out-of-date dynamic shape, `drcState = nil`, unwaived DRC, missing `DESIGN_OUTLINE` (and legacy `OUTLINE` fallback) |
| **Special-Char Stems & Prefixes** | Empty prefix `""`, dots (`REV1.2.3`), percent (`100%TEST`), trailing `_`/`-`, illegal chars rejected cleanly |
| **Artwork Setup / Gen Edge Cases** | `ARTWORK_PREFIX` preserve (`nil`) vs clear (`""`), per-board `artwork_films.cfg` override, duplicate `[Section]` rejection, rollback on failure, `ads_sdart` isolation |
| **Impedance Control Edge Cases** | Obsolete `Z-CTRL_*` cleanup, partial re-run preserving film membership, sanitized CSet token collision abort |
| **Assembly PDF Edge Cases** | Neither film exists (fail), only `Assembly_top` exists (1-page pass), explicit missing side request (fail), `Assembly_bot` `mirrored` flag restored on both pass and error |
| **Production Package Orchestrator** | `stopOnError = t` vs `nil`, `ABC_SETTINGS` save/reload/reset, relative `output_dir` normalization, full directory tree verification |

---

## 5. Declarative `manifest.json` Schema

Every fixture folder (under `tests/fixtures_public/` or `tests/fixtures/`) may include a `manifest.json` describing its expected invariants:

```json
{
  "description": "Human-readable summary of what this fixture tests",
  "tier": "public",
  "units": "mm",
  "etch_layers": 6,
  "expected_stem": "ABC-6L-100",
  "preflight": {
    "expect_pass": true,
    "waived_drcs": 1
  },
  "impedance": {
    "expected_csets": ["Z50", "Z90_DIFF", "Z100"],
    "excluded_csets": ["PWR_20MIL"],
    "min_subclasses": 3
  },
  "nc": {
    "has_slots": true,
    "expect_route_files": true,
    "min_drill_files": 2,
    "min_legend_layers": 2
  },
  "ipc356": {
    "expect_status": "ok",
    "expect_aliased_nets": true,
    "expect_refdes_collisions": false,
    "expect_pin_collisions": false
  },
  "pnp": {
    "has_reference": true,
    "expect_ambiguous_without_overrides": true,
    "expected_categories": ["sm_top", "sm_bot", "th_top", "th_bot"],
    "expect_body_center_diff": false
  },
  "assembly_pdf": {
    "expected_pages": 2
  }
}
```

### Test Runner CLI (`tests/run_batch_tests.py`)
- `python tests/run_batch_tests.py --unit-only` — Unit, comparator, and static wiring tests (no Allegro needed).
- `python tests/run_batch_tests.py` — Runs unit tests + all discovered fixtures (`tests/fixtures_public/` + `tests/fixtures/` if present) + SKILL-mutated negative suite.
- `python tests/run_batch_tests.py --public-only` — Runs only `tests/fixtures_public/` (reproducible on any machine).
- `python tests/run_batch_tests.py --private-only` — Runs only `tests/fixtures/`.
- `python tests/run_batch_tests.py --fixture <name>` — Runs a single named fixture for fast iteration.
