package require Tcl 8.6

if {![info exists ::DebugThisScript]} { set ::DebugThisScript 0 }
if {![info exists ::mylog]}           { set ::mylog "stdout" }

namespace eval ::LiberoUtils {

    namespace export \
        EnsureFolderStructure \
        DeletePartialProject \
        DefaultConfig \
        CfgGet \
        LoadConfiguration \
        ApplyEnvironmentVars \
        InitLogging \
        FinalizeLogging \
        LogStage \
        EnterProc \
        GetCurrentStage \
        GetLastProc \
        LogErrorTrace \
        INFO_MSG \
        WARN_MSG \
        ERR_MSG \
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

    variable version 2.3
    variable MyDescription "LiberoUtils (Dict Architecture + OS Env Management + Tracing)"
    variable home [file dirname [file normalize [info script]]]

    # Shared component tracking & sourced-file stack for error tracing
    variable currentTop ""
    variable sharedOwner
    array set sharedOwner {}
    variable sourcedFileStack {}
    variable failedSourcedChain {}

    # Tracks env vars set by this script across repeated runs in the same Libero GUI session
    variable scriptManagedEnvVars
    if {![info exists scriptManagedEnvVars]} {
        set scriptManagedEnvVars [dict create]
    }

    # Logging, procedure tracking & stage timing state
    variable currentStage "Initialization"
    variable lastEnteredProc "MAIN"
    variable runStartMs 0
    variable stageStartMs 0
    variable debugToConsole 0
    variable traceProcs 1
    variable earlyMessages {}
    variable logInitialized 0

