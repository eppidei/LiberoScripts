package require Tcl 8.6

namespace eval ::LiberoUtils {

    namespace export \
        EnsureFolderStructure \
        DeletePartialProject \
        DefaultConfig \
        CfgGet \
        LoadConfiguration \
        DEBUG_MSG \
        DEBUG_DICT \
        DEBUG_ARRAY \
        SearchCores \
        AssociateRepo \
        DownloadCores \
        CheckLiberoVersion \
        CheckWinPathLength \
        PrintHelp \
        ParseArguments \
        CheckSpecificKit \
        CreateNewProject \
        SourceRecursiveTcl \
        PickTopLevel \
        LoadConstraints \
        LoadRefKitConstraints \
        DeriveConstraints \
        SourceScript \
        FindTbName \
        FindTbComponents \
        GenerateTclTestbench \
        GenerateSimTestbench \
        GenerateStimuliTestbench \
        GenerateModelsimOptions \
        ConfigTool \
        RunTool \
        ImportMss \
        PullHssSubtree \
        CheckVault

    variable version 2.0
    variable MyDescription "LiberoUtils (Dict Architecture)"
    variable home [file dirname [file normalize [info script]]]

    # Shared component tracking for *_recursive.tcl source override
    variable currentTop ""
    variable sharedOwner
    array set sharedOwner {}

    # Schema paths whose values are nested sub-dicts (rather than scalar/list leaves)
    variable nestedDictPaths {
        {logging}
        {project}
        {device}
        {constraints}
        {soc}
        {testbench}
        {testbench modelsim}
        {tools}
        {tools synthesize}
        {tools placeroute}
        {tools verifytiming}
        {flow}
        {flow hooks}
    }
}

# ==============================================================================
# CONFIGURATION SCHEMA & DICT HELPERS
# ==============================================================================

proc ::LiberoUtils::DefaultConfig {} {
    return {
        logging {
            debug   0
            logfile ""
        }
        project {
            name           ""
            top_level      ""
            vault_location ""
            version_tested ""
        }
        device {
            family                  ""
            die                     ""
            package                 ""
            speed                   ""
            part_range              ""
            voltage                 ""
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
            derive    1
            io        {}
            floorplan {}
            timing    {}
        }
        soc {
            mss_cfg ""
            hss_tag ""
        }
        testbench {
            tcl_script     ""
            sim_files      {}
            stimuli_files  {}
            stimuli_passed {}
            modelsim {
                module_name     ""
                custom_do       ""
                include_do      ""
                log_all_signals ""
                time_unit       ""
                time_unit_base  ""
                precision       ""
                precision_base  ""
                runtime         ""
            }
        }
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
        flow {
            commands {}
            hooks {
                pre_synth       ""
                post_synth      ""
                post_placeroute ""
                post_prog_data  ""
                post_prog_file  ""
            }
        }
    }
}

proc ::LiberoUtils::CfgGet {cfgDict keyPath {default ""}} {
    if {[dict exists $cfgDict {*}$keyPath]} {
        return [dict get $cfgDict {*}$keyPath]
    }
    return $default
}

proc ::LiberoUtils::MergeWithSchema {schemaDict userDict {prefixPath {}}} {
    variable nestedDictPaths

    if {[catch {set itemCount [llength $userDict]} err] || ($itemCount % 2) != 0} {
        set loc [expr {[llength $prefixPath] ? [join $prefixPath .] : "top-level"}]
        error "Invalid dictionary syntax in BuildCfg section '$loc' (unbalanced braces or odd key/value count)."
    }

    set merged $schemaDict
    dict for {k v} $userDict {
        set curPath [concat $prefixPath [list $k]]
        if {![dict exists $schemaDict $k]} {
            puts "Warning: Unknown configuration key '[join $curPath .]' in BuildCfg (kept as-is)"
            dict set merged $k $v
        } elseif {$curPath in $nestedDictPaths} {
            set subSchema [dict get $schemaDict $k]
            dict set merged $k [MergeWithSchema $subSchema $v $curPath]
        } else {
            dict set merged $k $v
        }
    }
    return $merged
}

proc ::LiberoUtils::LoadConfiguration {cfg_file {src_dir "../src"}} {
    global DebugThisScript
    global mylog

    set cfg_path [file normalize [file join $src_dir $cfg_file]]
    if {![file exists $cfg_path]} {
        error "Configuration file not found: $cfg_path"
    }

    set fd [open $cfg_path r]
    set rawText [read $fd 1048576]
    close $fd

    # Strip full-line comments starting with '#' at any indentation level
    set cleanLines {}
    foreach line [split $rawText "\n"] {
        set trimmed [string trim $line]
        if {$trimmed eq "" || [string index $trimmed 0] eq "#"} {
            continue
        }
        lappend cleanLines $line
    }
    set cleanBody [join $cleanLines "\n"]

    # Support either direct top-level dict keys OR 'set BuildCfg { ... }'
    if {![catch {llength $cleanBody} topLen] && $topLen == 3 && [lindex $cleanBody 0] eq "set"} {
        set userDict [lindex $cleanBody 2]
    } else {
        set userDict $cleanBody
    }

    set cfg [MergeWithSchema [DefaultConfig] $userDict]

    # Validate mandatory project.name
    set prjName [string trim [CfgGet $cfg {project name} ""]]
    if {$prjName eq ""} {
        error "BuildCfg error: 'project.name' must not be empty."
    }

    # Validate timing constraint entries
    foreach entry [CfgGet $cfg {constraints timing} {}] {
        if {[catch {dict size $entry}] || ![dict exists $entry file]} {
            error "BuildCfg error: Each entry in 'constraints.timing' must be a dict with 'file' and 'tools' keys, e.g. {file \"clk.sdc\" tools {S P V}}"
        }
    }

    # Configure global logging state
    set dbgVal [string trim [CfgGet $cfg {logging debug} 0]]
    set DebugThisScript [expr {$dbgVal eq "1" ? 1 : 0}]

    set logVal [string trim [CfgGet $cfg {logging logfile} ""]]
    if {$logVal eq ""} {
        set mylog "stdout"
        puts "Info: Logging directed to stdout"
    } else {
        set mylog [file normalize $logVal]
        puts "Info: Logging directed to $mylog"
    }

    return $cfg
}

