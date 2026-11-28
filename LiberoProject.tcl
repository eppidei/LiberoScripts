# Script by LDC
# Libero Template Source script tcl
# To change Error, Warning, Info color Preferences->Log Window

set ConfigFileName "BuildCfg"

# ######### SECONDARY PARAMS #############
set resource_folder_rel_path "../src"
set constraint_path $resource_folder_rel_path/constraints
set install_loc [defvar_get -name ACTEL_SW_DIR]
set mss_config_loc "$install_loc/bin64/pfasc_mss"
if {[info script] ne ""} {
    set local_dir [file dirname [file normalize [info script]]]
} else {
    set local_dir [pwd]
}
set build_dir [file normalize $local_dir/../build]
set ThisScriptName $argv0
set OS [lindex $tcl_platform(os) 0]
set resource_folder_abs_path [file normalize $local_dir/$resource_folder_rel_path]
set DefaultVault "C:/Microchip/Libero_SoC_2025.1/MegaVault/Libero_SoC_v2025.1_MegaVault"

package forget LiberoUtils
pkg_mkIndex $local_dir *.tcl
lappend ::auto_path $local_dir
package require LiberoUtils 1.0

# #######################################################################################
# ##### THIS source override is to avoid to source same tcl in components multiple times
# ##### when more than one top level (*_recursive.tcl) is available in the design #######
# #######################################################################################

if {[info commands _source] eq ""} {
    rename source _source
}

