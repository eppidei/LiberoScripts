# ==============================================================================
# Microchip Libero SoC Automation Framework (v2.6)
# File        : BuildCfgTemplate.tcl
# Usage       : Copy or rename this template to ../src/BuildCfg.tcl (or BuildCfg)
#
# SYNTAX RULES:
#   1. Place '#' comments on their own line (do NOT place inline '#' comments
#      at the end of a key/value line).
#   2. Always use forward slashes '/' in paths inside quotes (e.g. "C:/MyPath").
#   3. Leave optional scalar fields as "" and optional list fields as {}.
#   4. Fields marked [MANDATORY] must keep a valid non-empty value.
# ==============================================================================

# ------------------------------------------------------------------------------
# LOGGING & DIAGNOSTICS
# ------------------------------------------------------------------------------
logging {
    # [MANDATORY] Enable verbose debug messages in log (0 = off, 1 = on)
    debug            0

    # Optional log file path (e.g. "./BuildLog.txt"); leave "" for console only
    logfile          ""

    # [MANDATORY] Mirror DEBUG_MSG lines to Libero GUI console when logfile != "" (0 | 1)
    debug_to_console 0

    # [MANDATORY] Log '[PROC] --> ENTER' for every utility procedure entered (0 | 1)
    trace_procs      1
}

# ------------------------------------------------------------------------------
# PORTABLE OS ENVIRONMENT VARIABLES
# ------------------------------------------------------------------------------
environment {
    # [MANDATORY] Environment persistence scope (1 | 0):
    #   1 = also save to Windows User Environment (HKCU\Environment) so opening
    #       the .prjx project later from Explorer/GUI still resolves variables.
    #   0 = set only inside the active Libero process (use on restricted/corporate
    #       PCs where registry/setx writes are blocked or not desired).
    persist_os 1

    # Optional list of environment variables to validate & set at startup.
    # Relative paths are resolved against the scripts/ directory.
    # Example:
    #   vars {
    #       {name "SOC_SRC_ROOT" value "../src"}
    #   }
    vars {}
}

# ------------------------------------------------------------------------------
# PROJECT IDENTIFICATION & VERSION CHECK
# ------------------------------------------------------------------------------
project {
    # [MANDATORY] Libero project name (cannot be empty)
    name           "MY_PROJECT_NAME"

    # [MANDATORY IF MULTIPLE *_recursive.tcl EXIST] Active root module name
    # (e.g. "CAM_TOP" or a testbench top). Leave "" if only one *_recursive.tcl
    # exists in src/, or override at runtime via CLI 'top:<ModuleName>'.
    top_level       ""

    # Optional multi-board / multi-family isolation flag (0 | 1):
    #   0 = source all *_recursive.tcl files in src/ (useful when loading both
    #       synthesis DUT and simulation testbench tops into one project).
    #   1 = source ONLY <top_level>_recursive.tcl (recommended when src/ holds
    #       multiple board/family SmartDesigns such as PolarFire + PolarFireSoC).
    only_active_top 0

    # Optional explicit list of top names whose <name>_recursive.tcl should be sourced
    recursive_tops  {}

    # Optional custom MegaVault path; leave "" to keep Libero's default vault
    vault_location  ""

    # Optional Libero <major>.<minor> version check (e.g. "2025.1"); leave "" to skip
    version_tested  ""
}

# ------------------------------------------------------------------------------
# TARGET FPGA / SOC DEVICE SETTINGS
# ------------------------------------------------------------------------------
device {
    # [MANDATORY unless overridden via CLI args or Kit flag (ICICLE_KIT, KIT300T, SPLASHKIT)]
    # Examples:
    #   PolarFire    : family "PolarFire"    die "MPF300T"  package "FCG1152" speed "-1"  part_range "EXT" voltage "1.0"
    #   PolarFireSoC : family "PolarFireSoC" die "MPFS250T" package "FCVG484" speed "STD" part_range "EXT" voltage "1.05"
    family                  "PolarFire"
    die                     "MPF300T"
    package                 "FCG1152"
    speed                   "-1"
    part_range              "EXT"
    voltage                 "1.0"

    # [MANDATORY] Default I/O standard passed to new_project (e.g. "LVCMOS 1.8V", "LVCMOS 3.3V")
    io_default_std          "LVCMOS 1.8V"

    # Optional G4-only (SmartFusion2 / IGLOO2) power settings; leave "" for PolarFire / PolarFireSoC
    pll_supply              ""
    vdd_ramp_time           ""

    # [MANDATORY] Pin reservation & controller flags required by new_project (0 | 1)
    restrict_location_pins  1
    reserve_migration_pins  1
    restrict_probe_pins     0
    restrict_spi_pins       0
    sys_ctrl_suspend_mode   0
}

# ------------------------------------------------------------------------------
# DESIGN CONSTRAINTS (LINK OR IMPORT)
# ------------------------------------------------------------------------------
constraints {
    # [MANDATORY] Constraint registration mode ("link" | "import"):
    #   "link"   = register constraints in-place from src/constraints via create_links
    #              so GUI edits (I/O Editor, ChipPlanner, Synplify) appear directly in Git
    #   "import" = copy constraint files into build/constraint via import_files
    mode      "link"

    # [MANDATORY] Run derive_constraints_sdc automatically (1 = yes, 0 = no)
    derive    1

    # Optional I/O PDC files in src/constraints (-io_pdc -> PLACEROUTE)
    # Example: io { "pins_bank2.pdc" "ddr4_io.pdc" }
    io        {}

    # Optional Floorplan PDC files in src/constraints (-fp_pdc -> PLACEROUTE)
    floorplan {}

    # Optional Synplify Netlist Constraint files in src/constraints (-net_fdc -> SYNTHESIZE)
    fdc       {}

    # Optional Compile-Point Constraint files in src/constraints (-ndc -> SYNTHESIZE)
    ndc       {}

    # Optional Timing SDC files with explicit tool association:
    #   S = SYNTHESIZE, P = PLACEROUTE, V = VERIFYTIMING (order defines priority)
    # Example:
    #   timing {
    #       {file "clocks.sdc"          tools {S P V}}
    #       {file "user_exceptions.sdc" tools {P V}}
    #   }
    timing    {}
}