# ==============================================================================
# WORKSPACE & LOGGING UTILITIES
# ==============================================================================

proc ::LiberoUtils::EnsureFolderStructure {iResourceDir} {
    # Note: src/softconsole/hss is intentionally omitted so 'git subtree add' in PullHssSubtree succeeds
    set subDirs {
        ""
        components
        constraints
        clients
        clients/ram
        clients/snvm
        clients/spi
        clients/uprom
        clients/envm
        softconsole
        userscripts
        simulation
        stimulus
        MSS
    }

    set createdCount 0
    foreach sub $subDirs {
        set targetDir [file normalize [file join $iResourceDir $sub]]
        if {![file isdirectory $targetDir]} {
            file mkdir $targetDir
            puts "Info: Created missing workspace folder: $targetDir"
            incr createdCount
        }
    }

    if {$createdCount == 0} {
        puts "Info: Workspace folder tree verified at $iResourceDir"
    } else {
        puts "Info: Created $createdCount missing workspace folder(s) under $iResourceDir"
    }
}

proc ::LiberoUtils::DeletePartialProject {iPrjName} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"
    file delete -force $iPrjName
}

proc ::LiberoUtils::DEBUG_MSG {iDebug iMsg} {
    global mylog
    if {$iDebug == 1} {
        if {$mylog eq "stdout"} {
            puts "Info: (DEBUG) $iMsg"
        } else {
            set fid [open $mylog a]
            puts $fid "Info: (DEBUG) $iMsg"
            close $fid
        }
    }
}

proc ::LiberoUtils::FlattenDictForDebug {d {prefix ""}} {
    variable nestedDictPaths
    set rows {}
    dict for {k v} $d {
        set pathList [expr {$prefix eq "" ? [list $k] : [concat [split $prefix .] [list $k]]}]
        set pathStr [join $pathList .]
        if {$pathList in $nestedDictPaths && ![catch {dict size $v}]} {
            lappend rows {*}[FlattenDictForDebug $v $pathStr]
        } else {
            lappend rows [list $pathStr $v]
        }
    }
    return $rows
}

proc ::LiberoUtils::DEBUG_DICT {iDebug dictVal {label "Dict"}} {
    global mylog
    if {$iDebug != 1} {
        return
    }

    set rows [FlattenDictForDebug $dictVal]
    if {[llength $rows] == 0} {
        DEBUG_MSG $iDebug "${label} is empty"
        return
    }

    set maxl 0
    foreach row $rows {
        set keyLen [string length [lindex $row 0]]
        if {$keyLen > $maxl} {
            set maxl $keyLen
        }
    }
    set maxl [expr {$maxl + [string length $label] + 2}]

    if {$mylog eq "stdout"} {
        foreach row $rows {
            lassign $row k v
            set nameStr [format "%s(%s)" $label $k]
            puts stdout [format "%-*s = %s" $maxl $nameStr $v]
        }
    } else {
        set fid [open $mylog a]
        foreach row $rows {
            lassign $row k v
            set nameStr [format "%s(%s)" $label $k]
            puts $fid [format "%-*s = %s" $maxl $nameStr $v]
        }
        close $fid
    }
}

proc ::LiberoUtils::DEBUG_ARRAY {iDebug a {pattern *}} {
    global mylog
    upvar 1 $a array
    if {![array exists array]} {
        return -code error "\"$a\" isn't an array"
    }
    if {$iDebug != 1} {
        return
    }

    set maxl 0
    set names [lsort [array names array $pattern]]
    foreach name $names {
        if {[string length $name] > $maxl} {
            set maxl [string length $name]
        }
    }
    set maxl [expr {$maxl + [string length $a] + 2}]

    if {$mylog eq "stdout"} {
        foreach name $names {
            puts stdout [format "%-*s = %s" $maxl "${a}(${name})" $array($name)]
        }
    } else {
        set fid [open $mylog a]
        foreach name $names {
            puts $fid [format "%-*s = %s" $maxl "${a}(${name})" $array($name)]
        }
        close $fid
    }
}

# ==============================================================================
# ENVIRONMENT, VAULT & CORE MANAGEMENT
# ==============================================================================

proc ::LiberoUtils::CheckVault {iCfgDict iDefaultVault} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set vaultLoc [string trim [CfgGet $iCfgDict {project vault_location} ""]]
    DEBUG_MSG $DebugThisScript "INFO: Vault Location '$vaultLoc' | Default '$iDefaultVault'"

    if {$vaultLoc ne "" && $vaultLoc ne $iDefaultVault} {
        change_vault_location -location $vaultLoc
    } else {
        DEBUG_MSG $DebugThisScript "INFO: Vault Location matches default or is unspecified"
    }
}

proc ::LiberoUtils::CheckWinPathLength {OsType} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    puts "Info: Checking Path Length"
    if {$OsType eq "Windows"} {
        if {[string length [pwd]] < 90} {
            puts "Info: Project path length ok."
        } else {
            error "Path to project ([pwd]) is too long (>= 90 chars). Please reduce path length/depth and try again."
        }
    }
}

proc ::LiberoUtils::CheckLiberoVersion {iCfgDict} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    puts "Info: Checking Libero Version"
    set testedVersion [string trim [CfgGet $iCfgDict {project version_tested} ""]]

    if {$testedVersion ne ""} {
        set execpath [file normalize [info nameofexecutable]]
        set libero_release [split [get_libero_version] .]
        set libero_Testrelease [split $testedVersion .]

        puts "Libero $libero_release detected."
        if {[lindex $libero_release 0] eq [lindex $libero_Testrelease 0] &&
            [lindex $libero_release 1] eq [lindex $libero_Testrelease 1]} {
            puts "Info: Libero version compatibility successfully tested"
        } else {
            error "Incorrect Libero version $libero_release detected (executable: $execpath).\nDesign was tested on $testedVersion (set project.version_tested to \"\" in BuildCfg to bypass)."
        }
    }
}

