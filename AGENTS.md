# AB-Consult — Cadence PCB Editor 23.1 SKILL Workspace

Cadence Allegro / OrCAD X PCB Editor **23.1** SKILL package (`abConsultRoot` auto-detects the package directory at load time).

## Final Goal
Build modular standalone PCB Editor output scripts that will ultimately be orchestrated by a **single unified Production Package UI** (`specs/production_package.md`) calling each tool sequentially with shared stem/output settings into a structured output folder (`gerbers/`, `gerbers/z-ctrl/`, `drill/`, `netlist/`, `pnp/`, with PDFs in the output root). Every new tool must preserve the decoupled `*Run` / `?interactive nil` / `?outputDir` / Option A naming / `abcGetLastResult(toolKey)` contracts so it plugs cleanly into the orchestrator.

## Architecture
- `ab_consult_init.il` — Package entry point (loaded from `allegro.ilinit`), auto-detects `abConsultRoot`, registers `abc_reload`, loads `abConsultToolFiles` (`tools/abc_common.il` first) and `ab_consult_menu.il`, and refreshes the menu on `abc_reload` via `abConsultEnsureMenu()`.
- `ab_consult_menu.il` — Registers top-level **AB-Consult** menu via `'menu` trigger (`abConsultMenuTrigger`), skipping Symbol Editor and `-nographic`.
- `config/` — Runtime-editable external tool configurations (e.g. `config/artwork_films.cfg`, overridable per-board via `<brd_dir>/artwork_films.cfg`).
- `tools/abc_common.il` — Shared string/path/env helpers (`_abcGetEnvString` guarding non-string `t`), Option A base-stem normalization/validation, `<brd_dir>/output` isolation (`_abcRunInOutputDir`), CLI `@rest args` parsing, and `abcGetLastResult` diagnostics.
- `tools/abc_<tool>.il` — Individual tools with decoupled headless `*Run` APIs recording `abcGetLastResult(toolKey)`, uniform Option A base-stem naming (`ARTWORK_PREFIX` → `<designName>` fallback; `abcArtworkRun` preserves `ARTWORK_PREFIX` on `nil` and deletes only on `""`), selectable `?outputDir` defaulting to `<brd_dir>/output` (ignoring `ads_sdart`), non-interactive `@rest args` CLI `batch` / `nogui` (`?interactive nil`), and never auto-saving `.brd`.
- `specs/` — Functional specifications; keep `specs/*.md` aligned when implemented tool capabilities change.
- `tests/` — Python output comparator (`compare_pnp.py`), headless Allegro batch runner (`run_batch_tests.py`), and `.brd` + reference fixtures (`tests/fixtures/`).

## Local SPB 23.1 Environment
- **Install root**: `C:\Cadence\SPB_23.1\`
- **PCB Editor binary**: `C:\Cadence\SPB_23.1\tools\bin\allegro.exe`
- **Required headless product flag**: `-product OrCAD_X_Professional_Layout` (`-nographic` without `-product` exits with code `2`: `No licenses available, exiting program.`)
- **Authoritative local docs & examples** (check these before searching the web):
  - `C:\Cadence\SPB_23.1\doc\algroskill\` (AXL SKILL API reference)
  - `C:\Cadence\SPB_23.1\doc\cmug\`, `C:\Cadence\SPB_23.1\doc\cmref\`, `C:\Cadence\SPB_23.1\doc\cmskill\` (Constraint Manager hierarchy, precedence & SKILL APIs)
  - `C:\Cadence\SPB_23.1\doc\acoms\`, `C:\Cadence\SPB_23.1\doc\ncoms\`, `C:\Cadence\SPB_23.1\doc\fcoms\`, `C:\Cadence\SPB_23.1\doc\algroman\`, `C:\Cadence\SPB_23.1\doc\algroncdrill\`, `C:\Cadence\SPB_23.1\doc\algroenvvar\` (CLI, Artwork/NC Control Forms, manufacturing guides & env vars)
  - `C:\Cadence\SPB_23.1\share\pcb\batchhelp\` (authoritative CLI flags for `artwork.txt`, `nctape.txt`, `ncroute.txt`, etc.)
  - `C:\Cadence\SPB_23.1\share\pcb\examples\skill\` (`ui\menu.il`, `form\basic\finline.il`, `form\basic\axlform.il`, `form\basic\axlform.form`)
  - `C:\Cadence\SPB_23.1\share\pcb\text\forms\` (native Allegro form definitions such as `film_control.form`)

## Guardrails
- Never modify or launch Allegro directly against `.brd` files inside `tests/fixtures/` — always copy `.brd` files to `$env:TEMP` first (never into `.gemini/antigravity/brain/...`, where Allegro 23.1 crashes with `0xC0000005`).
- Never edit the user's `allegro.ilinit` outside this workspace unless explicitly asked; give them the `load("<path_to_repo>/ab_consult_init.il")` line instead.
- Keep all production SKILL tools (`tools/abc_*.il`) 100% self-contained in SKILL + native Cadence SPB 23.1 batch binaries (`axlRunBatchDBProgram`); never invoke external runtime utilities (Python, PowerShell, or third-party tools) from `.il` scripts.
- Use the PCB stem (`ARTWORK_PREFIX` → `<designName>`) for bare-board fabrication outputs (Gerbers, NC Drill/Route, IPC-D-356), and a separate editable **PCBA number** stem for assembly deliverables (e.g., `<pcbaStem>_assembly.pdf`).
- After editing `.il` files, run:
  - `python .agents/skills/cadence-skill-23-1/scripts/check_skill.py`
  - `python tests/run_batch_tests.py --timeout 180` (or `python tests/run_batch_tests.py --unit-only` after Python-only edits)

## Workspace Skills
- `cadence-skill-23-1` ([SKILL.md](.agents/skills/cadence-skill-23-1/SKILL.md)) — SPB 23.1 SKILL DB/runtime gotchas, inline modal forms, menus, and static syntax validator.
- `allegro-headless-testing` ([SKILL.md](.agents/skills/allegro-headless-testing/SKILL.md)) — Headless `-nographic` `.scr` runbook, `compare_pnp.py`, `run_batch_tests.py`, and fixture conventions.
