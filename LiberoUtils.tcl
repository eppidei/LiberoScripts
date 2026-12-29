package require Tcl 8.6

if {![info exists ::DebugThisScript]} { set ::DebugThisScript 0 }
if {![info exists ::mylog]}           { set ::mylog "stdout" }

namespace eval ::LiberoUtils {

    namespace export \
        ResetRunState \
        ResetFileRegistry \
        InvokeNativeLiberoCmd \
        DispatchFileRegistration \
        DispatchMssImport \
        EnsureFolderStructure \
        DeletePartialProject \
        DefaultConfig \
        CfgGet \
        GetConstraintMode \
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
        CollectConstraintSpec \
        RegisterConstraintFiles \
        OrganizeConstraintTools \
        OrganizeToolFilesUnique \
        LoadConstraints \
        LoadRefKitConstraints \
        DeriveConstraints \
        SourceScript \
        ConfigTool \
        RunTool \
		ResolveMssConfiguratorExe \
        ImportMss \
        PullHssSubtree \
        SyncExtRepos \
        ResolveSoftConsoleDir \
        BuildSoftConsole \
        CheckVault

    variable version 2.6
    variable MyDescription "LiberoUtils (Dict Architecture + Decoupled File Registry + Constraint Linking)"
    variable home [file dirname [file normalize [info script]]]

    # Shared component tracking & sourced-file stack for error tracing
    variable currentTop ""
    variable sharedOwner
    array set sharedOwner {}
    variable sourcedFileStack {}
    variable failedSourcedChain {}

    # Canonical project file & basename registries (prevents Libero overwrite prompts)
    variable registeredProjectFiles [dict create]
    variable registeredBasenames    [dict create]
    variable registeredMssFiles     [dict create]
    variable deduplicatedSkipCount  0

    # Optional CLI override for constraints.mode ("import" | "link" | "")
    variable cliConstraintModeOverride ""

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
        {ext_repos}
        {softconsole}
        {tools}
        {tools synthesize}
        {tools placeroute}
        {tools verifytiming}
        {flow}
        {flow hooks}
    }
}

# ==============================================================================
# SESSION STATE & CANONICAL FILE REGISTRATION GUARD (ANTI-OVERWRITE LAYER)
# ==============================================================================

proc ::LiberoUtils::ResetFileRegistry {} {
    variable registeredProjectFiles
    variable registeredBasenames
    variable registeredMssFiles
    variable deduplicatedSkipCount

    set registeredProjectFiles [dict create]
    set registeredBasenames    [dict create]
    set registeredMssFiles     [dict create]
    set deduplicatedSkipCount  0
}

proc ::LiberoUtils::ResetRunState {} {
    variable sharedOwner
    variable currentTop
    variable sourcedFileStack
    variable failedSourcedChain
    variable cliConstraintModeOverride
    variable currentStage
    variable lastEnteredProc
    variable runStartMs
    variable stageStartMs
    variable earlyMessages
    variable logInitialized

    array unset sharedOwner
    array set sharedOwner {}
    set currentTop ""
    set sourcedFileStack {}
    set failedSourcedChain {}
    set cliConstraintModeOverride ""
    set currentStage "Initialization"
    set lastEnteredProc "MAIN"
    set runStartMs 0
    set stageStartMs 0
    set earlyMessages {}
    set logInitialized 0

    ResetFileRegistry
}

proc ::LiberoUtils::GetRegistrationOwner {} {
    variable currentTop
    variable sourcedFileStack

    if {$currentTop ne ""} {
        if {[llength $sourcedFileStack] > 1} {
            set leafFile [file tail [lindex $sourcedFileStack end]]
            if {$leafFile ne $currentTop} {
                return "$currentTop -> $leafFile"
            }
        }
        return $currentTop
    }

    set internalCmds {
        GetRegistrationOwner     ::LiberoUtils::GetRegistrationOwner
        DispatchFileRegistration ::LiberoUtils::DispatchFileRegistration
        DispatchMssImport        ::LiberoUtils::DispatchMssImport
        import_files             ::import_files
        create_links             ::create_links
        import_mss_component     ::import_mss_component
    }
    set found "MAIN"
    catch {
        for {set lvl [expr {[info level] - 1}]} {$lvl >= 1} {incr lvl -1} {
            set procName [lindex [info level $lvl] 0]
            if {$procName ni $internalCmds} {
                set found [namespace tail $procName]
                break
            }
        }
    }
    return $found
}

proc ::LiberoUtils::CanonicalizeCandidatePath {rawFileSpec} {
    set trimmed [string trim [string trim $rawFileSpec] "\x22"]
    if {$trimmed eq ""} {
        return ""
    }

    # Expand $VAR / ${VAR} / %VAR% if the literal string is not already an existing path
    set candidate $trimmed
    if {![file exists $candidate] && [regexp {(?:\$\{?[A-Za-z_][A-Za-z0-9_]*\}?|%[A-Za-z_][A-Za-z0-9_]*%)} $candidate]} {
        set candidate [ExpandEnvTokens $candidate ""]
    }

    set slashClean [string map {"\\" "/"} $candidate]
    if {[string index $slashClean 0] eq "~"} {
        if {[catch {file normalize $slashClean} absPath]} {
            set absPath $slashClean
        }
    } elseif {[file pathtype $slashClean] eq "relative"} {
        set absPath [file normalize [file join [pwd] $slashClean]]
    } else {
        set absPath [file normalize $slashClean]
    }

    return [string map {"\\" "/"} $absPath]
}

proc ::LiberoUtils::GetFileFlagBuckets {cmdName flag lowerLib} {
    # Returns [list canonicalBucket basenameCollisionBucket]
    # Note: In import_files, HDL files are copied into a flat build/hdl/ folder regardless
    # of VHDL library, whereas create_links keeps them in place per library.
    switch -exact -- $flag {
        "-hdl_source"      -
        "-edif"            -
        "-verilog_netlist" -
        "-verilog_include" {
            set canonBucket "hdl:${lowerLib}"
            set tailBucket  [expr {$cmdName eq "import_files" ? "hdl_import_dir" : "hdl:${lowerLib}"}]
        }
        "-stimulus" -
        "-vcd"      {
            set canonBucket "stimulus"
            set tailBucket  "stimulus"
        }
        "-simulation" -
        "-dcf"        -
        "-crt"        {
            set canonBucket "simulation"
            set tailBucket  "simulation"
        }
        "-io_pdc" -
        "-pdc"    -
        "-pin"    {
            set canonBucket "constraint:io"
            set tailBucket  "constraint:io"
        }
        "-fp_pdc" {
            set canonBucket "constraint:fp"
            set tailBucket  "constraint:fp"
        }
        "-sdc"     -
        "-net_fdc" -
        "-ndc"     {
            set canonBucket "constraint:base"
            set tailBucket  "constraint:base"
        }
        default {
            set canonBucket "other:${flag}"
            set tailBucket  "other:${flag}"
        }
    }
    return [list $canonBucket $tailBucket]
}

proc ::LiberoUtils::ExpandPossibleFileList {rawVal} {
    set single [CanonicalizeCandidatePath $rawVal]
    if {$single eq "" || [file exists $single]} {
        return [list $single]
    }
    if {![catch {llength $rawVal} listLen] && $listLen > 1} {
        set allExist 1
        set expandedList {}
        foreach item $rawVal {
            set subPath [CanonicalizeCandidatePath $item]
            if {$subPath eq "" || ![file exists $subPath]} {
                set allExist 0
                break
            }
            lappend expandedList $subPath
        }
        if {$allExist} {
            return $expandedList
        }
    }
    return [list $single]
}

proc ::LiberoUtils::InvokeNativeLiberoCmd {cmdName argList} {
    set origSlot "::_libero_orig_${cmdName}"
    set wrapTemp "::_libero_wrap_${cmdName}"

    if {[info commands $origSlot] eq ""} {
        return [namespace eval :: [list $cmdName {*}$argList]]
    }

    # Temporarily restore native C++ command to ::<cmdName> so Libero's C++
    # command dispatcher receives the exact unadorned command name in argv[0].
    rename ::${cmdName} $wrapTemp
    rename $origSlot ::${cmdName}
    try {
        return [namespace eval :: [list $cmdName {*}$argList]]
    } finally {
        if {[info commands ::${cmdName}] ne "" && [info commands $origSlot] eq ""} {
            rename ::${cmdName} $origSlot
        }
        if {[info commands $wrapTemp] ne "" && [info commands ::${cmdName}] eq ""} {
            rename $wrapTemp ::${cmdName}
        }
    }
}