proc ::LiberoUtils::SearchCores {iStartFolder iRelSearchFolder} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set matchCoreList {}
    set relPath [file join $iRelSearchFolder components]
    set compList [glob -dir $relPath -nocomplain *.tcl]
    DEBUG_MSG $DebugThisScript "CompList: $compList"

    foreach file $compList {
        set fd [open $file r]
        set filecontent [read $fd 1048576]
        close $fd

        if {[regexp -- {-core_vlnv \{\(([\w:.]+)\)\}} $filecontent matchCore sub1]} {
            if {$sub1 ne "" && $sub1 ni $matchCoreList} {
                lappend matchCoreList $sub1
                DEBUG_MSG $DebugThisScript "Added Core: $sub1"
            }
        }
    }
    return $matchCoreList
}

proc ::LiberoUtils::AssociateRepo {iCore2ndID} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    switch -exact -- $iCore2ndID {
        "SystemBuilder" { set repoName "SgCore" }
        "SolutionCore"  -
        "MiV"           { set repoName "DirectCore" }
        default         { set repoName $iCore2ndID }
    }
    DEBUG_MSG $DebugThisScript "iCore2ndID=$iCore2ndID -> RepoName=$repoName"
    return $repoName
}

proc ::LiberoUtils::DownloadCores {iCore2Download} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    foreach core $iCore2Download {
        lassign [split $core :] vendor coreClass coreIp coreVersion
        set repoFolder [AssociateRepo $coreClass]
        puts "---------------------------------Info:$repoFolder"
        DEBUG_MSG $DebugThisScript "CoreClass=$coreClass RepoFolder=$repoFolder"

        # SystemBuilder itself is not downloadable
        if {$coreIp ne "SystemBuilder"} {
            download_core -vlnv $core -location "www.microchip-ip.com/repositories/$repoFolder"
        }
    }
}

# ==============================================================================
# CLI ARGUMENTS, DEV KITS & PROJECT CREATION
# ==============================================================================

proc ::LiberoUtils::PrintHelp {} {
    puts "************************ Valid Params case insensitive (family,die,package,speed,voltage,range) ************************"
    puts "************************ Usage -> Param1:Value1 Param2:Value2 Variable1 ************************"
    puts "************************ Example -> family:PolarFire die:MPF300T package:FCVG484 ************************"
}

proc ::LiberoUtils::ParseArguments {} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    puts "Info: Parsing Arguments"
    set paramsDict [dict create]
    set variablesList {}

    if {$::argc > 0} {
        DEBUG_MSG $DebugThisScript "argc=$::argc argv=$::argv"
        foreach arg $::argv {
            if {[string match "*:*" $arg]} {
                lassign [split $arg ":"] parName parVal
                switch -nocase -- $parName {
                    "family"      { dict set paramsDict family $parVal;      puts "Info: Setting FAMILY_ID to $parVal" }
                    "die"         { dict set paramsDict die $parVal;         puts "Info: Setting DIE_ID to $parVal" }
                    "package"     { dict set paramsDict package $parVal;     puts "Info: Setting PACKAGE_ID to $parVal" }
                    "speed"       { dict set paramsDict speed $parVal;       puts "Info: Setting SPEED_ID to $parVal" }
                    "voltage"     -
                    "die_voltage" { dict set paramsDict die_voltage $parVal; puts "Info: Setting DIE_VOLTAGE_ID to $parVal" }
                    "range"       { dict set paramsDict range $parVal;       puts "Info: Setting PART_RANGE_ID to $parVal" }
                    default {
                        PrintHelp
                        error "Configuration parameter '$parName' not recognized."
                    }
                }
            } else {
                lappend variablesList $arg
                puts "Info: Adding '$arg' to VariablesList"
            }
        }

        set hasKit [expr {"ICICLE_KIT" in $variablesList || "SPLASHKIT" in $variablesList || "KIT300T" in $variablesList}]
        if {[dict size $paramsDict] > 0 && !$hasKit} {
            if {![dict exists $paramsDict family] || ![dict exists $paramsDict die] || ![dict exists $paramsDict package]} {
                error "When specifying device parameters on CLI, at least family, die, AND package must be provided."
            }
        }
    } else {
        puts "Warning: No command line arguments passed... using BuildCfg / Defaults."
    }

    return [list $paramsDict $variablesList]
}

proc ::LiberoUtils::CheckSpecificKit {iParamsDict iVariables} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    puts "Info: Checking available kit configuration"
    set paramsDict $iParamsDict

    if {"ICICLE_KIT" in $iVariables} {
        set paramsDict [dict merge $paramsDict {
            family      PolarFireSoC
            die         MPFS250T_ES
            package     FCVG484
            speed       STD
            die_voltage 1.05
            range       EXT
        }]
        puts "Info: Setting project for Icicle Kit Overriding Selective Option"
    } elseif {"KIT300T" in $iVariables} {
        set paramsDict [dict merge $paramsDict {
            family      PolarFire
            die         MPF300TS
            package     FCG1152
            speed       -1
            die_voltage 1.0
            range       IND
        }]
        puts "Info: Setting project for KIT300T Overriding Selective Option"
    } elseif {"SPLASHKIT" in $iVariables} {
        set paramsDict [dict merge $paramsDict {
            family      PolarFire
            die         MPF300T
            package     FCG484
            speed       -1
            die_voltage 1.0
            range       EXT
        }]
        puts "Info: Setting project for SPLASHKIT Overriding Selective Option"
    }

    return $paramsDict
}

