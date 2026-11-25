---
name: allegro-headless-testing
description: >-
  Use this skill when running headless Cadence PCB Editor 23.1 (allegro.exe
  -nographic) scripts, probing .brd files, adding test fixtures, or running and
  debugging tests/run_batch_tests.py and tests/compare_pnp.py.
---

# Headless Allegro 23.1 Testing & Comparison Runbook

## 1. Headless Allegro CLI Rules (SPB 23.1)

Invoke PCB Editor headlessly with an explicit `-product` flag:

```text
"C:\Cadence\SPB_23.1\tools\bin\allegro.exe" -product OrCAD_X_Professional_Layout -nographic -j <journal.jrl> -s <script.scr> <board_copy.brd>
```

Critical rules observed on this workstation:
1. **`-product OrCAD_X_Professional_Layout` is required with `-nographic`**: Without `-product`, `-nographic` skips the Product Choices dialog and exits with code `2`: `No licenses available, exiting program.`
2. **Always copy `.brd` files to `$env:TEMP`**: Never launch Allegro directly on fixture boards under `tests/fixtures/` so fixtures stay untouched and unlocked, and **never** place `.brd` copies under `.gemini/antigravity/brain/...` (Allegro 23.1 crashes with access violation `0xC0000005` on those paths).
3. **FlexLM license server (`5280@Orcad01`) & sandbox**: Live Allegro tests require network reachability to `5280@Orcad01` (VPN/office network, and `BypassSandbox: true` when running from a network-restricted sandbox; `ERROR (LMF-13096)` / `NameResolutionSucceeded = False` indicates the license server is unreachable).
4. **Always end `.scr` scripts with `exit`**: Omitting `exit` causes `-nographic` sessions to hang indefinitely.
5. **Avoid dirty-DB prompts on `exit`**: If `.scr` commands modify the temp board (e.g., attaching `PNP_TYPE`), call `skill axlSaveDesign(?noConfirm t)` before `exit`.
6. **Avoid `.jrl` echo false-positives**: Allegro echoes executed `.scr` commands verbatim into `.jrl`. Build status markers dynamically (`axlMsgPut("%s %s" "ABC_PNP_STATUS_SYMBOL:" "OK")`) or use `_non_echo_output(stdout, jrl)` so checks only match execution output.
7. **Cleaning `MANUFACTURING/NCLEGEND*` subclasses on temp boards**: Drill legends are stored as `GROUP` objects (`DRILL_LEGEND_*`). Filter `axlSetFindFilter` strictly to `'("NOALL" "TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS")` (omitting `"SYMBOLS"`/`"PINS"`) before `axlAddSelectAll()` + `axlDeleteObject(axlGetSelSet())` + `axlDeleteObject(axlLayerGet(lay))` so fixed board symbols and pins are not touched.
8. **Verifying persisted design properties (`ARTWORK_PREFIX`)**: Call `axlSaveDesign(?noConfirm t)` and verify the property in a fresh reopened Allegro session (or after `axlDBRefreshId(design)`).
9. **Synthetic etch & constraint test setup**: `axlDBCreatePath(r_path "ETCH/TOP" netName)` only attaches to `netName` when touching an existing pin, via, shape, or cline of that net (and requires `axlDBRefreshId(nil)` to refresh cached `branch->children`); `axlDiffPair` requires clean signal nets and rejects power rails such as `3V3` or `GND` (`dbid:removed`).
10. **Headless Visibility pane (`form.vf_vis`) & menu (`axlUIMenuDump`) checks**:
    - Native `form.vf_vis` is instantiated even under `-nographic` (`axlUIWExposeByName("vf_vis")` → `t`). Verify Visibility **Views** dropdown updates in `.scr` via `setwindow form.vf_vis` → `FORM vf_vis colorview_list Film: <name>` → `setwindow pcb` (place **after** `axlSaveDesign(?noConfirm t)` so view switches do not modify saved visibility): a properly removed film logs `\e (...) Value for field is not legal`, a stale ghost entry logs `\t (...) Film not found: <name>`, and a present film logs neither. Note that Allegro appends a trailing space to `\i (...) FORM vf_vis colorview_list Film: <name> ` journal lines, and do not rely on `axlGetVariable("nographic")` (returns `nil`) or `axlUIMenuFind(nil -1) == 0` (`0` is a valid 0-based menu handle on success; failure returns `nil`).
    - Verify menu insertion and reload idempotency in `-nographic` by calling `abConsultInsertMenu()` twice and inspecting `axlUIMenuDump("<file>.men")` (`POPUP "AB-Consult"` appears once with `"Output"` and all 7 commands).