proc ::LiberoUtils::DispatchFileRegistration {cmdName rawArgs} {
    global DebugThisScript
    variable registeredProjectFiles
    variable registeredBasenames
    variable deduplicatedSkipCount

    if {[llength $rawArgs] == 0} {
        return [InvokeNativeLiberoCmd $cmdName {}]
    }

    set isWindows [expr {[string equal -nocase $::tcl_platform(platform) "windows"]}]
    set owner     [GetRegistrationOwner]

    set knownFileFlags {
        -hdl_source -stimulus -simulation -io_pdc -fp_pdc -sdc -net_fdc -ndc
        -edif -verilog_netlist -vcd -dcf -pin -crt -cxf -cxz -sdr -pdc -verilog_include
    }
    set knownValueFlags {
        -library -convert_EDN_to_HDL -module -from_dir -relative_path
    }

    set libTokens {}
    set nArgs [llength $rawArgs]
    for {set idx 0} {$idx < $nArgs} {incr idx} {
        set tok [lindex $rawArgs $idx]
        if {$tok eq "-library" && ($idx + 1) < $nArgs} {
            lappend libTokens [lindex $rawArgs [expr {$idx + 1}]]
            incr idx
        } elseif {($tok in $knownFileFlags || $tok in $knownValueFlags) && ($idx + 1) < $nArgs} {
            incr idx
        }
    }
    set currentLib [expr {[llength $libTokens] == 1 ? [string trim [lindex $libTokens 0]] : "work"}]
    if {$currentLib eq ""} {
        set currentLib "work"
    }

    set rebuiltArgs    {}
    set pendingCanon   [dict create]
    set pendingTails   [dict create]
    set totalFileCount 0
    set keptFileCount  0

    for {set i 0} {$i < $nArgs} {incr i} {
        set tok [lindex $rawArgs $i]

        if {$tok in $knownFileFlags && ($i + 1) < $nArgs} {
            incr i
            set rawFileArg [lindex $rawArgs $i]
            set candidatePaths [ExpandPossibleFileList $rawFileArg]
            set lowerLib [string tolower $currentLib]
            lassign [GetFileFlagBuckets $cmdName $tok $lowerLib] canonBucket tailBucket

            foreach canonPath $candidatePaths {
                if {$canonPath eq ""} {
                    continue
                }
                incr totalFileCount

                set normKey [expr {$isWindows ? [string tolower $canonPath] : $canonPath}]
                set tailStr [file tail $canonPath]
                set tailKey [expr {$isWindows ? [string tolower $tailStr] : $tailStr}]

                set canonSlot "${canonBucket}|${normKey}"
                set tailSlot  "${tailBucket}|${tailKey}"

                if {[dict exists $registeredProjectFiles $canonSlot] || [dict exists $pendingCanon $canonSlot]} {
                    set prevMeta [expr {[dict exists $registeredProjectFiles $canonSlot]
                        ? [dict get $registeredProjectFiles $canonSlot]
                        : [dict get $pendingCanon $canonSlot]}]
                    set prevOwner [dict get $prevMeta owner]
                    set prevCmd   [dict get $prevMeta cmd]
                    incr deduplicatedSkipCount
                    if {$prevCmd ne $cmdName} {
                        WARN_MSG "Skipping $cmdName ($tok) for '$canonPath': already registered via $prevCmd by $prevOwner"
                    } else {
                        INFO_MSG "Skipping duplicate $cmdName ($tok): '$canonPath' (already registered by $prevOwner)"
                    }
                    continue
                }

                if {[dict exists $registeredBasenames $tailSlot] || [dict exists $pendingTails $tailSlot]} {
                    set prevTailMeta [expr {[dict exists $registeredBasenames $tailSlot]
                        ? [dict get $registeredBasenames $tailSlot]
                        : [dict get $pendingTails $tailSlot]}]
                    set prevPath  [dict get $prevTailMeta path]
                    set prevOwner [dict get $prevTailMeta owner]
                    if {($isWindows && ![string equal -nocase $prevPath $canonPath]) || (!$isWindows && $prevPath ne $canonPath)} {
                        error "File collision in '$tailBucket' for '$tailStr': already registered from '$prevPath' (by $prevOwner); refusing to overwrite with '$canonPath' (in $owner)."
                    }
                }

                set meta [dict create path $canonPath cmd $cmdName flag $tok owner $owner library $currentLib]
                dict set pendingCanon $canonSlot $meta
                dict set pendingTails $tailSlot  $meta
                lappend rebuiltArgs $tok $canonPath
                incr keptFileCount
            }
        } elseif {$tok eq "-library" && ($i + 1) < $nArgs} {
            incr i
            set val [lindex $rawArgs $i]
            if {[string trim $val] ne ""} {
                set currentLib [string trim $val]
            }
            lappend rebuiltArgs $tok $val
        } elseif {$tok in $knownValueFlags && ($i + 1) < $nArgs} {
            incr i
            lappend rebuiltArgs $tok [lindex $rawArgs $i]
        } elseif {[string index $tok 0] eq "-" && ($i + 1) < $nArgs && [string index [lindex $rawArgs [expr {$i + 1}]] 0] ne "-"} {
            incr i
            lappend rebuiltArgs $tok [lindex $rawArgs $i]
        } else {
            lappend rebuiltArgs $tok
        }
    }

    if {$totalFileCount > 0 && $keptFileCount == 0} {
        DEBUG_MSG $DebugThisScript "All $totalFileCount file(s) in '$cmdName' (caller: $owner) already registered; native Libero call skipped."
        return ""
    }

    DEBUG_MSG $DebugThisScript "Executing native $cmdName $rebuiltArgs (owner: $owner)"
    set cmdResult [InvokeNativeLiberoCmd $cmdName $rebuiltArgs]

    dict for {k v} $pendingCanon {
        dict set registeredProjectFiles $k $v
    }
    dict for {k v} $pendingTails {
        dict set registeredBasenames $k $v
    }

    return $cmdResult
}

