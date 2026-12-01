# Microchip Libero SoC Git-Friendly Build Framework (`LiberoScripts` v2.6)

A modular, Git-first Tcl automation framework for **Microchip Libero SoC** (PolarFire, PolarFire SoC, SmartFusion2, IGLOO2, RTG4). It decouples human-authored design sources (`src/`) from disposable Libero `.prjx` build databases (`build/`) so teams can put FPGA/SoC designs under clean Git configuration control.

## Table of Contents

1. [Rationale: Why This Framework Exists](#1-rationale-why-this-framework-exists)
2. [Workspace Layout](#2-workspace-layout)
3. [Step-by-Step Workflow: Putting a Project Under Configuration Control](#3-step-by-step-workflow-putting-a-project-under-configuration-control)
4. [Configuration Reference (`src/BuildCfg.tcl`)](#4-configuration-reference-srcbuildcfgtcl)
5. [CLI Arguments & Partial Re-Runs](#5-cli-arguments--partial-re-runs)
6. [Framework Architecture](#6-framework-architecture)
7. [`LiberoUtils` Procedure Reference](#7-liberoutils-procedure-reference)
8. [Known Libero SoC Quirks & Best Practices](#8-known-libero-soc-quirks--best-practices)

## 1. Rationale: Why This Framework Exists

Native Libero SoC `.prjx` projects mix human-authored files, generated IP wrappers, synthesis netlists, and binary databases in one folder—making Git merges, code reviews, and portable builds painful:

* **Disposable `build/` vs. Tracked `src/`:** All human-authored files live in `src/` and `scripts/`. The `.prjx` project inside `build/` is Git-ignored and regenerated deterministically at any time.
* **In-Place Linking (`constraints.mode "link"` + Env Anchors):** Constraints (`.sdc`, `.pdc`, `.fdc`, `.ndc`) and RTL are linked directly from `src/` using portable environment variables (e.g., `$::env(SOC_SRC_ROOT)`). Edits made in Libero's I/O Editor, ChipPlanner, or SmartTime immediately show up in `git diff`.
* **Multi-Top & Anti-Overwrite Guard:** Synthesis tops and testbenches coexist as `*_recursive.tcl` scripts in `src/`. Native file-registration wrappers deduplicate shared components and files automatically so Libero never triggers overwrite prompts.
* **Single Declarative Config (`src/BuildCfg.tcl`):** Device settings, vaults, PolarFire SoC MSS/HSS generation, tool options, and custom Tcl hooks live in one schema-validated Tcl dictionary.

## 2. Workspace Layout

```
<PROJECT_NAME>/                     # Dedicated FPGA Project Git Repository
├── .gitignore                      # Ignores build/, *.prjx, *.cxz, logs
├── scripts/                        # Pulled via 'git subtree' from LiberoScripts
│   ├── LiberoProject.tcl           # Main build orchestrator & command wrappers
│   ├── LiberoUtils.tcl             # Core procedure library (::LiberoUtils v2.6)
│   ├── BuildCfgTemplate.tcl        # Blank configuration template
│   └── README.md                   # This documentation
├── src/                            # 100% Git-tracked design sources
│   ├── BuildCfg.tcl                # Active project configuration
│   ├── <TOP>_recursive.tcl         # Exported hierarchical Tcl for synthesis top
│   ├── <TB_TOP>_recursive.tcl      # Optional hierarchical Tcl for testbench top(s)
│   ├── components/                 # Child SmartDesign / IP core .tcl scripts
│   ├── hdl/                        # User Verilog / SystemVerilog / VHDL sources
│   ├── constraints/                # Timing (.sdc), I/O & Floorplan (.pdc), Synplify (.fdc/.ndc)
│   ├── MSS/                        # PolarFire SoC MSS Configurator (.cfg) files
│   ├── softconsole/                # Firmware / Hart Software Services (HSS subtree)
│   ├── clients/                    # Memory initialization clients (ram, snvm, spi, uprom, envm)
│   └── userscripts/                # Optional pre/post stage Tcl hooks
└── build/                          # Generated Libero project (.prjx) & outputs [GIT-IGNORED]
```

## 3. Step-by-Step Workflow: Putting a Project Under Configuration Control

### Step 1 — Bootstrap the Project Repo (via `LiberoManifest` Helper)
Configure `LiberoManifest.cfg` in the companion **`LiberoManifest`** helper tool and run `LiberoManifest.bat` (Windows) or `./LiberoManifest.sh` (Linux). It creates `<PROJECT_NAME>/`, initializes Git, pulls `LiberoScripts` into `scripts/` as a subtree, and copies `scripts/BuildCfgTemplate.tcl` to `src/BuildCfg.tcl`.  
*(Note: When cloning an **existing** project repository later, skip `LiberoManifest`—`git clone` already brings both `src/` and `scripts/`).*

### Step 2 — Extract Tcl Hierarchy & Copy Sources into `src/`
*(Tip: `EnsureFolderStructure` creates all `src/` sub-folders automatically when `LiberoProject.tcl` runs, or you can create them as you copy files).*

1. **Export Hierarchical Tcl:** In your reference Libero project, right-click the top-level module in **Design Hierarchy → Export Script...** (hierarchical). Copy `<TOP>_recursive.tcl` into `src/` and the exported `components/*.tcl` files into `src/components/`. *(Export any testbench tops the same way as `<TB_TOP>_recursive.tcl` into `src/`).*
2. **Copy Design Sources:** Place RTL files in `src/hdl/`, constraints (`.sdc`, `.pdc`, `.fdc`, `.ndc`) in `src/constraints/`, PolarFire SoC `<MSS>.cfg` in `src/MSS/` (never `.cxz`), and optional hook scripts in `src/userscripts/`.
3. **Link `hdl_source` Paths:** In `<TOP>_recursive.tcl` (and any HDL component `.tcl` files), replace hardcoded `import_files` paths with `create_links` using your portable environment variable and forward slashes (`/`):
   ```tcl
   create_links \
       -convert_EDN_to_HDL 0 \
       -library {work} \
       -hdl_source "$::env(SOC_SRC_ROOT)/hdl/my_module.v"
   ```

### Step 3 — Fill Out `src/BuildCfg.tcl`
Edit `src/BuildCfg.tcl` to set:
* `environment.vars` (e.g., `{name "SOC_SRC_ROOT" value "../src"}`),
* `project.name` and `project.top_level` (required when multiple `*_recursive.tcl` tops exist),
* `device` target parameters (matching your MSS `.cfg` if using PolarFire SoC),
* `constraints` (`mode "link"` recommended so GUI constraint edits save directly into `src/constraints/`),
* `soc`, `tools`, and `flow.commands` (leave `commands {}` if you only want project creation on the first run).

### Step 4 — Run `scripts/LiberoProject.tcl` & Verify
* **GUI:** Open a **fresh** Libero SoC instance → **Project → Execute Script...** → select `<PROJECT_NAME>/scripts/LiberoProject.tcl` (optionally pass `SKIP_BUILD SKIP_PROG` to test project setup first).
* **Batch / CI:** `libero SCRIPT:scripts/LiberoProject.tcl "SCRIPT_ARGS:SKIP_BUILD SKIP_PROG" LOGFILE:scripts/libero_batch.log`

### Step 5 — Commit & Baseline Under Git Configuration Control
Once `build/` generates cleanly, commit your tracked `src/` baseline and push to your remote repository:
```bash
cd <PROJECT_NAME>
git status          # Verify 'build/' and '*.cxz' are ignored
git add src/
git commit -m "feat(fpga): put Libero project under configuration control"
git remote add origin https://github.com/<your-org>/<PROJECT_NAME>.git
git push -u origin main
```

### Day-to-Day Maintenance
* **Linked RTL & Constraints:** Edits saved in Libero I/O Editor, ChipPlanner, or SmartTime modify `src/` directly—review via `git diff` and commit.
* **SmartDesign / IP Changes:** Whenever you modify a SmartDesign canvas or IP core in the GUI, **Export Script** for that block back into `src/components/` (or `<TOP>_recursive.tcl` into `src/`) and commit.
* **Subtree Sync:** Pull script updates via `git subtree pull --prefix scripts <LiberoScripts_URL> main --squash`, or push improvements back via `git subtree push --prefix scripts <LiberoScripts_URL> main`.

## 4. Configuration Reference (`src/BuildCfg.tcl`)

`LoadConfiguration` accepts either `src/BuildCfg` or `src/BuildCfg.tcl`. Full-line `#` comments are supported at any indentation level (do not place inline `#` comments after values on the same line):

```tcl
logging {
    debug            0
    logfile          "./BuildLog.txt"
    debug_to_console 0
    trace_procs      1
}

environment {
    # 1 = also persist to Windows HKCU\Environment; 0 = active Libero process only
    persist_os 1
    vars {
        {name "SOC_SRC_ROOT" value "../src"}
    }
}

project {
    name           "MyPolarFireDesign"
    top_level      "TOP_MODULE"
    vault_location ""
    version_tested "2025.1"
}

device {
    family                  "PolarFireSoC"
    die                     "MPFS250TS"
    package                 "FCG1152"
    speed                   "-1"
    part_range              "EXT"
    voltage                 "1.0"
    io_default_std          "LVCMOS 1.8V"
    pll_supply              ""
    vdd_ramp_time           ""
    restrict_location_pins  1
    reserve_migration_pins  1
    restrict_probe_pins     0
    restrict_spi_pins       0
    sys_ctrl_suspend_mode   0
}

constraints {
    mode      "link"
    derive    1
    io        { "board_io.pdc" }
    floorplan {}
    fdc       {}
    ndc       {}
    # Tool letters: S = SYNTHESIZE, P = PLACEROUTE, V = VERIFYTIMING
    timing {
        {file "timing_exceptions.sdc" tools {S P V}}
    }
}

soc {
    mss_cfg ""
    hss_tag ""
}

tools {
    synthesize   { retiming "" }
    placeroute   { timing_driven "true" }
    verifytiming { constraints_coverage "1" }
}

flow {
    commands {
        SYNTHESIZE
        PLACEROUTE
        VERIFYTIMING
    }
    hooks {
        pre_synth       ""
        post_synth      ""
        post_placeroute ""
        post_prog_data  ""
        post_prog_file  ""
    }
}
```

## 5. CLI Arguments & Partial Re-Runs

Pass space-separated `param:value` overrides or flags in Libero's **Execute Script** dialog (or `SCRIPT_ARGS:` in batch mode):

| Argument / Flag | Type | Description |
| :--- | :--- | :--- |
| `SKIP_PRJ` | Flag | Skips `new_project`, hierarchy sourcing, and constraints—runs build/prog on the open project. |
| `SKIP_BUILD` | Flag | Skips `SYNTHESIZE`, `PLACEROUTE`, and `VERIFYTIMING`. |
| `SKIP_PROG` | Flag | Skips bitstream, programming data, and SPI flash image generation. |
| `top:<Module>` | `key:val` | Overrides `project.top_level` (e.g., `top:CAM_TOP_TB`). |
| `constraints_mode:<link\|import>` | `key:val` | Overrides `constraints.mode` for a single run. |
| `family:<F> die:<D> package:<P>` | `key:val` | Overrides target device parameters (optional `speed:<S>`, `voltage:<V>`, `range:<R>`). |
| `ICICLE_KIT` / `KIT300T` / `SPLASHKIT` | Flag | Applies built-in Microchip evaluation kit device presets. |

## 6. Framework Architecture

### A. Orchestrator & Native Command Interception (`LiberoProject.tcl`)
1. **Session Auto-Healing:** Restores any previously wrapped Tcl/Libero commands at the start of a run so repeated GUI executions never double-wrap.
2. **Command Interception Layer:**
   * **`::source` Wrapper:** Preserves Tcl 8.6 `source -encoding ...` calls, tracks sourced-file call stacks for error diagnostics, and skips duplicate `src/components/*.tcl` files across multiple `*_recursive.tcl` tops.
   * **`::import_files` / `::create_links` / `::import_mss_component` Wrappers:** Deduplicate canonical file paths across tops and block true basename collisions. `InvokeNativeLiberoCmd` temporarily restores the exact global command name in `argv[0]` before calling Libero's C++ router.
3. **8-Stage Pipeline:**
```
  [ Init ]       EnsureFolderStructure -> LoadConfiguration -> InitLogging -> ApplyEnvironmentVars
  [ Stage 1 ]    CheckVault -> CheckWinPathLength -> CheckLiberoVersion -> SearchCores / DownloadCores
  [ Stage 2 ]    ParseArguments -> CheckSpecificKit
  [ Stage 3 ]    (unless SKIP_PRJ) CreateNewProject -> PullHssSubtree -> ImportMss
  [ Stage 4 ]    SourceRecursiveTcl (*_recursive.tcl) -> PickTopLevel -> set_root
  [ Stage 5 ]    CollectConstraintSpec -> RegisterConstraintFiles -> OrganizeConstraintTools -> DeriveConstraints
  [ Stage 6 ]    build_design_hierarchy -> ConfigTool (SYNTHESIZE / PLACEROUTE / VERIFYTIMING)
  [ Stage 7 ]    (unless SKIP_BUILD) pre_synth -> SYNTHESIZE -> post_synth -> PLACEROUTE -> post_placeroute -> VERIFYTIMING
  [ Stage 8 ]    (unless SKIP_PROG) GENERATEPROGRAMMINGDATA -> post_prog_data -> GENERATEPROGRAMMINGFILE / SPI
```

### B. Decoupled Constraints & Schema-Validated Dicts (`LiberoUtils.tcl`)
Configuration is validated into an immutable nested Tcl `dict` (`DefaultConfig`). Constraint handling is split into `CollectConstraintSpec` → `RegisterConstraintFiles` → `OrganizeConstraintTools` so a single `.sdc` shared across `S`, `P`, and `V` is linked/imported once and associated cleanly per tool.

## 7. `LiberoUtils` Procedure Reference

### Session State & Anti-Overwrite Guard Layer
| Procedure | Purpose |
| :--- | :--- |
| `ResetRunState` / `ResetFileRegistry` | Resets component ownership, call stacks, timers, and canonical file registries per run/project. |
| `InvokeNativeLiberoCmd` | Restores wrapped C++ commands to exact `argv[0]` names during native calls inside a `finally` guard. |
| `DispatchFileRegistration` | Intercepts `import_files` / `create_links`, skips duplicate canonical loads, and rejects basename collisions. |
| `DispatchMssImport` | Intercepts `import_mss_component` to prevent duplicate `.cxz` imports and detect collisions. |

### Configuration, Environment & Logging
| Procedure | Purpose |
| :--- | :--- |
| `DefaultConfig` / `LoadConfiguration` / `CfgGet` | Defines schema defaults, parses/validates `BuildCfg(.tcl)`, and reads nested keys safely. |
| `GetConstraintMode` | Resolves active constraint mode (`CLI` override > `BuildCfg` `constraints.mode`). |
| `ApplyEnvironmentVars` | Validates, expands, and sets `environment.vars` in `::env` (and Windows `HKCU\Environment` when `persist_os 1`). |
| `InitLogging` / `LogStage` / `EnterProc` / `FinalizeLogging` | Manages `BuildLog.txt`, stage banners, procedure entry tracing, and file-registry summary counts. |
| `LogErrorTrace` | Crash handler outputting stage, last proc, active `*_recursive.tcl` top, file chain, and full Tcl stack trace. |
| `INFO_MSG` / `WARN_MSG` / `ERR_MSG` / `DEBUG_*` | Timestamped console/file loggers and dictionary/array debug dumpers. |

### Workspace, Cores, Project, Constraints & Flow
| Procedure | Purpose |
| :--- | :--- |
| `EnsureFolderStructure` | Creates missing standard subdirectories under `src/` (excluding `src/softconsole/hss` for clean git subtree add). |
| `CheckVault` / `CheckWinPathLength` / `CheckLiberoVersion` | Configures custom vault paths, enforces `< 90` char Windows path limit, and checks `major.minor` Libero version. |
| `SearchCores` / `AssociateRepo` / `DownloadCores` | Scans `src/components/*.tcl` for `-core_vlnv` entries and downloads missing cores into the vault. |
| `ParseArguments` / `CheckSpecificKit` / `PrintHelp` | Parses CLI `key:val` overrides, control flags (`SKIP_*`), and evaluation kit presets. |
| `CreateNewProject` | Resolves device parameters, cleans existing `build/`, and runs `new_project`. |
| `SourceRecursiveTcl` / `PickTopLevel` | Sources all `src/*_recursive.tcl` hierarchies and selects the active synthesis or testbench root module. |
| `LoadConstraints` / `LoadRefKitConstraints` / `DeriveConstraints` | Links or imports `.sdc`/`.pdc`/`.fdc`/`.ndc` constraints, organizes them per tool, and runs `derive_constraints_sdc`. |
| `ConfigTool` / `RunTool` / `SourceScript` | Applies tool parameters, executes `flow.commands` stages, and runs `src/userscripts/` hooks. |
| `ImportMss` / `PullHssSubtree` | Generates/imports PolarFire SoC `.cxz` from `src/MSS/<mss_cfg>.cfg` via `pfsoc_mss` and manages the HSS git subtree. |

## 8. Known Libero SoC Quirks & Best Practices

* **`Unable to select die '...'` on Re-Runs:** Libero's C++ Project Manager caches state across `new_project` calls in the same GUI session. Open a fresh Libero instance for full project regeneration, or pass `SKIP_PRJ` when re-running synthesis/P&R.
* **SmartDesign Canvas Edits:** Linked RTL and constraints update in Git automatically, whereas graphical SmartDesign/IP changes must be re-exported (**Export Script**) into `src/components/` or `src/`.
* **Path Slashes & Depth:** Always use forward slashes (`"C:/prj/..."`) inside Tcl strings, and keep Windows workspace paths under 90 characters.
* **Corporate PCs:** Set `environment.persist_os 0` if IT policy blocks registry/`setx` writes; process-level `::env` variables still work for Libero and all child tools.