    # Schema paths whose values are nested sub-dicts (rather than scalar/list leaves)
    variable nestedDictPaths {
        {logging}
        {environment}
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
# STRUCTURED LOGGING, PROCEDURE ENTRY TRACING & CRASH-PROOF ERROR REPORTING
# ==============================================================================

proc ::LiberoUtils::SafeMillis {} {
    if {[catch {clock milliseconds} ms]} {
        return 0
    }
    return $ms
}

proc ::LiberoUtils::GetTimestamp {} {
    if {[catch {clock seconds} nowSec]} {
        return "0000-00-00 00:00:00"
    }
    if {[catch {clock format $nowSec -format "%Y-%m-%d %H:%M:%S"} ts]} {
        return "t=${nowSec}s"
    }
    return $ts
}

proc ::LiberoUtils::GetCurrentStage {} {
    variable currentStage
    return $currentStage
}

proc ::LiberoUtils::GetLastProc {} {
    variable lastEnteredProc
    return $lastEnteredProc
}

proc ::LiberoUtils::GetCallerName {} {
    set skipProcs {
        GetCallerName   ::LiberoUtils::GetCallerName
        WriteLogLine    ::LiberoUtils::WriteLogLine
        EnterProc       ::LiberoUtils::EnterProc
        DEBUG_MSG       ::LiberoUtils::DEBUG_MSG
        INFO_MSG        ::LiberoUtils::INFO_MSG
        WARN_MSG        ::LiberoUtils::WARN_MSG
        ERR_MSG         ::LiberoUtils::ERR_MSG
        LogStage        ::LiberoUtils::LogStage
        LogErrorTrace   ::LiberoUtils::LogErrorTrace
        FinalizeLogging ::LiberoUtils::FinalizeLogging
    }
    set found "MAIN"
    catch {
        for {set lvl [expr {[info level] - 1}]} {$lvl >= 1} {incr lvl -1} {
            set procName [lindex [info level $lvl] 0]
            if {$procName ni $skipProcs} {
                set found [namespace tail $procName]
                break
            }
        }
    }
    return $found
}

proc ::LiberoUtils::AppendToLogFile {textBlock} {
    global mylog
    if {![info exists mylog] || $mylog eq "" || $mylog eq "stdout"} {
        return
    }
    if {[catch {
        set logDir [file dirname $mylog]
        if {![file isdirectory $logDir]} {
            file mkdir $logDir
        }
        set fid [open $mylog a]
        puts $fid $textBlock
        close $fid
    } ioErr]} {
        puts "Warning: \[Logger\] Could not write to logfile '$mylog': $ioErr"
    }
}

proc ::LiberoUtils::WriteLogLine {level msg} {
    global mylog
    variable debugToConsole
    variable logInitialized
    variable earlyMessages

    set ts [GetTimestamp]
    set caller [GetCallerName]

    switch -exact -- $level {
        "STAGE" { set line "Info: \[$ts\] \[STAGE\] ========== $msg ==========" }
        "PROC"  { set line "Info: \[$ts\] \[PROC\] $msg" }
        "DEBUG" { set line "Info: (DEBUG) \[$ts\] \[$caller\] $msg" }
        "WARN"  { set line "Warning: \[$ts\] \[$caller\] $msg" }
        "ERROR" { set line "Error: \[$ts\] \[$caller\] $msg" }
        default { set line "Info: \[$ts\] \[$caller\] $msg" }
    }

    set hasLogFile [expr {[info exists mylog] && $mylog ne "" && $mylog ne "stdout"}]

    if {$level ne "DEBUG" || !$hasLogFile || $debugToConsole == 1} {
        puts $line
    }

    if {!$logInitialized} {
        lappend earlyMessages $line
    } elseif {$hasLogFile} {
        AppendToLogFile $line
    }
}

proc ::LiberoUtils::EnterProc {{contextInfo ""}} {
    variable traceProcs
    variable lastEnteredProc

    set callerProc "UNKNOWN_PROC"
    catch {
        if {[info level] >= 2} {
            set rawName [lindex [info level -1] 0]
            set resolved [uplevel 1 [list namespace which -command $rawName]]
            set callerProc [expr {$resolved ne "" ? $resolved : $rawName}]
        }
    }
    set lastEnteredProc $callerProc

    if {$contextInfo ne ""} {
        set msg "--> ENTER $callerProc ($contextInfo)"
    } else {
        set msg "--> ENTER $callerProc"
    }

    if {$traceProcs == 1} {
        WriteLogLine "PROC" $msg
    } else {
        set dbg [expr {[info exists ::DebugThisScript] ? $::DebugThisScript : 0}]
        DEBUG_MSG $dbg $msg
    }
}

proc ::LiberoUtils::INFO_MSG {iMsg} {
    WriteLogLine "INFO" $iMsg
}

proc ::LiberoUtils::WARN_MSG {iMsg} {
    WriteLogLine "WARN" $iMsg
}

proc ::LiberoUtils::ERR_MSG {iMsg} {
    WriteLogLine "ERROR" $iMsg
}

proc ::LiberoUtils::DEBUG_MSG {iDebug iMsg} {
    if {$iDebug == 1} {
        WriteLogLine "DEBUG" $iMsg
    }
}

proc ::LiberoUtils::InitLogging {iCfgDict} {
    global DebugThisScript
    global mylog
    variable debugToConsole
    variable traceProcs
    variable runStartMs
    variable stageStartMs
    variable earlyMessages
    variable logInitialized

    EnterProc

    set nowMs [SafeMillis]
    if {$runStartMs == 0} {
        set runStartMs $nowMs
    }
    set stageStartMs $nowMs

    set dbgConsoleVal [string trim [CfgGet $iCfgDict {logging debug_to_console} 0]]
    set debugToConsole [expr {$dbgConsoleVal eq "1" ? 1 : 0}]

    set traceVal [string trim [CfgGet $iCfgDict {logging trace_procs} 1]]
    set traceProcs [expr {$traceVal eq "0" ? 0 : 1}]

    if {[info exists mylog] && $mylog ne "" && $mylog ne "stdout"} {
        if {[file exists $mylog]} {
            file delete -force $mylog
        }
        set ts [GetTimestamp]
        set prjName [CfgGet $iCfgDict {project name} "Unknown"]
        set headerLines [list \
            "# ==============================================================================" \
            "# Libero SoC Automation Build Log" \
            "# Project   : $prjName" \
            "# Started   : $ts" \
            "# WorkDir   : [pwd]" \
            "# LogFile   : $mylog" \
            "# ==============================================================================" \
        ]
        if {[llength $earlyMessages] > 0} {
            lappend headerLines {*}$earlyMessages
        }
        AppendToLogFile [join $headerLines "\n"]
    }

    set earlyMessages {}
    set logInitialized 1
    INFO_MSG "Logging initialized (debug=$DebugThisScript, trace_procs=$traceProcs, target=$mylog)"
}

proc ::LiberoUtils::LogStage {stageName} {
    variable currentStage
    variable stageStartMs
    variable runStartMs

    set nowMs [SafeMillis]
    if {$runStartMs == 0} {
        set runStartMs $nowMs
    }
    if {$currentStage ne "" && $currentStage ne "Initialization" && $stageStartMs > 0} {
        set elapsedSec [format "%.2f" [expr {($nowMs - $stageStartMs) / 1000.0}]]
        set dbg [expr {[info exists ::DebugThisScript] ? $::DebugThisScript : 0}]
        DEBUG_MSG $dbg "Completed stage '$currentStage' in ${elapsedSec}s"
    }

    set currentStage $stageName
    set stageStartMs $nowMs
    WriteLogLine "STAGE" $stageName
}

proc ::LiberoUtils::FinalizeLogging {} {
    variable currentStage
    variable stageStartMs
    variable runStartMs

    EnterProc

    set nowMs [SafeMillis]
    if {$currentStage ne "" && $stageStartMs > 0} {
        set stageSec [format "%.2f" [expr {($nowMs - $stageStartMs) / 1000.0}]]
        set dbg [expr {[info exists ::DebugThisScript] ? $::DebugThisScript : 0}]
        DEBUG_MSG $dbg "Completed stage '$currentStage' in ${stageSec}s"
    }
    set totalSec [format "%.2f" [expr {($nowMs - $runStartMs) / 1000.0}]]
    set currentStage "Completed"
    WriteLogLine "STAGE" "Build Flow Completed Successfully (Total Elapsed: ${totalSec}s)"
}

proc ::LiberoUtils::SummarizeArg {arg {maxLen 70}} {
    set clean [regsub -all {\s+} [string trim $arg] " "]
    if {[string length $clean] > $maxLen} {
        return "[string range $clean 0 [expr {$maxLen - 4}]]..."
    }
    return $clean
}

proc ::LiberoUtils::FormatErrorStack {errStack} {
    set lines {}
    set idx 0
    foreach {tag val} $errStack {
        switch -exact -- $tag {
            "INNER" {
                lappend lines [format "  #%d \[INNER\] %s" $idx [SummarizeArg $val 140]]
                incr idx
            }
            "CALL" {
                set cmdName [lindex $val 0]
                set shortArgs {}
                foreach a [lrange $val 1 end] {
                    lappend shortArgs [SummarizeArg $a 60]
                }
                set sig [string trim "$cmdName [join $shortArgs { }]"]
                lappend lines [format "  #%d \[CALL \] %s" $idx $sig]
                incr idx
            }
        }
    }
    return $lines
}

proc ::LiberoUtils::EmergencyEmitLines {linesList} {
    global mylog
    foreach ln $linesList {
        puts $ln
    }
    if {[info exists mylog] && $mylog ne "" && $mylog ne "stdout"} {
        catch {
            set logDir [file dirname $mylog]
            if {![file isdirectory $logDir]} {
                file mkdir $logDir
            }
            set fid [open $mylog a]
            foreach ln $linesList {
                puts $fid $ln
            }
            close $fid
        }
    }
}

proc ::LiberoUtils::LogErrorTrace {errMsg errOpts} {
    global mylog
    variable currentStage
    variable lastEnteredProc
    variable currentTop
    variable failedSourcedChain
    variable sourcedFileStack
    variable runStartMs
    variable logInitialized
    variable earlyMessages

    if {!$logInitialized && [llength $earlyMessages] > 0} {
        if {[info exists mylog] && $mylog ne "" && $mylog ne "stdout"} {
            AppendToLogFile [join $earlyMessages "\n"]
        }
        set earlyMessages {}
        set logInitialized 1
    }

    set nowMs [SafeMillis]
    set elapsedSec [expr {$runStartMs > 0 ? [format "%.2f" [expr {($nowMs - $runStartMs) / 1000.0}]] : "0.00"}]
    set errCode [expr {[dict exists $errOpts -errorcode] ? [dict get $errOpts -errorcode] : "NONE"}]
    set errInfo [expr {[dict exists $errOpts -errorinfo] ? [dict get $errOpts -errorinfo] : $::errorInfo}]
    set activeFiles [expr {[llength $failedSourcedChain] > 0 ? $failedSourcedChain : $sourcedFileStack}]
    set workDir ""
    catch { set workDir [pwd] }

    set outLines {}
    lappend outLines "Error: ======================================================================"
    lappend outLines "Error: FLOW ABORTED IN STAGE  : $currentStage (after ${elapsedSec}s)"
    lappend outLines "Error: LAST PROCEDURE ENTERED : $lastEnteredProc"
    lappend outLines "Error: ERROR MESSAGE          : $errMsg"
    lappend outLines "Error: ERROR CODE             : $errCode"
    lappend outLines "Error: WORKING DIRECTORY      : $workDir"

    if {$currentTop ne ""} {
        lappend outLines "Error: ACTIVE RECURSIVE TOP   : $currentTop"
    }
    if {[llength $activeFiles] > 0} {
        lappend outLines "Error: SOURCED FILE CHAIN     : [join $activeFiles { -> }]"
    }

    if {[dict exists $errOpts -errorstack]} {
        set stackLines {}
        catch { set stackLines [FormatErrorStack [dict get $errOpts -errorstack]] }
        if {[llength $stackLines] > 0} {
            lappend outLines "Error: CALL STACK (innermost first):"
            foreach sl $stackLines {
                lappend outLines "Error: $sl"
            }
        }
    }

    lappend outLines "Error: FULL TCL TRACEBACK:"
    foreach tbLine [split $errInfo "\n"] {
        lappend outLines "Error:   $tbLine"
    }
    if {[info exists mylog] && $mylog ne "" && $mylog ne "stdout"} {
        lappend outLines "Error: Full diagnostic trace saved to: $mylog"
    }
    lappend outLines "Error: ======================================================================"

    EmergencyEmitLines $outLines
}

# ==============================================================================
# CONFIGURATION SCHEMA & DICT HELPERS
# ==============================================================================

proc ::LiberoUtils::DefaultConfig {} {
    return {
        logging {
            debug            0
            logfile          ""
            debug_to_console 0
            trace_procs      1
        }
        environment {
            persist_os 1
            vars       {}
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

    set loc [expr {[llength $prefixPath] ? [join $prefixPath .] : "top-level"}]
    if {![info complete $userDict]} {
        error "Unbalanced braces or quotes in BuildCfg section '$loc'."
    }
    if {[catch {set itemCount [llength $userDict]} err] || ($itemCount % 2) != 0} {
        error "Invalid dictionary syntax in BuildCfg section '$loc' (odd key/value count; check for inline '#' comments or missing values)."
    }

    set merged $schemaDict
    dict for {k v} $userDict {
        if {[string index $k 0] eq "#"} {
            error "Inline '#' comment detected in BuildCfg section '$loc' near '$k'. Place '#' comments on their own line."
        }
        set curPath [concat $prefixPath [list $k]]
        if {![dict exists $schemaDict $k]} {
            WARN_MSG "Unknown configuration key '[join $curPath .]' in BuildCfg (kept as-is)"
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
    variable logInitialized

    set logInitialized 0
    set cfg_path [file normalize [file join $src_dir $cfg_file]]
    EnterProc $cfg_path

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

    if {![info complete $cleanBody]} {
        error "Syntax error in $cfg_path: unbalanced braces '{...}' or quotes '\"...\"'."
    }

    # Catch unescaped Windows backslashes inside double quotes (e.g. "C:\MYPATH" -> Tcl eats \M or turns \t into TAB)
    if {[regexp {\x22[A-Za-z]:\\[^\x22\\]} $cleanBody badWinStr]} {
        error "Unescaped Windows backslash inside double quotes in $cfg_path near '$badWinStr...'. Tcl interprets '\\t', '\\n', etc. inside quotes; use forward slashes (\"C:/MYPATH\") or braces ({C:\\MYPATH})."
    }

    # Support either direct top-level dict keys OR 'set BuildCfg { ... }'
    if {![catch {llength $cleanBody} topLen] && $topLen == 3 && [lindex $cleanBody 0] eq "set"} {
        set userDict [lindex $cleanBody 2]
    } else {
        set userDict $cleanBody
    }

    set cfg [MergeWithSchema [DefaultConfig] $userDict]

    # Configure global logging target early so validation errors also know where to log
    set dbgVal [string trim [CfgGet $cfg {logging debug} 0]]
    set DebugThisScript [expr {$dbgVal eq "1" ? 1 : 0}]

    set logVal [string trim [CfgGet $cfg {logging logfile} ""]]
    if {$logVal eq ""} {
        set mylog "stdout"
    } else {
        set mylog [file normalize $logVal]
    }

    # Validate mandatory project.name
    set prjName [string trim [CfgGet $cfg {project name} ""]]
    if {$prjName eq ""} {
        error "BuildCfg error: 'project.name' must not be empty (in $cfg_path)."
    }

    # Validate timing constraint entries
    foreach entry [CfgGet $cfg {constraints timing} {}] {
        if {[catch {dict size $entry}] || ![dict exists $entry file]} {
            error "BuildCfg error: Each entry in 'constraints.timing' must be a dict with 'file' and 'tools' keys, e.g. {file \"clk.sdc\" tools {S P V}}"
        }
    }

    # Validate environment.vars entries
    set rawEnvVars [CfgGet $cfg {environment vars} {}]
    if {![info complete $rawEnvVars] || [catch {llength $rawEnvVars}]} {
        error "BuildCfg error: 'environment.vars' is not a valid Tcl list in $cfg_path."
    }
    foreach entry $rawEnvVars {
        if {[catch {dict size $entry}] || ![dict exists $entry name] || (![dict exists $entry value] && ![dict exists $entry default])} {
            error "BuildCfg error: Each entry in 'environment.vars' must be a dict with 'name' and 'value', e.g. {name \"SOC_SRC_ROOT\" value \"C:/MYPATH\"}"
        }
    }

    return $cfg
}

# ==============================================================================
# OS ENVIRONMENT VARIABLE MANAGEMENT & VALIDATION
# ==============================================================================

proc ::LiberoUtils::ExpandEnvTokens {rawStr selfVarName} {
    set out $rawStr
    set guard 0
    while {[incr guard] <= 12} {
        if {[regexp {\$\{([A-Za-z_][A-Za-z0-9_]*)\}} $out match refName] ||
            [regexp {%([A-Za-z_][A-Za-z0-9_]*)%} $out match refName] ||
            [regexp {\$([A-Za-z_][A-Za-z0-9_]*)} $out match refName]} {
            if {[string equal -nocase $refName $selfVarName]} {
                error "Self/circular environment variable reference '$match' detected while resolving env($selfVarName) = '$rawStr'."
            }
            if {![info exists ::env($refName)] || [string trim $::env($refName)] eq ""} {
                error "Environment reference '$match' inside env($selfVarName) value '$rawStr' refers to unset or empty env($refName)."
            }
            set refVal [string trim [string trim $::env($refName)] "\x22"]
            set out [string map [list $match $refVal] $out]
        } else {
            break
        }
    }
    if {$guard > 12} {
        error "Circular or overly deep (>12) environment variable expansion in '$rawStr' for env($selfVarName)."
    }
    return $out
}

proc ::LiberoUtils::NormalizeAndValidatePath {rawPath anchorDir varName isWindows} {
    # Catch control characters produced by Tcl backslash escapes like \t, \n, \r, \b, \f
    if {[regexp {[\x00-\x1F\x7F]} $rawPath]} {
        error "Value for env($varName) contains control characters (caused by unescaped backslashes like \\t or \\n). Use forward slashes (\"C:/MYPATH\") or braces ({C:\\MYPATH})."
    }

    # Catch drive-relative paths on Windows like "C:MYPATH" (caused by stripped backslashes in "C:\MYPATH")
    if {$isWindows && [regexp {^[A-Za-z]:[^/\\]} $rawPath]} {
        error "Invalid Windows drive-relative path '$rawPath' for env($varName) (missing '/' after drive colon). Use \"C:/MYPATH\"."
    }

    # Catch illegal filename/path characters
    if {[regexp {[<>|?*\x22]} $rawPath]} {
        error "Path '$rawPath' for env($varName) contains illegal characters (< > | ? * \")."
    }
    if {$isWindows && [string length $rawPath] > 2} {
        set afterDrive [expr {[regexp {^[A-Za-z]:} $rawPath] ? [string range $rawPath 2 end] : $rawPath}]
        if {[string first ":" $afterDrive] != -1} {
            error "Path '$rawPath' for env($varName) contains an invalid ':' character outside the drive letter."
        }
    }

    # Resolve ~, relative paths against anchorDir, or absolute paths, using forward slashes
    set slashClean [string map {"\\" "/"} $rawPath]
    if {[string index $slashClean 0] eq "~"} {
        if {[catch {file normalize $slashClean} norm]} {
            error "Cannot expand '~' home directory in path '$rawPath' for env($varName): $norm"
        }
    } elseif {[file pathtype $slashClean] eq "relative"} {
        set norm [file normalize [file join $anchorDir $slashClean]]
    } else {
        set norm [file normalize $slashClean]
    }
    set norm [string map {"\\" "/"} $norm]

    # Strip trailing '/' unless root ("/" or "C:/")
    if {[string length $norm] > 1 && ![regexp {^[A-Za-z]:/$} $norm]} {
        set norm [string trimright $norm "/"]
    }

    # Verify Windows drive/volume root exists first for clearer diagnostics
    if {$isWindows && [regexp {^([A-Za-z]:)/} $norm -> driveRoot]} {
        if {![file isdirectory "${driveRoot}/"]} {
            error "Drive '${driveRoot}/' in env($varName) path '$norm' does not exist or is not mounted."
        }
    }

    return $norm
}

proc ::LiberoUtils::ReadWindowsUserEnv {varName outValVar} {
    upvar 1 $outValVar outVal
    set outVal ""

    if {![catch {package require registry}]} {
        if {![catch {registry get {HKEY_CURRENT_USER\Environment} $varName} regVal]} {
            set outVal $regVal
            return 1
        }
        return 0
    }

    if {![catch {exec reg query "HKCU\\Environment" /v $varName} regOut]} {
        foreach line [split $regOut "\n"] {
            if {[regexp -nocase "^\\s*[regsub -all {([\\^$.|?*+()\[\]{}])} $varName {\\\1}]\\s+REG_(?:EXPAND_)?SZ\\s+(.*)$" [string trimright $line "\r"] -> parsedVal]} {
                set outVal $parsedVal
                return 1
            }
        }
    }
    return 0
}

proc ::LiberoUtils::PersistWindowsUserEnv {varName finalVal} {
    # Skip slow writes/broadcasts if Windows HKCU\Environment already holds the exact value
    set existingOsVal ""
    if {[ReadWindowsUserEnv $varName existingOsVal] && $existingOsVal eq $finalVal} {
        DEBUG_MSG $::DebugThisScript "Windows User Environment (HKCU\\Environment) already has $varName = '$finalVal'"
        return
    }

    if {[string length $finalVal] >= 1024} {
        WARN_MSG "env($varName) length ([string length $finalVal] chars) exceeds Windows setx 1024-char limit; writing via registry without setx."
    }

    set wroteOk 0
    set lastErr ""

    # Write directly via Tcl registry package or reg.exe first (no truncation or leading '-'/'/' flag issues)
    if {![catch {package require registry}]} {
        if {![catch {registry set {HKEY_CURRENT_USER\Environment} $varName $finalVal sz} regErr]} {
            set wroteOk 1
        } else {
            set lastErr $regErr
        }
    } else {
        if {![catch {exec reg add "HKCU\\Environment" /v $varName /t REG_SZ /d $finalVal /f} regErr]} {
            set wroteOk 1
        } else {
            set lastErr $regErr
        }
    }

    # Broadcast WM_SETTINGCHANGE via setx when safe so Windows Explorer / new shells pick it up immediately
    if {[string length $finalVal] < 1000 && [string index $finalVal 0] ni {"-" "/"}} {
        if {![catch {exec setx $varName $finalVal} setxErr]} {
            set wroteOk 1
        } elseif {!$wroteOk} {
            set lastErr $setxErr
        }
    }

    # Verify readback from HKCU\Environment
    set verifyOsVal ""
    if {$wroteOk && [ReadWindowsUserEnv $varName verifyOsVal] && $verifyOsVal eq $finalVal} {
        INFO_MSG "Persisted env($varName) = '$finalVal' into Windows OS User Environment (HKCU\\Environment)"
    } else {
        WARN_MSG "Active process env($varName) = '$finalVal' is set, but persisting to Windows HKCU\\Environment could not be verified ($lastErr)."
    }
}

proc ::LiberoUtils::ApplyEnvironmentVars {iCfgDict iAnchorDir} {
    variable scriptManagedEnvVars
    EnterProc "anchor=$iAnchorDir"

    if {$iAnchorDir eq "" || ![file isdirectory $iAnchorDir]} {
        error "ApplyEnvironmentVars requires an existing anchor directory (got '$iAnchorDir')."
    }
    set anchorAbs [string map {"\\" "/"} [file normalize $iAnchorDir]]
    set isWindows [expr {[string equal -nocase $::tcl_platform(platform) "windows"]}]

    set persistOs [expr {[string trim [CfgGet $iCfgDict {environment persist_os} 1]] eq "0" ? 0 : 1}]
    set entries   [CfgGet $iCfgDict {environment vars} {}]

    if {[llength $entries] == 0} {
        DEBUG_MSG $::DebugThisScript "No environment variables configured (environment.vars is empty)"
        return
    }

    set protectedVars {
        PATH SYSTEMROOT WINDIR COMSPEC PATHEXT TEMP TMP
        USERPROFILE HOME HOMEDRIVE HOMEPATH USERNAME OS PROCESSOR_ARCHITECTURE
        ACTEL_SW_DIR TCL_LIBRARY TK_LIBRARY
        LM_LICENSE_FILE SNPSLMD_LICENSE_FILE MGLS_LICENSE_FILE SALT_LICENSE_SERVER
    }

    set allowedEntryKeys {
        name value default overwrite is_path must_exist expected_type create_if_missing persist_os
    }

    set seenVars [dict create]

    foreach entry $entries {
        if {[catch {dict size $entry}]} {
            error "Malformed dictionary entry in environment.vars: '$entry'"
        }

        # Warn on misspelled per-entry keys so typos like 'overwirte' or 'val' are never silently ignored
        dict for {ek ev} $entry {
            if {$ek ni $allowedEntryKeys} {
                error "Unknown key '$ek' in environment.vars entry '$entry'. Valid keys: $allowedEntryKeys"
            }
        }

        set varName [string trim [CfgGet $entry {name} ""]]
        if {$varName eq ""} {
            error "Empty 'name' key in environment.vars entry: '$entry'"
        }
        if {![regexp {^[A-Za-z_][A-Za-z0-9_]*$} $varName]} {
            error "Invalid environment variable name '$varName' in BuildCfg (use ASCII letters, digits, and '_', not starting with a digit)."
        }

        set normKey [expr {$isWindows ? [string toupper $varName] : $varName}]
        if {[string toupper $varName] in $protectedVars} {
            error "Refusing to modify protected OS/Libero/License environment variable '$varName' from BuildCfg."
        }
        if {[dict exists $seenVars $normKey]} {
            error "Duplicate environment variable '$varName' defined more than once in BuildCfg 'environment.vars'."
        }
        dict set seenVars $normKey 1

        # Prefer 'value', fall back to 'default' if provided
        if {[dict exists $entry value]} {
            set rawCfgVal [CfgGet $entry {value} ""]
        } else {
            set rawCfgVal [CfgGet $entry {default} ""]
        }

        # Check raw string for control chars BEFORE string trim strips leading/trailing \t or \n!
        if {[regexp {[\x00-\x1F\x7F]} $rawCfgVal]} {
            error "Value for env($varName) contains control characters (likely unescaped backslashes like \\t or \\n inside quotes). Use forward slashes (\"C:/MYPATH\")."
        }

        set cleanCfgVal [string trim [string trim $rawCfgVal] "\x22"]
        if {$cleanCfgVal eq ""} {
            error "Value for env($varName) in BuildCfg must not be empty."
        }

        set overwrite     [expr {[string trim [CfgGet $entry {overwrite} 1]] eq "0" ? 0 : 1}]
        set isPath        [expr {[string trim [CfgGet $entry {is_path} 1]] eq "0" ? 0 : 1}]
        set mustExist     [expr {[string trim [CfgGet $entry {must_exist} $isPath]] eq "0" ? 0 : 1}]
        set expectedType  [string tolower [string trim [CfgGet $entry {expected_type} [expr {$isPath ? "dir" : "any"}]]]]
        set createMissing [expr {[string trim [CfgGet $entry {create_if_missing} 0]] eq "1" ? 1 : 0}]
        set entryPersist  [expr {[string trim [CfgGet $entry {persist_os} $persistOs]] eq "0" ? 0 : 1}]

        if {$expectedType ni {"dir" "file" "any"}} {
            error "Invalid expected_type '$expectedType' for env($varName) (must be 'dir', 'file', or 'any')."
        }

        # Detect any existing variable in ::env (including case-insensitive matches on Windows)
        set existingKeys {}
        set rawExisting ""
        if {[info exists ::env($varName)]} {
            lappend existingKeys $varName
            set rawExisting $::env($varName)
        }
        if {$isWindows} {
            foreach k [array names ::env] {
                if {[string equal -nocase $k $varName] && $k ni $existingKeys} {
                    lappend existingKeys $k
                    if {$rawExisting eq ""} {
                        set rawExisting $::env($k)
                    }
                }
            }
        }
        set cleanExisting [string trim [string trim $rawExisting] "\x22"]
        set wasSetByScript [dict exists $scriptManagedEnvVars $normKey]

        # Resolve whether BuildCfg value or pre-existing external OS value applies
        if {[llength $existingKeys] > 0 && $cleanExisting ne "" && $overwrite == 0 && !$wasSetByScript} {
            set expanded [ExpandEnvTokens $cleanExisting $varName]
            set sourceTag "pre-existing OS environment (overwrite=0)"
        } else {
            set expanded [ExpandEnvTokens $cleanCfgVal $varName]
            set sourceTag "BuildCfg"
        }

        if {$isPath} {
            set finalVal [NormalizeAndValidatePath $expanded $anchorAbs $varName $isWindows]

            if {![file exists $finalVal]} {
                if {$createMissing && $expectedType ne "file"} {
                    if {[catch {file mkdir $finalVal} mkErr]} {
                        error "Failed to create directory '$finalVal' for env($varName): $mkErr"
                    }
                    INFO_MSG "Created missing directory for env($varName): $finalVal"
                } elseif {$mustExist} {
                    error "Path for env($varName) (from $sourceTag) does not exist on disk: '$finalVal'"
                } else {
                    WARN_MSG "Path for env($varName) (from $sourceTag) does not currently exist on disk: '$finalVal'"
                }
            }

            if {[file exists $finalVal]} {
                if {$expectedType eq "dir" && ![file isdirectory $finalVal]} {
                    error "Path for env($varName) exists but is NOT a directory: '$finalVal' (set expected_type \"file\" if pointing to a file)."
                }
                if {$expectedType eq "file" && ![file isfile $finalVal]} {
                    error "Path for env($varName) exists but is NOT a regular file: '$finalVal'."
                }
                if {![file readable $finalVal]} {
                    error "Path for env($varName) is not readable (check OS permissions): '$finalVal'."
                }
            }

            # EDA / Tcl portability hazard checks
            if {[regexp {[^\x20-\x7E]} $finalVal]} {
                WARN_MSG "env($varName) path '$finalVal' contains non-ASCII characters which may cause Libero/Synplify failures."
            }
            if {[regexp {[\[\]\{\}\$;]} $finalVal]} {
                WARN_MSG "env($varName) path '$finalVal' contains Tcl/SDC special characters (\[\]\{\}\$;) which may break tool scripts."
            }
            if {[string first " " $finalVal] != -1} {
                WARN_MSG "env($varName) path '$finalVal' contains spaces; ensure linked paths in Tcl/ModelSim scripts are quoted or braced."
            }
            if {$isWindows && [string length $finalVal] >= 90} {
                WARN_MSG "env($varName) path '$finalVal' is [string length $finalVal] chars (>= 90); deep paths on Windows may hit Libero path limits."
            }
        } else {
            set finalVal $expanded
        }

        # Log clearly if replacing a different pre-existing OS value
        if {$cleanExisting ne "" && !$wasSetByScript} {
            set cmpExisting [expr {$isPath ? [string map {"\\" "/"} [string trimright $cleanExisting "/\\"]] : $cleanExisting}]
            set isSame [expr {$isWindows ? [string equal -nocase $cmpExisting $finalVal] : ($cmpExisting eq $finalVal)}]
            if {!$isSame && $sourceTag eq "BuildCfg"} {
                WARN_MSG "Updating pre-existing env($varName): '$cleanExisting' -> '$finalVal'"
            }
        }

        # Clean up any case-mismatched duplicate keys on Windows before setting exact varName
        foreach oldKey $existingKeys {
            if {$oldKey ne $varName} {
                catch {unset ::env($oldKey)}
            }
        }

        # Set process environment variable and verify immediate readback
        if {[catch {set ::env($varName) $finalVal} setErr]} {
            error "Failed setting process ::env($varName) to '$finalVal': $setErr"
        }
        if {![info exists ::env($varName)] || $::env($varName) ne $finalVal} {
            error "Readback verification failed for ::env($varName): expected '$finalVal'."
        }

        if {$sourceTag eq "BuildCfg"} {
            dict set scriptManagedEnvVars $normKey $finalVal
        }

        INFO_MSG "Set active OS process env($varName) = '$finalVal' (source: $sourceTag)"

        # Persist to Windows User Environment (HKCU\Environment) if enabled
        if {$entryPersist} {
            if {$isWindows} {
                PersistWindowsUserEnv $varName $finalVal
            } else {
                DEBUG_MSG $::DebugThisScript "Linux/Unix detected: env($varName) is active for Libero and all child tools in this session."
            }
        }
    }
}

# ==============================================================================
# WORKSPACE & DEBUG DUMP UTILITIES
# ==============================================================================

proc ::LiberoUtils::EnsureFolderStructure {iResourceDir} {
    EnterProc $iResourceDir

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
            INFO_MSG "Created missing workspace folder: $targetDir"
            incr createdCount
        }
    }

    if {$createdCount == 0} {
        INFO_MSG "Workspace folder tree verified at $iResourceDir"
    } else {
        INFO_MSG "Created $createdCount missing workspace folder(s) under $iResourceDir"
    }
}

proc ::LiberoUtils::DeletePartialProject {iPrjName} {
    EnterProc $iPrjName
    file delete -force $iPrjName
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
    variable debugToConsole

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

    set formattedLines {}
    foreach row $rows {
        lassign $row k v
        set nameStr [format "%s(%s)" $label $k]
        lappend formattedLines [format "Info: (DEBUG) %-*s = %s" $maxl $nameStr $v]
    }
    set block [join $formattedLines "\n"]

    set hasLogFile [expr {[info exists mylog] && $mylog ne "" && $mylog ne "stdout"}]
    if {!$hasLogFile || $debugToConsole == 1} {
        puts $block
    }
    if {$hasLogFile} {
        AppendToLogFile $block
    }
}

proc ::LiberoUtils::DEBUG_ARRAY {iDebug a {pattern *}} {
    global mylog
    variable debugToConsole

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

    set formattedLines {}
    foreach name $names {
        lappend formattedLines [format "Info: (DEBUG) %-*s = %s" $maxl "${a}(${name})" $array($name)]
    }
    set block [join $formattedLines "\n"]

    set hasLogFile [expr {[info exists mylog] && $mylog ne "" && $mylog ne "stdout"}]
    if {!$hasLogFile || $debugToConsole == 1} {
        puts $block
    }
    if {$hasLogFile} {
        AppendToLogFile $block
    }
}

# ==============================================================================
# ENVIRONMENT, VAULT & CORE MANAGEMENT
# ==============================================================================

proc ::LiberoUtils::CheckVault {iCfgDict iDefaultVault} {
    global DebugThisScript
    EnterProc

    set vaultLoc [string trim [CfgGet $iCfgDict {project vault_location} ""]]
    DEBUG_MSG $DebugThisScript "Vault Location '$vaultLoc' | Default '$iDefaultVault'"

    if {$vaultLoc ne "" && [file normalize $vaultLoc] ne [file normalize $iDefaultVault]} {
        INFO_MSG "Changing vault location to: $vaultLoc"
        change_vault_location -location $vaultLoc
    } else {
        INFO_MSG "Vault location matches default or is unspecified"
    }
}

proc ::LiberoUtils::CheckWinPathLength {OsType} {
    EnterProc "OS=$OsType"

    set curLen [string length [pwd]]
    INFO_MSG "Checking Windows path length ($curLen chars)"
    if {$OsType eq "Windows"} {
        if {$curLen < 90} {
            INFO_MSG "Project path length ok."
        } else {
            error "Path to project ([pwd]) is too long ($curLen >= 90 chars). Please reduce path length/depth and try again."
        }
    }
}

proc ::LiberoUtils::CheckLiberoVersion {iCfgDict} {
    EnterProc

    INFO_MSG "Checking Libero version"
    set testedVersion [string trim [CfgGet $iCfgDict {project version_tested} ""]]

    if {$testedVersion ne ""} {
        set execpath [file normalize [info nameofexecutable]]
        set rawDetected [string trimleft [string trim [get_libero_version]] "vV"]
        set rawTested   [string trimleft $testedVersion "vV"]
        set libero_release [split $rawDetected .]
        set libero_Testrelease [split $rawTested .]

        INFO_MSG "Libero $rawDetected detected (tested target: $testedVersion)"
        if {[lindex $libero_release 0] eq [lindex $libero_Testrelease 0] &&
            [lindex $libero_release 1] eq [lindex $libero_Testrelease 1]} {
            INFO_MSG "Libero version compatibility verified"
        } else {
            error "Incorrect Libero version $rawDetected detected (executable: $execpath). Design was tested on $testedVersion (set project.version_tested to \"\" in BuildCfg to bypass)."
        }
    }
}

proc ::LiberoUtils::SearchCores {iStartFolder iRelSearchFolder} {
    global DebugThisScript
    EnterProc $iRelSearchFolder

    set matchCoreList {}
    set relPath [file join $iRelSearchFolder components]
    set compList [glob -dir $relPath -nocomplain *.tcl]
    DEBUG_MSG $DebugThisScript "Component scripts found ([llength $compList]): $compList"

    foreach file $compList {
        set fd [open $file r]
        set filecontent [read $fd 1048576]
        close $fd

        if {[regexp -- {-core_vlnv \{\(([\w:.]+)\)\}} $filecontent matchCore sub1]} {
            if {$sub1 ne "" && $sub1 ni $matchCoreList} {
                lappend matchCoreList $sub1
                DEBUG_MSG $DebugThisScript "Discovered catalog core: $sub1 (in [file tail $file])"
            }
        }
    }
    INFO_MSG "Discovered [llength $matchCoreList] unique catalog core(s)"
    return $matchCoreList
}

proc ::LiberoUtils::AssociateRepo {iCore2ndID} {
    global DebugThisScript
    EnterProc $iCore2ndID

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
    EnterProc "[llength $iCore2Download] core(s)"

    foreach core $iCore2Download {
        lassign [split $core :] vendor coreClass coreIp coreVersion
        set repoFolder [AssociateRepo $coreClass]
        DEBUG_MSG $DebugThisScript "Core=$core | RepoFolder=$repoFolder"

        if {$coreIp ne "SystemBuilder"} {
            INFO_MSG "Ensuring core in vault: $core (repo: $repoFolder)"
            download_core -vlnv $core -location "www.microchip-ip.com/repositories/$repoFolder"
        }
    }
}

# ==============================================================================
# CLI ARGUMENTS, DEV KITS & PROJECT CREATION
# ==============================================================================

proc ::LiberoUtils::PrintHelp {} {
    EnterProc
    INFO_MSG "Valid CLI Params (case-insensitive): family, die, package, speed, voltage, range"
    INFO_MSG "Usage   -> Param1:Value1 Param2:Value2 Variable1"
    INFO_MSG "Example -> family:PolarFire die:MPF300T package:FCVG484"
}

proc ::LiberoUtils::ParseArguments {} {
    global DebugThisScript
    EnterProc "argc=$::argc"

    INFO_MSG "Parsing script arguments"
    set paramsDict [dict create]
    set variablesList {}

    if {$::argc > 0} {
        DEBUG_MSG $DebugThisScript "argc=$::argc argv=$::argv"
        foreach arg $::argv {
            if {[string match "*:*" $arg]} {
                lassign [split $arg ":"] parName parVal
                switch -nocase -- $parName {
                    "family"      { dict set paramsDict family $parVal;      INFO_MSG "CLI override FAMILY_ID = $parVal" }
                    "die"         { dict set paramsDict die $parVal;         INFO_MSG "CLI override DIE_ID = $parVal" }
                    "package"     { dict set paramsDict package $parVal;     INFO_MSG "CLI override PACKAGE_ID = $parVal" }
                    "speed"       { dict set paramsDict speed $parVal;       INFO_MSG "CLI override SPEED_ID = $parVal" }
                    "voltage"     -
                    "die_voltage" { dict set paramsDict die_voltage $parVal; INFO_MSG "CLI override DIE_VOLTAGE_ID = $parVal" }
                    "range"       { dict set paramsDict range $parVal;       INFO_MSG "CLI override PART_RANGE_ID = $parVal" }
                    default {
                        PrintHelp
                        error "Configuration parameter '$parName' (from argument '$arg') not recognized."
                    }
                }
            } else {
                lappend variablesList $arg
                INFO_MSG "Added CLI flag '$arg' to VariablesList"
            }
        }

        set hasKit [expr {"ICICLE_KIT" in $variablesList || "SPLASHKIT" in $variablesList || "KIT300T" in $variablesList}]
        if {[dict size $paramsDict] > 0 && !$hasKit} {
            if {![dict exists $paramsDict family] || ![dict exists $paramsDict die] || ![dict exists $paramsDict package]} {
                error "When specifying device parameters on CLI, at least family, die, AND package must be provided."
            }
        }
    } else {
        WARN_MSG "No command line arguments passed; using BuildCfg / Default device settings."
    }

    return [list $paramsDict $variablesList]
}

proc ::LiberoUtils::CheckSpecificKit {iParamsDict iVariables} {
    EnterProc "$iVariables"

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
        INFO_MSG "Applied ICICLE_KIT preset overrides"
    } elseif {"KIT300T" in $iVariables} {
        set paramsDict [dict merge $paramsDict {
            family      PolarFire
            die         MPF300TS
            package     FCG1152
            speed       -1
            die_voltage 1.0
            range       IND
        }]
        INFO_MSG "Applied KIT300T preset overrides"
    } elseif {"SPLASHKIT" in $iVariables} {
        set paramsDict [dict merge $paramsDict {
            family      PolarFire
            die         MPF300T
            package     FCG484
            speed       -1
            die_voltage 1.0
            range       EXT
        }]
        INFO_MSG "Applied SPLASHKIT preset overrides"
    }

    return $paramsDict
}

proc ::LiberoUtils::ResolveDeviceParam {paramsDict cfgDict paramKey cfgKey fallbackVal label} {
    if {[dict exists $paramsDict $paramKey] && [string trim [dict get $paramsDict $paramKey]] ne ""} {
        set val [string trim [dict get $paramsDict $paramKey]]
        INFO_MSG "Using CLI/Kit $label = $val"
        return $val
    }
    set cfgVal [string trim [CfgGet $cfgDict [list device $cfgKey] ""]]
    if {$cfgVal ne ""} {
        set dbg [expr {[info exists ::DebugThisScript] ? $::DebugThisScript : 0}]
        DEBUG_MSG $dbg "Using BuildCfg device.$cfgKey ($label) = $cfgVal"
        return $cfgVal
    }
    INFO_MSG "No $label specified in CLI or BuildCfg; defaulting to $fallbackVal"
    return $fallbackVal
}

proc ::LiberoUtils::CreateNewProject {iParamsDict iPRJPATH iCfgDict} {
    EnterProc $iPRJPATH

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
        WARN_MSG "Build directory already exists ($iPRJPATH); closing any open project and cleaning previous build..."
        if {[catch {close_project} err]} {
            INFO_MSG "No project currently open in Libero; deleting previous build directory."
            after 3000 ms
        }
        file delete -force $iPRJPATH
    }

    set prjName    [CfgGet $iCfgDict {project name}]
    set ioDeftStd  [CfgGet $iCfgDict {device io_default_std} "LVCMOS 1.8V"]
    set pllSupply  [CfgGet $iCfgDict {device pll_supply} ""]
    set vddRamp    [CfgGet $iCfgDict {device vdd_ramp_time} ""]
    set resMigPins [CfgGet $iCfgDict {device reserve_migration_pins} 1]
    set resPrbPins [CfgGet $iCfgDict {device restrict_probe_pins} 0]
    set resSpiPins [CfgGet $iCfgDict {device restrict_spi_pins} 0]
    set sysSuspend [CfgGet $iCfgDict {device sys_ctrl_suspend_mode} 0]

    INFO_MSG "Creating Libero project '$prjName' at $iPRJPATH ($familyId / $dieId / $packageId / $speedId)"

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
    EnterProc $iSrcFilesFolder

    set topLevelList {}
    cd $iSrcFilesFolder
    try {
        set tclList [glob -nocomplain *.tcl]
        DEBUG_MSG $DebugThisScript "Tcl scripts in $iSrcFilesFolder: $tclList"
        if {[llength $tclList] == 0} {
            error "No .tcl files available in $iSrcFilesFolder; please export the hierarchical *_recursive.tcl script there."
        }

        foreach s $tclList {
            if {[regexp {^(.+)_recursive\.tcl$} $s -> topName]} {
                INFO_MSG "Sourcing hierarchical Tcl: $s (top module: $topName)"
                set currentTop $s
                source $s
                INFO_MSG "Completed sourcing: $s"
                lappend topLevelList $topName
            }
        }

        if {[llength $topLevelList] == 0} {
            error "No *_recursive.tcl script found in $iSrcFilesFolder (files present: $tclList)"
        }
        DEBUG_MSG $DebugThisScript "Discovered recursive top levels: $topLevelList"
    } finally {
        set currentTop ""
        cd $iMainScriptFolder
    }

    return $topLevelList
}

proc ::LiberoUtils::PickTopLevel {iCfgDict iTopList} {
    EnterProc "$iTopList"

    set desiredTop [string trim [CfgGet $iCfgDict {project top_level} ""]]
    if {$desiredTop eq ""} {
        error "Multiple top levels found ($iTopList), and 'project.top_level' is empty in BuildCfg."
    }
    if {$desiredTop ni $iTopList} {
        error "Desired top level '$desiredTop' (from project.top_level) not found in available list: $iTopList"
    }
    return $desiredTop
}

# ==============================================================================
# CONSTRAINTS MANAGEMENT
# ==============================================================================

proc ::LiberoUtils::CollectListConstraints {iCfgDict subKey label} {
    EnterProc "$label (constraints.$subKey)"

    set rawList [CfgGet $iCfgDict [list constraints $subKey] {}]
    set result {}
    foreach item $rawList {
        set trimmed [string trim $item]
        if {$trimmed ne ""} {
            lappend result $trimmed
        }
    }
    if {[llength $result] == 0} {
        INFO_MSG "No $label constraints specified (constraints.$subKey is empty)"
    } else {
        INFO_MSG "Loading [llength $result] $label constraint file(s): $result"
    }
    return $result
}

proc ::LiberoUtils::CollectSDCConstraints {iCfgDict} {
    EnterProc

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

        if {$joinedTools eq ""} {
            WARN_MSG "Timing constraint '$fname' has an empty 'tools' list and will not be associated with S, P, or V"
        }
        if {[string first "S" $joinedTools] != -1} { lappend synList $fname }
        if {[string first "P" $joinedTools] != -1} { lappend parList $fname }
        if {[string first "V" $joinedTools] != -1} { lappend timList $fname }
    }

    if {[llength $synList] == 0 && [llength $parList] == 0 && [llength $timList] == 0} {
        INFO_MSG "No TIMING constraints specified (constraints.timing is empty)"
    } else {
        INFO_MSG "Loaded SDC constraints (SYN: $synList | PAR: $parList | VER: $timList)"
    }

    return [list $synList $parList $timList]
}

proc ::LiberoUtils::LoadConstraints {iCfgDict iConstraintPath iBuildDir iTopLib} {
    global DebugThisScript
    EnterProc $iTopLib

    set pdc_par_filelist [CollectListConstraints $iCfgDict io "IOCON"]
    lassign [CollectSDCConstraints $iCfgDict] sdc_syn_filelist sdc_par_filelist sdc_tim_filelist
    set fpc_par_filelist [CollectListConstraints $iCfgDict floorplan "FPCON"]

    set importArgs {}
    foreach fname $pdc_par_filelist {
        set fpath [file join $iConstraintPath $fname]
        if {![file exists $fpath]} {
            error "IO constraint file not found: $fpath (configured in constraints.io)"
        }
        lappend importArgs -io_pdc $fpath
    }

    set seenSdc [dict create]
    foreach fname [concat $sdc_syn_filelist $sdc_par_filelist $sdc_tim_filelist] {
        if {![dict exists $seenSdc $fname]} {
            dict set seenSdc $fname 1
            set fpath [file join $iConstraintPath $fname]
            if {![file exists $fpath]} {
                error "Timing constraint file not found: $fpath (configured in constraints.timing)"
            }
            lappend importArgs -sdc $fpath
        }
    }

    foreach fname $fpc_par_filelist {
        set fpath [file join $iConstraintPath $fname]
        if {![file exists $fpath]} {
            error "Floorplan constraint file not found: $fpath (configured in constraints.floorplan)"
        }
        lappend importArgs -fp_pdc $fpath
    }

    if {[llength $importArgs] > 0} {
        DEBUG_MSG $DebugThisScript "import_files -convert_EDN_to_HDL 0 $importArgs"
        import_files -convert_EDN_to_HDL 0 {*}$importArgs
    }

    set parArgs {}
    foreach fname $sdc_par_filelist {
        lappend parArgs -file [file join $iBuildDir constraint [file tail $fname]]
    }
    foreach fname $pdc_par_filelist {
        lappend parArgs -file [file join $iBuildDir constraint io [file tail $fname]]
    }
    foreach fname $fpc_par_filelist {
        lappend parArgs -file [file join $iBuildDir constraint fp [file tail $fname]]
    }
    if {[llength $parArgs] > 0} {
        DEBUG_MSG $DebugThisScript "organize_tool_files PLACEROUTE: $parArgs"
        organize_tool_files -tool {PLACEROUTE} {*}$parArgs -module $iTopLib -input_type {constraint}
    }

    set synArgs {}
    foreach fname $sdc_syn_filelist {
        lappend synArgs -file [file join $iBuildDir constraint [file tail $fname]]
    }
    if {[llength $synArgs] > 0} {
        DEBUG_MSG $DebugThisScript "organize_tool_files SYNTHESIZE: $synArgs"
        organize_tool_files -tool {SYNTHESIZE} {*}$synArgs -module $iTopLib -input_type {constraint}
    }

    set verArgs {}
    foreach fname $sdc_tim_filelist {
        lappend verArgs -file [file join $iBuildDir constraint [file tail $fname]]
    }
    if {[llength $verArgs] > 0} {
        DEBUG_MSG $DebugThisScript "organize_tool_files VERIFYTIMING: $verArgs"
        organize_tool_files -tool {VERIFYTIMING} {*}$verArgs -module $iTopLib -input_type {constraint}
    }
}

proc ::LiberoUtils::LoadRefKitConstraints {iVariables} {
    EnterProc "$iVariables"

    if {"SPLASHKIT" in $iVariables} {
        INFO_MSG "Importing reference SPLASHKIT pinout constraint (SplashRefPinout.pdc)"
        import_files -convert_EDN_to_HDL 0 -io_pdc "SplashRefPinout.pdc"
    }
}

proc ::LiberoUtils::DeriveConstraints {iCfgDict} {
    EnterProc

    if {[CfgGet $iCfgDict {constraints derive} 0] == 1} {
        INFO_MSG "Deriving SDC constraints (derive_constraints_sdc)"
        derive_constraints_sdc
    } else {
        INFO_MSG "Skipping derive_constraints_sdc (constraints.derive = 0)"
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
    EnterProc $iTbTcl

    set fd [open $iTbTcl r]
    set filecontent [read $fd 1048576]
    close $fd

    if {![regexp -line {^new_testbench_file_for_design(?::.*)?\s+-name\s+\{([^\}]+)\}} $filecontent -> tbName]} {
        error "Could not extract testbench component name from $iTbTcl"
    }
    DEBUG_MSG $DebugThisScript "TbName = $tbName"
    return $tbName
}

proc ::LiberoUtils::FindTbComponents {iBuildDir} {
    global DebugThisScript
    EnterProc $iBuildDir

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
    EnterProc $iTopLevel

    set tbScript [string trim [CfgGet $iCfgDict {testbench tcl_script} ""]]
    if {$tbScript eq ""} {
        INFO_MSG "No testbench.tcl_script specified in BuildCfg"
        return
    }

    set fname [file join $iResourceDir $tbScript]
    if {![file exists $fname]} {
        error "Testbench Tcl script not found: $fname (configured in testbench.tcl_script)"
    }

    INFO_MSG "Sourcing SmartDesign testbench script: $fname"
    source $fname
    set tbname [FindTbName $fname]
    generate_component -component_name $tbname -recursive 0

    set ioCompList [FindTbComponents $iBuildDir]
    set compDir [file join $iBuildDir component work $tbname]
    if {![file isdirectory $compDir]} {
        error "Missing generated testbench component directory: $compDir"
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
        error "Generated testbench HDL file (${tbname}.v/.vhd/.sv) not found in $compDir"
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
    EnterProc $iTopLevel

    set simFiles [CfgGet $iCfgDict {testbench sim_files} {}]
    set importArgs {}

    foreach f $simFiles {
        set fTrim [string trim $f]
        if {$fTrim eq ""} { continue }

        set ext [string tolower [string trimleft [file extension $fTrim] "."]]
        if {$ext in {v sv hdl vhd}} {
            error "HDL file '$fTrim' listed in testbench.sim_files; move HDL stimulus files to testbench.stimuli_files."
        }
        set fpath [file join $iResourceDir simulation $fTrim]
        if {![file exists $fpath]} {
            error "Simulation file not found: $fpath (configured in testbench.sim_files)"
        }
        lappend importArgs -simulation $fpath
    }

    if {[llength $importArgs] == 0} {
        INFO_MSG "No testbench.sim_files specified in BuildCfg"
        return
    }

    INFO_MSG "Importing non-HDL simulation files"
    DEBUG_MSG $DebugThisScript "import_files -convert_EDN_to_HDL 0 -library {work} $importArgs"
    import_files -convert_EDN_to_HDL 0 -library {work} {*}$importArgs
}

proc ::LiberoUtils::GenerateStimuliTestbench {iCfgDict iResourceDir iBuildDir iTopLevel} {
    global DebugThisScript
    EnterProc $iTopLevel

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
        set fpath [file join $resourceStimDir $fTrim]
        if {![file exists $fpath]} {
            error "Stimulus file not found: $fpath (configured in testbench.stimuli_files)"
        }
        lappend importArgs -stimulus $fpath
    }

    if {[llength $importArgs] == 0} {
        INFO_MSG "No testbench.stimuli_files specified in BuildCfg"
        return
    }

    INFO_MSG "Importing HDL stimulus files"
    DEBUG_MSG $DebugThisScript "import_files -convert_EDN_to_HDL 0 -library {work} $importArgs"
    import_files -convert_EDN_to_HDL 0 -library {work} {*}$importArgs

    set orgArgs {}
    foreach p $passedList {
        set pTrim [string trim $p]
        if {$pTrim ne ""} {
            lappend orgArgs -file [file join $buildStimDir [file tail $pTrim]]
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
    EnterProc $iTopLevel

    set buildSimDir [file join $iBuildDir simulation]
    set msCfg       [CfgGet $iCfgDict {testbench modelsim} {}]
    set modArgs     {}

    set customDo [string trim [CfgGet $msCfg {custom_do} ""]]
    if {$customDo ne ""} {
        lappend modArgs -use_automatic_do_file 0 -user_do_file [file join $buildSimDir [file tail $customDo]]
    } else {
        lappend modArgs -use_automatic_do_file 1
    }

    set includeDo [string trim [CfgGet $msCfg {include_do} ""]]
    if {$includeDo ne ""} {
        lappend modArgs -include_do_file TRUE -included_do_file [file join $buildSimDir [file tail $includeDo]]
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
    EnterProc $iTOOLName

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
    set appliedCount 0
    dict for {cfgKey liberoParam} $paramMap {
        set val [string trim [CfgGet $toolCfg [list $cfgKey] ""]]
        if {$val ne ""} {
            INFO_MSG "Configuring $iTOOLName -> ${liberoParam}:${val}"
            configure_tool -name $iTOOLName -params "${liberoParam}:${val}"
            incr appliedCount
        }
    }
    if {$appliedCount == 0} {
        DEBUG_MSG $DebugThisScript "Using default Libero tool parameters for $iTOOLName"
    }
}

proc ::LiberoUtils::RunTool {iCfgDict iTOOLName} {
    global DebugThisScript
    EnterProc $iTOOLName

    set flowCmds [CfgGet $iCfgDict {flow commands} {}]
    if {$iTOOLName in $flowCmds} {
        INFO_MSG "Starting Libero tool: $iTOOLName ..."
        set t0 [SafeMillis]
        run_tool -name $iTOOLName
        set elapsed [format "%.2f" [expr {([SafeMillis] - $t0) / 1000.0}]]
        INFO_MSG "Finished Libero tool: $iTOOLName (elapsed: ${elapsed}s)"
    } else {
        DEBUG_MSG $DebugThisScript "Skipping $iTOOLName (not listed in flow.commands)"
    }
}

proc ::LiberoUtils::SourceScript {iCfgDict iHookKey iResourceFolder} {
    EnterProc $iHookKey

    set scriptName [string trim [CfgGet $iCfgDict [list flow hooks $iHookKey] ""]]
    if {$scriptName ne ""} {
        set scriptFile [file join $iResourceFolder userscripts $scriptName]
        if {[file exists $scriptFile]} {
            INFO_MSG "Sourcing user hook ($iHookKey): $scriptFile"
            source $scriptFile
            INFO_MSG "Completed user hook ($iHookKey): $scriptName"
        } else {
            WARN_MSG "User script '$scriptFile' specified for flow.hooks.$iHookKey does not exist"
        }
    }
}

# ==============================================================================
# SOC (MSS & HSS SUBTREE)
# ==============================================================================

proc ::LiberoUtils::ImportMss {iCfgDict iResourceDir iMssCfgExe} {
    global DebugThisScript
    EnterProc

    set mssName [string trim [CfgGet $iCfgDict {soc mss_cfg} ""]]
    if {$mssName eq ""} {
        return
    }

    set mssResDir [file join $iResourceDir MSS]
    set mssFiles  [glob -nocomplain -dir $mssResDir *]
    if {[llength $mssFiles] == 0} {
        error "soc.mss_cfg is set to '$mssName', but MSS folder ($mssResDir) is empty."
    }

    set normExe [file normalize $iMssCfgExe]
    set cfgFile [file join $mssResDir "${mssName}.cfg"]
    set cxzFile [file join $mssResDir "${mssName}.cxz"]

    if {![file exists $cfgFile]} {
        error "MSS configuration file not found: $cfgFile (configured in soc.mss_cfg)"
    }

    INFO_MSG "Generating MSS component from $cfgFile"
    DEBUG_MSG $DebugThisScript "exec $normExe -GENERATE -CONFIGURATION_FILE:$cfgFile -OUTPUT_DIR:$mssResDir"
    exec $normExe -GENERATE -CONFIGURATION_FILE:$cfgFile -OUTPUT_DIR:$mssResDir

    INFO_MSG "Importing generated MSS component: $cxzFile"
    import_mss_component -file $cxzFile
}

proc ::LiberoUtils::WaitForGitFile {iFile iIterations} {
    EnterProc "$iFile (iter=$iIterations)"

    set ntries [expr {$iIterations - 1}]
    if {$ntries <= 1} {
        WARN_MSG "Git operation file check timeout ($iFile)"
    } elseif {[file exists $iFile]} {
        INFO_MSG "Git subtree file verified ($iFile)"
    } else {
        after 3000 [list ::LiberoUtils::WaitForGitFile $iFile $ntries]
    }
}

proc ::LiberoUtils::GetChangelogLastVersion {iChangeLog} {
    EnterProc $iChangeLog

    set fd [open $iChangeLog r]
    set filecontent [read $fd 1048576]
    close $fd

    set matchList [regexp -all -inline -- {\#\#\ ([0-9]{4}\.[0-9]{2})} $filecontent]
    set dbg [expr {[info exists ::DebugThisScript] ? $::DebugThisScript : 0}]
    DEBUG_MSG $dbg "HSS changelog versions = $matchList"
    return [lindex $matchList 1]
}

proc ::LiberoUtils::PullHssSubtree {iCfgDict iMainScriptFolder iResourceDir} {
    global DebugThisScript
    EnterProc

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
            INFO_MSG "Adding HSS git subtree ($hssTag) into $gitHssRelPath"
            if {[catch {exec -ignorestderr -- git subtree add --prefix=$gitHssRelPath $hssRemote tags/$hssTag --squash} results options]} {
                DEBUG_MSG $DebugThisScript "Git error details: [dict get $options -errorcode] | $results"
                error "git subtree add failed ($results); verify working tree status is clean."
            }
        } else {
            set hssVersion [GetChangelogLastVersion $changelogPath]
            if {"v$hssVersion" eq $hssTag} {
                INFO_MSG "HSS subtree version v$hssVersion already present"
            } else {
                INFO_MSG "Replacing existing HSS v$hssVersion with $hssTag"
                file delete -force $hssAbsPath
                if {[catch {exec -ignorestderr -- git rm -r $gitHssRelPath} results options]} {
                    error "git rm $gitHssRelPath failed: $results"
                }
                if {[catch {exec -ignorestderr -- git commit -m "Removed old HSS v$hssVersion"} results options]} {
                    error "git commit for HSS removal failed: $results"
                }
                if {[catch {exec -ignorestderr -- git subtree add --prefix=$gitHssRelPath $hssRemote tags/$hssTag --squash} results options]} {
                    error "git subtree re-add failed ($results); verify working tree status is clean."
                }
                INFO_MSG "HSS subtree updated to $hssTag"
            }
        }

        WaitForGitFile $readmePath 5
    } finally {
        cd $iMainScriptFolder
    }
}

package provide LiberoUtils $::LiberoUtils::version