proc ::LiberoUtils::DispatchMssImport {rawArgs} {
    variable registeredMssFiles

    set isWindows [expr {[string equal -nocase $::tcl_platform(platform) "windows"]}]
    set owner     [GetRegistrationOwner]

    set cxzFile ""
    set nArgs [llength $rawArgs]
    for {set i 0} {$i < $nArgs} {incr i} {
        if {[lindex $rawArgs $i] eq "-file" && ($i + 1) < $nArgs} {
            set cxzFile [CanonicalizeCandidatePath [lindex $rawArgs [expr {$i + 1}]]]
            break
        }
    }

    if {$cxzFile eq ""} {
        return [InvokeNativeLiberoCmd import_mss_component $rawArgs]
    }

    set tailName [file tail $cxzFile]
    set tailKey  [expr {$isWindows ? [string tolower $tailName] : $tailName}]

    if {[dict exists $registeredMssFiles $tailKey]} {
        set prev [dict get $registeredMssFiles $tailKey]
        set prevPath  [dict get $prev path]
        set prevOwner [dict get $prev owner]
        if {($isWindows && [string equal -nocase $prevPath $cxzFile]) || (!$isWindows && $prevPath eq $cxzFile)} {
            INFO_MSG "Skipping duplicate import_mss_component for '$cxzFile' (already imported by $prevOwner)"
            return ""
        } else {
            error "MSS component collision for '$tailName': already imported from '$prevPath' (by $prevOwner); refusing to overwrite with '$cxzFile'."
        }
    }

    set rebuilt {}
    for {set i 0} {$i < $nArgs} {incr i} {
        set tok [lindex $rawArgs $i]
        if {$tok eq "-file" && ($i + 1) < $nArgs} {
            incr i
            lappend rebuilt -file $cxzFile
        } else {
            lappend rebuilt $tok
        }
    }

    set res [InvokeNativeLiberoCmd import_mss_component $rebuilt]
    dict set registeredMssFiles $tailKey [dict create path $cxzFile owner $owner]
    return $res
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
        GetCallerName     ::LiberoUtils::GetCallerName
        WriteLogLine      ::LiberoUtils::WriteLogLine
        EnterProc         ::LiberoUtils::EnterProc
        DEBUG_MSG         ::LiberoUtils::DEBUG_MSG
        INFO_MSG          ::LiberoUtils::INFO_MSG
        WARN_MSG          ::LiberoUtils::WARN_MSG
        ERR_MSG           ::LiberoUtils::ERR_MSG
        LogStage          ::LiberoUtils::LogStage
        LogErrorTrace     ::LiberoUtils::LogErrorTrace
        FinalizeLogging   ::LiberoUtils::FinalizeLogging
        import_files      ::import_files
        create_links      ::create_links
        import_mss_component ::import_mss_component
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
    variable cliConstraintModeOverride

    EnterProc

    set cliConstraintModeOverride ""

    set nowMs [SafeMillis]
    if {$runStartMs == 0} {
        set runStartMs $nowMs
    }
    set stageStartMs $nowMs

    set dbgConsoleVal [string trim [CfgGet $iCfgDict {logging debug_to_console} 0]]
    set debugToConsole [expr {$dbgConsoleVal eq "1" ? 1 : 0}]

    set traceVal [string trim [CfgGet $iCfgDict {logging trace_procs} 1]]
    set traceProcs [expr {$traceVal eq "0" ? 0 : 1}]

    set cMode [GetConstraintMode $iCfgDict]

    if {[info exists mylog] && $mylog ne "" && $mylog ne "stdout"} {
        if {[file exists $mylog]} {
            file delete -force $mylog
        }
        set ts [GetTimestamp]
        set prjName [CfgGet $iCfgDict {project name} "Unknown"]
        set headerLines [list \
            "# ==============================================================================" \
            "# Libero SoC Automation Build Log" \
            "# Project          : $prjName" \
            "# Constraints Mode : $cMode" \
            "# Started          : $ts" \
            "# WorkDir          : [pwd]" \
            "# LogFile          : $mylog" \
            "# ==============================================================================" \
        ]
        if {[llength $earlyMessages] > 0} {
            lappend headerLines {*}$earlyMessages
        }
        AppendToLogFile [join $headerLines "\n"]
    }

    set earlyMessages {}
    set logInitialized 1
    INFO_MSG "Logging initialized (debug=$DebugThisScript, trace_procs=$traceProcs, constraints.mode=$cMode, target=$mylog)"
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
    variable registeredProjectFiles
    variable deduplicatedSkipCount

    EnterProc

    set nowMs [SafeMillis]
    if {$currentStage ne "" && $stageStartMs > 0} {
        set stageSec [format "%.2f" [expr {($nowMs - $stageStartMs) / 1000.0}]]
        set dbg [expr {[info exists ::DebugThisScript] ? $::DebugThisScript : 0}]
        DEBUG_MSG $dbg "Completed stage '$currentStage' in ${stageSec}s"
    }
    set totalSec [format "%.2f" [expr {($nowMs - $runStartMs) / 1000.0}]]
    INFO_MSG "File registry summary: [dict size $registeredProjectFiles] unique file(s) registered, $deduplicatedSkipCount duplicate load(s) prevented."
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
# CONFIGURATION SCHEMA, CONSTRAINT MODE & DICT HELPERS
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
            name            ""
            top_level       ""
            only_active_top 0
            recursive_tops  {}
            vault_location  ""
            version_tested  ""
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
            mode      "import"
            derive    1
            io        {}
            floorplan {}
            fdc       {}
            ndc       {}
            timing    {}
        }
        soc {
            mss_cfg ""
            hss_tag ""
        }
        ext_repos {
            base_dir     "ext_repos"
            default_mode "subtree"
            repos        {}
        }
        softconsole {
            enable      0
            install_dir ""
            run_stage   "post_flow"
            projects    {}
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

proc ::LiberoUtils::ValidateConstraintMode {rawVal contextLabel} {
    set clean [string tolower [string trim $rawVal]]
    if {$clean eq ""} {
        return "import"
    }
    if {$clean ni {"import" "link"}} {
        error "Invalid $contextLabel value '$rawVal'. Allowed values are \"import\" or \"link\"."
    }
    return $clean
}

proc ::LiberoUtils::GetConstraintMode {iCfgDict} {
    variable cliConstraintModeOverride

    if {$cliConstraintModeOverride ne ""} {
        return $cliConstraintModeOverride
    }
    return [ValidateConstraintMode [CfgGet $iCfgDict {constraints mode} "import"] "constraints.mode"]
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

        if {$curPath eq {testbench}} {
            WARN_MSG "BuildCfg section 'testbench' is deprecated and ignored (manage testbenches as alternative *_recursive.tcl top levels)."
            continue
        }
        if {$curPath eq {constraints source_mode}} {
            if {[string trim $v] ne ""} {
                dict set merged mode $v
            }
            continue
        }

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

proc ::LiberoUtils::ExtractCliConfigFile {{defaultCfg "BuildCfg"}} {
    set selected $defaultCfg
    if {[info exists ::argc] && $::argc > 0 && [info exists ::argv]} {
        foreach arg $::argv {
            set cIdx [string first ":" $arg]
            if {$cIdx > 0} {
                set parName [string range $arg 0 [expr {$cIdx - 1}]]
                set parVal  [string trim [string range $arg [expr {$cIdx + 1}] end] " \t\x22"]
                if {[string tolower $parName] in {"cfg" "config" "buildcfg"}} {
                    if {$parVal eq ""} {
                        error "CLI parameter '$parName:' requires a non-empty BuildCfg file name or path."
                    }
                    set selected $parVal
                }
            }
        }
    }
    return $selected
}

proc ::LiberoUtils::ResolveConfigFilePath {cfg_file src_dir} {
    set cleanCfg [string map {"\\" "/"} [string trim $cfg_file " \t\x22"]]
    set bases {}
    if {[file pathtype $cleanCfg] ne "relative"} {
        lappend bases [file normalize $cleanCfg]
    } else {
        lappend bases [file normalize [file join $src_dir $cleanCfg]]
        lappend bases [file normalize [file join $src_dir .. $cleanCfg]]
    }

    set tried {}
    foreach base $bases {
        set variants [list $base]
        if {[file extension $base] eq ""} {
            lappend variants "${base}.tcl"
        } elseif {[string equal -nocase [file extension $base] ".tcl"]} {
            lappend variants [file rootname $base]
        }
        foreach cand $variants {
            lappend tried $cand
            if {[file isfile $cand]} {
                return [string map {"\\" "/"} [file normalize $cand]]
            }
        }
    }
    error "Configuration file '$cfg_file' not found (checked: [join $tried {, }])."
}

proc ::LiberoUtils::LoadConfiguration {cfg_file {src_dir "../src"}} {
    global DebugThisScript
    global mylog
    variable logInitialized

    set logInitialized 0
    set cfg_path [ResolveConfigFilePath $cfg_file $src_dir]
    EnterProc $cfg_path
    INFO_MSG "Loading configuration file: $cfg_path"

    set fd [open $cfg_path r]
    set rawText [read $fd 1048576]
    close $fd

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

    if {[regexp {\x22[A-Za-z]:\\[^\x22\\]} $cleanBody badWinStr]} {
        error "Unescaped Windows backslash inside double quotes in $cfg_path near '$badWinStr...'. Tcl interprets '\\t', '\\n', etc. inside quotes; use forward slashes (\"C:/MYPATH\") or braces ({C:\\MYPATH})."
    }

    if {![catch {llength $cleanBody} topLen] && $topLen == 3 && [lindex $cleanBody 0] eq "set"} {
        set userDict [lindex $cleanBody 2]
    } else {
        set userDict $cleanBody
    }

    set cfg [MergeWithSchema [DefaultConfig] $userDict]

    set dbgVal [string trim [CfgGet $cfg {logging debug} 0]]
    set DebugThisScript [expr {$dbgVal eq "1" ? 1 : 0}]

    set logVal [string trim [CfgGet $cfg {logging logfile} ""]]
    if {$logVal eq ""} {
        set mylog "stdout"
    } else {
        set mylog [file normalize $logVal]
    }

    set prjName [string trim [CfgGet $cfg {project name} ""]]
    if {$prjName eq ""} {
        error "BuildCfg error: 'project.name' must not be empty (in $cfg_path)."
    }

    dict set cfg constraints mode [ValidateConstraintMode [CfgGet $cfg {constraints mode} "import"] "constraints.mode"]

    foreach entry [CfgGet $cfg {constraints timing} {}] {
        if {[catch {dict size $entry}] || ![dict exists $entry file]} {
            error "BuildCfg error: Each entry in 'constraints.timing' must be a dict with 'file' and 'tools' keys, e.g. {file \"clk.sdc\" tools {S P V}}"
        }
    }

    set rawEnvVars [CfgGet $cfg {environment vars} {}]
    if {![info complete $rawEnvVars] || [catch {llength $rawEnvVars}]} {
        error "BuildCfg error: 'environment.vars' is not a valid Tcl list in $cfg_path."
    }
    foreach entry $rawEnvVars {
        if {[catch {dict size $entry}] || ![dict exists $entry name] || (![dict exists $entry value] && ![dict exists $entry default])} {
            error "BuildCfg error: Each entry in 'environment.vars' must be a dict with 'name' and 'value', e.g. {name \"SOC_SRC_ROOT\" value \"C:/MYPATH\"}"
        }
    }

    set extDefMode [string tolower [string trim [CfgGet $cfg {ext_repos default_mode} "subtree"]]]
    if {$extDefMode eq ""} {
        set extDefMode "subtree"
    }
    if {$extDefMode ni {"subtree" "submodule"}} {
        error "BuildCfg error: 'ext_repos.default_mode' must be \"subtree\" or \"submodule\" (got '$extDefMode')."
    }
    dict set cfg ext_repos default_mode $extDefMode

    foreach repoEntry [CfgGet $cfg {ext_repos repos} {}] {
        if {[catch {dict size $repoEntry}] || ![dict exists $repoEntry name] || ![dict exists $repoEntry url]} {
            error "BuildCfg error: Each entry in 'ext_repos.repos' must be a dict containing at least 'name' and 'url'."
        }
        set entryMode [string tolower [string trim [CfgGet $repoEntry {mode} $extDefMode]]]
        if {$entryMode ni {"subtree" "submodule"}} {
            error "BuildCfg error: Invalid mode '$entryMode' in ext_repos.repos entry '[CfgGet $repoEntry {name}]' (use \"subtree\" or \"submodule\")."
        }
    }

    set scStage [string tolower [string trim [CfgGet $cfg {softconsole run_stage} "post_flow"]]]
    if {$scStage eq ""} {
        set scStage "post_flow"
    }
    if {$scStage ni {"pre_synth" "pre_prog_data" "post_flow"}} {
        error "BuildCfg error: 'softconsole.run_stage' must be \"pre_synth\", \"pre_prog_data\", or \"post_flow\" (got '$scStage')."
    }
    dict set cfg softconsole run_stage $scStage

    foreach scEntry [CfgGet $cfg {softconsole projects} {}] {
        if {[catch {dict size $scEntry}] || ![dict exists $scEntry path] || [string trim [CfgGet $scEntry {path} ""]] eq ""} {
            error "BuildCfg error: Each entry in 'softconsole.projects' must be a dict containing a non-empty 'path'."
        }
    }

    return $cfg
}

# ==============================================================================
# OS ENVIRONMENT VARIABLE MANAGEMENT & PATH RESOLUTION
# ==============================================================================

proc ::LiberoUtils::ExpandEnvTokens {rawStr selfVarName} {
    set out $rawStr
    set guard 0
    while {[incr guard] <= 12} {
        if {[regexp {\$\{([A-Za-z_][A-Za-z0-9_]*)\}} $out match refName] ||
            [regexp {%([A-Za-z_][A-Za-z0-9_]*)%} $out match refName] ||
            [regexp {\$([A-Za-z_][A-Za-z0-9_]*)} $out match refName]} {
            if {$selfVarName ne "" && [string equal -nocase $refName $selfVarName]} {
                error "Self/circular environment variable reference '$match' detected while resolving env($selfVarName) = '$rawStr'."
            }
            if {![info exists ::env($refName)] || [string trim $::env($refName)] eq ""} {
                error "Environment reference '$match' inside '$rawStr' refers to unset or empty env($refName)."
            }
            set refVal [string trim [string trim $::env($refName)] "\x22"]
            set out [string map [list $match $refVal] $out]
        } else {
            break
        }
    }
    if {$guard > 12} {
        error "Circular or overly deep (>12) environment variable expansion in '$rawStr'."
    }
    return $out
}

proc ::LiberoUtils::ResolveSourceFilePath {rawFileSpec defaultBaseDir configKeyLabel} {
    set trimmed [string trim [string trim $rawFileSpec] "\x22"]
    if {$trimmed eq ""} {
        error "Empty file path encountered in $configKeyLabel."
    }

    set expanded [ExpandEnvTokens $trimmed ""]
    set slashClean [string map {"\\" "/"} $expanded]

    if {[string index $slashClean 0] eq "~"} {
        if {[catch {file normalize $slashClean} absPath]} {
            error "Cannot expand '~' in path '$rawFileSpec' ($configKeyLabel): $absPath"
        }
    } elseif {[file pathtype $slashClean] eq "relative"} {
        set absPath [file normalize [file join $defaultBaseDir $slashClean]]
    } else {
        set absPath [file normalize $slashClean]
    }

    set absPath [string map {"\\" "/"} $absPath]
    if {![file exists $absPath]} {
        error "Constraint file not found: '$absPath' (configured as '$rawFileSpec' in $configKeyLabel)"
    }
    if {![file isfile $absPath]} {
        error "Configured constraint path is not a regular file: '$absPath' ($configKeyLabel)"
    }
    return $absPath
}

proc ::LiberoUtils::NormalizeAndValidatePath {rawPath anchorDir varName isWindows} {
    if {[regexp {[\x00-\x1F\x7F]} $rawPath]} {
        error "Value for env($varName) contains control characters (caused by unescaped backslashes like \\t or \\n). Use forward slashes (\"C:/MYPATH\") or braces ({C:\\MYPATH})."
    }

    if {$isWindows && [regexp {^[A-Za-z]:[^/\\]} $rawPath]} {
        error "Invalid Windows drive-relative path '$rawPath' for env($varName) (missing '/' after drive colon). Use \"C:/MYPATH\"."
    }

    if {[regexp {[<>|?*\x22]} $rawPath]} {
        error "Path '$rawPath' for env($varName) contains illegal characters (< > | ? * \")."
    }
    if {$isWindows && [string length $rawPath] > 2} {
        set afterDrive [expr {[regexp {^[A-Za-z]:} $rawPath] ? [string range $rawPath 2 end] : $rawPath}]
        if {[string first ":" $afterDrive] != -1} {
            error "Path '$rawPath' for env($varName) contains an invalid ':' character outside the drive letter."
        }
    }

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

    if {[string length $norm] > 1 && ![regexp {^[A-Za-z]:/$} $norm]} {
        set norm [string trimright $norm "/"]
    }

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

    if {[string length $finalVal] < 1000 && [string index $finalVal 0] ni {"-" "/"}} {
        if {![catch {exec setx $varName $finalVal} setxErr]} {
            set wroteOk 1
        } elseif {!$wroteOk} {
            set lastErr $setxErr
        }
    }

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

        if {[dict exists $entry value]} {
            set rawCfgVal [CfgGet $entry {value} ""]
        } else {
            set rawCfgVal [CfgGet $entry {default} ""]
        }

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

            if {[regexp {[^\x20-\x7E]} $finalVal]} {
                WARN_MSG "env($varName) path '$finalVal' contains non-ASCII characters which may cause Libero/Synplify failures."
            }
            if {[regexp {[\[\]\{\}\$;]} $finalVal]} {
                WARN_MSG "env($varName) path '$finalVal' contains Tcl/SDC special characters (\[\]\{\}\$;) which may break tool scripts."
            }
            if {[string first " " $finalVal] != -1} {
                WARN_MSG "env($varName) path '$finalVal' contains spaces; ensure linked paths in Tcl scripts are quoted or braced."
            }
            if {$isWindows && [string length $finalVal] >= 90} {
                WARN_MSG "env($varName) path '$finalVal' is [string length $finalVal] chars (>= 90); deep paths on Windows may hit Libero path limits."
            }
        } else {
            set finalVal $expanded
        }

        if {$cleanExisting ne "" && !$wasSetByScript} {
            set cmpExisting [expr {$isPath ? [string map {"\\" "/"} [string trimright $cleanExisting "/\\"]] : $cleanExisting}]
            set isSame [expr {$isWindows ? [string equal -nocase $cmpExisting $finalVal] : ($cmpExisting eq $finalVal)}]
            if {!$isSame && $sourceTag eq "BuildCfg"} {
                WARN_MSG "Updating pre-existing env($varName): '$cleanExisting' -> '$finalVal'"
            }
        }

        foreach oldKey $existingKeys {
            if {$oldKey ne $varName} {
                catch {unset ::env($oldKey)}
            }
        }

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
# WORKSPACE, RECURSIVE GLOB & DEBUG DUMP UTILITIES
# ==============================================================================

proc ::LiberoUtils::EnsureFolderStructure {iResourceDir} {
    EnterProc $iResourceDir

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

    set extReposRoot [file normalize [file join $iResourceDir .. ext_repos]]
    if {![file isdirectory $extReposRoot]} {
        file mkdir $extReposRoot
        INFO_MSG "Created missing external repositories root folder: $extReposRoot"
    }
}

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
    INFO_MSG "Valid CLI Params (case-insensitive): cfg (or buildcfg/config), family, die, package, speed, voltage, range, top, constraints_mode"
    INFO_MSG "Valid CLI Flags  : SKIP_PRJ, SKIP_BUILD, SKIP_PROG, SKIP_EXT_REPOS, UPDATE_EXT_REPOS, SKIP_SC, ONLY_SC, ICICLE_KIT, KIT300T, SPLASHKIT"
    INFO_MSG "Example (Config) -> cfg:BuildCfg_mpf300_video.tcl"
    INFO_MSG "Example (Synth)  -> family:PolarFire die:MPF300T package:FCVG484 constraints_mode:link"
    INFO_MSG "Example (TB Top) -> top:CAM_TOP_TB SKIP_BUILD SKIP_PROG"
    INFO_MSG "Example (FW Only)-> ONLY_SC"
}

proc ::LiberoUtils::ParseArguments {} {
    global DebugThisScript
    variable cliConstraintModeOverride
    EnterProc "argc=$::argc"

    INFO_MSG "Parsing script arguments"
    set paramsDict [dict create]
    set variablesList {}
    set cliConstraintModeOverride ""
    set hasDeviceOverride 0

    if {$::argc > 0} {
        DEBUG_MSG $DebugThisScript "argc=$::argc argv=$::argv"
        foreach arg $::argv {
            set cIdx [string first ":" $arg]
            if {$cIdx > 0} {
                set parName [string range $arg 0 [expr {$cIdx - 1}]]
                set parVal  [string range $arg [expr {$cIdx + 1}] end]
                switch -nocase -- $parName {
                    "cfg"         -
                    "config"      -
                    "buildcfg"    {
                        dict set paramsDict cfg [string trim $parVal]
                        INFO_MSG "CLI override CFG = [string trim $parVal]"
                    }
                    "family"      { dict set paramsDict family $parVal;      set hasDeviceOverride 1; INFO_MSG "CLI override FAMILY_ID = $parVal" }
                    "die"         { dict set paramsDict die $parVal;         set hasDeviceOverride 1; INFO_MSG "CLI override DIE_ID = $parVal" }
                    "package"     { dict set paramsDict package $parVal;     set hasDeviceOverride 1; INFO_MSG "CLI override PACKAGE_ID = $parVal" }
                    "speed"       { dict set paramsDict speed $parVal;       set hasDeviceOverride 1; INFO_MSG "CLI override SPEED_ID = $parVal" }
                    "voltage"     -
                    "die_voltage" { dict set paramsDict die_voltage $parVal; set hasDeviceOverride 1; INFO_MSG "CLI override DIE_VOLTAGE_ID = $parVal" }
                    "range"       { dict set paramsDict range $parVal;       set hasDeviceOverride 1; INFO_MSG "CLI override PART_RANGE_ID = $parVal" }
                    "top"         -
                    "top_level"   {
                        dict set paramsDict top [string trim $parVal]
                        INFO_MSG "CLI override TOP_LEVEL = $parVal"
                    }
                    "constraints_mode" -
                    "constraint_mode"  {
                        set cliConstraintModeOverride [ValidateConstraintMode $parVal "CLI constraints_mode"]
                        INFO_MSG "CLI override CONSTRAINTS_MODE = $cliConstraintModeOverride"
                    }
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
        if {$hasDeviceOverride && !$hasKit} {
            if {![dict exists $paramsDict family] || ![dict exists $paramsDict die] || ![dict exists $paramsDict package]} {
                error "When specifying device parameters on CLI, at least family, die, AND package must be provided."
            }
        }
    } else {
        WARN_MSG "No command line arguments passed; using BuildCfg / Default settings."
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

    # Fresh Libero project -> reset canonical file and component registries cleanly
    ResetFileRegistry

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
        } else {
            after 500
        }
        if {[catch {file delete -force $iPRJPATH} delErr]} {
            WARN_MSG "Build directory briefly locked ($delErr); retrying delete after 2s..."
            after 2000
            file delete -force $iPRJPATH
        }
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
# HIERARCHY SOURCING & MULTI-TOP SELECTION (SYNTHESIS + TESTBENCH TOPS)
# ==============================================================================

proc ::LiberoUtils::SourceRecursiveTcl {iMainScriptFolder iSrcFilesFolder {iCfgDict {}} {iParamsDict {}}} {
    global DebugThisScript
    variable currentTop
    variable deduplicatedSkipCount
    EnterProc $iSrcFilesFolder

    set skipsBefore $deduplicatedSkipCount
    set topLevelList {}

    set onlyActive   [expr {[string trim [CfgGet $iCfgDict {project only_active_top} 0]] eq "1"}]
    set explicitTops [CfgGet $iCfgDict {project recursive_tops} {}]
    set cliTop       [expr {[dict exists $iParamsDict top] ? [string trim [dict get $iParamsDict top]] : ""}]
    set cfgTop       [string trim [CfgGet $iCfgDict {project top_level} ""]]
    set desiredTop   [expr {$cliTop ne "" ? $cliTop : $cfgTop}]

    cd $iSrcFilesFolder
    try {
        set tclList [lsort [glob -nocomplain *.tcl]]
        DEBUG_MSG $DebugThisScript "Tcl scripts in $iSrcFilesFolder: $tclList"
        if {[llength $tclList] == 0} {
            error "No .tcl files available in $iSrcFilesFolder; please export your hierarchical *_recursive.tcl script(s) there."
        }

        set allowedTops {}
        if {$onlyActive && $desiredTop ne ""} {
            set allowedTops [list $desiredTop]
            INFO_MSG "project.only_active_top=1: restricting recursive Tcl sourcing to active top '$desiredTop'"
        } elseif {[llength $explicitTops] > 0} {
            foreach t $explicitTops {
                set tt [string trim $t]
                if {$tt ne "" && $tt ni $allowedTops} {
                    lappend allowedTops $tt
                }
            }
            if {$cliTop ne "" && $cliTop ni $allowedTops} {
                lappend allowedTops $cliTop
            }
            INFO_MSG "project.recursive_tops configured: restricting recursive Tcl sourcing to '$allowedTops'"
        }

        set allDiscoveredTops {}
        foreach s $tclList {
            if {[regexp {^(.+)_recursive\.tcl$} $s -> topName]} {
                lappend allDiscoveredTops $topName
                if {[llength $allowedTops] > 0 && $topName ni $allowedTops} {
                    DEBUG_MSG $DebugThisScript "Skipping non-selected recursive Tcl: $s (top: $topName)"
                    continue
                }
                INFO_MSG "Sourcing hierarchical Tcl: $s (top module: $topName)"
                set currentTop $s
                source $s
                INFO_MSG "Completed sourcing: $s"
                lappend topLevelList $topName
            }
        }

        if {[llength $topLevelList] == 0} {
            if {[llength $allowedTops] > 0} {
                error "Requested top-level script(s) ($allowedTops) not found among *_recursive.tcl in $iSrcFilesFolder (available: $allDiscoveredTops)"
            }
            error "No *_recursive.tcl script found in $iSrcFilesFolder (files present: $tclList)"
        }

        set skipsDuringTops [expr {$deduplicatedSkipCount - $skipsBefore}]
        INFO_MSG "Available top-level modules ([llength $topLevelList]): $topLevelList (shared file duplicates skipped: $skipsDuringTops)"
    } finally {
        set currentTop ""
        cd $iMainScriptFolder
    }

    return $topLevelList
}

proc ::LiberoUtils::PickTopLevel {iCfgDict iTopList {iParamsDict {}}} {
    EnterProc "available=$iTopList"

    set cliTop [expr {[dict exists $iParamsDict top] ? [string trim [dict get $iParamsDict top]] : ""}]
    set cfgTop [string trim [CfgGet $iCfgDict {project top_level} ""]]

    if {[llength $iTopList] == 1} {
        set onlyTop [lindex $iTopList 0]
        if {$cliTop ne "" && $cliTop ne $onlyTop} {
            error "CLI top '$cliTop' not found in available *_recursive.tcl top list: $iTopList"
        }
        return $onlyTop
    }

    if {$cliTop ne ""} {
        set desiredTop $cliTop
        set topSource "CLI argument 'top:$cliTop'"
    } elseif {$cfgTop ne ""} {
        set desiredTop $cfgTop
        set topSource "BuildCfg 'project.top_level'"
    } else {
        error "Multiple top levels found ($iTopList), and neither CLI 'top:<Name>' nor BuildCfg 'project.top_level' was specified."
    }

    if {$desiredTop ni $iTopList} {
        error "Desired top level '$desiredTop' (from $topSource) not found in available *_recursive.tcl top list: $iTopList"
    }

    INFO_MSG "Selected active top level '$desiredTop' (from $topSource; available tops: $iTopList)"
    return $desiredTop
}

# ==============================================================================
# DECOUPLED CONSTRAINTS PIPELINE:
#   1. CollectConstraintSpec   -> parse, resolve & deduplicate BuildCfg entries
#   2. RegisterConstraintFiles -> link or import each unique file once
#   3. OrganizeConstraintTools -> associate deduplicated file sets per tool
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
        INFO_MSG "Configured [llength $result] $label constraint entry(ies): $result"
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
        INFO_MSG "Configured SDC constraints (SYN: $synList | PAR: $parList | VER: $timList)"
    }

    return [list $synList $parList $timList]
}

proc ::LiberoUtils::ResolveConstraintOrgPath {constraintMode buildDir buildSubDirs srcAbsPath} {
    if {$constraintMode eq "link"} {
        return $srcAbsPath
    }

    set tailName [file tail $srcAbsPath]
    set expected [string map {"\\" "/"} [file normalize [file join $buildDir constraint {*}$buildSubDirs $tailName]]]
    if {[file exists $expected]} {
        return $expected
    }

    set foundList [RGlob [list [file join $buildDir constraint]] [list $tailName]]
    if {[llength $foundList] > 0} {
        return [string map {"\\" "/"} [file normalize [lindex $foundList 0]]]
    }

    return $expected
}

proc ::LiberoUtils::CollectConstraintSpec {iCfgDict iConstraintPath} {
    EnterProc $iConstraintPath

    set isWindows [expr {[string equal -nocase $::tcl_platform(platform) "windows"]}]

    set pdcList [CollectListConstraints $iCfgDict io        "IOCON"]
    lassign [CollectSDCConstraints $iCfgDict] sdcSynList sdcParList sdcTimList
    set fpcList [CollectListConstraints $iCfgDict floorplan "FPCON"]
    set fdcList [CollectListConstraints $iCfgDict fdc       "FDC (Synplify Netlist)"]
    set ndcList [CollectListConstraints $iCfgDict ndc       "NDC (Compile Point)"]

    set regRecords {}
    set seenReg    [dict create]
    set resolvedCache [dict create]

    # Helper lambda to resolve once and append unique registration records
    set registerCandidate {
        {rawName baseDir cfgLabel cliFlag buildSubDirs} {
            upvar 1 isWindows isWindows regRecords regRecords seenReg seenReg resolvedCache resolvedCache
            set cacheKey [list $cfgLabel $rawName]
            if {[dict exists $resolvedCache $cacheKey]} {
                set absPath [dict get $resolvedCache $cacheKey]
            } else {
                set absPath [::LiberoUtils::ResolveSourceFilePath $rawName $baseDir $cfgLabel]
                dict set resolvedCache $cacheKey $absPath
            }
            set normKey [expr {$isWindows ? [string tolower $absPath] : $absPath}]
            set regKey  "${cliFlag}|${normKey}"
            if {![dict exists $seenReg $regKey]} {
                dict set seenReg $regKey 1
                lappend regRecords [dict create flag $cliFlag src $absPath subdir $buildSubDirs]
            } elseif {$cfgLabel ne "constraints.timing"} {
                ::LiberoUtils::WARN_MSG "Duplicate constraint entry '$rawName' in $cfgLabel ignored (preserving first entry)."
            }
            return $absPath
        }
    }

    set parEntries {}
    set synEntries {}
    set verEntries {}

    foreach fname $pdcList {
        set abs [apply $registerCandidate $fname $iConstraintPath "constraints.io" "-io_pdc" {io}]
        lappend parEntries [dict create src $abs subdir {io}]
    }

    foreach fname $sdcSynList {
        set abs [apply $registerCandidate $fname $iConstraintPath "constraints.timing" "-sdc" {}]
        lappend synEntries [dict create src $abs subdir {}]
    }
    foreach fname $sdcParList {
        set abs [apply $registerCandidate $fname $iConstraintPath "constraints.timing" "-sdc" {}]
        lappend parEntries [dict create src $abs subdir {}]
    }
    foreach fname $sdcTimList {
        set abs [apply $registerCandidate $fname $iConstraintPath "constraints.timing" "-sdc" {}]
        lappend verEntries [dict create src $abs subdir {}]
    }

    foreach fname $fpcList {
        set abs [apply $registerCandidate $fname $iConstraintPath "constraints.floorplan" "-fp_pdc" {fp}]
        lappend parEntries [dict create src $abs subdir {fp}]
    }

    foreach fname $fdcList {
        set abs [apply $registerCandidate $fname $iConstraintPath "constraints.fdc" "-net_fdc" {}]
        lappend synEntries [dict create src $abs subdir {}]
    }

    foreach fname $ndcList {
        set abs [apply $registerCandidate $fname $iConstraintPath "constraints.ndc" "-ndc" {}]
        lappend synEntries [dict create src $abs subdir {}]
    }

    # Preserve traditional PLACEROUTE ordering: SDC -> IO_PDC -> FP_PDC
    set orderedPar {}
    foreach item $parEntries { if {[dict get $item subdir] eq {}}   { lappend orderedPar $item } }
    foreach item $parEntries { if {[dict get $item subdir] eq {io}} { lappend orderedPar $item } }
    foreach item $parEntries { if {[dict get $item subdir] eq {fp}} { lappend orderedPar $item } }

    return [dict create \
        files $regRecords \
        tools [dict create \
            PLACEROUTE   $orderedPar \
            SYNTHESIZE   $synEntries \
            VERIFYTIMING $verEntries \
        ] \
    ]
}

proc ::LiberoUtils::RegisterConstraintFiles {iSpecDict iConstraintMode} {
    global DebugThisScript
    EnterProc "mode=$iConstraintMode"

    set regRecords [CfgGet $iSpecDict {files} {}]
    if {[llength $regRecords] == 0} {
        INFO_MSG "No constraint files to register."
        return
    }

    set cmdArgs {}
    foreach rec $regRecords {
        lappend cmdArgs [dict get $rec flag] [dict get $rec src]
    }

    if {$iConstraintMode eq "link"} {
        INFO_MSG "Linking [llength $regRecords] unique constraint file(s) from source tree (create_links)"
        DEBUG_MSG $DebugThisScript "create_links -convert_EDN_to_HDL 0 $cmdArgs"
        create_links -convert_EDN_to_HDL 0 {*}$cmdArgs
    } else {
        INFO_MSG "Importing [llength $regRecords] unique constraint file(s) into build directory (import_files)"
        DEBUG_MSG $DebugThisScript "import_files -convert_EDN_to_HDL 0 $cmdArgs"
        import_files -convert_EDN_to_HDL 0 {*}$cmdArgs
    }
}

proc ::LiberoUtils::OrganizeToolFilesUnique {iToolName iFilePaths iTopLib {iInputType "constraint"}} {
    global DebugThisScript
    EnterProc "$iToolName ([llength $iFilePaths] candidate file(s))"

    if {[llength $iFilePaths] == 0} {
        return
    }

    set isWindows [expr {[string equal -nocase $::tcl_platform(platform) "windows"]}]
    set seenPaths [dict create]
    set fileArgs  {}

    foreach fpath $iFilePaths {
        set norm [string map {"\\" "/"} [file normalize $fpath]]
        set key  [expr {$isWindows ? [string tolower $norm] : $norm}]
        if {![dict exists $seenPaths $key]} {
            dict set seenPaths $key 1
            lappend fileArgs -file $norm
        } else {
            DEBUG_MSG $DebugThisScript "Deduplicated repeated -file '$norm' in organize_tool_files ($iToolName)"
        }
    }

    if {[llength $fileArgs] > 0} {
        DEBUG_MSG $DebugThisScript "organize_tool_files -tool {$iToolName} $fileArgs -module $iTopLib -input_type {$iInputType}"
        organize_tool_files -tool $iToolName {*}$fileArgs -module $iTopLib -input_type $iInputType
    }
}

proc ::LiberoUtils::OrganizeConstraintTools {iSpecDict iConstraintMode iBuildDir iTopLib} {
    EnterProc "$iTopLib (mode=$iConstraintMode)"

    set toolsDict [CfgGet $iSpecDict {tools} {}]
    foreach toolName {PLACEROUTE SYNTHESIZE VERIFYTIMING} {
        set toolEntries [CfgGet $toolsDict [list $toolName] {}]
        if {[llength $toolEntries] == 0} {
            continue
        }
        set resolvedList {}
        foreach item $toolEntries {
            set srcAbs [dict get $item src]
            set subDir [dict get $item subdir]
            lappend resolvedList [ResolveConstraintOrgPath $iConstraintMode $iBuildDir $subDir $srcAbs]
        }
        OrganizeToolFilesUnique $toolName $resolvedList $iTopLib "constraint"
    }
}

proc ::LiberoUtils::LoadConstraints {iCfgDict iConstraintPath iBuildDir iTopLib} {
    set mode [GetConstraintMode $iCfgDict]
    EnterProc "$iTopLib (constraints.mode=$mode)"

    set specDict [CollectConstraintSpec $iCfgDict $iConstraintPath]
    RegisterConstraintFiles $specDict $mode
    OrganizeConstraintTools $specDict $mode $iBuildDir $iTopLib
}

proc ::LiberoUtils::LoadRefKitConstraints {iVariables {iCfgDict {}} {iConstraintPath ""} {iBuildDir ""} {iTopLib ""}} {
    set mode [expr {[dict size $iCfgDict] > 0 ? [GetConstraintMode $iCfgDict] : "import"}]
    EnterProc "$iVariables (constraints.mode=$mode)"

    if {"SPLASHKIT" in $iVariables} {
        set refPinFile "SplashRefPinout.pdc"
        if {$iConstraintPath ne "" && [file exists [file join $iConstraintPath $refPinFile]]} {
            set refPinFile [string map {"\\" "/"} [file normalize [file join $iConstraintPath $refPinFile]]]
        }
        if {$mode eq "link"} {
            INFO_MSG "Ensuring reference SPLASHKIT pinout constraint is linked ($refPinFile)"
            create_links -convert_EDN_to_HDL 0 -io_pdc $refPinFile
        } else {
            INFO_MSG "Ensuring reference SPLASHKIT pinout constraint is imported ($refPinFile)"
            import_files -convert_EDN_to_HDL 0 -io_pdc $refPinFile
        }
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

proc ::LiberoUtils::ResolveMssConfiguratorExe {iMssCfgExe} {
    set dirName [file dirname $iMssCfgExe]
    set candidates [list \
        $iMssCfgExe \
        "${iMssCfgExe}.exe" \
        [file join $dirName pfsoc_mss] \
        [file join $dirName pfsoc_mss.exe] \
        [file join [file dirname $dirName] bin64 pfsoc_mss] \
        [file join [file dirname $dirName] bin64 pfsoc_mss.exe] \
    ]
    foreach cand $candidates {
        set norm [file normalize $cand]
        if {[file isfile $norm]} {
            return $norm
        }
    }
    error "PolarFire SoC MSS Configurator executable not found (checked '$iMssCfgExe' and pfsoc_mss in '$dirName')."
}

proc ::LiberoUtils::ImportMss {iCfgDict iResourceDir iMssCfgExe} {
    global DebugThisScript
    EnterProc

    set mssName [string trim [CfgGet $iCfgDict {soc mss_cfg} ""]]
    if {$mssName eq ""} {
        return
    }

    set mssResDir [file normalize [file join $iResourceDir MSS]]
    set cfgFile   [file normalize [file join $mssResDir "${mssName}.cfg"]]
    set cxzFile   [string map {"\\" "/"} [file normalize [file join $mssResDir "${mssName}.cxz"]]]

    if {![file exists $cfgFile]} {
        error "MSS configuration file not found: $cfgFile (configured in soc.mss_cfg)"
    }

    set normExe [ResolveMssConfiguratorExe $iMssCfgExe]

    INFO_MSG "Generating MSS component from $cfgFile using $normExe"
    DEBUG_MSG $DebugThisScript "exec $normExe -GENERATE -CONFIGURATION_FILE:$cfgFile -OUTPUT_DIR:$mssResDir"
    if {[catch {exec $normExe -GENERATE -CONFIGURATION_FILE:$cfgFile -OUTPUT_DIR:$mssResDir} genOut genOpts]} {
        error "pfsoc_mss generation failed for '$cfgFile': $genOut"
    }

    # Verify generated .cxz (pfsoc_mss names the .cxz after the internal component_name inside .cfg)
    if {![file exists $cxzFile]} {
        set foundCxz [glob -nocomplain -dir $mssResDir *.cxz]
        if {[llength $foundCxz] == 1} {
            set cxzFile [string map {"\\" "/"} [file normalize [lindex $foundCxz 0]]]
            WARN_MSG "'${mssName}.cfg' generated '[file tail $cxzFile]' instead of '${mssName}.cxz'; importing '$cxzFile'."
        } else {
            error "Expected MSS archive '$cxzFile' was not produced by pfsoc_mss (found in $mssResDir: $foundCxz)."
        }
    }

    INFO_MSG "Importing generated MSS component: $cxzFile"
    try {
        import_mss_component -file $cxzFile
    } on error {errMsg errOpts} {
        if {[string trim $errMsg] eq ""} {
            set fam [CfgGet $iCfgDict {device family} "PolarFire"]
            set die [CfgGet $iCfgDict {device die} ""]
            set pkg [CfgGet $iCfgDict {device package} ""]
            error "Libero C++ import_mss_component rejected '$cxzFile' (check the Libero GUI Log Window line right above this trace; verify project family='$fam', die='$die', package='$pkg' match the PolarFireSoC target inside '[file tail $cfgFile]')."
        }
        return -options $errOpts $errMsg
    }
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

# ==============================================================================
# EXTERNAL GIT REPOSITORIES (SUBTREE / SUBMODULE IN ext_repos/)
# ==============================================================================

proc ::LiberoUtils::ResolveRemoteGitCommit {name url targetSpec {branchHint ""}} {
    global DebugThisScript

    set spec [expr {$targetSpec ne "" ? $targetSpec : "HEAD"}]
    if {![catch {exec -ignorestderr -- git fetch --no-tags $url $spec} fetchOut]} {
        if {![catch {exec git rev-parse --verify "FETCH_HEAD^{commit}"} shaOut]} {
            return [string trim $shaOut]
        }
    } else {
        DEBUG_MSG $DebugThisScript "Direct 'git fetch $url $spec' note for '$name': $fetchOut; falling back to branch/full fetch."
    }

    if {$branchHint ne "" && $branchHint ne $spec} {
        catch {exec -ignorestderr -- git fetch --no-tags $url $branchHint}
        if {![catch {exec git rev-parse --verify "${spec}^{commit}"} shaOut]} {
            return [string trim $shaOut]
        }
    }

    if {[catch {exec -ignorestderr -- git fetch --tags $url} fullFetchErr]} {
        error "Failed fetching external repo '$name' from '$url': $fullFetchErr"
    }
    if {[catch {exec git rev-parse --verify "${spec}^{commit}"} shaOut]} {
        error "Could not resolve commit/ref '$spec' in external repo '$name' ($url): $shaOut"
    }
    return [string trim $shaOut]
}

proc ::LiberoUtils::SyncExtRepos {iCfgDict iMainScriptFolder iResourceDir {iVariablesList {}}} {
    global DebugThisScript
    EnterProc

    set repoEntries [CfgGet $iCfgDict {ext_repos repos} {}]
    if {[llength $repoEntries] == 0} {
        DEBUG_MSG $DebugThisScript "No external repositories configured (ext_repos.repos is empty)"
        return
    }

    set rawBaseDir [string trim [CfgGet $iCfgDict {ext_repos base_dir} "ext_repos"]]
    if {$rawBaseDir eq ""} {
        set rawBaseDir "ext_repos"
    }
    set baseDirRel [string trim [string map {"\\" "/"} $rawBaseDir] "/"]
    if {[string first ".." $baseDirRel] != -1 || [file pathtype $baseDirRel] ne "relative"} {
        error "BuildCfg error: 'ext_repos.base_dir' must be a clean relative path inside the project repository (got '$rawBaseDir')."
    }

    set defMode  [string tolower [string trim [CfgGet $iCfgDict {ext_repos default_mode} "subtree"]]]
    set doUpdate [expr {"UPDATE_EXT_REPOS" in $iVariablesList}]
    set repoRoot [file normalize [file join $iResourceDir ..]]

    if {![file isdirectory [file join $repoRoot .git]]} {
        error "Project root '$repoRoot' is not a Git repository (.git missing); cannot manage ext_repos via git subtree/submodule."
    }

    set baseDirAbs [file join $repoRoot {*}[split $baseDirRel "/"]]
    if {![file isdirectory $baseDirAbs]} {
        file mkdir $baseDirAbs
    }

    cd $repoRoot
    try {
        foreach entry $repoEntries {
            set name      [string trim [CfgGet $entry {name}   ""] "/\\ "]
            set url       [string trim [CfgGet $entry {url}    ""]]
            set ref       [string trim [CfgGet $entry {ref}    ""]]
            set commitPin [string trim [CfgGet $entry {commit} ""]]
            set mode      [string tolower [string trim [CfgGet $entry {mode} $defMode]]]
            set squashVal [string trim [CfgGet $entry {squash} 1]]
            set doSquash  [expr {$squashVal eq "0" ? 0 : 1}]
            set targetSpec [expr {$commitPin ne "" ? $commitPin : ($ref ne "" ? $ref : "HEAD")}]

            if {$name eq "" || $url eq ""} {
                error "Malformed entry in ext_repos.repos: both 'name' and 'url' must be non-empty ('$entry')."
            }

            set relPrefix "${baseDirRel}/${name}"
            set targetAbs [file join $repoRoot {*}[split $relPrefix "/"]]
            set subItems  [expr {[file isdirectory $targetAbs] ? [glob -nocomplain -directory $targetAbs * .*] : {}}]
            set isPopulated 0
            foreach item $subItems {
                set tail [file tail $item]
                if {$tail ne "." && $tail ne ".."} {
                    set isPopulated 1
                    break
                }
            }

            if {$mode eq "subtree"} {
                if {!$isPopulated} {
                    if {[file isdirectory $targetAbs]} {
                        file delete -force $targetAbs
                    }
                    if {[catch {exec git status --porcelain -uno 2>@1} trackedDirty]} {
                        error "Failed checking git status in '$repoRoot': $trackedDirty"
                    }
                    if {[string trim $trackedDirty] ne ""} {
                        error "Cannot run initial 'git subtree add' for '$relPrefix' because tracked files have uncommitted changes:\n$trackedDirty\nCommit or stash tracked changes first (or pass SKIP_EXT_REPOS)."
                    }
                    INFO_MSG "Fetching external repo '$name' via git subtree ($url @ $targetSpec) -> $relPrefix ..."
                    set resolvedSha [ResolveRemoteGitCommit $name $url $targetSpec $ref]
                    set shortSha    [string range $resolvedSha 0 11]
                    set cmd [list git subtree add --prefix=$relPrefix $resolvedSha]
                    if {$doSquash} {
                        lappend cmd --squash
                    }
                    lappend cmd -m "Add external repo '$name' ($shortSha) into $relPrefix"
                    if {[catch {exec -ignorestderr -- {*}$cmd} subOut subOpts]} {
                        DEBUG_MSG $DebugThisScript "git subtree add error: $subOpts | $subOut"
                        error "git subtree add failed for '$name' ($url @ $targetSpec -> $resolvedSha): $subOut"
                    }
                    INFO_MSG "Added external repo '$name' ($shortSha) into $relPrefix"
                } elseif {$doUpdate} {
                    if {[catch {exec git status --porcelain -uno 2>@1} trackedDirty]} {
                        error "Failed checking git status in '$repoRoot': $trackedDirty"
                    }
                    if {[string trim $trackedDirty] ne ""} {
                        error "Cannot run 'git subtree merge' for '$relPrefix' while tracked files have uncommitted changes:\n$trackedDirty"
                    }
                    INFO_MSG "Updating external repo '$name' via git subtree ($url @ $targetSpec) -> $relPrefix ..."
                    set resolvedSha [ResolveRemoteGitCommit $name $url $targetSpec $ref]
                    set shortSha    [string range $resolvedSha 0 11]
                    set cmd [list git subtree merge --prefix=$relPrefix $resolvedSha]
                    if {$doSquash} {
                        lappend cmd --squash
                    }
                    lappend cmd -m "Update external repo '$name' ($shortSha) in $relPrefix"
                    if {[catch {exec -ignorestderr -- {*}$cmd} subOut subOpts]} {
                        error "git subtree merge failed for '$name' ($url @ $targetSpec -> $resolvedSha): $subOut"
                    }
                    INFO_MSG "Updated external repo '$name' ($shortSha) in $relPrefix"
                } else {
                    INFO_MSG "External repo '$name' already present at $relPrefix (pinned ref: $targetSpec; pass UPDATE_EXT_REPOS to sync)"
                }
            } elseif {$mode eq "submodule"} {
                set hasGitmoduleEntry 0
                set gitmodulesFile [file join $repoRoot .gitmodules]
                if {[file isfile $gitmodulesFile]} {
                    set gfd [open $gitmodulesFile r]
                    set gtxt [read $gfd]
                    close $gfd
                    if {[string first $relPrefix $gtxt] != -1} {
                        set hasGitmoduleEntry 1
                    }
                }
                if {!$hasGitmoduleEntry && ![catch {exec git ls-files --stage -- $relPrefix} stageLine]} {
                    if {[string match "160000 *" [string trim $stageLine]]} {
                        set hasGitmoduleEntry 1
                    }
                }

                if {!$isPopulated} {
                    if {$hasGitmoduleEntry} {
                        INFO_MSG "Initializing existing git submodule '$name' -> $relPrefix ..."
                        catch {exec -ignorestderr -- git submodule sync -- $relPrefix}
                        if {[catch {exec -ignorestderr -- git submodule update --init --recursive -- $relPrefix} smOut]} {
                            error "git submodule update --init failed for '$relPrefix': $smOut"
                        }
                    } else {
                        if {[file isdirectory $targetAbs]} {
                            file delete -force $targetAbs
                        }
                        INFO_MSG "Adding external repo '$name' via git submodule ($url) -> $relPrefix ..."
                        if {[catch {exec -ignorestderr -- git submodule add --force -- $url $relPrefix} smOut]} {
                            error "git submodule add failed for '$name' ($url): $smOut"
                        }
                    }

                    set curSha ""
                    catch {set curSha [string trim [exec git -C $targetAbs rev-parse HEAD]]}
                    set needCheckout 0
                    if {$commitPin ne ""} {
                        if {![string match -nocase "${commitPin}*" $curSha]} {
                            set needCheckout 1
                        }
                    } elseif {$targetSpec ne "" && $targetSpec ne "HEAD"} {
                        set needCheckout 1
                    }

                    if {$needCheckout} {
                        INFO_MSG "Checking out '$targetSpec' in submodule $relPrefix ..."
                        if {[catch {exec -ignorestderr -- git -C $targetAbs checkout $targetSpec} coOut]} {
                            catch {exec -ignorestderr -- git -C $targetAbs fetch --no-tags origin $targetSpec}
                            catch {exec -ignorestderr -- git -C $targetAbs fetch --all --tags}
                            if {[catch {exec -ignorestderr -- git -C $targetAbs checkout $targetSpec} coOut2]} {
                                error "Failed checking out '$targetSpec' in submodule '$relPrefix': $coOut2"
                            }
                        }
                        catch {exec -ignorestderr -- git -C $targetAbs submodule update --init --recursive}
                    }

                    if {!$hasGitmoduleEntry} {
                        catch {exec -ignorestderr -- git add .gitmodules $relPrefix}
                    }
                    set finalSha ""
                    catch {set finalSha [string range [string trim [exec git -C $targetAbs rev-parse HEAD]] 0 11]}
                    INFO_MSG "Initialized external repo '$name' via git submodule at $relPrefix ($finalSha)"
                } else {
                    if {![catch {exec git -C $targetAbs remote get-url origin} curUrl]} {
                        if {[string trim $curUrl] ne $url} {
                            INFO_MSG "Updating origin URL for submodule '$name' -> $url"
                            catch {exec -ignorestderr -- git -C $targetAbs remote set-url origin $url}
                            if {[file isfile $gitmodulesFile]} {
                                catch {exec -ignorestderr -- git config -f $gitmodulesFile "submodule.${relPrefix}.url" $url}
                                catch {exec -ignorestderr -- git submodule sync -- $relPrefix}
                            }
                        }
                    }

                    set curSha ""
                    catch {set curSha [string trim [exec git -C $targetAbs rev-parse HEAD]]}

                    if {$commitPin ne ""} {
                        if {![string match -nocase "${commitPin}*" $curSha]} {
                            INFO_MSG "Submodule '$name' HEAD ([string range $curSha 0 11]) differs from BuildCfg commit '$commitPin'; updating submodule version ..."
                            if {[catch {exec git -C $targetAbs cat-file -e "${commitPin}^{commit}"}]} {
                                catch {exec -ignorestderr -- git -C $targetAbs fetch --no-tags origin $commitPin}
                                catch {exec -ignorestderr -- git -C $targetAbs fetch --all --tags}
                            }
                            if {[catch {exec -ignorestderr -- git -C $targetAbs checkout $commitPin} coOut]} {
                                error "Failed switching submodule '$relPrefix' to commit '$commitPin': $coOut"
                            }
                            catch {exec -ignorestderr -- git -C $targetAbs submodule update --init --recursive}
                            set newSha [string trim [exec git -C $targetAbs rev-parse HEAD]]
                            catch {exec -ignorestderr -- git add -- $relPrefix}
                            INFO_MSG "Updated submodule '$name' ($relPrefix) to [string range $newSha 0 11] and staged gitlink (commit parent repo to record new submodule version)"
                        } elseif {$doUpdate} {
                            INFO_MSG "External submodule '$name' already matches pinned commit [string range $curSha 0 11] (edit 'commit' in BuildCfg or set commit \"\" to pull latest '$ref')"
                        } else {
                            INFO_MSG "External submodule '$name' verified at pinned commit [string range $curSha 0 11] ($relPrefix)"
                        }
                    } elseif {$doUpdate} {
                        set targetRef [expr {$ref ne "" ? $ref : "HEAD"}]
                        INFO_MSG "Updating git submodule '$name' ($relPrefix) to latest '$targetRef' ..."
                        catch {exec -ignorestderr -- git -C $targetAbs fetch --all --tags}
                        if {$targetRef ne "HEAD" && ![catch {exec git -C $targetAbs rev-parse --verify "refs/remotes/origin/${targetRef}^{commit}"} remSha]} {
                            set resolvedRef [string trim $remSha]
                        } else {
                            set resolvedRef $targetRef
                        }
                        if {$resolvedRef ne "HEAD"} {
                            if {[catch {exec -ignorestderr -- git -C $targetAbs checkout $resolvedRef} coOut]} {
                                error "Failed checking out '$targetRef' ($resolvedRef) in submodule '$relPrefix': $coOut"
                            }
                        } else {
                            if {[catch {exec -ignorestderr -- git submodule update --remote --recursive -- $relPrefix} smOut]} {
                                error "git submodule update --remote failed for '$relPrefix': $smOut"
                            }
                        }
                        catch {exec -ignorestderr -- git -C $targetAbs submodule update --init --recursive}
                        set newSha [string trim [exec git -C $targetAbs rev-parse HEAD]]
                        catch {exec -ignorestderr -- git add -- $relPrefix}
                        INFO_MSG "Updated submodule '$name' ($relPrefix) to '$targetRef' @ $newSha and staged gitlink (pin commit \"$newSha\" in BuildCfg if desired)"
                    } else {
                        INFO_MSG "External submodule '$name' present at [string range $curSha 0 11] ($relPrefix; pass UPDATE_EXT_REPOS to pull latest '$ref')"
                    }
                }
            } else {
                error "Unsupported ext_repos mode '$mode' for '$name'."
            }
        }
    } finally {
        cd $iMainScriptFolder
    }
}

# ==============================================================================
# HEADLESS SOFTCONSOLE (ECLIPSE CDT) FIRMWARE BUILDER
# ==============================================================================

proc ::LiberoUtils::ResolveSoftConsoleDir {iCfgDict} {
    EnterProc

    set isWindows [expr {[string equal -nocase $::tcl_platform(platform) "windows"]}]
    set candidates {}

    set cfgDir [string trim [CfgGet $iCfgDict {softconsole install_dir} ""]]
    if {$cfgDir ne ""} {
        lappend candidates [ExpandEnvTokens $cfgDir ""]
    }
    if {[info exists ::env(SC_INSTALL_DIR)] && [string trim $::env(SC_INSTALL_DIR)] ne ""} {
        lappend candidates [string trim $::env(SC_INSTALL_DIR) " \x22"]
    }

    if {$isWindows} {
        foreach rootDir {"C:/Microchip" "C:/Microsemi"} {
            if {[file isdirectory $rootDir]} {
                set found [lsort -dictionary [glob -nocomplain -directory $rootDir -type d "SoftConsole*"]]
                for {set idx [expr {[llength $found] - 1}]} {$idx >= 0} {incr idx -1} {
                    lappend candidates [lindex $found $idx]
                }
            }
        }
    } else {
        set searchRoots [list "/opt/microchip" "/usr/local/microchip"]
        if {[info exists ::env(HOME)]} {
            lappend searchRoots [file join $::env(HOME) Microchip] [file join $::env(HOME) microsemi]
        }
        foreach rootDir $searchRoots {
            if {[file isdirectory $rootDir]} {
                set found [lsort -dictionary [glob -nocomplain -directory $rootDir -type d "SoftConsole*"]]
                for {set idx [expr {[llength $found] - 1}]} {$idx >= 0} {incr idx -1} {
                    lappend candidates [lindex $found $idx]
                }
            }
        }
    }

    foreach cand $candidates {
        set norm [string map {"\\" "/"} [file normalize $cand]]
        if {![file isdirectory $norm]} {
            continue
        }
        if {$isWindows} {
            foreach exeRel {"eclipse/eclipsec.exe" "eclipse/eclipse.exe"} {
                set exeAbs [file join $norm {*}[split $exeRel "/"]]
                if {[file isfile $exeAbs]} {
                    return [list $norm [string map {"\\" "/"} $exeAbs]]
                }
            }
        } else {
            set exeAbs [file join $norm eclipse eclipse]
            if {[file isfile $exeAbs]} {
                return [list $norm $exeAbs]
            }
        }
    }

    error "SoftConsole installation could not be found (checked softconsole.install_dir='$cfgDir', env(SC_INSTALL_DIR), and standard Microchip/SoftConsole-* directories)."
}

proc ::LiberoUtils::ReadCdtProjectName {projDir} {
    set dotProj [file join $projDir .project]
    if {![file isfile $dotProj]} {
        error "SoftConsole Eclipse '.project' file not found in '$projDir'."
    }
    set fd [open $dotProj r]
    set xml [read $fd 262144]
    close $fd

    if {[regexp {<projectDescription>.*?<name>\s*([^<\r\n]+?)\s*</name>} $xml -> parsedName]} {
        return [string trim $parsedName]
    }
    return [file tail $projDir]
}

proc ::LiberoUtils::BuildSoftConsole {iCfgDict iMainScriptFolder iResourceDir iBuildDir {iForceEnable 0}} {
    global DebugThisScript
    EnterProc "force=$iForceEnable"

    set enabled [expr {$iForceEnable || [string trim [CfgGet $iCfgDict {softconsole enable} 0]] eq "1"}]
    if {!$enabled} {
        DEBUG_MSG $DebugThisScript "Headless SoftConsole build disabled (softconsole.enable = 0)"
        return 0
    }

    set projects [CfgGet $iCfgDict {softconsole projects} {}]
    if {[llength $projects] == 0} {
        if {$iForceEnable} {
            WARN_MSG "ONLY_SC requested, but 'softconsole.projects' in BuildCfg is empty."
        } else {
            WARN_MSG "softconsole.enable is 1, but 'softconsole.projects' is empty; nothing to build."
        }
        return 0
    }

    lassign [ResolveSoftConsoleDir $iCfgDict] scRoot eclipseExe
    INFO_MSG "Using SoftConsole installation: $scRoot ($eclipseExe)"

    set isWindows [expr {[string equal -nocase $::tcl_platform(platform) "windows"]}]
    set pathSep   [expr {$isWindows ? ";" : ":"}]

    set hadScEnv   [info exists ::env(SC_INSTALL_DIR)]
    set oldScEnv   [expr {$hadScEnv ? $::env(SC_INSTALL_DIR) : ""}]
    set hadJavaEnv [info exists ::env(JAVA_HOME)]
    set oldJavaEnv [expr {$hadJavaEnv ? $::env(JAVA_HOME) : ""}]
    set oldPathEnv [expr {[info exists ::env(PATH)] ? $::env(PATH) : ""}]

    set repoRoot  [file normalize [file join $iResourceDir ..]]
    set scBaseDir [file normalize [file join $iResourceDir softconsole]]
    set scWsDir   [string map {"\\" "/"} [file normalize [file join $repoRoot sc_workspace]]]

    try {
        set ::env(SC_INSTALL_DIR) $scRoot
        set bundledJre [file join $scRoot eclipse jre]
        if {[file isdirectory $bundledJre]} {
            set ::env(JAVA_HOME) [string map {"\\" "/"} $bundledJre]
        }

        set extraPaths {}
        foreach subPath {
            "build_tools/bin"
            "riscv-unknown-elf-gcc/bin"
            "riscv64-unknown-elf-gcc/bin"
            "arm-none-eabi-gcc/bin"
            "python3"
            "eclipse/jre/bin"
        } {
            set absToolDir [file join $scRoot {*}[split $subPath "/"]]
            if {[file isdirectory $absToolDir]} {
                lappend extraPaths [file nativename $absToolDir]
            }
        }
        if {[llength $extraPaths] > 0} {
            set ::env(PATH) "[join $extraPaths $pathSep]${pathSep}${oldPathEnv}"
        }

        set eclipseWorkDir [file join $scRoot eclipse]
        cd $eclipseWorkDir

        foreach entry $projects {
            set rawProjPath [string trim [CfgGet $entry {path} ""]]
            set expandedPath [ExpandEnvTokens $rawProjPath ""]
            if {[file pathtype $expandedPath] eq "relative"} {
                set projAbsDir [file normalize [file join $scBaseDir $expandedPath]]
            } else {
                set projAbsDir [file normalize $expandedPath]
            }
            set projAbsDir [string map {"\\" "/"} $projAbsDir]

            if {![file isdirectory $projAbsDir]} {
                error "SoftConsole project directory does not exist: '$projAbsDir' (configured as '$rawProjPath')."
            }
            if {![file isfile [file join $projAbsDir .cproject]]} {
                error "SoftConsole CDT '.cproject' file not found in '$projAbsDir'."
            }

            set cdtProjName [ReadCdtProjectName $projAbsDir]
            set cfgList     [CfgGet $entry {configs} {}]
            set doClean     [expr {[string trim [CfgGet $entry {clean} 1]] ne "0"}]
            set buildFlag   [expr {$doClean ? "-cleanBuild" : "-build"}]

            file mkdir $scWsDir

            if {[regexp {^[A-Za-z]:/} $projAbsDir]} {
                set importUri "file:/[string map {" " "%20"} $projAbsDir]"
            } else {
                set importUri $projAbsDir
            }

            set projMetaDir [file join $scWsDir .metadata .plugins org.eclipse.core.resources .projects $cdtProjName]
            set alreadyImported [file isdirectory $projMetaDir]

            set baseCdtArgs [list \
                -nosplash \
                --launcher.suppressErrors \
                -application org.eclipse.cdt.managedbuilder.core.headlessbuild \
                -data $scWsDir \
            ]

            set targetCdtArgs {}
            if {[llength $cfgList] == 0 || ([llength $cfgList] == 1 && [string equal -nocase [lindex $cfgList 0] "all"])} {
                lappend targetCdtArgs $buildFlag "all"
                set targetDesc "all configurations"
            } else {
                foreach cfgName $cfgList {
                    set cleanCfg [string trim $cfgName]
                    if {$cleanCfg ne ""} {
                        lappend targetCdtArgs $buildFlag "${cdtProjName}/${cleanCfg}"
                    }
                }
                set targetDesc "configs: $cfgList"
            }

            if {$alreadyImported} {
                set cdtArgs [concat $baseCdtArgs $targetCdtArgs]
                INFO_MSG "Building SoftConsole project '$cdtProjName' ($targetDesc) in existing workspace $scWsDir ..."
            } else {
                set cdtArgs [concat $baseCdtArgs [list -import $importUri] $targetCdtArgs]
                INFO_MSG "Importing & building SoftConsole project '$cdtProjName' ($targetDesc) in $scWsDir ..."
            }
            DEBUG_MSG $DebugThisScript "exec -- $eclipseExe $cdtArgs"

            set t0 [SafeMillis]
            set exitFailed [catch {exec -- $eclipseExe {*}$cdtArgs 2>@1} buildOut buildOpts]

            # Self-heal if repo was moved on disk leaving a stale cached project path in sc_workspace
            if {$alreadyImported && $exitFailed && ![string match -nocase "*in use*" $buildOut]} {
                WARN_MSG "Cached SoftConsole workspace entry for '$cdtProjName' failed; re-importing project into $scWsDir ..."
                catch {file delete -force $projMetaDir}
                set cdtArgs [concat $baseCdtArgs [list -import $importUri] $targetCdtArgs]
                set exitFailed [catch {exec -- $eclipseExe {*}$cdtArgs 2>@1} buildOut buildOpts]
            }
            set elapsedSec [format "%.2f" [expr {([SafeMillis] - $t0) / 1000.0}]]

            foreach outLine [split $buildOut "\n"] {
                set trimLine [string trimright $outLine "\r"]
                if {$trimLine ne ""} {
                    DEBUG_MSG $DebugThisScript "\[SC\] $trimLine"
                }
            }

            set hasMakeErr [regexp {(?m)(?:make(?:\[\d+\])?:\s*\*\*\*|Build Failed|Error: Program "[^"]+" not found in PATH|collect2(?:\.exe)?: error:)} $buildOut]
            if {$exitFailed || $hasMakeErr} {
                set metaLog [file join $scWsDir .metadata .log]
                if {[file isfile $metaLog]} {
                    catch {
                        set mfd [open $metaLog r]
                        set mtxt [read $mfd 65536]
                        close $mfd
                        append buildOut "\n--- Eclipse Workspace Log ($metaLog) ---\n$mtxt"
                    }
                }
                ERR_MSG "Headless SoftConsole build output for '$cdtProjName':\n$buildOut"
                error "Headless SoftConsole build failed for project '$cdtProjName' (after ${elapsedSec}s)."
            }

            if {[llength $cfgList] > 0 && !([llength $cfgList] == 1 && [string equal -nocase [lindex $cfgList 0] "all"])} {
                foreach cfgName $cfgList {
                    set cleanCfg [string trim $cfgName]
                    if {$cleanCfg eq ""} { continue }
                    set cfgOutDir [file join $projAbsDir $cleanCfg]
                    set bins [glob -nocomplain -directory $cfgOutDir *.elf *.hex *.bin *.a]
                    if {[llength $bins] == 0} {
                        ERR_MSG "Headless SoftConsole build output for '$cdtProjName':\n$buildOut"
                        error "SoftConsole configuration '${cdtProjName}/${cleanCfg}' produced no binary artifacts (.elf/.hex/.bin/.a) in '$cfgOutDir'."
                    }
                    INFO_MSG "Verified SoftConsole output (${cdtProjName}/${cleanCfg}): [join [lmap b $bins {file tail $b}] {, }]"
                }
            }

            foreach artSpec [CfgGet $entry {artifacts} {}] {
                set artSrcRel [string trim [CfgGet $artSpec {src} ""]]
                set artDstRel [string trim [CfgGet $artSpec {dst} ""]]
                if {$artSrcRel eq "" || $artDstRel eq ""} {
                    error "Each entry in softconsole.projects.artifacts must specify non-empty 'src' and 'dst'."
                }
                set artSrcAbs [expr {[file pathtype $artSrcRel] eq "relative"
                    ? [file normalize [file join $projAbsDir $artSrcRel]]
                    : [file normalize $artSrcRel]}]
                set artDstAbs [expr {[file pathtype $artDstRel] eq "relative"
                    ? [file normalize [file join $iResourceDir $artDstRel]]
                    : [file normalize $artDstRel]}]
                if {![file isfile $artSrcAbs]} {
                    error "Configured SoftConsole artifact '$artSrcAbs' does not exist after build."
                }
                file mkdir [file dirname $artDstAbs]
                file copy -force $artSrcAbs $artDstAbs
                INFO_MSG "Copied firmware artifact: [file tail $artSrcAbs] -> $artDstAbs"
            }

            INFO_MSG "Completed headless SoftConsole build for '$cdtProjName' in ${elapsedSec}s"
        }
    } finally {
        cd $iMainScriptFolder
        if {$hadScEnv} {
            set ::env(SC_INSTALL_DIR) $oldScEnv
        } else {
            catch {unset ::env(SC_INSTALL_DIR)}
        }
        if {$hadJavaEnv} {
            set ::env(JAVA_HOME) $oldJavaEnv
        } else {
            catch {unset ::env(JAVA_HOME)}
        }
        set ::env(PATH) $oldPathEnv
    }
    return 1
}

package provide LiberoUtils $::LiberoUtils::version