proc ::LiberoUtils::ResolveDeviceParam {paramsDict cfgDict paramKey cfgKey fallbackVal label} {
    if {[dict exists $paramsDict $paramKey] && [string trim [dict get $paramsDict $paramKey]] ne ""} {
        set val [string trim [dict get $paramsDict $paramKey]]
        puts "Info: Creating project with $label $val"
        return $val
    }
    set cfgVal [string trim [CfgGet $cfgDict [list device $cfgKey] ""]]
    if {$cfgVal ne ""} {
        return $cfgVal
    }
    puts "Info: No $label specified in CLI or BuildCfg... Defaulting to $fallbackVal"
    return $fallbackVal
}

proc ::LiberoUtils::CreateNewProject {iParamsDict iPRJPATH iCfgDict} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    puts "Info: Creating New Project"
    set paramsDict $iParamsDict

    set familyId  [ResolveDeviceParam $paramsDict $iCfgDict family      family     "PolarFire" "FAMILY_ID"]
    set dieId     [ResolveDeviceParam $paramsDict $iCfgDict die         die        "MPF300T"   "DIE_ID"]
    set packageId [ResolveDeviceParam $paramsDict $iCfgDict package     package    "FCG1152"   "PACKAGE_ID"]
    set speedId   [ResolveDeviceParam $paramsDict $iCfgDict speed       speed      "-1"        "SPEED_ID"]
    set voltDef   [expr {$familyId eq "SmartFusion2" ? "1.2" : "1.0"}]
    set voltageId [ResolveDeviceParam $paramsDict $iCfgDict die_voltage voltage    $voltDef    "DIE_VOLTAGE_ID"]
    set rangeId   [ResolveDeviceParam $paramsDict $iCfgDict range       part_range "EXT"       "PART_RANGE_ID"]

    dict set paramsDict family      $familyId
    dict set paramsDict die         $dieId
    dict set paramsDict package     $packageId
    dict set paramsDict speed       $speedId
    dict set paramsDict die_voltage $voltageId
    dict set paramsDict range       $rangeId

    if {[file isdirectory $iPRJPATH]} {
        puts "Warning: build directory already exists, closing project and deleting previous build..."
        if {[catch {close_project} err]} {
            puts "Info: Project not opened... deleting only (safe to ignore close_project message)"
            after 3000 ms
        }
        file delete -force $iPRJPATH
    }

    set prjName     [CfgGet $iCfgDict {project name}]
    set ioDeftStd   [CfgGet $iCfgDict {device io_default_std} "LVCMOS 1.8V"]
    set pllSupply   [CfgGet $iCfgDict {device pll_supply} ""]
    set vddRamp     [CfgGet $iCfgDict {device vdd_ramp_time} ""]
    set resMigPins  [CfgGet $iCfgDict {device reserve_migration_pins} 1]
    set resPrbPins  [CfgGet $iCfgDict {device restrict_probe_pins} 0]
    set resSpiPins  [CfgGet $iCfgDict {device restrict_spi_pins} 0]
    set sysSuspend  [CfgGet $iCfgDict {device sys_ctrl_suspend_mode} 0]

    new_project \
        -location $iPRJPATH \
        -name $prjName \
        -project_description {} \
        -block_mode 0 \
        -standalone_peripheral_initialization 0 \
        -instantiate_in_smartdesign 1 \
        -ondemand_build_dh 1 \
        -use_relative_path 0 \
        -linked_files_root_dir_env {} \
        -hdl {VERILOG} \
        -family $familyId \
        -die $dieId \
        -package $packageId \
        -speed $speedId \
        -die_voltage $voltageId \
        -part_range $rangeId \
        -adv_options "IO_DEFT_STD:$ioDeftStd" \
        -adv_options "PLL_SUPPLY:$pllSupply" \
        -adv_options "DSW_VCCA_VOLTAGE_RAMP_RATE:$vddRamp" \
        -adv_options "RESERVEMIGRATIONPINS:$resMigPins" \
        -adv_options "RESTRICTPROBEPINS:$resPrbPins" \
        -adv_options "RESTRICTSPIPINS:$resSpiPins" \
        -adv_options "SYSTEM_CONTROLLER_SUSPEND_MODE:$sysSuspend"

    return $paramsDict
}

# ==============================================================================
# HIERARCHY SOURCING & TOP-LEVEL SELECTION
# ==============================================================================

proc ::LiberoUtils::SourceRecursiveTcl {iMainScriptFolder iSrcFilesFolder} {
    global DebugThisScript
    variable currentTop
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set topLevelList {}
    cd $iSrcFilesFolder
    try {
        set tclList [glob -nocomplain *.tcl]
        DEBUG_MSG $DebugThisScript "Tcl scripts found: $tclList"
        if {[llength $tclList] == 0} {
            error "No .tcl files available in $iSrcFilesFolder; please export the hierarchical Tcl there."
        }

        foreach s $tclList {
            if {[regexp {^(.+)_recursive\.tcl$} $s -> topName]} {
                puts "Info: Sourcing $s"
                set currentTop $s
                source $s
                puts "Info: Sourced $s"
                lappend topLevelList $topName
            }
        }

        if {[llength $topLevelList] == 0} {
            error "No *_recursive.tcl script found among: $tclList"
        }
        DEBUG_MSG $DebugThisScript "TopLevelList: $topLevelList"
    } finally {
        cd $iMainScriptFolder
    }

    return $topLevelList
}

proc ::LiberoUtils::PickTopLevel {iCfgDict iTopList} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set desiredTop [string trim [CfgGet $iCfgDict {project top_level} ""]]
    if {$desiredTop eq ""} {
        error "Multiple top levels found ($iTopList), and 'project.top_level' is empty in BuildCfg."
    }
    if {$desiredTop ni $iTopList} {
        error "Desired top level '$desiredTop' not found in available list: $iTopList"
    }
    return $desiredTop
}

# ==============================================================================
# CONSTRAINTS MANAGEMENT
# ==============================================================================

