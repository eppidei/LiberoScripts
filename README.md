# Microchip Libero SoC Git-Friendly Build Framework

A modular, Git-first Tcl automation framework for **Microchip Libero SoC** (PolarFire, PolarFire SoC, SmartFusion2, IGLOO2, RTG4), designed to work seamlessly alongside the companion [**`LiberoManifest`**](https://github.com/eppidei/LiberoManifest) workspace bootstrapper. Built around Libero's native **SmartDesign hierarchical Tcl export** capability, it decouples human-authored design sources (`src/`) from disposable Libero `.prjx` build databases (`build/`) so teams can put FPGA/SoC designs under clean Git configuration control and automate project reconstruction.

## Table of Contents

1. [Rationale: Why This Framework Exists](#1-rationale-why-this-framework-exists)
2. [Workspace Layout](#2-workspace-layout)
3. [Step-by-Step Workflow: Putting a Project Under Configuration Control](#3-step-by-step-workflow-putting-a-project-under-configuration-control)
4. [Upgrading a Design to a New Libero SoC Version](#4-upgrading-a-design-to-a-new-libero-soc-version)
5. [Configuration Reference (`src/BuildCfg.tcl`)](#5-configuration-reference-srcbuildcfgtcl)
6. [CLI Arguments & Partial Re-Runs](#6-cli-arguments--partial-re-runs)
7. [Framework Architecture & Why Command Interception Exists](#7-framework-architecture--why-command-interception-exists)
8. [`LiberoUtils` Procedure Reference](#8-liberoutils-procedure-reference)
9. [Known Libero SoC Quirks & Best Practices](#9-known-libero-soc-quirks--best-practices)

## 1. Rationale: Why This Framework Exists

Native Libero SoC `.prjx` projects mix human-authored files, generated IP wrappers, synthesis netlists, and binary databases in one folder—making Git merges, code reviews, portable builds, and tool version upgrades painful. By leveraging Libero's ability to export a SmartDesign top-level hierarchy as pure Tcl (`*_recursive.tcl` + `components/*.tcl`) and building an orchestration layer around it, this framework provides:

* **Disposable `build/` vs. Tracked `src/`:** All human-authored files live in `src/` and `scripts/`. The `.prjx` project inside `build/` is Git-ignored and regenerated deterministically at any time.
* **Flexible Source Management (`create_links` vs. `import_files`):** Both linking and importing are fully supported, with an important distinction in where each is controlled:
  * **Constraints (Controlled via `BuildCfg.tcl`):** You choose `"link"` or `"import"` directly in `BuildCfg.tcl` (`constraints.mode`). `"link"` registers `.sdc`, `.pdc`, `.fdc`, and `.ndc` files in-place from `src/constraints/` so GUI edits show up immediately in `git diff`; `"import"` copies them into `build/constraint/`.
  * **HDL Sources (Inherited from Original Project Tcl Export, Editable Anytime):** Because HDL registration lives inside the Libero-exported `hdl_source.tcl` (or `*_recursive.tcl`) script, Libero automatically emits `create_links` or `import_files` depending on how the HDL files were added in the original project. Both are completely legal—and you can always edit `hdl_source.tcl` / `*_recursive.tcl` afterward to switch between `import_files` and `create_links` (if you keep `import_files`, simply synchronize modified files from `build/hdl/` back into `src/hdl/` before committing).
* **Multi-Top Support Without Libero Conflicts:** Synthesis tops, board variants, and simulation testbenches coexist side-by-side as `*_recursive.tcl` scripts in `src/`. Native command interception (`import_files`, `create_links`, `import_mss_component`, and `source`) prevents Libero from crashing or prompting overwrites when multiple tops share the same sub-components or HDL files.
* **Clean, Stale-Free Libero SoC Version Upgrades:** Opening an old `.prjx` project directly in a newer Libero release often leaves hidden, outdated `.cxz` IP archives inside the project database (`component/` folder) even when those cores are no longer compatible with the new tool version. Rebuilding from Tcl scripts guarantees a 100% fresh project database with zero legacy `.cxz` leftovers (see [Section 4](#4-upgrading-a-design-to-a-new-libero-soc-version)).
* **Single Declarative Config (`src/BuildCfg.tcl`):** Device settings, vaults, PolarFire SoC MSS/HSS generation, tool options, and custom Tcl hooks live in one schema-validated Tcl dictionary.

## 2. Workspace Layout

```
<PROJECT_NAME>/                     # Dedicated FPGA Project Git Repository
├── .gitignore                      # Ignores build/, *.prjx, *.cxz, firmware build dirs, logs
├── build.bat / build.sh            # Root turnkey CLI launchers (no GUI required)
├── scripts/                        # Pulled via 'git subtree' from LiberoScripts
│   ├── LiberoProject.tcl           # Main build orchestrator & command wrappers
│   ├── LiberoUtils.tcl             # Core procedure library (::LiberoUtils v2.6)
│   ├── BuildCfgTemplate.tcl        # Blank configuration template
│   ├── run_build.bat / run_build.sh# Cross-platform headless CLI runners (Libero + SoftConsole)
│   └── README.md                   # This documentation
├── ext_repos/                      # External Git repos fetched automatically (subtree default, or submodule)
├── src/                            # 100% Git-tracked design sources (scaffolded by LiberoManifest)
│   ├── BuildCfg.tcl                # Active project configuration
│   ├── <TOP>_recursive.tcl         # Exported hierarchical Tcl for synthesis top
│   ├── <TB_TOP>_recursive.tcl      # Optional hierarchical Tcl for testbench/variant top(s)
│   ├── components/                 # Child SmartDesign / IP core .tcl scripts
│   ├── hdl/                        # User Verilog / SystemVerilog / VHDL sources
│   ├── constraints/                # Timing (.sdc), I/O & Floorplan (.pdc), Synplify (.fdc/.ndc)
│   ├── MSS/                        # PolarFire SoC MSS Configurator (.cfg) files
│   ├── softconsole/                # SoftConsole Eclipse CDT projects & HSS subtree
│   ├── clients/                    # Memory initialization clients (ram, snvm, spi, uprom, envm)
│   └── userscripts/                # Optional pre/post stage Tcl hooks
├── build/                          # Generated Libero hardware project (.prjx) [GIT-IGNORED]
└── sc_workspace/                   # Generated SoftConsole Eclipse workspace (GUI-ready) [GIT-IGNORED]
```

## 3. Step-by-Step Workflow: Putting a Project Under Configuration Control

### Step 1 — Bootstrap the Project Repo & `src/` Tree (via [`LiberoManifest`](https://github.com/eppidei/LiberoManifest))
Configure `LiberoManifest.cfg` in the companion [**`LiberoManifest`**](https://github.com/eppidei/LiberoManifest) helper tool and run `LiberoManifest.bat` (Windows) or `./LiberoManifest.sh` (Linux). It creates `<PROJECT_NAME>/`, initializes Git, pulls `LiberoScripts` into `scripts/` as a subtree, **generates the entire `src/` directory tree upfront** (so all expected drop zones exist before running Libero for the first time), and copies `scripts/BuildCfgTemplate.tcl` to `src/BuildCfg.tcl`.  
*(Note: When cloning an **existing** project repository later, skip initial bootstrapping—`git clone` already brings both `src/` and `scripts/`).*

### Step 2 — Extract Tcl Hierarchy & Copy Sources into `src/`

1. **Export Hierarchical Tcl:** In your reference Libero project, right-click the SmartDesign top-level module in **Design Hierarchy → Export Script...** (hierarchical). Copy `<TOP>_recursive.tcl` (and `hdl_source.tcl` if generated separately) into `src/` and the exported `components/*.tcl` files into `src/components/`. *(Export any testbench or variant tops the same way as `<TB_TOP>_recursive.tcl` into `src/`).*
2. **Copy Design Sources:** Place RTL files in `src/hdl/`, constraints (`.sdc`, `.pdc`, `.fdc`, `.ndc`) in `src/constraints/`, PolarFire SoC `<MSS>.cfg` in `src/MSS/` (never `.cxz`), and optional hook scripts in `src/userscripts/`.
3. **Review `hdl_source` Paths & Link/Import Commands in `<TOP>_recursive.tcl`:**  
   Unlike constraints (whose `"link"` vs. `"import"` mode is controlled centrally in `BuildCfg.tcl`), **HDL link vs. import behavior is generated automatically by Libero during the Tcl export** based on how the original project was built (linked files export as `create_links`, imported files export as `import_files`).  
   Update the `hdl_source` paths in `<TOP>_recursive.tcl` (or `hdl_source.tcl`) to point to `src/hdl/` (using forward slashes `/` or `$::env(SOC_SRC_ROOT)`), and either keep the exported command as-is or edit the file to change the behavior:
   * **Link in-place (`create_links`):** Keeps HDL files in `src/hdl/` so edits made inside Libero are immediately visible to Git without copying files back:
     ```tcl
     create_links \
         -convert_EDN_to_HDL 0 \
         -library {work} \
         -hdl_source "$::env(SOC_SRC_ROOT)/hdl/my_module.v"
     ```
   * **Import into build (`import_files`):** Copies HDL files into `build/hdl/` (or stimulus files into `build/stimulus/`):
     ```tcl
     import_files \
         -convert_EDN_to_HDL 0 \
         -library {work} \
         -hdl_source "$::env(SOC_SRC_ROOT)/hdl/my_module.v"
     ```
     *Note:* Because `build/` is Git-ignored, if you keep `import_files` and modify HDL files inside Libero's editor, remember to synchronize `build/hdl/` back into `src/hdl/` before committing!

### Step 3 — Fill Out `src/BuildCfg.tcl`
Edit `src/BuildCfg.tcl` to set:
* `environment.vars` (e.g., `{name "SOC_SRC_ROOT" value "../src"}`),
* `project.name` and `project.top_level` (required when multiple `*_recursive.tcl` tops exist),
* `device` target parameters (matching your MSS `.cfg` if using PolarFire SoC),
* `constraints` (`mode "link"` edits `src/constraints/` in-place; `mode "import"` copies into `build/constraint/`—unlike HDL, constraint linking/importing is switched directly here in `BuildCfg.tcl`),
* `soc`, `tools`, and `flow.commands` (leave `commands {}` if you only want project creation on the first run).

### Step 4 — Run `build.bat` / `build.sh` (Headless) or `scripts/LiberoProject.tcl` (GUI)
* **Turnkey Headless CLI (no GUI needed):** Run `.\build.bat` (Windows) or `./build.sh` (Linux) from the repository root (delegates to `scripts/run_build.bat` / `scripts/run_build.sh`, auto-discovers `libero` and `SoftConsole`, fetches `ext_repos`, runs the configured Libero flow, and compiles configured SoftConsole firmware projects headlessly).
* **GUI:** Open a **fresh** Libero SoC instance → **Project → Execute Script...** → select `<PROJECT_NAME>/scripts/LiberoProject.tcl` (optionally pass `SKIP_BUILD SKIP_PROG` to test project setup first).
* **Direct Libero Batch:** `libero SCRIPT:scripts/LiberoProject.tcl "SCRIPT_ARGS:SKIP_BUILD SKIP_PROG" LOGFILE:build/libero_batch.log`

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

### Incremental Commits During Active Development
As you iterate on SmartDesign canvases, IP configurations, RTL, or constraints inside the generated Libero project (`build/`), commit incremental milestones back to Git using this 3-step cycle:

1. **Re-Export the Top-Level Hierarchy to a Temporary Folder:**  
   In Libero's **Design Hierarchy**, right-click your top-level module → **Export Script...** (hierarchical) into a temporary staging folder outside `src/`. *(Exporting to a staging folder first prevents Libero from overwriting customized `$::env(...)` or `create_links` paths in `src/` blindly).*
2. **Merge the Exported Tcl Content into `src/`:**  
   Merge the updated `<TOP>_recursive.tcl`, `hdl_source.tcl` (if newly added RTL files were registered), and `components/*.tcl` from the temporary export folder into `src/` and `src/components/`. Using a visual diff/merge tool (e.g., WinMerge, Meld, Beyond Compare, or VS Code Diff) makes it easy to bring in new/updated SmartDesign connections and IP blocks while preserving your portable `hdl_source` paths.
3. **Synchronize HDL & Constraints (Only Required If Imported):**  
   * **If HDL and constraints are linked (`create_links` and `constraints.mode "link"`):** Nothing else is needed—any edits made inside Libero's HDL editor, I/O Editor, ChipPlanner, or SmartTime were already saved directly inside `src/hdl/` and `src/constraints/`.
   * **If HDL and/or constraints are imported (`import_files` and/or `constraints.mode "import"`):** Merge any modified or newly created files from `build/hdl/` into `src/hdl/` and from `build/constraint/` into `src/constraints/` (again, a folder diff tool is recommended to inspect changes carefully before overwriting `src/`). Also update `src/BuildCfg.tcl` if you added new constraint filenames.

Finally, inspect `git diff` / `git status` and commit your clean incremental changes in `src/`.

*(Subtree Sync Tip: Pull framework updates anytime via `git subtree pull --prefix scripts <LiberoScripts_URL> main --squash`, or push script improvements upstream via `git subtree push --prefix scripts <LiberoScripts_URL> main`.)*

## 4. Upgrading a Design to a New Libero SoC Version

Migrating an existing `.prjx` project simply by opening it in a newer Libero SoC release is error-prone: Libero's in-place project upgrader can silently retain old `.cxz` IP core archives inside its internal project database (`component/work/...`) even when those cores are no longer compatible with the new Libero version—leading to subtle synthesis, simulation, or bitstream issues later on.

Because `LiberoScripts` reconstructs `build/` from pure text Tcl definitions (and never tracks `.cxz` archives in Git), upgrading to a new Libero SoC release is clean, explicit, and deterministic:

1. **Update the Target Version in `src/BuildCfg.tcl`:**  
   Set `project.version_tested` (and `project.vault_location` if you maintain version-specific vaults) to match the new Libero SoC release (e.g., `"2025.1"`).
2. **Update Version-Coupled IP Cores in `src/components/*.tcl`:**  
   Review the IP core scripts inside `src/components/*.tcl` (specifically their `-core_vlnv` version strings and `sd_instantiate_core` calls):
   * **Version-independent Catalog IPs:** Many standard DirectCore / SgCore blocks remain usable across Libero releases without changes (`SearchCores` / `DownloadCores` will automatically fetch them into the new vault if missing).
   * **Libero-version-coupled IPs:** System Builder blocks, family-specific transceivers/DDR/PF_CCC/PF_INIT_MONITOR macros, or PolarFire SoC MSS components tightly bound to a specific Libero SoC release must have their VLNV version numbers (or exported `src/components/<core>.tcl` / `src/MSS/<mss>.cfg` configurations) updated to the version shipped with the new Libero release.
3. **Regenerate `build/` from Scratch:**  
   Launch `scripts/LiberoProject.tcl` in the new Libero SoC version. `CreateNewProject` wipes the old `build/` folder and instantiates every IP core freshly from the new tool's vault/configurator—guaranteeing zero stale `.cxz` artifacts remain in the belly of the project. Commit the minimal diff in `src/BuildCfg.tcl` and `src/components/*.tcl` to Git.

## 5. Configuration Reference (`src/BuildCfg.tcl`)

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
    # "link" = edit in-place in src/constraints; "import" = copy into build/constraint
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

ext_repos {
    base_dir     "ext_repos"
    default_mode "subtree"
    repos {
        {
            name   "cv32e40x"
            url    "https://github.com/openhwfoundation/cv32e40x.git"
            ref    "master"
            mode   "subtree"
            squash 1
        }
    }
}

softconsole {
    enable      1
    install_dir ""
    run_stage   "post_flow"
    projects {
        {
            path      "my-baremetal-app"
            configs   {"Debug" "Release"}
            clean     1
            artifacts {}
        }
    }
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

## 6. CLI Arguments & Partial Re-Runs

CLI arguments (passed via Libero's **Execute Script** dialog or `SCRIPT_ARGS:` in batch mode) were primarily conceived to **re-run specific portions of the flow without starting from scratch**.

### Why Partial Re-Runs Matter
Full FPGA builds (project creation, IP core setup, synthesis, and place-and-route) can take a long time. When developing or debugging late-stage steps—for example, iteratively testing a custom Tcl hook in `src/userscripts/` (`flow.hooks.post_prog_data`) that configures SRAM/sNVM/uPROM/eNVM clients right before `generate_design_initialization_data`—rebuilding the `.prjx` project and re-running synthesis/P&R on every edit is impractical.

By passing `SKIP_*` flags against an already-open Libero project, you can jump straight to the stage under test:
* **Testing a `post_prog_data` / client initialization user script:** Pass `SKIP_PRJ SKIP_BUILD` so the script skips project creation, synthesis, and place-and-route, executing only Stage 8 (`GENERATEPROGRAMMINGDATA` $\rightarrow$ `post_prog_data` user script $\rightarrow$ `generate_design_initialization_data` $\rightarrow$ bitstream/SPI generation).
* **Validating project creation, hierarchy, or a testbench top only:** Pass `SKIP_BUILD SKIP_PROG` (optionally with `top:<TB_Module>`) to build the `.prjx` project and stop before synthesis.
* **Re-running Synthesis & Place-and-Route on an open project:** Pass `SKIP_PRJ` (which also avoids Libero's same-session `new_project` cache quirk).

### Supported CLI Arguments & Flags

| Argument / Flag | Status | Description |
| :--- | :--- | :--- |
| `cfg:<BuildCfgFile>` | Active | Selects an alternate `BuildCfg` file in `src/` (e.g., `cfg:BuildCfg_mpf300_video.tcl` or `cfg:BuildCfg_mpfs250_video`; aliases `config:` and `buildcfg:`), leaving `src/BuildCfg.tcl` as default. |
| `SKIP_PRJ` | Active | Skips `new_project`, hierarchy sourcing, and constraints—runs build/prog on the currently open project. |
| `SKIP_BUILD` | Active | Skips `SYNTHESIZE`, `PLACEROUTE`, and `VERIFYTIMING`. |
| `SKIP_PROG` | Active | Skips programming data, client initialization, bitstream, and SPI flash image generation. |
| `SKIP_EXT_REPOS` | Active | Skips `ext_repos` git subtree/submodule synchronization (for offline partial re-runs). |
| `UPDATE_EXT_REPOS` | Active | Pulls remote updates for already-populated `ext_repos` entries (`git subtree pull` / `submodule update`). |
| `SKIP_SC` | Active | Skips headless SoftConsole firmware compilation even when `softconsole.enable` is `1`. |
| `ONLY_SC` | Active | Skips all Libero FPGA project/build/prog stages and executes headless SoftConsole compilation only. |
| `top:<Module>` | Active | Overrides `project.top_level` for the run (e.g., `top:MY_TOP_TB`). |
| `constraints_mode:<link\|import>` | Active | Overrides `constraints.mode` for a single run. |
| `family:<F> die:<D> package:<P>` | Active | Overrides target device parameters on CLI (with optional `speed:<S>`, `voltage:<V>`, `range:<R>`). |
| `ICICLE_KIT` / `KIT300T` / `SPLASHKIT` | **WIP / Planned** | Development kit presets (see note below). |

> **Note on Development Kit / Board Presets (`ICICLE_KIT`, `KIT300T`, `SPLASHKIT`):**  
> The board-related CLI flags (`CheckSpecificKit` and `LoadRefKitConstraints`) were initially conceived to quickly spin up a base project for a known Microchip evaluation kit with pre-matched device parameters (family, die, package, speed grade, core voltage) and reference board pinout `.pdc` constraints. **This is a planned feature not yet fully implemented**—for production designs, define your target device and board `.pdc` files explicitly in `src/BuildCfg.tcl`.

## 7. Framework Architecture & Why Command Interception Exists

### A. Why We Intercept Native Tcl & Libero Commands
When you export a hierarchical script from Libero (`<TOP>_recursive.tcl`), Libero assumes that script is the **only** top-level script that will ever run in a fresh project. In real engineering projects, however, `src/` often contains **multiple `*_recursive.tcl` files** loaded into the same project—for example:
* A synthesis top (`MY_TOP_recursive.tcl`) alongside one or more SmartDesign/HDL simulation testbench tops (`MY_TOP_TB_recursive.tcl`), or
* Multiple top-level hardware variants sharing common sub-blocks.

Because `SourceRecursiveTcl` sources **all** `*_recursive.tcl` files so every synthesis and simulation hierarchy is available in the generated Libero project (before selecting the active root via `PickTopLevel`), two major collisions happen natively in Libero if left unguarded:
1. **Re-running `components/*.tcl` scripts crashes Libero:** A testbench top instantiates the DUT, so its exported `*_recursive.tcl` sources the exact same `components/FIFO.tcl`, `components/PLL.tcl`, and SmartDesign scripts already created by the synthesis top. Libero throws fatal errors (`component already exists`) if `create_and_configure_core` or `create_smartdesign` is executed a second time for the same component.
2. **Re-loading the same HDL, Stimulus, or MSS files triggers Libero overwrite prompts/errors:** Exported `*_recursive.tcl` scripts list every `import_files` or `create_links -hdl_source ...` call needed for their tree. When two tops (or user hooks) load the same RTL file or `.cxz` MSS component twice, Libero dislikes the duplicate registration—emitting interactive overwrite prompts, auto-replying to itself in batch logs, clobbering links/copies, or failing outright.

To allow users to drop Libero-exported `*_recursive.tcl` scripts directly into the same `src/` without hand-editing out shared sub-trees, `LiberoProject.tcl` intercepts four commands transparently:

* **`::source` Wrapper (Shared Component Deduplication & Call-Stack Tracing):** Tracks which `*_recursive.tcl` top (`sharedOwner`) first sourced each `src/components/*.tcl` script. When a second `*_recursive.tcl` top tries to source the same component script again, the wrapper logs an info message and skips it cleanly. *(It also preserves Tcl 8.6 `source -encoding ...` syntax and records the active file chain for crash diagnostics).*
* **`::import_files` & `::create_links` Wrappers (Canonical File Registry):** Both commands are intercepted identically so exported scripts work out-of-the-box regardless of whether the original project imported or linked its HDL. Every file path is environment-expanded and normalized (`/` slashes) into a per-run registry (`registeredProjectFiles`) before Libero ever sees it:
  * **Exact same source file requested again** (e.g., `my_pkg.sv` referenced by both `TOP_recursive.tcl` and `TB_recursive.tcl`): Silently filtered out with an `[INFO]` log (or a `[WARN]` if one script called `import_files` and another called `create_links` on the same file); if all files in a command were already registered, the native Libero call is skipped completely.
  * **Different source path with the same filename** (true collision, e.g., `dirA/fifo.v` vs. `dirB/fifo.v` copying into flat `build/hdl/` during `import_files` or into the same VHDL library during `create_links`): Immediately aborts with a clear collision error instead of letting Libero silently overwrite one file with the other.
* **`::import_mss_component` Wrapper:** Ensures a PolarFire SoC `.cxz` archive is imported at most once per project build, preventing duplicate MSS overwrite dialogs.
* **`argv[0]` Restoration (`InvokeNativeLiberoCmd`) & Session Auto-Healing:** Libero's internal C++ command router inspects the exact command name (`argv[0]`) and fails if called via a renamed alias like `::_import_files`. `InvokeNativeLiberoCmd` temporarily restores the original C++ command name during native execution inside a `try ... finally` block, and the top of `LiberoProject.tcl` unwraps any leftover aliases so re-running inside the same Libero GUI session never double-wraps.

### B. 8-Stage Execution Pipeline & Decoupled Constraints
```
  [ Init ]       EnsureFolderStructure (verify/restore) -> LoadConfiguration -> InitLogging -> ApplyEnvironmentVars
  [ Stage 1 ]    CheckVault -> CheckWinPathLength -> CheckLiberoVersion -> SearchCores / DownloadCores
  [ Stage 2 ]    ParseArguments -> CheckSpecificKit
  [ Stage 3 ]    (unless SKIP_PRJ) CreateNewProject -> PullHssSubtree -> ImportMss
  [ Stage 4 ]    SourceRecursiveTcl (*_recursive.tcl) -> PickTopLevel -> set_root
  [ Stage 5 ]    CollectConstraintSpec -> RegisterConstraintFiles -> OrganizeConstraintTools -> DeriveConstraints
  [ Stage 6 ]    build_design_hierarchy -> ConfigTool (SYNTHESIZE / PLACEROUTE / VERIFYTIMING)
  [ Stage 7 ]    (unless SKIP_BUILD) pre_synth -> SYNTHESIZE -> post_synth -> PLACEROUTE -> post_placeroute -> VERIFYTIMING
  [ Stage 8 ]    (unless SKIP_PROG) GENERATEPROGRAMMINGDATA -> post_prog_data -> GENERATEPROGRAMMINGFILE / SPI
```

Configuration is validated into an immutable nested Tcl `dict` (`DefaultConfig`). In Stage 5, constraint handling is intentionally decoupled into three steps (`CollectConstraintSpec` → `RegisterConstraintFiles` → `OrganizeConstraintTools`) so an `.sdc` file shared across Synthesis (`S`), Place & Route (`P`), and Timing Verification (`V`) is linked or imported into the Libero project **once**, then associated cleanly with each tool via `organize_tool_files`.

## 8. `LiberoUtils` Procedure Reference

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
| `EnsureFolderStructure` | Runtime safety check that verifies the `src/` layout (originally generated upfront by [`LiberoManifest`](https://github.com/eppidei/LiberoManifest)) and recreates any empty subfolders omitted by `git clone` (excluding `src/softconsole/hss`). |
| `CheckVault` / `CheckWinPathLength` / `CheckLiberoVersion` | Configures custom vault paths, enforces `< 90` char Windows path limit, and checks `major.minor` Libero version. |
| `SearchCores` / `AssociateRepo` / `DownloadCores` | Scans `src/components/*.tcl` for `-core_vlnv` entries and downloads missing cores into the vault. |
| `ParseArguments` / `CheckSpecificKit` / `PrintHelp` | Parses CLI `key:val` overrides, partial re-run flags (`SKIP_*`), and planned evaluation kit presets. |
| `CreateNewProject` | Resolves device parameters, cleans existing `build/`, and runs `new_project`. |
| `SourceRecursiveTcl` / `PickTopLevel` | Sources all `src/*_recursive.tcl` hierarchies and selects the active synthesis or testbench root module. |
| `LoadConstraints` / `LoadRefKitConstraints` / `DeriveConstraints` | Links or imports `.sdc`/`.pdc`/`.fdc`/`.ndc` constraints, organizes them per tool, and runs `derive_constraints_sdc` (`LoadRefKitConstraints` is a WIP kit helper). |
| `ConfigTool` / `RunTool` / `SourceScript` | Applies tool parameters, executes `flow.commands` stages, and runs `src/userscripts/` hooks. |
| `ImportMss` / `PullHssSubtree` | Generates/imports PolarFire SoC `.cxz` from `src/MSS/<mss_cfg>.cfg` via `pfsoc_mss` and manages the HSS git subtree. |
| `SyncExtRepos` | Fetches and updates external Git repositories under `ext_repos/` via `git subtree` (default) or `git submodule`. |
| `ResolveSoftConsoleDir` / `BuildSoftConsole` | Auto-discovers Microchip SoftConsole and runs headless Eclipse CDT builds into `build/sc_workspace` with artifact verification and optional client copy. |

## 9. Known Libero SoC Quirks & Best Practices

* **`Unable to select die '...'` on Re-Runs:** Libero's C++ Project Manager caches state across `new_project` calls in the same GUI session. Open a fresh Libero instance for full project regeneration, or pass `SKIP_PRJ` when re-running synthesis/P&R.
* **Imported HDL / Constraints Synchronization:** If your exported `*_recursive.tcl` uses `import_files` (or you set `constraints.mode "import"` in `BuildCfg.tcl`), always sync modified files from `build/hdl/` or `build/constraint/` back into `src/` before running `git commit` or regenerating `build/` (or edit `*_recursive.tcl` to replace `import_files` with `create_links`).
* **SmartDesign Canvas Edits:** Graphical SmartDesign/IP changes must always be re-exported (**Export Script**) into `src/components/` or `src/`.
* **Path Slashes & Depth:** Always use forward slashes (`"C:/prj/..."`) inside Tcl strings, and keep Windows workspace paths under 90 characters.
* **Corporate PCs:** Set `environment.persist_os 0` if IT policy blocks registry/`setx` writes; process-level `::env` variables still work for Libero and all child tools.