# ------------------------------------------------------------------------------
# POLARFIRE SOC (MSS & HSS GIT SUBTREE)
# ------------------------------------------------------------------------------
soc {
    # Optional MSS Configurator basename in src/MSS without extension (e.g. "MSS_DESIGN")
    mss_cfg ""

    # Optional Hart Software Services release tag (e.g. "v2025.03"); leave "" to skip
    hss_tag ""
}

# ------------------------------------------------------------------------------
# EXTERNAL GIT REPOSITORIES (FETCHED INTO ../ext_repos/<name>)
# ------------------------------------------------------------------------------
ext_repos {
    # Target parent directory relative to project repository root
    base_dir     "ext_repos"

    # Default integration mode ("subtree" | "submodule"), overridable per repo entry
    default_mode "subtree"

    # Optional list of external repositories to fetch automatically.
    # Pin 'commit' (or 'ref') to an exact tested 40-char commit SHA for reproducible builds:
    #   {
    #       name   "cv32e40x"
    #       url    "https://github.com/openhwfoundation/cv32e40x.git"
    #       ref    "master"
    #       commit "d952cd63bc1b4eb58cd893c28ef8283c781e345e"
    #       mode   "subtree"
    #       squash 1
    #   }
    repos {}
}

# ------------------------------------------------------------------------------
# HEADLESS SOFTCONSOLE (ECLIPSE CDT) FIRMWARE BUILD
# ------------------------------------------------------------------------------
softconsole {
    # Enable automatic headless SoftConsole compilation (1 = yes, 0 = no)
    enable      0

    # Optional SoftConsole root path; leave "" to auto-detect from SC_INSTALL_DIR or C:/Microchip/SoftConsole-*
    install_dir ""

    # Pipeline stage ("pre_synth" | "pre_prog_data" | "post_flow")
    run_stage   "post_flow"

    # Optional list of Eclipse CDT projects under src/softconsole/ to build:
    #   {
    #       path      "my-baremetal-app"
    #       configs   {"Debug" "Release"}
    #       clean     1
    #       artifacts {}
    #   }
    projects {}
}

# ------------------------------------------------------------------------------
# EDA TOOL PARAMETER OVERRIDES (LEAVE "" TO KEEP LIBERO DEFAULTS)
# ------------------------------------------------------------------------------
tools {
    synthesize {
        active_implementation      ""
        auto_compile_point         ""
        block_mode                 ""
        cdc_min_regs               ""
        cdc_report                 ""
        clock_async                ""
        clock_data                 ""
        clock_gate_enable          ""
        clock_gate_thresh_global   ""
        clock_gate_thresh_row      ""
        clock_global               ""
        gb_count                   ""
        gb_max_rclkint_insertion   ""
        min_fanout_rclkint         ""
        ram_opt_power              ""
        retiming                   ""
        rom_to_logic               ""
        seq_shift_to_uram          ""
        synplify_options           ""
        synplify_tcl_file          ""
    }

    placeroute {
        timing_driven    ""
        power_driven     ""
        io_reg_combining ""
        gb_demotion      ""
        replication      ""
        effort_level     ""
        repair_min_delay ""
    }

    verifytiming {
        constraints_coverage                 ""
        format                               ""
        max_expanded_paths_timing            ""
        max_expanded_paths_violation         ""
        max_parallel_paths_timing            ""
        max_parallel_paths_violation         ""
        max_paths_interactive_report         ""
        max_paths_timing                     ""
        max_paths_violation                  ""
        max_timing_fast_hv_lt                ""
        max_timing_multi_corner              ""
        max_timing_slow_lv_ht                ""
        max_timing_slow_lv_lt                ""
        max_timing_violations_fast_hv_lt     ""
        max_timing_violations_multi_corner   ""
        max_timing_violations_slow_lv_ht     ""
        max_timing_violations_slow_lv_lt     ""
        min_timing_fast_hv_lt                ""
        min_timing_multi_corner              ""
        min_timing_slow_lv_ht                ""
        min_timing_slow_lv_lt                ""
        min_timing_violations_fast_hv_lt     ""
        min_timing_violations_multi_corner   ""
        min_timing_violations_slow_lv_ht     ""
        min_timing_violations_slow_lv_lt     ""
        slack_threshold_violation            ""
        smart_interactive                    ""
    }
}

# ------------------------------------------------------------------------------
# BUILD FLOW EXECUTION & CUSTOM TCL USER HOOKS
# ------------------------------------------------------------------------------
flow {
    # Optional list of Libero flow steps to execute automatically when running the script.
    # Valid commands:
    #   SYNTHESIZE
    #   PLACEROUTE
    #   VERIFYTIMING
    #   GENERATEPROGRAMMINGDATA
    #   GENERATEPROGRAMMINGFILE
    #   GENERATE_SPI_FLASH_IMAGE
    # Leave {} to stop after project creation, hierarchy build, and tool configuration.
    commands {}

    # Optional custom Tcl hook scripts located in src/userscripts/
    hooks {
        pre_synth       ""
        post_synth      ""
        post_placeroute ""
        post_prog_data  ""
        post_prog_file  ""
    }
}
