# AB-Consult PCB Editor Tools

Modular SKILL automation suite for **Cadence Allegro / OrCAD X PCB Editor (23.1 and up)**. Generate complete fabrication and assembly release packages in one click — or run any verification, board-prep, or export tool standalone.

- **100% Native SKILL** — zero external runtime dependencies; relies solely on Cadence SKILL and native PCB Editor batch utilities.
- **One-Click Production Package** — runs pre-flight checks, board prep, and all manufacturing/assembly outputs into a clean, repeatable folder layout.
- **In-`.brd` Settings (`ABC_SETTINGS`)** — tool settings are stored inside the board database itself (no sidecar files, and `.brd` is never auto-saved).
- **GUI, CLI & Programmatic API** — every tool works from the **AB-Consult** menu, headlessly via `batch` / `nogui`, or from SKILL scripts.

---

## Requirements

- **Cadence Allegro / OrCAD X PCB Editor 23.1 or newer** (`23.1+`).

---

## Installation

1. Clone this repository to a local folder:
   ```bash
   git clone https://github.com/anderswb/AB-Consult_PCB_Editor_Tools.git
   ```
2. Add one line to your `allegro.ilinit` file (adjust the path to match your local clone):
   ```skill
   load("<path_to_repo>/ab_consult_init.il")
   ```
3. Launch PCB Editor (or run `abc_reload` in an open session). The **AB-Consult** menu is added automatically before **Help**.

---

## Tools

Every tool is documented in detail in its specification under [`specs/`](specs/).

### `AB-Consult → Output`

| Tool | Command | Description | Spec |
|---|---|---|---|
| **Production Package...** | `abc_production_package` | Unified orchestrator running selected prep & export steps into one structured release folder | [production_package.md](specs/production_package.md) |
| **Pre-Flight Check** | `abc_preflight` | Read-only 6-point check (`dbdoctor`, shapes, unplaced, unrouted, DRCs, outline) | [preflight.md](specs/preflight.md) |
| **Prepare Drill / Route Legend** | `abc_nc_legend` | Creates or updates standardized NC drill/route legends in place | [nc_legend.md](specs/nc_legend.md) |
| **Prepare Impedance Control Layers** | `abc_impedance_control` | Copies impedance-controlled clines (`^Z[0-9]+` Physical CSets) onto `MANUFACTURING/Z-CTRL_*` | [impedance_control.md](specs/impedance_control.md) |
| **Prepare Artwork Setup...** | `abc_artwork_setup` | Configures RS274X Gerber parameters and Film Control records from `artwork_films.cfg` | [artwork_setup.md](specs/artwork_setup.md) |
| **Generate Artwork (Gerbers)...** | `abc_artwork_gen` | Pre-flight validated Gerber RS274X export with `Z-CTRL_*` subfolder routing | [artwork_generator.md](specs/artwork_generator.md) |
| **Generate Drill / Route...** | `abc_nc_gen` | Standardized metric Enhanced Excellon drill (`.drl`) and route (`.rou`) export | [nc_drill_route.md](specs/nc_drill_route.md) |
| **Generate IPC-D-356A Netlist...** | `abc_ipc356_gen` | IPC-D-356A test netlist export with long-name truncation audit | [ipc356.md](specs/ipc356.md) |
| **Generate Pick n Place...** | `abc_pnp_export` | Split SM/TH top & bottom placement files with interactive footprint classification | [pick_n_place.md](specs/pick_n_place.md) |
| **Generate Assembly Drawing PDF...** | `abc_assembly_pdf` | Multi-page Top + mirrored Bottom assembly drawing PDF export | [assembly_pdf.md](specs/assembly_pdf.md) |

### `AB-Consult → Tools`

| Tool | Command | Description | Spec |
|---|---|---|---|
| **Assembly Drawing Check** | `abc_assembly_check` | Verifies assembly outlines, text, and refdes readability with a clickable HTML report | [assembly_check.md](specs/assembly_check.md) |

### `AB-Consult → Developer`

| Command | Description |
|---|---|
| `abc_print_settings` | View the current board's saved `ABC_SETTINGS` attachment |
| `abc_reset_settings` | Delete `ABC_SETTINGS` from the open board to restore defaults |
| `abc_reload` | Hot-reload all package `.il` files and refresh the menu without restarting PCB Editor |

---

## Production Package Output Layout

Running **Production Package** outputs bare-board fabrication files using **PCB SN** and assembly deliverables using **PCBA SN** (default `<brd_dir>/output`):

```text
<outputDir>/
├── <pcbaPrefix>_assembly.pdf
├── gerbers/
│   ├── art_param.txt
│   ├── <pcbPrefix>_<film>.art
│   └── z-ctrl/                         # created only when Z-CTRL_* films exist
│       └── <pcbPrefix>_Z-CTRL_*.art
├── drill/
│   ├── nc_param.txt
│   ├── <pcbPrefix>-<l1>-<l2>.drl       # + -np.drl, nc_tools_auto.txt
│   └── <pcbPrefix>_<l1>-<l2>_plated.rou
├── netlist/
│   └── <pcbPrefix>.ipc
└── pnp/
    ├── <pcbaPrefix>_sm_top.txt
    ├── <pcbaPrefix>_sm_bot.txt
    ├── <pcbaPrefix>_th_top.txt
    └── <pcbaPrefix>_th_bot.txt
```

*(Leaving **PCB SN** or **PCBA SN** blank produces clean, separator-free filenames.)*

---

## Configuration & Headless CLI

- **Artwork Film Mapping**: Edit [`config/artwork_films.cfg`](config/artwork_films.cfg) globally, or place an `artwork_films.cfg` alongside a `.brd` file to override it per board.
- **Headless / Batch Mode**: Every tool supports non-interactive execution from the PCB Editor command line (zero modal dialogs):
  ```text
  abc_production_package batch [<outputDir> [<pcbSn> [<pcbaSn>]]]
  abc_pnp_export batch [<outputDir> [<prefix>]]
  ```
  See the individual tool specs in [`specs/`](specs/) for full CLI syntax and programmatic `*Run(...)` SKILL APIs.

---

## Development & Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for the repository architecture, shared SKILL contracts, automated test suite, and guide for adding new tools.

---

## License

Licensed under the [Apache License 2.0](LICENSE) — Copyright 2026 Anders Brandt ([A. Brandt Consult](https://abrandtconsult.dk)). See [NOTICE](NOTICE) for attribution details.
