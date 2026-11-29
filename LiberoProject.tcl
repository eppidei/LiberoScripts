# Script by LDC
# Libero Template Source script tcl (Tcl Dict Architecture)
# To change Error, Warning, Info color Preferences->Log Window

set ConfigFileName "BuildCfg"

# ######### SECONDARY PARAMS #############
set resource_folder_rel_path "../src"
set install_loc [defvar_get -name ACTEL_SW_DIR]
set mss_config_loc "$install_loc/bin64/pfasc_mss"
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

package forget LiberoUtils
pkg_mkIndex $local_dir LiberoUtils.tcl
if {$local_dir ni $::auto_path} {
    set ::auto_path [linsert $::auto_path 0 $local_dir]
}
package require LiberoUtils 2.0

# #######################################################################################
# ##### THIS source override is to avoid sourcing same tcl in components multiple times
# ##### when more than one top level (*_recursive.tcl) is available in the design #######
# #######################################################################################

if {[info commands _source] eq ""} {
    rename source _source
}

proc source {file} {
    variable ::LiberoUtils::sharedOwner
    variable ::LiberoUtils::currentTop
    set fullpath [file normalize $file]

    # Apply special handling only to shared component files
    if {[string match */components/* $fullpath]} {
        if {[info exists sharedOwner($fullpath)]} {
            if {$sharedOwner($fullpath) ne $currentTop} {
                puts "Info: Skipping $file already sourced by $sharedOwner($fullpath)"
                return
            }
        } else {
            set sharedOwner($fullpath) $currentTop
        }
    }

    return [::_source $file]
}

# #######################################################################################
# ######################################## MAIN #########################################
# #######################################################################################

array unset ::LiberoUtils::sharedOwner
array set ::LiberoUtils::sharedOwner {}
set ::LiberoUtils::currentTop ""

set DebugThisScript 0
set mylog "stdout"

# CHECK AND CREATE WORKSPACE FOLDER STRUCTURE IF MISSING #
::LiberoUtils::EnsureFolderStructure $resource_folder_abs_path

# READ STRUCTURED DICT CONFIGURATION FILE #
set CfgDict [::LiberoUtils::LoadConfiguration $ConfigFileName $resource_folder_abs_path]

# DELETE OLD LOG IF WRITING TO A FILE #
if {$mylog ne "stdout" && [file exists $mylog]} {
    file delete -force $mylog
}

# PRINT MERGED CONFIGURATION DICT #
::LiberoUtils::DEBUG_DICT $DebugThisScript $CfgDict "CfgDict"

# CHECK VAULT, PATH LENGTH, AND LIBERO VERSION #
::LiberoUtils::CheckVault $CfgDict $DefaultVault
::LiberoUtils::CheckWinPathLength $OS
::LiberoUtils::CheckLiberoVersion $CfgDict

# COLLECT AND DOWNLOAD CATALOG CORES #
set CatalogCores [::LiberoUtils::SearchCores $local_dir $resource_folder_abs_path]
::LiberoUtils::DownloadCores $CatalogCores

# PARSE CLI ARGUMENTS AND KIT OVERRIDES #
lassign [::LiberoUtils::ParseArguments] ParamsDict VariablesList
::LiberoUtils::DEBUG_DICT $DebugThisScript $ParamsDict "ParamsDict_BeforeKit"

set ParamsDict [::LiberoUtils::CheckSpecificKit $ParamsDict $VariablesList]
::LiberoUtils::DEBUG_DICT $DebugThisScript $ParamsDict "ParamsDict_AfterKit"

if {"SKIP_PRJ" ni $VariablesList} {

    # CREATE LIBERO PROJECT #
    set ParamsDict [::LiberoUtils::CreateNewProject $ParamsDict $build_dir $CfgDict]

    # GENERATE AND IMPORT HSS / MSS IF SPECIFIED #
    ::LiberoUtils::PullHssSubtree $CfgDict $local_dir $resource_folder_abs_path
    ::LiberoUtils::ImportMss $CfgDict $resource_folder_abs_path $mss_config_loc

    # SOURCE HIERARCHICAL *_recursive.tcl SCRIPTS #
    set TopLevelList [::LiberoUtils::SourceRecursiveTcl $local_dir $resource_folder_abs_path]
    ::LiberoUtils::DEBUG_MSG $DebugThisScript "Top Level list in main script: $TopLevelList"

    # SET TOP LEVEL MODULE #
    if {[llength $TopLevelList] == 1} {
        set ActualTop [lindex $TopLevelList 0]
    } else {
        set ActualTop [::LiberoUtils::PickTopLevel $CfgDict $TopLevelList]
    }
    set TopPlusLib "${ActualTop}::work"
    ::LiberoUtils::DEBUG_MSG $DebugThisScript "TopPlusLib: $TopPlusLib"
    set_root -module $TopPlusLib

    # IMPORT USER & KIT CONSTRAINTS #
    ::LiberoUtils::LoadConstraints $CfgDict $constraint_path $build_dir $TopPlusLib
    ::LiberoUtils::LoadRefKitConstraints $VariablesList

    # DERIVE TIMING CONSTRAINTS #
    ::LiberoUtils::DeriveConstraints $CfgDict

    save_project

    # RESET SMARTDESIGN LAYOUT IF APPLICABLE #
    if {[catch {sd_reset_layout -sd_name $ActualTop} layoutErr]} {
        ::LiberoUtils::DEBUG_MSG $DebugThisScript "sd_reset_layout note for $ActualTop: $layoutErr"
    }

    # CONFIGURE SIMULATION & TESTBENCH #
    ::LiberoUtils::GenerateTclTestbench     $CfgDict $resource_folder_abs_path $build_dir $ActualTop
    ::LiberoUtils::GenerateSimTestbench     $CfgDict $resource_folder_abs_path $build_dir $ActualTop
    ::LiberoUtils::GenerateStimuliTestbench $CfgDict $resource_folder_abs_path $build_dir $ActualTop
    ::LiberoUtils::GenerateModelsimOptions  $CfgDict $resource_folder_abs_path $build_dir $ActualTop

    # BUILD DESIGN HIERARCHY #
    build_design_hierarchy

    # CONFIGURE TOOLS #
    ::LiberoUtils::ConfigTool $CfgDict SYNTHESIZE
    ::LiberoUtils::ConfigTool $CfgDict PLACEROUTE
    ::LiberoUtils::ConfigTool $CfgDict VERIFYTIMING

    save_project
}

if {"SKIP_BUILD" ni $VariablesList} {

    ::LiberoUtils::SourceScript $CfgDict pre_synth $resource_folder_abs_path

    ::LiberoUtils::RunTool $CfgDict SYNTHESIZE

    set state [get_tool_state -name {SYNTHESIZE}]
    puts "Info: SYNTHESIZE $state"
    if {$state eq "Tool executed" || $state eq "Tool successfully run"} {
        ::LiberoUtils::SourceScript $CfgDict post_synth $resource_folder_abs_path
    }

    ::LiberoUtils::RunTool $CfgDict PLACEROUTE

    set state [get_tool_state -name {PLACEROUTE}]
    puts "Info: PLACEROUTE $state"
    if {$state eq "Tool executed" || $state eq "Tool successfully run"} {
        ::LiberoUtils::SourceScript $CfgDict post_placeroute $resource_folder_abs_path
    }

    ::LiberoUtils::RunTool $CfgDict VERIFYTIMING
}

if {"SKIP_PROG" ni $VariablesList} {

    ::LiberoUtils::RunTool $CfgDict GENERATEPROGRAMMINGDATA

    set state [get_tool_state -name {GENERATEPROGRAMMINGDATA}]
    puts "Info: GENERATEPROGRAMMINGDATA $state"
    if {$state eq "Tool executed" || $state eq "Tool successfully run"} {
        ::LiberoUtils::SourceScript $CfgDict post_prog_data $resource_folder_abs_path
        generate_design_initialization_data
    }

    ::LiberoUtils::RunTool $CfgDict GENERATEPROGRAMMINGFILE
    ::LiberoUtils::RunTool $CfgDict GENERATE_SPI_FLASH_IMAGE

    set state [get_tool_state -name {GENERATEPROGRAMMINGFILE}]
    puts "Info: GENERATEPROGRAMMINGFILE $state"
    if {$state eq "Tool executed" || $state eq "Tool successfully run"} {
        ::LiberoUtils::SourceScript $CfgDict post_prog_file $resource_folder_abs_path
    }
}

save_project