proc ::LiberoUtils::CollectListConstraints {iCfgDict subKey label} {
    global DebugThisScript
    set rawList [CfgGet $iCfgDict [list constraints $subKey] {}]
    set result {}
    foreach item $rawList {
        set trimmed [string trim $item]
        if {$trimmed ne ""} {
            lappend result $trimmed
        }
    }
    if {[llength $result] == 0} {
        puts "Info: No $label CONSTRAINTS specified... you can add files in constraints/ and list them under constraints.$subKey in BuildCfg"
    } else {
        puts "Info: Loading [llength $result] $label constraint file(s): $result"
    }
    return $result
}

proc ::LiberoUtils::CollectSDCConstraints {iCfgDict} {
    global DebugThisScript
    set entries [CfgGet $iCfgDict {constraints timing} {}]
    set synList {}
    set parList {}
    set timList {}

    foreach entry $entries {
        set fname [string trim [CfgGet $entry {file} ""]]
        if {$fname eq ""} {
            continue
        }
        set rawTools [CfgGet $entry {tools} {}]
        set joinedTools [string toupper [join $rawTools ""]]

        if {[string first "S" $joinedTools] != -1} { lappend synList $fname }
        if {[string first "P" $joinedTools] != -1} { lappend parList $fname }
        if {[string first "V" $joinedTools] != -1} { lappend timList $fname }
    }

    if {[llength $synList] == 0 && [llength $parList] == 0 && [llength $timList] == 0} {
        puts "Info: No TIMING CONSTRAINTS specified... you can add files in constraints/ and list them under constraints.timing in BuildCfg"
    } else {
        puts "Info: Loaded SDC constraints (SYN: $synList | PAR: $parList | VER: $timList)"
    }

    return [list $synList $parList $timList]
}

proc ::LiberoUtils::LoadConstraints {iCfgDict iConstraintPath iBuildDir iTopLib} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set pdc_par_filelist [CollectListConstraints $iCfgDict io "IOCON"]
    lassign [CollectSDCConstraints $iCfgDict] sdc_syn_filelist sdc_par_filelist sdc_tim_filelist
    set fpc_par_filelist [CollectListConstraints $iCfgDict floorplan "FPCON"]

    # Build deduplicated import arguments preserving priority order
    set importArgs {}
    foreach fname $pdc_par_filelist {
        lappend importArgs -io_pdc [file join $iConstraintPath $fname]
    }

    set seenSdc [dict create]
    foreach fname [concat $sdc_syn_filelist $sdc_par_filelist $sdc_tim_filelist] {
        if {![dict exists $seenSdc $fname]} {
            dict set seenSdc $fname 1
            lappend importArgs -sdc [file join $iConstraintPath $fname]
        }
    }

    foreach fname $fpc_par_filelist {
        lappend importArgs -fp_pdc [file join $iConstraintPath $fname]
    }

    if {[llength $importArgs] > 0} {
        DEBUG_MSG $DebugThisScript "import_files -convert_EDN_to_HDL 0 $importArgs"
        import_files -convert_EDN_to_HDL 0 {*}$importArgs
    }

    # Organize PLACEROUTE constraints
    set parArgs {}
    foreach fname $sdc_par_filelist {
        lappend parArgs -file [file join $iBuildDir constraint $fname]
    }
    foreach fname $pdc_par_filelist {
        lappend parArgs -file [file join $iBuildDir constraint io $fname]
    }
    foreach fname $fpc_par_filelist {
        lappend parArgs -file [file join $iBuildDir constraint fp $fname]
    }
    if {[llength $parArgs] > 0} {
        DEBUG_MSG $DebugThisScript "organize_tool_files PLACEROUTE: $parArgs"
        organize_tool_files -tool {PLACEROUTE} {*}$parArgs -module $iTopLib -input_type {constraint}
    }

    # Organize SYNTHESIZE constraints
    set synArgs {}
    foreach fname $sdc_syn_filelist {
        lappend synArgs -file [file join $iBuildDir constraint $fname]
    }
    if {[llength $synArgs] > 0} {
        DEBUG_MSG $DebugThisScript "organize_tool_files SYNTHESIZE: $synArgs"
        organize_tool_files -tool {SYNTHESIZE} {*}$synArgs -module $iTopLib -input_type {constraint}
    }

    # Organize VERIFYTIMING constraints
    set verArgs {}
    foreach fname $sdc_tim_filelist {
        lappend verArgs -file [file join $iBuildDir constraint $fname]
    }
    if {[llength $verArgs] > 0} {
        DEBUG_MSG $DebugThisScript "organize_tool_files VERIFYTIMING: $verArgs"
        organize_tool_files -tool {VERIFYTIMING} {*}$verArgs -module $iTopLib -input_type {constraint}
    }
}

proc ::LiberoUtils::LoadRefKitConstraints {iVariables} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    if {"SPLASHKIT" in $iVariables} {
        import_files -convert_EDN_to_HDL 0 -io_pdc "SplashRefPinout.pdc"
    }
}

proc ::LiberoUtils::DeriveConstraints {iCfgDict} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    if {[CfgGet $iCfgDict {constraints derive} 0] == 1} {
        derive_constraints_sdc
    } else {
        puts "Info: Not deriving constraints"
    }
}

# ==============================================================================
# TESTBENCH & SIMULATION
# ==============================================================================

proc ::LiberoUtils::RGlob {dirlist globlist} {
    set result {}
    set recurse {}
    foreach dir $dirlist {
        if {![file isdirectory $dir]} {
            continue
        }
        foreach pattern $globlist {
            lappend result {*}[glob -nocomplain -directory $dir -- $pattern]
        }
        foreach entry [glob -nocomplain -directory $dir -- *] {
            if {[file isdirectory $entry]} {
                set tail [file tail $entry]
                if {$tail ne "." && $tail ne ".."} {
                    lappend recurse $entry
                }
            }
        }
    }
    if {[llength $recurse] > 0} {
        lappend result {*}[RGlob $recurse $globlist]
    }
    return $result
}

