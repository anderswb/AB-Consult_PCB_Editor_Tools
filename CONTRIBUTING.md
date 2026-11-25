# Contributing & Developer Guide

This document covers the internal architecture, shared SKILL contracts, testing workflow, and guidelines for adding new tools to **AB-Consult PCB Editor Tools** (targeted for Cadence Allegro / OrCAD X PCB Editor **23.1 and up**).

---

## Repository Layout

```text
.
├── ab_consult_init.il          # Package entry point (auto-detects abConsultRoot + abc_reload)
├── ab_consult_menu.il          # Registers top-level "AB-Consult" menu (Output / Tools / Developer)
├── config/
│   └── artwork_films.cfg       # Default Artwork film & class/subclass mapping
├── specs/                      # Functional specifications for every tool & the orchestrator
├── tools/
│   ├── abc_common.il           # Shared helpers, ABC_SETTINGS persistence, naming, outputDir & diagnostics
│   └── abc_<tool>.il           # Standalone tools + unified Production Package orchestrator
└── tests/
    ├── compare_pnp.py          # PnP format validator & order-independent comparator
    ├── run_batch_tests.py      # Python unit tests + headless Allegro batch fixture runner
    └── fixtures/               # Local gitignored .brd fixtures (see tests/fixtures/README.md)
```

---

## Development Workflow

After loading `ab_consult_init.il` from your `allegro.ilinit`, you can hot-reload all package `.il` files inside an open PCB Editor session without restarting:

```text
abc_reload
```

`abConsultLoadAll()` loads `tools/abc_common.il` first, followed by every file in `abConsultToolFiles` and `ab_consult_menu.il`, returning `t` only when every file exists and loads cleanly. Menu registration skips Symbol Editor and `-nographic` sessions cleanly and prevents duplicate menus on reload.

---

## Cross-Cutting Tool Contracts

All tools under `tools/abc_*.il` are **100% self-contained in SKILL + native Cadence batch binaries** (`axlRunBatchDBProgram`) — never shell out to Python, PowerShell, or external tools from `.il` scripts, and never auto-save the `.brd`.

1. **Uniform File Naming & Stem Normalization**:
   - Base stem resolution when `?prefix` is omitted (`nil`): saved `ABC_SETTINGS` → board `ARTWORK_PREFIX` (for fab tools) → `_abcGetDesignName()` fallback (or empty prefix `""` where supported).
   - Trailing `_` and `-` separators are normalized off the stem (`_abcNormalizeBaseStem`) to prevent doubled separators (`__`).
   - Illegal filename characters (`"`, `/`, `\`, `:`, `*`, `?`, `<`, `>`, `|`, control chars) are rejected upfront with an explicit error and `nil` return.
   - Dots (`.`) and percent signs (`%`) in stems are protected when invoking native batch tools (`artwork`, `nctape`, `ncroute`, `ipc356_out`, `pdf_out`).

2. **Selectable Output Directory (`<brd_dir>/output` Default)**:
   - Output-producing tools expose an output directory selector in their modal UI, `*Run(?outputDir ...)` API, and CLI `batch` command.
   - Relative paths are stored in `ABC_SETTINGS` relative to `<brd_dir>` (default `"output"`), always ignoring `ads_sdart` in `pcbenv/env`.
   - Batch executables run inside `_abcRunInOutputDir` using a temporary `$TEMP` `pcbenv/env` (`unset ads_sdart`) and `changeWorkingDir(outDir)` wrapped in `unwindProtect`.

3. **In-`.brd` Settings Persistence (`ABC_SETTINGS`) & 3-Button Modal Dialogs**:
   - Settings are persisted in the board database attachment `"ABC_SETTINGS"` via helpers in `tools/abc_common.il` (no external sidecar files).
   - Modal dialogs follow the 3-button standard: **Cancel**, **Save** (writes `ABC_SETTINGS` in memory without running), and **Save & Run**.
   - See [specs/production_package.md](specs/production_package.md) for the full `ABC_SETTINGS` schema.

4. **Non-Interactive CLI (`batch` / `nogui`)**:
   - Every tool command accepts `@rest args`: `abc_<tool> batch|nogui|t [...]` executes with `?interactive nil` (zero modal dialogs). Pass `"-"` to keep a positional argument at its default or `""` for an explicit empty prefix.
   - Unknown flags or excess arguments fail cleanly with `nil`.

5. **Structured Last-Run Diagnostics (`abcGetLastResult(toolKey)`)**:
   - Every `*Run` API returns `t` or `nil` and records a DPL accessible via `abcGetLastResult(toolKey)` containing:
     `'tool`, `'ok`, `'status` (`"ok"`, `"warn"`, `"error"`), `'outputDir`, `'stem`, `'generatedFiles`, `'warnings`, `'errors`, and `'details`.

---

## Testing & Validation

```powershell
# Fast Python unit & wiring tests (no Allegro license needed)
python tests/run_batch_tests.py --unit-only

# Static SKILL parentheses & inline-form syntax validator
python .agents/skills/cadence-skill-23-1/scripts/check_skill.py

# Full unit + live headless Allegro 23.1+ fixture suite
python tests/run_batch_tests.py --timeout 180

# Standalone Pick n Place directory comparator
python tests/compare_pnp.py <reference_dir> <new_dir> [--design <design>] [--stem <stem>]
```

See [tests/fixtures/README.md](tests/fixtures/README.md) for setting up local `.brd` test fixtures.

---

## Adding a New Tool

1. Create `tools/abc_<tool_name>.il` reusing helpers from `tools/abc_common.il`, with a decoupled `abc<Tool>Run(...)` API (recording `abcGetLastResult`) and an `@rest args` `axlCmdRegister(...)` interactive/batch command.
2. Add `"tools/abc_<tool_name>.il"` to `abConsultToolFiles` in [ab_consult_init.il](ab_consult_init.il) (after `tools/abc_common.il`).
3. Register the menu entry in [ab_consult_menu.il](ab_consult_menu.il).
4. Add a specification in `specs/<tool_name>.md`, wire up unit/integration tests in `tests/run_batch_tests.py`, and verify with `abc_reload` in PCB Editor.
