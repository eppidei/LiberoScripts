# Microchip Libero SoC Git-Friendly Build Framework (`LiberoManifest` v2.6)

A clean, modular, and Git-first Tcl automation framework for **Microchip Libero SoC** (PolarFire, PolarFire SoC, SmartFusion2, IGLOO2, RTG4). It decouples human-authored design sources from ephemeral Libero project databases so teams can track, diff, branch, and rebuild FPGA/SoC designs deterministically from a clean repository.

---

## Table of Contents

1. [Rationale: Why This Framework Exists](#1-rationale-why-this-framework-exists)
2. [Repository Layout](#2-repository-layout)
3. [Quick-Start Workflow (5 Steps)](#3-quick-start-workflow-5-steps)
4. [Configuration Template (`BuildCfg.tcl`)](#4-configuration-template-buildcfgtcl)
5. [CLI Arguments & Partial Re-Runs](#5-cli-arguments--partial-re-runs)
6. [Framework Architecture](#6-framework-architecture)
7. [`LiberoUtils` Procedure Reference](#7-liberoutils-procedure-reference)
8. [Known Libero SoC Quirks & Best Practices](#8-known-libero-soc-quirks--best-practices)

---

## 1. Rationale: Why This Framework Exists

Microchip Libero SoC is powerful for SmartDesign IP integration, synthesis, and timing closure, but its native `.prjx` project model creates major friction for modern software engineering and version control workflows:

* **Opaque & Volatile Project Databases:** A native Libero project mixes source files, generated IP wrappers, tool caches, synthesis netlists, and binary databases inside a single directory tree. Committing a `.prjx` folder directly to Git causes constant merge conflicts and bloated repositories.
* **Copied Files Disconnect Edits from Git:** By default, importing constraints (`.sdc`, `.pdc`, `.fdc`) or RTL copies them into `build/constraint/` or `build/hdl/`. When an engineer tweaks pin assignments in the I/O Editor, floorplans in ChipPlanner, or timing exceptions in Synplify/SmartTime, those changes happen inside the disposable project directory rather than the Git-tracked `src/` folder—making it easy to lose work when regenerating a project.
* **Machine-Specific Hardcoded Paths:** Exported Libero Tcl scripts often embed workstation-specific paths or require manual vault/IP core setup before a teammate or CI runner can open the design.
* **Multi-Top & Testbench Duplication Prompts:** Maintaining both a synthesis top-level and one or more SmartDesign/HDL testbench hierarchies in the same workspace causes native exported scripts to re-source shared IP components and re-import shared HDL files, triggering interactive *"Overwrite?"* prompts or silent collisions.
* **Cryptic Native Tcl Errors:** Errors inside nested SmartDesign or C++ Libero commands frequently fail with misleading line numbers or empty Tcl error strings unless guarded with structured call-stack tracing.

### How This Framework Solves It

1. **Strict Source vs. Build Separation:** Everything tracked by Git lives under `src/` and `scripts/`. The entire `build/` directory (containing the `.prjx` project and tool outputs) is treated as a disposable build artifact that can be regenerated at any time.
2. **In-Place Source & Constraint Linking (`constraints.mode "link"` + Portable Env Vars):** Constraints (`.sdc`, `.pdc`, `.fdc`, `.ndc`) and HDL sources can be linked directly from `src/` via portable OS environment anchors (e.g., `$::env(SOC_SRC_ROOT)`). Edits made inside Libero GUI tools immediately appear in `git status` and `git diff`.
3. **Multi-Top Hierarchy & Anti-Overwrite Registry:** Synthesis tops and testbenches live side-by-side as standard `*_recursive.tcl` scripts. A transparent command-interception layer deduplicates shared components and canonical file registrations automatically.
4. **Declarative Single-File Configuration (`BuildCfg` / `BuildCfg.tcl`):** Device selection, IP vaults, MSS/HSS SoC generation, tool options (`SYNTHESIZE`, `PLACEROUTE`, `VERIFYTIMING`), and custom Tcl hooks are controlled from one schema-validated Tcl dictionary file.

---

## 2. Repository Layout

```text
<project_root>/
├── LiberoManifest.bat          # Bootstrapper: initializes workspace skeleton & templates
├── README.md
├── .gitignore                  # Ignores build/ and transient logs
├── scripts/
│   ├── LiberoProject.tcl       # Main build orchestrator & native command wrapper layer
│   └── LiberoUtils.tcl         # Core procedure library (::LiberoUtils v2.6)
├── src/                        # 100% Git-tracked design sources
│   ├── BuildCfg.tcl            # Project & flow configuration dictionary (or 'BuildCfg')
│   ├── <TOP>_recursive.tcl     # Exported hierarchical Tcl for synthesis top-level
│   ├── <TB_TOP>_recursive.tcl  # Optional exported hierarchical Tcl for testbench top(s)
│   ├── components/             # Child SmartDesign / IP core .tcl scripts (exported by Libero)
│   ├── hdl/                    # User Verilog / SystemVerilog / VHDL source files
│   ├── constraints/            # Timing (.sdc), I/O & Floorplan (.pdc), Synplify (.fdc/.ndc)
│   ├── MSS/                    # PolarFire SoC MSS Configurator (.cfg) files
│   ├── softconsole/            # Bare-metal / Hart Software Services (HSS git subtree)
│   ├── clients/                # Memory initialization clients (ram, snvm, spi, uprom, envm)
│   └── userscripts/            # Custom pre/post stage hook scripts (.tcl)
└── build/                      # Generated Libero project (.prjx) & outputs [GIT-IGNORED]
```

---

## 3. Quick-Start Workflow (5 Steps)

### Step A — Run `LiberoManifest.bat`
Run `LiberoManifest.bat` from the root of your repository (or target project folder).
* Creates the standardized `src/` and `scripts/` folder tree (`components/`, `constraints/`, `MSS/`, `userscripts/`, `clients/`, etc.).
* Initializes basic Git ignore rules (excluding `build/`) and places starter templates if not already present.
* *(Note: `EnsureFolderStructure` inside `LiberoProject.tcl` also verifies this tree on every run so freshly cloned repos with empty folders never fail).*

### Step B — Export the Hierarchical Tcl Description from Libero
From your existing reference or prototype Libero SoC project:
1. In the **Design Hierarchy** tab, right-click your top-level module (SmartDesign or HDL) and select **Export Script...** (or export hierarchical Tcl).
2. Ensure hierarchical export is enabled so Libero generates `<TOP>_recursive.tcl` along with the `components/` subfolder containing individual IP/SmartDesign `.tcl` scripts.
3. Copy `<TOP>_recursive.tcl` and the exported `components/` scripts into your repository's `src/` folder.
4. **Testbenches:** If you have simulation testbenches, build/export each testbench as an alternative top-level `<TB_NAME>_recursive.tcl` and drop it into `src/` alongside the synthesis top.

### Step C — Adapt `hdl_source` Paths (For Portable Linking)
Inspect your exported `<TOP>_recursive.tcl` (and any custom HDL component scripts) where `import_files` or `create_links` references RTL files:
* To edit RTL inside Libero or external editors and have changes tracked directly by Git, replace hardcoded `import_files -hdl_source {...}` paths with `create_links` anchored to your configured environment variable (or relative to `src/`):
  ```tcl
  create_links \
      -convert_EDN_to_HDL 0 \
      -library {work} \
      -hdl_source "$::env(SOC_SRC_ROOT)/hdl/my_module.v"
  ```
* Always use forward slashes (`/`) in Tcl paths.

### Step D — Fill Out `src/BuildCfg.tcl` (or `src/BuildCfg`)
Open `src/BuildCfg.tcl` and configure your target:
1. **`environment`**: Define portable path variables such as `{name "SOC_SRC_ROOT" value "../src"}`. Set `persist_os 0` on restricted corporate PCs where registry/user-environment writes are blocked, or `1` on developer workstations so opening the `.prjx` directly from Explorer resolves linked paths.
2. **`project` & `device`**: Set `project.name`, `project.top_level` (if multiple `*_recursive.tcl` tops exist), `project.version_tested`, and your FPGA/SoC `family`, `die`, `package`, `speed`, `voltage`, and `part_range`.
3. **`constraints`**: Set `mode "link"` (recommended for Git tracking) or `"import"`, list your `io` (`.pdc`), `floorplan` (`.pdc`), `fdc` (`.fdc`), `ndc` (`.ndc`), and `timing` (`{file "..." tools {S P V}}`) files.
4. **`soc` / `tools` / `flow`**: Optionally add your PolarFire SoC `mss_cfg` base name, `hss_tag`, Synthesis/Place-and-Route/Timing parameters, and `flow.commands` (`SYNTHESIZE`, `PLACEROUTE`, `VERIFYTIMING`, `GENERATEPROGRAMMINGDATA`, `GENERATEPROGRAMMINGFILE`, `GENERATE_SPI_FLASH_IMAGE`).

### Step E — Run `scripts/LiberoProject.tcl`
You can launch the build either from the **Libero GUI** or in **headless batch mode**:

* **From Libero SoC GUI:**
  1. Open a **fresh** Libero SoC instance.
  2. Go to **Project → Execute Script...**
  3. Browse to `scripts/LiberoProject.tcl`.
  4. *(Optional)* Enter CLI arguments (e.g., `SKIP_BUILD SKIP_PROG` to only generate the project, or `top:CAM_TOP_TB SKIP_BUILD SKIP_PROG` to set a testbench as root).
  5. Click **Run**.
* **From Command Line / CI:**
  ```bat
  libero SCRIPT:scripts/LiberoProject.tcl "SCRIPT_ARGS:constraints_mode:link" LOGFILE:scripts/libero_batch.log
  ```

---

## 4. Configuration Template (`BuildCfg.tcl`)

`LoadConfiguration` accepts either `src/BuildCfg` or `src/BuildCfg.tcl`. Full-line `#` comments are supported at any indentation level (avoid inline `#` comments after values on the same line):

```tcl
logging {
    debug            0
    logfile          "./BuildLog.txt"
    debug_to_console 0
    trace_procs      1
}

environment {
    # 1 = also save to Windows User Environment (HKCU\Environment) so opening the
    #     .prjx project later from Explorer/GUI still resolves the variable.
    # 0 = set only inside the active Libero process (safe on locked-down/restricted
    #     corporate PCs where registry/setx writes are blocked or not desired).
    persist_os 1

    # Relative paths are resolved against scripts/ ($local_dir)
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
    # "link"   = link constraints in place via create_links (edits show up in Git)
    # "import" = copy constraints into build/constraint/ via import_files
    mode      "link"
    derive    1

    io {
        "board_io.pdc"
    }
    floorplan {}
    fdc       {}
    ndc       {}

    # Tool letters: S = SYNTHESIZE, P = PLACEROUTE, V = VERIFYTIMING
    timing {
        {file "timing_exceptions.sdc" tools {S P V}}
    }
}

soc {
    # Base filename (without .cfg) inside src/MSS/
    mss_cfg ""
    # Optional Hart Software Services git tag (e.g. "v2024.09")
    hss_tag ""
}

tools {
    synthesize {
        retiming ""
    }
    placeroute {
        timing_driven "true"
        effort_level  ""
    }
    verifytiming {
        constraints_coverage "1"
    }
}

flow {
    # Tools to execute automatically when SKIP_BUILD / SKIP_PROG are not set:
    # SYNTHESIZE PLACEROUTE VERIFYTIMING GENERATEPROGRAMMINGDATA
    # GENERATEPROGRAMMINGFILE GENERATE_SPI_FLASH_IMAGE
    commands {
        SYNTHESIZE
        PLACEROUTE
        VERIFYTIMING
    }

    # Optional custom Tcl scripts located in src/userscripts/
    hooks {
        pre_synth       ""
        post_synth      ""
        post_placeroute ""
        post_prog_data  ""
        post_prog_file  ""
    }
}
```

---

## 5. CLI Arguments & Partial Re-Runs

Pass space-separated `param:value` overrides or control flags in Libero's **Execute Script** dialog (or `SCRIPT_ARGS:` in batch mode):

| Argument / Flag | Type | Description |
| :--- | :--- | :--- |
| `SKIP_PRJ` | Flag | Skips project creation (`new_project`), hierarchy sourcing, and constraint loading—runs synthesis/P&R/programming on the currently open project. |
| `SKIP_BUILD` | Flag | Skips `SYNTHESIZE`, `PLACEROUTE`, and `VERIFYTIMING`. Combine `SKIP_BUILD SKIP_PROG` to only create & configure the project. |
| `SKIP_PROG` | Flag | Skips bitstream, programming data, and SPI flash image generation. |
| `top:<Module>` | `key:val` | Overrides `project.top_level` for the run (e.g., `top:CAM_TOP_TB` to switch root to a testbench top). |
| `constraints_mode:<link\|import>` | `key:val` | Overrides `constraints.mode` for a single run. |
| `family:<F> die:<D> package:<P>` | `key:val` | Overrides target device parameters (optional `speed:<S>`, `voltage:<V>`, `range:<R>`). |
| `ICICLE_KIT` / `KIT300T` / `SPLASHKIT` | Flag | Applies built-in Microchip evaluation kit device presets. |

---

## 6. Framework Architecture

The automation system is split into two files under `scripts/` with clear separation of responsibilities:

### A. Orchestrator & Native Command Interception (`LiberoProject.tcl`)
1. **Session Auto-Healing:** At line 1, checks if `::source`, `::import_files`, `::create_links`, or `::import_mss_component` were wrapped in an earlier GUI run and restores their original native commands cleanly before loading `LiberoUtils.tcl`.
2. **Command Interception Layer:**
   * **`::source` Wrapper:** Supports variadic Tcl 8.6 arguments (including `source -encoding utf-8 ...` used internally by Tcl's `clock` library), evaluates scripts in the caller's stack frame (`uplevel 1`), tracks the active sourced-file chain for crash diagnostics, and skips duplicate `src/components/*.tcl` files already sourced by an earlier `*_recursive.tcl` top.
   * **`::import_files` / `::create_links` / `::import_mss_component` Wrappers:** Route file registration calls through `::LiberoUtils` to deduplicate identical canonical paths across multiple `*_recursive.tcl` tops and block colliding basenames from different directories. Native Libero C++ commands are invoked via `InvokeNativeLiberoCmd`, which temporarily restores the exact global command name in `argv[0]` so Libero's internal C++ command router never fails with empty errors.
3. **Staged Execution Pipeline:** Executes the flow across 8 logged stages (`LogStage`), wrapped in a top-level `try ... on error` block that emits a complete diagnostic traceback (`LogErrorTrace`) if any Tcl or Libero command aborts.

```text
  [ Workspace & Config Init ] --> EnsureFolderStructure -> LoadConfiguration -> InitLogging -> ApplyEnvironmentVars
               |
  [ Stage 1: Env & Cores    ] --> CheckVault -> CheckWinPathLength -> CheckLiberoVersion -> SearchCores / DownloadCores
               |
  [ Stage 2: CLI & Kits     ] --> ParseArguments -> CheckSpecificKit
               |
  [ Stage 3: Project & SoC  ] --> (unless SKIP_PRJ) CreateNewProject -> PullHssSubtree -> ImportMss
               |
  [ Stage 4: Hierarchy      ] --> SourceRecursiveTcl (*_recursive.tcl) -> PickTopLevel -> set_root
               |
  [ Stage 5: Constraints    ] --> CollectConstraintSpec -> RegisterConstraintFiles -> OrganizeConstraintTools -> DeriveConstraints
               |
  [ Stage 6: Tool Config    ] --> build_design_hierarchy -> ConfigTool (SYNTHESIZE / PLACEROUTE / VERIFYTIMING)
               |
  [ Stage 7: Build Flow     ] --> (unless SKIP_BUILD) pre_synth -> SYNTHESIZE -> post_synth -> PLACEROUTE -> post_placeroute -> VERIFYTIMING
               |
  [ Stage 8: Programming    ] --> (unless SKIP_PROG) GENERATEPROGRAMMINGDATA -> post_prog_data -> GENERATEPROGRAMMINGFILE / SPI
```

### B. Schema-Validated Dict Engine & Decoupled Pipelines (`LiberoUtils.tcl`)
* **No Global Array Side-Effects:** Configuration data is parsed into an immutable nested Tcl `dict`, validated against `DefaultConfig`, and passed explicitly to procedures.
* **Decoupled Constraint Pipeline:** Separating *collection* (`CollectConstraintSpec`), *project registration* (`RegisterConstraintFiles` via `create_links` or `import_files`), and *tool organization* (`OrganizeConstraintTools` via `organize_tool_files`) ensures a timing file shared across `S`, `P`, and `V` is registered in the project once while being associated cleanly with all three tools using the right path (`src/constraints/...` in `link` mode vs. `build/constraint/...` in `import` mode).

---

## 7. `LiberoUtils` Procedure Reference

### Session State & Anti-Overwrite Guard Layer
| Procedure | Purpose |
| :--- | :--- |
| `ResetRunState` | Resets per-run component ownership (`sharedOwner`), sourced-file stacks, stage timers, and file registries before each execution. |
| `ResetFileRegistry` | Clears `registeredProjectFiles`, `registeredBasenames`, and `registeredMssFiles` when creating a fresh Libero project. |
| `InvokeNativeLiberoCmd` | Temporarily restores a wrapped Libero C++ command (`import_files`, `create_links`, `import_mss_component`) to its exact global `argv[0]` name during native execution and re-installs the wrapper inside a `finally` guard. |
| `DispatchFileRegistration` | Intercepts `import_files` and `create_links`, canonicalizes paths, filters out already-registered files (preventing overwrite prompts), errors on true basename collisions, and skips no-op calls. |
| `DispatchMssImport` | Intercepts `import_mss_component` to prevent duplicate `.cxz` imports and detect conflicting MSS archives. |
| `CanonicalizeCandidatePath` | Expands `$VAR` / `${VAR}` / `%VAR%` tokens and normalizes paths to forward slashes (`/`). *(Internal helper)* |
| `GetFileFlagBuckets` | Maps Libero file flags (`-hdl_source`, `-sdc`, `-io_pdc`, `-fp_pdc`, `-net_fdc`, etc.) to logical deduplication and collision buckets. *(Internal helper)* |

### Configuration & OS Environment Management
| Procedure | Purpose |
| :--- | :--- |
| `DefaultConfig` | Returns the canonical nested Tcl dictionary schema with safe default values for all sections. |
| `LoadConfiguration` | Reads `BuildCfg` or `BuildCfg.tcl`, strips full-line `#` comments, checks brace/quote balance and unescaped Windows backslashes, merges user settings with `DefaultConfig`, and validates mandatory fields. |
| `CfgGet` | Safely retrieves a nested key path from the configuration dict, returning a fallback default if absent. |
| `GetConstraintMode` | Resolves the active constraint mode (`"link"` or `"import"`), giving priority to CLI `constraints_mode:` over `constraints.mode` in `BuildCfg`. |
| `ApplyEnvironmentVars` | Validates, expands, normalizes, and sets `environment.vars` entries into `::env(...)` for the active Libero process (and optionally persists them to Windows `HKCU\Environment` when `persist_os 1` is enabled). |
| `ExpandEnvTokens` | Safely expands chained environment variable references without `eval`/`subst` command-execution side effects, guarding against circular references. *(Internal helper)* |
| `ResolveSourceFilePath` | Expands environment tokens, resolves relative paths against a base folder, and verifies the target file exists on disk. *(Internal helper)* |

### Logging, Procedure Tracing & Diagnostics
| Procedure | Purpose |
| :--- | :--- |
| `InitLogging` | Initializes `BuildLog.txt` (flushing any buffered pre-init messages) and configures debug/procedure tracing flags. |
| `LogStage` | Prints a prominent `========== <Stage> ==========` banner and records elapsed time for the previous stage. |
| `EnterProc` | Logs `[PROC] --> ENTER ::LiberoUtils::<Proc>` (when `logging.trace_procs` is `1`) and records the last entered procedure for crash reports. |
| `FinalizeLogging` | Logs total build elapsed time and summarizes unique registered files vs. prevented duplicate loads. |
| `LogErrorTrace` | Zero-dependency crash handler that prints the active stage, last entered procedure, active `*_recursive.tcl` top, sourced-file chain, call stack, and full Tcl traceback to both the GUI console and `BuildLog.txt`. |
| `GetCurrentStage` / `GetLastProc` | Accessors used by the top-level error handler to include stage and procedure context in the final abort summary. |
| `INFO_MSG` / `WARN_MSG` / `ERR_MSG` | Timestamped, caller-tagged message writers for console and log file output. |
| `DEBUG_MSG` / `DEBUG_DICT` / `DEBUG_ARRAY` | Conditional diagnostic loggers active when `logging.debug` is `1`. |

### Workspace, Vault & IP Catalog Cores
| Procedure | Purpose |
| :--- | :--- |
| `EnsureFolderStructure` | Verifies and creates missing standard subdirectories under `src/` (intentionally excluding `src/softconsole/hss` so `git subtree add` succeeds cleanly). |
| `CheckVault` | Compares `project.vault_location` against `$DefaultVault` and runs `change_vault_location` when a custom MegaVault path is specified. |
| `CheckWinPathLength` | Enforces `< 90` character working path length on Windows to prevent deep-path tool failures in Libero/Synplify. |
| `CheckLiberoVersion` | Compares `major.minor` of the running Libero executable (`get_libero_version`) against `project.version_tested` when set. |
| `SearchCores` | Scans `src/components/*.tcl` for `-core_vlnv` tags and returns a deduplicated list of required IP catalog cores. |
| `AssociateRepo` | Maps core vendor classes (`SystemBuilder`, `SolutionCore`, `MiV`, `SgCore`, `DirectCore`) to their Microchip IP repository URLs. |
| `DownloadCores` | Calls `download_core` for each discovered VLNV core so fresh vaults populate automatically before hierarchy creation. |
| `DeletePartialProject` / `RGlob` | Utility helpers for directory cleanup and recursive file globbing. |

### CLI Arguments, Project Creation & Multi-Top Hierarchy
| Procedure | Purpose |
| :--- | :--- |
| `ParseArguments` | Parses CLI `key:value` overrides (`family`, `die`, `package`, `speed`, `voltage`, `range`, `top`, `constraints_mode`) and flags (`SKIP_PRJ`, `SKIP_BUILD`, `SKIP_PROG`, kit presets). |
| `PrintHelp` | Displays supported CLI parameters, flags, and usage examples in the log. |
| `CheckSpecificKit` | Applies device parameter presets when `ICICLE_KIT`, `KIT300T`, or `SPLASHKIT` is passed on the CLI. |
| `CreateNewProject` | Resolves final device settings (CLI > Kit > `BuildCfg` > defaults), cleans any previous `build/` folder, resets the file registry, and invokes Libero's `new_project`. |
| `SourceRecursiveTcl` | Finds and sources all `*_recursive.tcl` scripts in `src/` (supporting both synthesis tops and testbench tops) and returns the list of discovered top-level module names. |
| `PickTopLevel` | Selects the active root module when multiple `*_recursive.tcl` files exist (CLI `top:<Name>` > `project.top_level` in `BuildCfg`). |

### Decoupled Constraints Pipeline
| Procedure | Purpose |
| :--- | :--- |
| `CollectConstraintSpec` | Parses `io`, `floorplan`, `fdc`, `ndc`, and `timing` lists from `BuildCfg`, verifies files on disk, deduplicates registration records, and preserves tool ordering (`SDC -> IO_PDC -> FP_PDC`). |
| `RegisterConstraintFiles` | Registers all unique constraint files in a single call using `create_links` (`mode "link"`) or `import_files` (`mode "import"`). |
| `OrganizeConstraintTools` | Associates the resolved constraint file lists (`src/constraints/...` in link mode or `build/constraint/...` in import mode) with `PLACEROUTE`, `SYNTHESIZE`, and `VERIFYTIMING`. |
| `OrganizeToolFilesUnique` | Deduplicates `-file` arguments per tool and executes `organize_tool_files`. |
| `LoadConstraints` | High-level entry point chaining `CollectConstraintSpec` → `RegisterConstraintFiles` → `OrganizeConstraintTools`. |
| `LoadRefKitConstraints` | Links or imports kit-specific reference pinout constraints when applicable (e.g., `SPLASHKIT`). |
| `DeriveConstraints` | Runs `derive_constraints_sdc` when `constraints.derive` is `1` to generate IP/PLL/XCVR timing constraints. |

### Tool Configuration, Execution, Hooks & SoC (MSS / HSS)
| Procedure | Purpose |
| :--- | :--- |
| `ConfigTool` | Translates `BuildCfg` keys under `tools.synthesize`, `tools.placeroute`, and `tools.verifytiming` into Libero `configure_tool` parameters. |
| `RunTool` | Executes `run_tool` for a given stage (`SYNTHESIZE`, `PLACEROUTE`, `VERIFYTIMING`, `GENERATEPROGRAMMINGDATA`, `GENERATEPROGRAMMINGFILE`, `GENERATE_SPI_FLASH_IMAGE`) if listed in `flow.commands`, logging execution duration. |
| `SourceScript` | Sources optional user Tcl hook scripts (`pre_synth`, `post_synth`, `post_placeroute`, `post_prog_data`, `post_prog_file`) from `src/userscripts/`. |
| `ImportMss` | Locates `pfsoc_mss(.exe)`, generates the PolarFire SoC `.cxz` component from `src/MSS/<mss_cfg>.cfg`, and imports it into the project with detailed C++ error context. |
| `PullHssSubtree` | Adds or updates the official PolarFire SoC Hart Software Services (`hart-software-services`) repository under `src/softconsole/hss` via `git subtree` matching `soc.hss_tag`. |

---

## 8. Known Libero SoC Quirks & Best Practices

1. **Re-Creating Projects in the Same Libero GUI Instance (`Unable to select die '...'`):**
   Libero SoC's internal C++ Project Manager caches device/die state across `new_project` calls within a single process. Running `new_project` a second time in the same GUI session (even after `close_project`) can falsely reject a valid die such as `MPFS250TS`.
   * **Solution:** Launch a fresh Libero instance when running full project creation, or pass `SKIP_PRJ` when re-running synthesis/place-and-route on an already-created project.
2. **Always Use Forward Slashes (`/`) in `BuildCfg.tcl` and Tcl Scripts:**
   Inside double quotes (`"..."`), Tcl interprets `\t`, `\n`, `\r`, etc. as control characters. Always write paths as `"C:/prj/my_repo/src"` (`LoadConfiguration` automatically detects and blocks unescaped Windows backslashes).
3. **Corporate PCs & Environment Persistence:**
   If corporate IT group policy restricts `HKCU\Environment` registry writes or `setx.exe`, set `environment.persist_os 0` in `BuildCfg.tcl`. Process-level `::env(...)` variables require zero admin rights and work seamlessly for Libero and all child tools (`Synplify`, `Place & Route`, `ModelSim`, `pfsoc_mss`).
4. **Keep Path Depth Short on Windows (`< 90` chars):**
   Clone repositories near the drive root (e.g., `C:/prj/<repo>`) so generated SmartDesign and Synplify subdirectories never exceed Windows `MAX_PATH` limits.