11. **Inspecting native batch invocations**: Run `set wait_debug` in a `.scr` script to print exact `cmd= ...` lines Allegro passes to `artwork`, `nctape`, `ncroute`, etc., and check `C:\Cadence\SPB_23.1\share\pcb\batchhelp\` for authoritative CLI flags.
12. **Synthetic unplaced parts & out-of-date dynamic shapes**: Clear `"FIXED"` on both `comp` and `comp->symbol` (`axlDBDeleteProp`) before `axlDeleteObject(comp->symbol)` + `axlDBRefreshId(comp)` to reliably unplace a component. To mark a dynamic shape out of date, call `axlDBControl('dynamicFillMode nil)` and create a copper rectangle (`axlDBCreateRectangle(..., t, "ETCH/<sublayer>", nil)`) inside an existing `axlDBGetShapes("BOUNDARY")` shape bbox, then assert `axlDBDynamicShapes(nil) > 0`.
13. **Gerber RS274X & metric Excellon test assertions**: Cadence `artwork` emits format and units in a combined block (`%FSLAX35Y35*MOMM*%`, not separate `%MOMM*%` lines). `nctape` exits with status `2` if `INTEGER-PLACES` cannot represent the board's max metric coordinate (e.g., `2.4` overflows `120 mm`; test custom metric formats with `INTEGER-PLACES >= 3`, such as `4.3`).
14. **Windows transient cleanup locks**: Occasionally `tmp_mgr.cleanup()` in `run_batch_tests.py` can hit `PermissionError` (`WinError 32` / `WinError 5`) right after `allegro.exe` exits due to brief OS/lock-file retention; re-run the single test with `python -m unittest tests.run_batch_tests.<TestClass>.<method>`.
15. **PowerShell waiting on `allegro.exe`**: In ad-hoc PowerShell probes, `allegro.exe` is a GUI-subsystem binary so `& allegro.exe` returns immediately without waiting; invoke with `Start-Process -FilePath ... -ArgumentList ... -Wait -NoNewWindow -PassThru`.
16. **Fast bulk deletion for synthetic zero-hole boards**: Disable dynamic shape fill (`axlDBControl('dynamicFillMode nil)`) before bulk-deleting symbols/vias, and delete in a single `axlDeleteObject(axlGetSelSet())` call rather than calling `axlDeleteObject` inside a per-symbol loop (which triggers repeated shape repours and can exceed the 120s timeout).
17. **Assert zero form-field warnings**: When testing scripted native forms (`FORM <form> ...`), assert `"Form field label not found"` and `"Value for field is not legal"` are absent from `_non_echo_output(stdout, jrl)`.
18. **IPC-D-356(A) fixture testing**: `_abcRunInOutputDir` preserves user `pcbenv/env` settings such as `ipc356_nomechpin_warnings`, so drill-less mechanical pin warning counts (`mechPinSkippedCount`) can legitimately be `0` in live runs even when standalone `ipc356_out.exe` logs them. To synthesize RefDes > 6-char truncation/collision fixtures cleanly, clear `"FIXED"` on `comp` and `comp->symbol` and call `axlRenameRefdes(comp newName)` followed by `axlDBRefreshId(nil)`.

---

## 2. Running Tests

`tests/run_batch_tests.py` runs all AB-Consult tool & integration suites (`44` tests total: `22` pure-Python `--unit-only` checks and `22` live headless Allegro 23.1 tests): Pick n Place (`TestComparePnp`, `TestPnpWiring`, `TestAllegroFixtures`), Shared Infra & Menu (`TestCommonWiring`, `TestRunnerCli`), Artwork Setup (`TestArtworkConfig`, `TestAllegroArtworkFixtures`), Impedance Control (`TestImpedanceControlWiring`, `TestAllegroImpedanceControlFixtures`), Artwork Generator (`TestArtworkGeneratorWiring`, `TestAllegroArtworkGeneratorFixtures`), Drill / Route Generator (`TestNcGeneratorWiring`, `TestAllegroNcGeneratorFixtures`), Drill / Route Legend (`TestNcLegendWiring`, `TestAllegroNcLegendFixtures`), IPC-D-356A Netlist (`TestIpc356Wiring`, `TestAllegroIpc356Fixtures`), Assembly PDF (`TestAssemblyPdfWiring`, `TestAllegroAssemblyPdfFixtures`), and R2–R4 Cross-Tool Integration (`TestAllegroR2R4Integration`).

### Fast Python Unit Tests (No License Required)
```powershell
python tests/run_batch_tests.py --unit-only
```

### Full Suite (Unit Tests + Live Headless Allegro 23.1)
```powershell
python tests/run_batch_tests.py --timeout 180
```

### Single Live Test Method
```powershell
python -m unittest tests.run_batch_tests.<TestClass>.<method_name>
```

Supported flags:
- `--fixture <name>` — run only one fixture folder under `tests/fixtures/`
- `--allegro <path>` — override `allegro.exe` (falls back to `ALLEGRO_EXE`, `C:\Cadence\SPB_23.1\tools\bin\allegro.exe`, or `PATH`)
- `--product <tier>` — override `-product` tier (falls back to `ALLEGRO_PRODUCT`, defaults to `OrCAD_X_Professional_Layout`)
- `--orcad` — pass `-orcad` instead of `-product`
- `--keep-temp` — preserve temporary working directories after test completion
- `--timeout <seconds>` — per-invocation timeout (default `120`; recommend `180` for multi-run integration tests)

### Standalone Output Comparator
```powershell
python tests/compare_pnp.py <reference_dir> <new_dir> [--design <prefix>] [--stem <stem>] [--tolerance 0.001] [--skip-format-check]
```

What `compare_pnp.py` checks:
- Exact file-set match across `_sm_top.txt`, `_sm_bot.txt`, `_th_top.txt`, `_th_bot.txt` (supporting decoupled `--stem` file prefix vs `--design` header check, auto-detecting when omitted) and flagging unexpected/stale `.txt`/`.TXT` files (case-insensitive, allowing `nc_tools_auto.txt` / `ncroutebits_auto.txt`).
- Format check on new outputs (unless `--skip-format-check`): strict Windows CRLF (`\r\n`, rejecting `\n` and `\r\r\n`, enforcing trailing CRLF on non-empty files), 75-char `*` and `-` borders, standardized header lines (`* Design name is: "<design>"`), no trailing blank lines or footers.
- Order-independent row match by `REFDES`: duplicate, missing, extra, and misclassified `REFDES`, numeric tolerance on `X`/`Y`/`ROT` (default `0.001`), exact `FOOTPRINT` and `VALUE` (using `split(None, 5)` to preserve spaces in `VALUE` and handle empty `VALUE`).

---

## 3. Fixture Layout & Local Baseline Notes

All contents under `tests/fixtures/` (except `tests/fixtures/README.md`) are gitignored so proprietary board names, `.brd` binaries, overrides, and placement reference tables stay local.

Place each local fixture in `tests/fixtures/<case_name>/`:
- `<board>.brd` — single board file
- `reference/` — either legacy `*_sm_top.txt`/... directly inside `reference/`, or mode subfolders `reference/symbol origin/` and/or `reference/body center/`
- `pnp_overrides.json` *(optional)*:
  ```json
  {
    "by_footprint": {
      "CONN_MIXED_FP": "TH",
      "MECH_STANDOFF_FP": "SM"
    },
    "by_refdes": {},
    "expect_ambiguous_without_overrides": true
  }
  ```

When `expect_ambiguous_without_overrides` is `true`, `run_batch_tests.py` also runs a clean board copy without overrides and verifies `abcPnpRun(?interactive nil)` returns `nil` and writes zero `.txt` files.

### Local Fixture Baseline Characteristics
- **Mixed components**: includes SMD, PTH, `SMD + PTH` ambiguous connectors (overridden to `TH` in `pnp_overrides.json`, triggering the negative ambiguity check when overrides are omitted), PTH mechanical standoffs (overridden to `SM` to match `sm_bot`), and fiducials/labels (`sym->type == "MECHANICAL"` with non-nil `comp->symbol`).
- **Legacy reference formatting**: legacy `*_th_top.txt` reference files use `* Data units = millimeters` on line 9 while `*_sm_top.txt` / `*_sm_bot.txt` use `* Data units = millimeters and Data are space separated`. `compare_pnp.py` parses reference rows after the 75-dash divider and enforces the standardized header on new outputs.
- **Artwork baseline**: multi-layer ETCH stackup, `NCLEGEND*` drill legend subclasses, legacy impedance subclasses with zero `MANUFACTURING/Z-CTRL_*` subclasses initially (exercising strict `Z-CTRL_` prefix filtering), pre-existing board `ARTWORK_PREFIX` property, and missing optional assembly/paste subclasses (exercising missing-subclass omission).
- **Impedance control baseline**: multiple Physical CSets matching `^Z[0-9]+` (plus spacing-only NetClasses that must be skipped), inherited through `NET_GROUP` / `DIFF_PAIR` / `XNET` hierarchy, producing `MANUFACTURING/Z-CTRL_*` subclasses on the routed ETCH layers.
- **Artwork generator baseline**: dynamic/degas shapes up to date and zero unplaced components, out-of-date DRCs (`drcState == nil`) with both unwaived and waived DRCs, and `FIXED`-flagged components/symbols.
- **NC drill / route baseline**: produces plated and non-plated `.drl` files, plated `.rou` slot outputs, `nc_tools_auto.txt`, and `ncroutebits_auto.txt` under `<brd_dir>/output/`.
- **IPC-D-356(A) baseline**: includes 6 nets > 14 chars (producing `P  NNAMEm0000`..`m0005` under `-A` and `C  NNAMEm0000`..`m0005` under legacy 356) and 6 padstacks > 20 chars (triggering cosmetic header-comment length warnings in `ipc356_out.log`).
