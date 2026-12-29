# Script by LDC
# Libero Template Source script tcl (Dict Architecture + Decoupled Linking + Tracing)
# To change Error, Warning, Info color Preferences->Log Window

# Restore native Tcl/Libero commands first if re-running inside the same Libero GUI session
if {[info commands ::_source] ne ""} {
    if {[info commands ::source] ne ""} {
        rename ::source ""
    }
    rename ::_source ::source
}
foreach _wrappedCmd {import_files create_links import_mss_component} {
    if {[info commands ::_libero_orig_${_wrappedCmd}] ne ""} {
        if {[info commands ::${_wrappedCmd}] ne ""} {
            rename ::${_wrappedCmd} ""
        }
        rename ::_libero_orig_${_wrappedCmd} ::${_wrappedCmd}
    } elseif {[info commands ::_${_wrappedCmd}] ne ""} {
        # Auto-heal session state from earlier ::_<cmd> wrapper
        if {[info commands ::${_wrappedCmd}] ne ""} {
            rename ::${_wrappedCmd} ""
        }
        rename ::_${_wrappedCmd} ::${_wrappedCmd}
    }
    if {[info commands ::_libero_wrap_${_wrappedCmd}] ne ""} {
        rename ::_libero_wrap_${_wrappedCmd} ""
    }
}
unset -nocomplain _wrappedCmd

# Supports either "BuildCfg" or "BuildCfg.tcl" in ../src
set ConfigFileName "BuildCfg"

# ######### SECONDARY PARAMS #############
set resource_folder_rel_path "../src"
set install_loc [defvar_get -name ACTEL_SW_DIR]
set mss_config_loc [file normalize [file join $install_loc bin64 pfsoc_mss]]
if {[info script] ne ""} {
    set local_dir [file dirname [file normalize [info script]]]
} else {
    set local_dir [pwd]
}
set build_dir [file normalize [file join $local_dir .. build]]
set ThisScriptName $argv0
set OS [lindex $tcl_platform(os) 0]
set resource_folder_abs_path [file normalize [file join $local_dir $resource_folder_rel_path]]
set constraint_path [file normalize [file join $resource_folder_abs_path constraints]]
set DefaultVault "C:/Microchip/Libero_SoC_2025.1/MegaVault/Libero_SoC_v2025.1_MegaVault"

# Load LiberoUtils directly so line numbers stay exact and stale pkgIndex.tcl files cannot shadow edits
package forget LiberoUtils
source [file join $local_dir LiberoUtils.tcl]
package require LiberoUtils 2.6

# #######################################################################################
# ##### COMMAND WRAPPERS
# #######################################################################################

rename ::source ::_source

proc ::source {args} {
    variable ::LiberoUtils::sharedOwner
    variable ::LiberoUtils::currentTop
    variable ::LiberoUtils::sourcedFileStack
    variable ::LiberoUtils::failedSourcedChain

    if {[llength $args] == 1} {
        set file [lindex $args 0]
    } elseif {[llength $args] == 3 && [lindex $args 0] eq "-encoding"} {
        set file [lindex $args 2]
    } else {
        return [uplevel 1 [list ::_source {*}$args]]
    }

    set fullpath [file normalize $file]

    if {$currentTop ne "" && [string match "*/components/*" $fullpath]} {
        if {[info exists sharedOwner($fullpath)]} {
            if {$sharedOwner($fullpath) ne $currentTop} {
                ::LiberoUtils::INFO_MSG "Skipping component script $file (already sourced by $sharedOwner($fullpath))"
                return
            }
        } else {
            set sharedOwner($fullpath) $currentTop
        }
    }

    set isTclRuntime [string match -nocase "*tcl8*" $fullpath]
    if {!$isTclRuntime} {
        lappend sourcedFileStack $fullpath
    }

    try {
        return [uplevel 1 [list ::_source {*}$args]]
    } on error {errMsg errOpts} {
        if {!$isTclRuntime && [llength $failedSourcedChain] == 0} {
            set failedSourcedChain $sourcedFileStack
        }
        return -options $errOpts $errMsg
    } finally {
        if {!$isTclRuntime && [llength $sourcedFileStack] > 0} {
            set sourcedFileStack [lrange $sourcedFileStack 0 end-1]
        }
    }
}