proc ::LiberoUtils::FindTbName {iTbTcl} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set fd [open $iTbTcl r]
    set filecontent [read $fd 1048576]
    close $fd

    if {![regexp -line {^new_testbench_file_for_design(?::.*)? -name \{([^\}]+)\}} $filecontent -> tbName]} {
        error "Could not extract testbench component name from $iTbTcl"
    }
    DEBUG_MSG $DebugThisScript "TbName = $tbName"
    return $tbName
}

proc ::LiberoUtils::FindTbComponents {iBuildDir} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set simCompDir [file join $iBuildDir component Actel Simulation]
    if {![file isdirectory $simCompDir]} {
        return {}
    }

    set allFiles [RGlob [list $simCompDir] {*.v *.vhd}]
    set filtered [lsearch -all -inline -not $allFiles *param*]
    DEBUG_MSG $DebugThisScript "TbComponents = $filtered"
    return $filtered
}

proc ::LiberoUtils::GenerateTclTestbench {iCfgDict iResourceDir iBuildDir iTopLevel} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set tbScript [string trim [CfgGet $iCfgDict {testbench tcl_script} ""]]
    if {$tbScript eq ""} {
        puts "Info: No testbench.tcl_script specified in BuildCfg"
        return
    }

    set fname [file join $iResourceDir $tbScript]
    if {![file exists $fname]} {
        error "Testbench Tcl script not found: $fname"
    }

    source $fname
    set tbname [FindTbName $fname]
    generate_component -component_name $tbname -recursive 0

    set ioCompList [FindTbComponents $iBuildDir]
    set compDir [file join $iBuildDir component work $tbname]
    if {![file isdirectory $compDir]} {
        error "Missing testbench component directory: $compDir"
    }

    set tbHdlFound ""
    foreach ext {.v .vhd .sv} {
        set candidate [file join $compDir "${tbname}${ext}"]
        if {[file exists $candidate]} {
            set tbHdlFound $candidate
            break
        }
    }
    if {$tbHdlFound eq ""} {
        error "Generated testbench HDL file not found in $compDir"
    }
    lappend ioCompList $tbHdlFound

    set fileArgs {}
    foreach elem $ioCompList {
        lappend fileArgs -file $elem
    }

    set topPlusLib "${iTopLevel}::work"
    organize_tool_files -tool {SIM_PRESYNTH}  {*}$fileArgs -module $topPlusLib -input_type {stimulus}
    organize_tool_files -tool {SIM_POSTSYNTH} {*}$fileArgs -module $topPlusLib -input_type {stimulus}
}

proc ::LiberoUtils::GenerateSimTestbench {iCfgDict iResourceDir iBuildDir iTopLevel} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set simFiles [CfgGet $iCfgDict {testbench sim_files} {}]
    set importArgs {}

    foreach f $simFiles {
        set fTrim [string trim $f]
        if {$fTrim eq ""} { continue }

        set ext [string tolower [string trimleft [file extension $fTrim] "."]]
        if {$ext in {v sv hdl vhd}} {
            error "HDL file '$fTrim' listed in testbench.sim_files; move HDL stimulus files to testbench.stimuli_files."
        }
        lappend importArgs -simulation [file join $iResourceDir simulation $fTrim]
    }

    if {[llength $importArgs] == 0} {
        puts "Info: No testbench.sim_files specified in BuildCfg"
        return
    }

    DEBUG_MSG $DebugThisScript "Importing sim_files: $importArgs"
    import_files -convert_EDN_to_HDL 0 -library {work} {*}$importArgs
}

proc ::LiberoUtils::GenerateStimuliTestbench {iCfgDict iResourceDir iBuildDir iTopLevel} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set stimFiles  [CfgGet $iCfgDict {testbench stimuli_files} {}]
    set passedList [CfgGet $iCfgDict {testbench stimuli_passed} {}]

    set resourceStimDir [file join $iResourceDir stimulus]
    set buildStimDir    [file join $iBuildDir stimulus]

    set importArgs {}
    foreach f $stimFiles {
        set fTrim [string trim $f]
        if {$fTrim eq ""} { continue }

        set ext [string tolower [string trimleft [file extension $fTrim] "."]]
        if {$ext ni {v sv hdl vhd svp}} {
            error "Non-HDL file '$fTrim' listed in testbench.stimuli_files; move non-HDL files to testbench.sim_files."
        }
        lappend importArgs -stimulus [file join $resourceStimDir $fTrim]
    }

    if {[llength $importArgs] == 0} {
        puts "Info: No testbench.stimuli_files specified in BuildCfg"
        return
    }

    DEBUG_MSG $DebugThisScript "Importing stimuli_files: $importArgs"
    import_files -convert_EDN_to_HDL 0 -library {work} {*}$importArgs

    set orgArgs {}
    foreach p $passedList {
        set pTrim [string trim $p]
        if {$pTrim ne ""} {
            lappend orgArgs -file [file join $buildStimDir $pTrim]
        }
    }

    if {[llength $orgArgs] > 0} {
        set topPlusLib "${iTopLevel}::work"
        DEBUG_MSG $DebugThisScript "Organizing stimuli_passed: $orgArgs"
        organize_tool_files -tool {SIM_PRESYNTH}  {*}$orgArgs -module $topPlusLib -input_type {stimulus}
        organize_tool_files -tool {SIM_POSTSYNTH} {*}$orgArgs -module $topPlusLib -input_type {stimulus}
    }
}