proc source {file} {
    variable ::LiberoUtils::sharedOwner
    variable ::LiberoUtils::currentTop
    set fullpath [file normalize $file]
    #
    # Apply special handling only to shared files
    #
    if {[string match */components/* $fullpath]} {

        if {[info exists sharedOwner($fullpath)]} {

            # File already belongs to another top
            if {$sharedOwner($fullpath) ne $currentTop} {
                puts "Info: Skipping $file already sourced by $sharedOwner($fullpath)"
                return
            }

            # Same top -> allow sourcing again
        } else {
            # First time this shared file is seen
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

array set CfgDataArray {}
# these params are set internally to procedures based on inputs provided by the user or default values
array set ParamArray {}
set VariablesList ""
set CatalogCores ""
set TopLevel ""
set DebugThisScript 0
set mylog "stdout"

# CHECK AND CREATE WORKSPACE FOLDER STRUCTURE IF MISSING #
LiberoUtils::EnsureFolderStructure $resource_folder_abs_path

# READ CONFIGURATION FILE , PROPERTIES ARE STORED IN CfgDataArray #
if {![LiberoUtils::LoadConfiguration $ConfigFileName CfgDataArray $resource_folder_abs_path]} {
    error "Need a property file named $ConfigFileName in $resource_folder_abs_path"
}

#### deleting old log if writing to a file
if {$mylog ne "stdout" && [file exists $mylog]} {
    file delete $mylog
}
##### printing configurations
LiberoUtils::DEBUG_ARRAY $DebugThisScript CfgDataArray

LiberoUtils::CheckVault CfgDataArray $DefaultVault

# parameters passed by reference are in-outs used to modify variables in the main
# CHECK PATH LENGTH FOR WINDOWS MACHINES #
LiberoUtils::CheckWinPathLength $OS

# COMPARE ACTUAL LIBERO VERSION WITH THE TESTED VERSION SPECIFIED IN CONFIGURATION FILE #
LiberoUtils::CheckLiberoVersion CfgDataArray

# COLLECT LIST OF CORE USED BY PARSING THE resource_folder_rel_path DIRECTORY #
LiberoUtils::SearchCores $local_dir $resource_folder_abs_path CatalogCores

# DOWNLOADS CORES USED #
LiberoUtils::DownloadCores $CatalogCores

# CONFIGURE PARAMETERS and/or VARIABLES SPECIFIED IN COMMAND LINE ARGUMENTS , STORED RESPECTIVELY IN ParamArray and VariablesList #
LiberoUtils::ParseArguments ParamArray VariablesList
LiberoUtils::DEBUG_MSG $DebugThisScript "ParamArray Before Kit"
parray ParamArray

# CHECK IF WE ASKED TO REGENERATE THE PROJECT ON A KNOWN DEV KIT IN COMMAND LINE #
LiberoUtils::CheckSpecificKit ParamArray $VariablesList
LiberoUtils::DEBUG_MSG $DebugThisScript "ParamArray After Kit"
parray ParamArray


if { [lsearch -exact $VariablesList SKIP_PRJ] == -1 } {

    # CREATES THE PROJECT #
    LiberoUtils::CreateNewProject ParamArray $build_dir CfgDataArray

    # GENERATE AND IMPORT MSS AND HSS IF PRESENT
    LiberoUtils::PullHssSubtree CfgDataArray $local_dir $resource_folder_abs_path
    LiberoUtils::ImportMss CfgDataArray $resource_folder_abs_path $mss_config_loc

    # SOURCES THE TCL FILES IN resource_folder_rel_path, TYPICALLY CREATED BY EXPORT HIERARCHICAL TCL COMMAND #
    LiberoUtils::SourceRecursiveTcl $local_dir $resource_folder_abs_path TopLevel
    LiberoUtils::DEBUG_MSG $DebugThisScript " Top Level list in main script $TopLevel"

    # SET TOP LEVEL MODULE # TO DO GENERALIZE work library
    if {[llength $TopLevel]==1} {
        set TopPlusLib [join [list $TopLevel :: work] ""]
        set ActualTop $TopLevel
    } else {
        LiberoUtils::PickTopLevel CfgDataArray $TopLevel PickedTopLevel
        set TopPlusLib [join [list $PickedTopLevel :: work] ""]
        set ActualTop $PickedTopLevel
    }
    LiberoUtils::DEBUG_MSG $DebugThisScript " TopPlusLib $TopPlusLib"
    set_root -module "$TopPlusLib"

    # IMPORTS IO CONSTRAINTS #
    ::LiberoUtils::LoadConstraints ParamArray CfgDataArray $constraint_path $build_dir $TopPlusLib
    # IMPORTS REF IO CONSTRAINTS (in case a standard kit has been specified as TCL argument) #
    ::LiberoUtils::LoadRefKitConstraints $VariablesList

    # DERIVE TIMING CONSTRAINTS #
    ::LiberoUtils::DeriveConstraints CfgDataArray

    # SAVES PROJECT
    save_project

    # RESET TOP LEVEL LAYOUT
    sd_reset_layout -sd_name $ActualTop

    # GENERATE TESTBENCH
    ::LiberoUtils::GenerateTclTestbench CfgDataArray $resource_folder_abs_path $build_dir $ActualTop
    ::LiberoUtils::GenerateSimTestbench CfgDataArray $resource_folder_abs_path $build_dir $ActualTop
    ::LiberoUtils::GenerateStimuliTestbench CfgDataArray $resource_folder_abs_path $build_dir $ActualTop
    ::LiberoUtils::GenerateModelsimOptions CfgDataArray $resource_folder_abs_path $build_dir $ActualTop

    # BUILDS DESIGN #
    build_design_hierarchy

    # CONFIGURE TOOLS #
    set tool_type SYNTHESIZE
    ::LiberoUtils::ConfigTool CfgDataArray $tool_type
    set tool_type PLACEROUTE
    ::LiberoUtils::ConfigTool CfgDataArray $tool_type

    # SAVES PROJECT
    save_project

}

if { [lsearch -exact $VariablesList SKIP_BUILD] == -1 } {

    # RUN AN OPTIONAL CUSTOM SCRIPT BEFORE SYNTHESIS
    set script_type PreSynthUserScript
    ::LiberoUtils::SourceScript CfgDataArray $script_type $resource_folder_abs_path

    set tool_type SYNTHESIZE
    ::LiberoUtils::RunTool CfgDataArray $tool_type

    # RUN AN OPTIONAL CUSTOM SCRIPT POST SYNTHESIS
    set script_type PostSynthUserScript
    set state [get_tool_state -name {SYNTHESIZE}]
    puts "Info: SYNTHESIZE $state"
    if {$state=="Tool executed" || $state=="Tool successfully run"} {
        ::LiberoUtils::SourceScript CfgDataArray $script_type $resource_folder_abs_path
    }

    set tool_type PLACEROUTE
    ::LiberoUtils::RunTool CfgDataArray $tool_type

    # RUN AN OPTIONAL CUSTOM SCRIPT POST P&R
    set script_type PostPlaceRouteUserScript
    set state [get_tool_state -name {PLACEROUTE}]
    puts "Info: PLACEROUTE $state"
    if {$state=="Tool executed" || $state=="Tool successfully run"} {
        ::LiberoUtils::SourceScript CfgDataArray $script_type $resource_folder_abs_path
    }

    set tool_type VERIFYTIMING
    ::LiberoUtils::RunTool CfgDataArray $tool_type

}

if { [lsearch -exact $VariablesList SKIP_PROG] == -1 } {

    set tool_type GENERATEPROGRAMMINGDATA
    ::LiberoUtils::RunTool CfgDataArray $tool_type

    # RUN AN OPTIONAL CUSTOM SCRIPT POST PROGRAMMING DATA
    set script_type PostProgrammingDataUserScript
    set state [get_tool_state -name {GENERATEPROGRAMMINGDATA}]
    puts "Info: GENERATEPROGRAMMINGDATA $state"
    if {$state=="Tool executed" || $state=="Tool successfully run"} {
        # after 10000 ms

        ::LiberoUtils::SourceScript CfgDataArray $script_type $resource_folder_abs_path
        generate_design_initialization_data
    }

    set tool_type GENERATEPROGRAMMINGFILE
    ::LiberoUtils::RunTool CfgDataArray $tool_type

    set tool_type GENERATE_SPI_FLASH_IMAGE
    ::LiberoUtils::RunTool CfgDataArray $tool_type

    set script_type PostProgrammingFileUserScript
    set state [get_tool_state -name {GENERATEPROGRAMMINGFILE}]
    puts "Info: GENERATEPROGRAMMINGFILE $state"
    if {$state=="Tool executed" || $state=="Tool successfully run"} {
        ::LiberoUtils::SourceScript CfgDataArray $script_type $resource_folder_abs_path
    }

}

save_project

# ####### TO BE DONE : try to use links for hdl/constraints, option for logfile , add example of typical client script######################################