if {[info commands ::import_files] ne ""} {
    rename ::import_files ::_libero_orig_import_files
    proc ::import_files {args} {
        return [uplevel 1 [list ::LiberoUtils::DispatchFileRegistration import_files $args]]
    }
}

if {[info commands ::create_links] ne ""} {
    rename ::create_links ::_libero_orig_create_links
    proc ::create_links {args} {
        return [uplevel 1 [list ::LiberoUtils::DispatchFileRegistration create_links $args]]
    }
}

if {[info commands ::import_mss_component] ne ""} {
    rename ::import_mss_component ::_libero_orig_import_mss_component
    proc ::import_mss_component {args} {
        return [uplevel 1 [list ::LiberoUtils::DispatchMssImport $args]]
    }
}

# #######################################################################################
# ######################################## MAIN #########################################
# #######################################################################################

::LiberoUtils::ResetRunState

set DebugThisScript 0
set mylog "stdout"

try {
    # CHECK AND CREATE WORKSPACE FOLDER STRUCTURE IF MISSING #
    ::LiberoUtils::LogStage "Workspace & Configuration Initialization"
    ::LiberoUtils::EnsureFolderStructure $resource_folder_abs_path

    # READ DICT CONFIGURATION (DEFAULT BuildCfg OR CLI cfg:<file>), INITIALIZE LOGGING & APPLY OS ENV #
    set EffectiveConfigFile [::LiberoUtils::ExtractCliConfigFile $ConfigFileName]
    set CfgDict [::LiberoUtils::LoadConfiguration $EffectiveConfigFile $resource_folder_abs_path]
    ::LiberoUtils::InitLogging $CfgDict
    ::LiberoUtils::ApplyEnvironmentVars $CfgDict $local_dir

    # PRINT MERGED CONFIGURATION DICT TO DEBUG LOG #
    ::LiberoUtils::DEBUG_DICT $DebugThisScript $CfgDict "CfgDict"

    # STAGE 1: ENVIRONMENT, VAULT & CORE MANAGEMENT #
    ::LiberoUtils::LogStage "Environment, Vault & Core Check"
    ::LiberoUtils::CheckVault $CfgDict $DefaultVault
    ::LiberoUtils::CheckWinPathLength $OS
    ::LiberoUtils::CheckLiberoVersion $CfgDict

    set CatalogCores [::LiberoUtils::SearchCores $local_dir $resource_folder_abs_path]
    ::LiberoUtils::DownloadCores $CatalogCores

    # STAGE 2: CLI ARGUMENTS & KIT OVERRIDES #
    ::LiberoUtils::LogStage "CLI Arguments & Kit Resolution"
    lassign [::LiberoUtils::ParseArguments] ParamsDict VariablesList
    ::LiberoUtils::DEBUG_DICT $DebugThisScript $ParamsDict "ParamsDict_BeforeKit"

    set ParamsDict [::LiberoUtils::CheckSpecificKit $ParamsDict $VariablesList]
    ::LiberoUtils::DEBUG_DICT $DebugThisScript $ParamsDict "ParamsDict_AfterKit"

    if {"ONLY_SC" in $VariablesList} {
        foreach _skipFlag {SKIP_PRJ SKIP_BUILD SKIP_PROG} {
            if {$_skipFlag ni $VariablesList} {
                lappend VariablesList $_skipFlag
            }
        }
        unset -nocomplain _skipFlag
        ::LiberoUtils::INFO_MSG "ONLY_SC flag detected; skipping FPGA project/build/prog stages to run headless SoftConsole build."
    }

    # EXTERNAL GIT REPOSITORIES SYNC (SUBTREE / SUBMODULE IN ext_repos/) #
    if {"SKIP_EXT_REPOS" ni $VariablesList} {
        ::LiberoUtils::LogStage "External Repositories Sync (ext_repos)"
        ::LiberoUtils::SyncExtRepos $CfgDict $local_dir $resource_folder_abs_path $VariablesList
    } else {
        ::LiberoUtils::INFO_MSG "SKIP_EXT_REPOS flag detected; skipping external repositories sync."
    }

    set scBuildDone 0
    set scRunStage  [string tolower [string trim [::LiberoUtils::CfgGet $CfgDict {softconsole run_stage} "post_flow"]]]

    if {"SKIP_PRJ" ni $VariablesList} {

        # STAGE 3: PROJECT CREATION & SOC IMPORT #
        ::LiberoUtils::LogStage "Project Creation & SoC Setup"
        set ParamsDict [::LiberoUtils::CreateNewProject $ParamsDict $build_dir $CfgDict]

        ::LiberoUtils::PullHssSubtree $CfgDict $local_dir $resource_folder_abs_path
        ::LiberoUtils::ImportMss $CfgDict $resource_folder_abs_path $mss_config_loc

        # STAGE 4: HIERARCHY SOURCING & TOP-LEVEL SELECTION (SYNTHESIS OR TESTBENCH TOPS) #
        ::LiberoUtils::LogStage "Design Hierarchy & Top-Level Setup"
        set TopLevelList [::LiberoUtils::SourceRecursiveTcl $local_dir $resource_folder_abs_path $CfgDict $ParamsDict]
        ::LiberoUtils::DEBUG_MSG $DebugThisScript "Top Level list in main script: $TopLevelList"

        set ActualTop [::LiberoUtils::PickTopLevel $CfgDict $TopLevelList $ParamsDict]
        set TopPlusLib "${ActualTop}::work"
        ::LiberoUtils::INFO_MSG "Setting design root module to $TopPlusLib"
        set_root -module $TopPlusLib

        # STAGE 5: DECOUPLED CONSTRAINT REGISTRATION & TOOL ORGANIZATION #
        ::LiberoUtils::LogStage "Constraint Registration, Organization & Derivation"
        ::LiberoUtils::LoadConstraints $CfgDict $constraint_path $build_dir $TopPlusLib
        ::LiberoUtils::LoadRefKitConstraints $VariablesList $CfgDict $constraint_path $build_dir $TopPlusLib
        ::LiberoUtils::DeriveConstraints $CfgDict

        save_project

        # RESET SMARTDESIGN LAYOUT IF APPLICABLE #
        if {[catch {sd_reset_layout -sd_name $ActualTop} layoutErr]} {
            ::LiberoUtils::DEBUG_MSG $DebugThisScript "sd_reset_layout skipped/note for $ActualTop: $layoutErr"
        }

        # STAGE 6: HIERARCHY BUILD & TOOL CONFIGURATION #
        ::LiberoUtils::LogStage "Build Design Hierarchy & Configure Tools"
        build_design_hierarchy

        ::LiberoUtils::ConfigTool $CfgDict SYNTHESIZE
        ::LiberoUtils::ConfigTool $CfgDict PLACEROUTE
        ::LiberoUtils::ConfigTool $CfgDict VERIFYTIMING

        save_project
    } else {
        ::LiberoUtils::INFO_MSG "SKIP_PRJ flag detected; skipping project creation phase."
    }

    if {"SKIP_BUILD" ni $VariablesList} {

        # STAGE 7: SYNTHESIS, PLACE & ROUTE, AND TIMING VERIFICATION #
        ::LiberoUtils::LogStage "Build Execution (Synth / PlaceRoute / Timing)"

        if {$scRunStage eq "pre_synth" && "SKIP_SC" ni $VariablesList} {
            ::LiberoUtils::LogStage "Headless SoftConsole Build (pre_synth)"
            ::LiberoUtils::BuildSoftConsole $CfgDict $local_dir $resource_folder_abs_path $build_dir 0
            set scBuildDone 1
        }

        ::LiberoUtils::SourceScript $CfgDict pre_synth $resource_folder_abs_path

        ::LiberoUtils::RunTool $CfgDict SYNTHESIZE

        set state [get_tool_state -name {SYNTHESIZE}]
        ::LiberoUtils::INFO_MSG "SYNTHESIZE state: $state"
        if {$state eq "Tool executed" || $state eq "Tool successfully run"} {
            ::LiberoUtils::SourceScript $CfgDict post_synth $resource_folder_abs_path
        }

        ::LiberoUtils::RunTool $CfgDict PLACEROUTE

        set state [get_tool_state -name {PLACEROUTE}]
        ::LiberoUtils::INFO_MSG "PLACEROUTE state: $state"
        if {$state eq "Tool executed" || $state eq "Tool successfully run"} {
            ::LiberoUtils::SourceScript $CfgDict post_placeroute $resource_folder_abs_path
        }

        ::LiberoUtils::RunTool $CfgDict VERIFYTIMING
    } else {
        ::LiberoUtils::INFO_MSG "SKIP_BUILD flag detected; skipping synthesis/place-and-route phase."
    }

    if {"SKIP_PROG" ni $VariablesList} {

        # STAGE 8: BITSTREAM & PROGRAMMING GENERATION #
        ::LiberoUtils::LogStage "Programming Data & Bitstream Generation"

        if {$scRunStage eq "pre_prog_data" && !$scBuildDone && "SKIP_SC" ni $VariablesList} {
            ::LiberoUtils::LogStage "Headless SoftConsole Build (pre_prog_data)"
            ::LiberoUtils::BuildSoftConsole $CfgDict $local_dir $resource_folder_abs_path $build_dir 0
            set scBuildDone 1
        }

        ::LiberoUtils::RunTool $CfgDict GENERATEPROGRAMMINGDATA

        set state [get_tool_state -name {GENERATEPROGRAMMINGDATA}]
        ::LiberoUtils::INFO_MSG "GENERATEPROGRAMMINGDATA state: $state"
        if {$state eq "Tool executed" || $state eq "Tool successfully run"} {
            ::LiberoUtils::SourceScript $CfgDict post_prog_data $resource_folder_abs_path
            generate_design_initialization_data
        }

        ::LiberoUtils::RunTool $CfgDict GENERATEPROGRAMMINGFILE
        ::LiberoUtils::RunTool $CfgDict GENERATE_SPI_FLASH_IMAGE

        set state [get_tool_state -name {GENERATEPROGRAMMINGFILE}]
        ::LiberoUtils::INFO_MSG "GENERATEPROGRAMMINGFILE state: $state"
        if {$state eq "Tool executed" || $state eq "Tool successfully run"} {
            ::LiberoUtils::SourceScript $CfgDict post_prog_file $resource_folder_abs_path
        }
    } else {
        ::LiberoUtils::INFO_MSG "SKIP_PROG flag detected; skipping programming phase."
    }

    if {!$scBuildDone} {
        if {"SKIP_SC" in $VariablesList} {
            ::LiberoUtils::INFO_MSG "SKIP_SC flag detected; skipping headless SoftConsole build."
        } elseif {"ONLY_SC" in $VariablesList || [string trim [::LiberoUtils::CfgGet $CfgDict {softconsole enable} 0]] eq "1"} {
            ::LiberoUtils::LogStage "Headless SoftConsole Firmware Build"
            ::LiberoUtils::BuildSoftConsole $CfgDict $local_dir $resource_folder_abs_path $build_dir [expr {"ONLY_SC" in $VariablesList}]
            set scBuildDone 1
        }
    }

    if {"ONLY_SC" ni $VariablesList} {
        if {"SKIP_PRJ" in $VariablesList} {
            catch {save_project}
        } else {
            save_project
        }
    }
    ::LiberoUtils::FinalizeLogging

} on error {errMsg errOpts} {
    ::LiberoUtils::LogErrorTrace $errMsg $errOpts
    error "Aborted in stage '[::LiberoUtils::GetCurrentStage]' (proc [::LiberoUtils::GetLastProc]): $errMsg"
}