proc ::LiberoUtils::GenerateModelsimOptions {iCfgDict iResourceDir iBuildDir iTopLevel} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set buildSimDir [file join $iBuildDir simulation]
    set msCfg       [CfgGet $iCfgDict {testbench modelsim} {}]
    set modArgs     {}

    set customDo [string trim [CfgGet $msCfg {custom_do} ""]]
    if {$customDo ne ""} {
        lappend modArgs -use_automatic_do_file 0 -user_do_file [file join $buildSimDir $customDo]
    } else {
        lappend modArgs -use_automatic_do_file 1
    }

    set includeDo [string trim [CfgGet $msCfg {include_do} ""]]
    if {$includeDo ne ""} {
        lappend modArgs -include_do_file TRUE -included_do_file [file join $buildSimDir $includeDo]
    } else {
        lappend modArgs -include_do_file FALSE
    }

    set optMap {
        module_name     -tb_module_name
        log_all_signals -log_all_signals
        time_unit       -timeunit
        time_unit_base  -timeunit_base
        precision       -precision
        precision_base  -precision_base
        runtime         -sim_runtime
    }

    dict for {cfgKey cliFlag} $optMap {
        set val [string trim [CfgGet $msCfg [list $cfgKey] ""]]
        if {$val ne ""} {
            lappend modArgs $cliFlag $val
        }
    }

    if {[llength $modArgs] > 0} {
        DEBUG_MSG $DebugThisScript "set_modelsim_options $modArgs"
        set_modelsim_options {*}$modArgs
    }
}

# ==============================================================================
# TOOL CONFIGURATION, EXECUTION & USER HOOKS
# ==============================================================================

proc ::LiberoUtils::ConfigTool {iCfgDict iTOOLName} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0] ($iTOOLName)"

    switch -exact -- $iTOOLName {
        "PLACEROUTE" {
            set sectionKey placeroute
            set paramMap {
                power_driven     PDPR
                timing_driven    TDPR
                io_reg_combining IOREG_COMBINING
                gb_demotion      GB_DEMOTION
                replication      REPLICATION
                effort_level     EFFORT_LEVEL
                repair_min_delay REPAIR_MIN_DELAY
            }
        }
        "SYNTHESIZE" {
            set sectionKey synthesize
            set paramMap {
                active_implementation      ACTIVE_IMPLEMENTATION
                auto_compile_point         AUTO_COMPILE_POINT
                block_mode                 BLOCK_MODE
                cdc_min_regs               CDC_MIN_NUM_SYNC_REGS
                cdc_report                 CDC_REPORT
                clock_async                CLOCK_ASYNC
                clock_data                 CLOCK_DATA
                clock_gate_enable          CLOCK_GATE_ENABLE
                clock_gate_thresh_global   CLOCK_GATE_ENABLE_THRESHOLD_GLOBAL
                clock_gate_thresh_row      CLOCK_GATE_ENABLE_THRESHOLD_ROW
                clock_global               CLOCK_GLOBAL
                gb_count                   PA4_GB_COUNT
                gb_max_rclkint_insertion   PA4_GB_MAX_RCLKINT_INSERTION
                min_fanout_rclkint         PA4_GB_MIN_GB_FANOUT_TO_USE_RCLKINT
                ram_opt_power              RAM_OPTIMIZED_FOR_POWER
                retiming                   RETIMING
                rom_to_logic               ROM_TO_LOGIC
                seq_shift_to_uram          SEQSHIFT_TO_URAM
                synplify_options           SYNPLIFY_OPTIONS
                synplify_tcl_file          SYNPLIFY_TCL_FILE
            }
        }
        "VERIFYTIMING" {
            set sectionKey verifytiming
            set paramMap {
                constraints_coverage                 CONSTRAINTS_COVERAGE
                format                               FORMAT
                max_expanded_paths_timing            MAX_EXPANDED_PATHS_TIMING
                max_expanded_paths_violation         MAX_EXPANDED_PATHS_VIOLATION
                max_parallel_paths_timing            MAX_PARALLEL_PATHS_TIMING
                max_parallel_paths_violation         MAX_PARALLEL_PATHS_VIOLATION
                max_paths_interactive_report         MAX_PATHS_INTERACTIVE_REPORT
                max_paths_timing                     MAX_PATHS_TIMING
                max_paths_violation                  MAX_PATHS_VIOLATION
                max_timing_fast_hv_lt                MAX_TIMING_FAST_HV_LT
                max_timing_multi_corner              MAX_TIMING_MULTI_CORNER
                max_timing_slow_lv_ht                MAX_TIMING_SLOW_LV_HT
                max_timing_slow_lv_lt                MAX_TIMING_SLOW_LV_LT
                max_timing_violations_fast_hv_lt     MAX_TIMING_VIOLATIONS_FAST_HV_LT
                max_timing_violations_multi_corner   MAX_TIMING_VIOLATIONS_MULTI_CORNER
                max_timing_violations_slow_lv_ht     MAX_TIMING_VIOLATIONS_SLOW_LV_HT
                max_timing_violations_slow_lv_lt     MAX_TIMING_VIOLATIONS_SLOW_LV_LT
                min_timing_fast_hv_lt                MIN_TIMING_FAST_HV_LT
                min_timing_multi_corner              MIN_TIMING_MULTI_CORNER
                min_timing_slow_lv_ht                MIN_TIMING_SLOW_LV_HT
                min_timing_slow_lv_lt                MIN_TIMING_SLOW_LV_LT
                min_timing_violations_fast_hv_lt     MIN_TIMING_VIOLATIONS_FAST_HV_LT
                min_timing_violations_multi_corner   MIN_TIMING_VIOLATIONS_MULTI_CORNER
                min_timing_violations_slow_lv_ht     MIN_TIMING_VIOLATIONS_SLOW_LV_HT
                min_timing_violations_slow_lv_lt     MIN_TIMING_VIOLATIONS_SLOW_LV_LT
                slack_threshold_violation            SLACK_THRESHOLD_VIOLATION
                smart_interactive                    SMART_INTERACTIVE
            }
        }
        default {
            error "Unsupported tool in ConfigTool: $iTOOLName"
        }
    }

    set toolCfg [CfgGet $iCfgDict [list tools $sectionKey] {}]
    dict for {cfgKey liberoParam} $paramMap {
        set val [string trim [CfgGet $toolCfg [list $cfgKey] ""]]
        if {$val ne ""} {
            DEBUG_MSG $DebugThisScript "configure_tool -name $iTOOLName -params ${liberoParam}:${val}"
            configure_tool -name $iTOOLName -params "${liberoParam}:${val}"
        }
    }
}

proc ::LiberoUtils::RunTool {iCfgDict iTOOLName} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0] ($iTOOLName)"

    set flowCmds [CfgGet $iCfgDict {flow commands} {}]
    if {$iTOOLName in $flowCmds} {
        run_tool -name $iTOOLName
    }
}

proc ::LiberoUtils::SourceScript {iCfgDict iHookKey iResourceFolder} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0] ($iHookKey)"

    set scriptName [string trim [CfgGet $iCfgDict [list flow hooks $iHookKey] ""]]
    if {$scriptName ne ""} {
        set scriptFile [file join $iResourceFolder userscripts $scriptName]
        if {[file exists $scriptFile]} {
            puts "Info: Sourcing $scriptName script ($iHookKey)"
            source $scriptFile
        } else {
            puts "Warning: User script '$scriptFile' specified for flow.hooks.$iHookKey does not exist"
        }
    }
}

# ==============================================================================
# SOC (MSS & HSS SUBTREE)
# ==============================================================================

proc ::LiberoUtils::ImportMss {iCfgDict iResourceDir iMssCfgExe} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set mssName [string trim [CfgGet $iCfgDict {soc mss_cfg} ""]]
    if {$mssName eq ""} {
        return
    }

    set mssResDir [file join $iResourceDir MSS]
    set mssFiles  [glob -nocomplain -dir $mssResDir *]
    if {[llength $mssFiles] == 0} {
        error "soc.mss_cfg is set to '$mssName', but MSS folder ($mssResDir) is empty."
    }

    set normExe [file join $iMssCfgExe]
    set cfgFile [file join $mssResDir "${mssName}.cfg"]
    set cxzFile [file join $mssResDir "${mssName}.cxz"]

    DEBUG_MSG $DebugThisScript "exec $normExe -GENERATE -CONFIGURATION_FILE:$cfgFile -OUTPUT_DIR:$mssResDir"
    exec $normExe -GENERATE -CONFIGURATION_FILE:$cfgFile -OUTPUT_DIR:$mssResDir

    DEBUG_MSG $DebugThisScript "import_mss_component -file $cxzFile"
    import_mss_component -file $cxzFile
}

proc ::LiberoUtils::WaitForGitFile {iFile iIterations} {
    set ntries [expr {$iIterations - 1}]
    if {$ntries <= 1} {
        puts "Warning: Git operation file check timeout ($iFile)"
    } elseif {[file exists $iFile]} {
        puts "Info: Git operation completed (remaining retries=$ntries)"
    } else {
        after 3000 [list ::LiberoUtils::WaitForGitFile $iFile $ntries]
    }
}

proc ::LiberoUtils::GetChangelogLastVersion {iChangeLog} {
    set fd [open $iChangeLog r]
    set filecontent [read $fd 1048576]
    close $fd

    set matchList [regexp -all -inline -- {\#\#\ ([0-9]{4}\.[0-9]{2})} $filecontent]
    puts "Info: changelog list = $matchList"
    return [lindex $matchList 1]
}

proc ::LiberoUtils::PullHssSubtree {iCfgDict iMainScriptFolder iResourceDir} {
    global DebugThisScript
    DEBUG_MSG $DebugThisScript "Entering [lindex [info level 0] 0]"

    set hssTag [string trim [CfgGet $iCfgDict {soc hss_tag} ""]]
    if {$hssTag eq ""} {
        DEBUG_MSG $DebugThisScript "No HSS tag specified (soc.hss_tag is empty)"
        return
    }

    set repoRoot      [file normalize [file join $iResourceDir ..]]
    set gitHssRelPath "src/softconsole/hss"
    set hssAbsPath    [file join $repoRoot src softconsole hss]
    set readmePath    [file join $hssAbsPath README.md]
    set changelogPath [file join $hssAbsPath CHANGELOG.md]
    set hssRemote     "https://github.com/polarfire-soc/hart-software-services.git"

    cd $repoRoot
    try {
        if {![file exists $readmePath]} {
            DEBUG_MSG $DebugThisScript "Adding HSS subtree ($hssTag)"
            if {[catch {exec -ignorestderr -- git subtree add --prefix=$gitHssRelPath $hssRemote tags/$hssTag --squash} results options]} {
                DEBUG_MSG $DebugThisScript "Git error details: [dict get $options -errorcode]"
                error "git subtree add failed; verify working tree status is clean."
            }
        } else {
            set hssVersion [GetChangelogLastVersion $changelogPath]
            if {"v$hssVersion" eq $hssTag} {
                DEBUG_MSG $DebugThisScript "Info: HSS subtree version v$hssVersion already present"
            } else {
                DEBUG_MSG $DebugThisScript "Replacing old HSS v$hssVersion with $hssTag"
                file delete -force $hssAbsPath
                if {[catch {exec -ignorestderr -- git rm -r $gitHssRelPath} results options]} {
                    error "git rm $gitHssRelPath failed: $results"
                }
                if {[catch {exec -ignorestderr -- git commit -m "Removed old HSS v$hssVersion"} results options]} {
                    error "git commit for HSS removal failed: $results"
                }
                if {[catch {exec -ignorestderr -- git subtree add --prefix=$gitHssRelPath $hssRemote tags/$hssTag --squash} results options]} {
                    error "git subtree re-add failed; verify working tree status is clean."
                }
                DEBUG_MSG $DebugThisScript "HSS subtree updated to $hssTag"
            }
        }

        WaitForGitFile $readmePath 5
    } finally {
        cd $iMainScriptFolder
    }
}

package provide LiberoUtils $::LiberoUtils::version