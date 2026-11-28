namespace eval ::LiberoUtils {

# Export MyProcedures
namespace export EnsureFolderStructure
namespace export DeletePartialProject
namespace export DEBUG_MSG
namespace export SearchCores
namespace export AssociateRepo
namespace export DownloadCores
namespace export CheckLiberoVersion
namespace export CheckWinPathLength
namespace export PrintHelp
namespace export ParseArguments
namespace export CheckSpecificKit
namespace export CreateNewProject
namespace export SourceRecursiveTcl
namespace export LoadConfiguration
namespace export LoadConstraints
namespace export LoadRefKitConstraints
namespace export SourceScript
namespace export DeriveConstraints
namespace export GenerateTclTestbench
namespace export GenerateSimTestbench
namespace export GenerateStimuliTestbench
namespace export GenerateModelsimOptions
namespace export FindTbName
namespace export RunTool
namespace export ConfigTool
namespace export ImportMss
namespace export PullHssSubtree
namespace export DEBUG_ARRAY
namespace export CheckVault
namespace export PickTopLevel
namespace export source

# My Variables
set version 1.0
set MyDescription "LiberoUtils"

# Variable for the path of the script
variable home [file join [pwd] [file dirname [info script]]]

# Set by the main script before sourcing each top
variable currentTop
variable sharedOwner

# file -> owner top
array set sharedOwner {}

}

proc ::LiberoUtils::EnsureFolderStructure { iResourceDir } {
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

proc ::LiberoUtils::DeletePartialProject { iPrjName } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

file delete -force $iPrjName
}

proc ::LiberoUtils::DEBUG_MSG {iDebug iMsg2Format} {

global mylog
if {${iDebug}==1} {
    if {${mylog}=="stdout"} {
        puts "Info: (DEBUG) [format $iMsg2Format]"
    } else {
        set fid [ open $mylog a]
        puts $fid "Info: (DEBUG) [format $iMsg2Format]"
        close $fid
    }
}

}

proc ::LiberoUtils::DEBUG_ARRAY {iDebug a {pattern *}} {

global mylog

upvar 1 $a array
if {![array exists array]} {
    return -code error "\"$a\" isn't an array"
}

set maxl 0
set names [lsort [array names array $pattern]]
foreach name $names {
    if {[string length $name] > $maxl} {
        set maxl [string length $name]
    }
}

set maxl [expr {$maxl + [string length $a] + 2}]
foreach name $names {
    set nameString [format %s(%s) $a $name]
    if {${iDebug}==1} {
        if {${mylog}=="stdout"} {
            puts stdout [format "%-*s = %s" $maxl $nameString $array($name)]
        } else {
            set fid [ open $mylog a]
            puts $fid [format "%-*s = %s" $maxl $nameString $array($name)]
            close $fid
        }
    }
}

}

proc ::LiberoUtils::SearchCores {iStartFolder iRelSearchFolder oList} {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

upvar 1 $oList MatchCoreList


set RelPath "$iRelSearchFolder/components"
DEBUG_MSG $DebugThisScript "iStartFolder $iStartFolder"
DEBUG_MSG $DebugThisScript "RelPath $RelPath"
set CompList [glob -dir $RelPath -nocomplain *.tcl]
DEBUG_MSG $DebugThisScript "CompList $CompList "


foreach file $CompList {

    set max_char_limit 1048576

    set fd [open $file r]
    DEBUG_MSG $DebugThisScript "file $file "
    set filecontent [read $fd $max_char_limit]
    catch {close $fd}

    regexp -- {-core_vlnv \{\(([\w:.]+)\)\}} $filecontent MatchCore Sub1

    if {[info exists MatchCore]} {
        DEBUG_MSG $DebugThisScript "MatchCore $MatchCore Sub1 $Sub1"

        set CheckUsed [lsearch -exact $MatchCoreList $Sub1]
        if {$MatchCore != "" && $CheckUsed==-1} {
            lappend MatchCoreList $Sub1
            DEBUG_MSG $DebugThisScript "MatchCoreList $MatchCoreList"
        }
    }

}


}

proc ::LiberoUtils::AssociateRepo {iCore2ndID oRepo} {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

upvar 1 $oRepo RepoName

#handle weird case of system builder

if {[string compare $iCore2ndID "SystemBuilder"]==0} {
    set RepoName "SgCore"
} elseif {[string compare $iCore2ndID "SolutionCore"]==0} {
    set RepoName "DirectCore"
} elseif {[string compare $iCore2ndID "MiV"]==0} {
    set RepoName "DirectCore"
} else {
    set RepoName $iCore2ndID
}
DEBUG_MSG $DebugThisScript "iCore2ndID $iCore2ndID RepoName $RepoName"

}

proc ::LiberoUtils::DownloadCores { iCore2Download } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


set RepoFolder ""

foreach core $iCore2Download {

    set CoreClass [lindex [split $core :] 1]
    set CoreIp [lindex [split $core :] 2]
    set CoreVersion [lindex [split $core :] 3]
    AssociateRepo $CoreClass RepoFolder
    puts "---------------------------------Info:$RepoFolder"
    DEBUG_MSG $DebugThisScript "CoreClass $CoreClass RepoFolder $RepoFolder"
    set DownString "download_core -vlnv \{$core\} -location \{www.microchip-ip.com/repositories/$RepoFolder\}"
    #System builder itself is not downloadable
    if {$CoreIp != "SystemBuilder"} {
        eval $DownString
    }
}

}

proc ::LiberoUtils::CheckLiberoVersion { iCfgDataArray } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

puts "Info: Checking Libero Version"


upvar 1 $iCfgDataArray CfgDataArrayInt

set this_proc_name [lindex [info level 0] 0]
set execpath [file normalize [info nameofexecutable]]
set script_path [ file dirname [ file normalize [ info script ] ] ]


if {${CfgDataArrayInt(VersionTested)}!= ""} {
    set TestedVersion $CfgDataArrayInt(VersionTested)

    set libero_release [split [get_libero_version] .]

    set libero_major [lindex $libero_release 0]
    set libero_minor [lindex $libero_release 1]

    puts "Libero $libero_release detected."
    set libero_Testrelease [split $TestedVersion .]

    if {[string compare [lindex $libero_release 0] [lindex $libero_Testrelease 0]] == 0 && [string compare [lindex $libero_release 1] [lindex $libero_Testrelease 1]] == 0} {
        puts "Info: Libero version compatibility successfully tested "
    } else {
        set err_line_num [lindex [info frame 0] 3]
        error "\n Incorrect Libero version $libero_release detected , executable is $execpath \n
According to the configuration file design has been tested on $TestedVersion \n
If you wanna force the execution please downgrade this error to warning in $script_path/LiberoUtils.tcl $this_proc_name @line$err_line_num \n"
    }

}


}

proc ::LiberoUtils::CheckWinPathLength { OsType } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

set this_proc_name [lindex [info level 0] 0]
set execpath [file normalize [info nameofexecutable]]
set script_path [ file dirname [ file normalize [ info script ] ] ]

puts "Info: Checking Path Length"

if { $OsType == "Windows" } {
    if {[string length [pwd]] < 90} {
        puts "Info: Project path length ok."
    } else {
        set err_line_num [lindex [info frame 0] 3]
        error "\n $script_path/LiberoUtils.tcl $this_proc_name @line$err_line_num \n
Path to project is too long, please reduce the path length and/or depth and try again.\n"
    }
}

}

proc ::LiberoUtils::PrintHelp { } {
puts "************************ Valid Params case insensitive (family,die,package,speed,voltage,range) ************************"
puts "************************ Usage -> Param1:Value1+Param2:Value2+Variable1 ************************"
puts "************************ Example -> family:PolarFire+die:MPF300T+package:FCVG484 ************************"

}

proc ::LiberoUtils::ParseArguments { iParams oVariables } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

puts "Info: Parsing Arguments"

upvar 1 $iParams ParamsInt
upvar 1 $oVariables VariablesInt


if { $::argc > 0 } {
    puts "************************EXPECTED TCL ARGUMENTS -> Param_w/o_arg+Param_w_arg:<arg> e.g. ************************"
    DEBUG_MSG $DebugThisScript "argc = $::argc"
    DEBUG_MSG $DebugThisScript "argv = $::argv"
    set i 0
    foreach arg $::argv {

        #here we parse arguments w values ARG:VALUE
        if {[string match "*:*" $arg]} {
            set temp [split $arg ":"]

            set ParName [lindex $temp 0]
            set ParValStr [lindex $temp 1]
            puts "Info: Setting parameter $ParName to $ParValStr"
            if {[string compare -nocase $ParName "family"]==0} {
                DEBUG_MSG $DebugThisScript "eccocil"
                set FAMILY_ID_INT $ParValStr
                set ParamsInt(family) $FAMILY_ID_INT
                puts "Info: Setting FAMILY_ID to $FAMILY_ID_INT"
            } elseif {[string compare -nocase $ParName "die"]==0} {
                set DIE_ID_INT $ParValStr
                set ParamsInt(die) $DIE_ID_INT
                puts "Info: Setting DIE_ID to $DIE_ID_INT"
            } elseif {[string compare -nocase $ParName "package"]==0} {
                set PACKAGE_ID_INT $ParValStr
                set ParamsInt(package) $PACKAGE_ID_INT
                puts "Info: Setting PACKAGE_ID to $PACKAGE_ID_INT"
            } elseif {[string compare -nocase $ParName "speed"]==0} {
                set SPEED_ID_INT $ParValStr
                set ParamsInt(speed) $SPEED_ID_INT
                puts "Info: Setting SPEED_ID to $SPEED_ID_INT"
            } elseif {[string compare -nocase $ParName "die_voltage"]==0} {
                set DIE_VOLTAGE_ID_INT $ParValStr
                set ParamsInt(die_voltage) $DIE_VOLTAGE_ID_INT
                puts "Info: Setting DIE_VOLTAGE_ID to $DIE_VOLTAGE_ID_INT"
            } elseif {[string compare -nocase $ParName "range"]==0} {
                set PART_RANGE_ID_INT $ParValStr
                set ParamsInt(range) $PART_RANGE_ID_INT
                puts "Info: Setting PART_RANGE_ID to $PART_RANGE_ID_INT"
            } else {
                PrintHelp
                error "Configuration parameter $ParName not recognized, you must set Family:<value>"
            }
        #here we parse Variables
        } else {
            lappend VariablesInt $arg
            puts "Info: adding $arg to VariablesList"
        }
        incr i
    }
    #mandatory parameters are family,die,package
    if { (![info exists FAMILY_ID_INT] || ![info exists DIE_ID_INT] || ![info exists PACKAGE_ID_INT]) && ([lsearch $VariablesInt ICICLE_KIT]==-1 && [lsearch $VariablesInt SPLASHKIT]==-1 && [lsearch $VariablesInt KIT300T]==-1) } {

        error " If specify parameters at least family AND die AND package need to be specified"

    }
} else {
    puts "Warning: no command line argument passed.....using Defaults...if you intended to use a specific setting please enter it as Script Argument"

}

}

proc ::LiberoUtils::CheckSpecificKit { iParams iVariables } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

puts "Info: Checking available kit configuration"

upvar 1 $iParams ParamsInt

DEBUG_MSG $DebugThisScript "iVariables $iVariables"
set IsIcicle [lsearch -exact $iVariables ICICLE_KIT]
DEBUG_MSG $DebugThisScript "IsIcicle $IsIcicle"
set IsKIT300T [lsearch -exact $iVariables KIT300T]
DEBUG_MSG $DebugThisScript "IsKIT300T $IsKIT300T"
set IsSplash [lsearch -exact $iVariables SPLASHKIT]
DEBUG_MSG $DebugThisScript "IsSplash $IsSplash"



if {${IsIcicle} >= 0} {

    set ParamsInt(family)     PolarFireSoC
    set ParamsInt(die)        MPFS250T_ES
    set ParamsInt(package)    FCVG484
    set ParamsInt(speed)      STD
    set ParamsInt(die_voltage) 1.05
    set ParamsInt(range)      EXT
    puts "Info: Setting project for Icicle Kit Overriding Selective Option"

} elseif {${IsKIT300T} >= 0} {

    set ParamsInt(family)     PolarFire
    set ParamsInt(die)        MPF300TS
    set ParamsInt(package)    FCG1152
    set ParamsInt(speed)      -1
    set ParamsInt(die_voltage) 1.0
    set ParamsInt(range)      IND
    puts "Info: Setting project for KIT300T Overriding Selective Option"

} elseif {${IsSplash} >= 0} {

    set ParamsInt(family)     PolarFire
    set ParamsInt(die)        MPF300T
    set ParamsInt(package)    FCG484
    set ParamsInt(speed)      -1
    set ParamsInt(die_voltage) 1.0
    set ParamsInt(range)      EXT
    puts "Info: Setting project for SPLASHKIT Overriding Selective Option"

}


}

#
# // Create Libero project
#
proc ::LiberoUtils::CreateNewProject { iParams iPRJPATH iCfgDataArray } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

puts "Info: Creating New Project"


upvar 1 $iParams ParamsInt
upvar 1 $iCfgDataArray CfgDataArrayInt

if {[info exists ParamsInt(family)]} {
    set FAMILY     $ParamsInt(family)
} else {
    set FAMILY {}
}
if {[info exists ParamsInt(die)]} {
    set DIE_ID     $ParamsInt(die)
} else {
    set DIE_ID {}
}
if {[info exists ParamsInt(package)]} {
    set PACKAGE_ID     $ParamsInt(package)
} else {
    set PACKAGE_ID {}
}
if {[info exists ParamsInt(speed)]} {
    set SPEED_ID     $ParamsInt(speed)
} else {
    set SPEED_ID {}
}
if {[info exists ParamsInt(die_voltage)]} {
    set DIE_VOLTAGE_ID     $ParamsInt(die_voltage)
} else {
    set DIE_VOLTAGE_ID {}
}
if {[info exists ParamsInt(range)]} {
    set PART_RANGE_ID     $ParamsInt(range)
} else {
    set PART_RANGE_ID {}
}

#If value not set neither in Input args nor as KIT
if {[string compare $FAMILY {} ]==0} {
    if {[info exists CfgDataArrayInt(FamilyTested)]} {
        if {${CfgDataArrayInt(FamilyTested)}!=""} {
            set FAMILY_ID_INT $CfgDataArrayInt(FamilyTested)
        } else {
            set FAMILY_ID_INT PolarFire
            puts "Info: No FAMILY_ID Specified in the CfgFile....Defaulting to $FAMILY_ID_INT"
        }
    } else {
        set FAMILY_ID_INT PolarFire
        puts "Info: No FAMILY_ID Specified in the arguments ....Defaulting to $FAMILY_ID_INT"
    }
    set ParamsInt(family) $FAMILY_ID_INT

} else {
    set FAMILY_ID_INT $FAMILY
    puts "Info: Creating project with FAMILY_ID $FAMILY"
}


if {[string compare $DIE_ID {} ]==0} {
    if {[info exists CfgDataArrayInt(DieTested)]} {
        if {${CfgDataArrayInt(DieTested)}!=""} {
            set DIE_ID_INT $CfgDataArrayInt(DieTested)
        } else {
            set DIE_ID_INT MPF300T
            puts "Info: No DIE_ID Specified in the  CfgFile....Defaulting to $DIE_ID_INT"
        }
    } else {
        set DIE_ID_INT MPF300T
        puts "Info: No DIE_ID Specified in the arguments....Defaulting to $DIE_ID_INT"
    }
    set ParamsInt(die) $DIE_ID_INT

} else {
    set DIE_ID_INT $DIE_ID
    puts "Info: Creating project with DIE_ID $DIE_ID"
}


if {[string compare $PACKAGE_ID {} ]==0} {
    if {[info exists CfgDataArrayInt(PackageTested)]} {
        if {${CfgDataArrayInt(PackageTested)}!=""} {
            set PACKAGE_ID_INT $CfgDataArrayInt(PackageTested)
        } else {
            set PACKAGE_ID_INT FCG1152
            puts "Info: No PACKAGE_ID Specified in CfgFile....Defaulting to $PACKAGE_ID_INT"
        }
    } else {
        set PACKAGE_ID_INT FCG1152
        puts "Info: No PACKAGE_ID Specified in the arguments ....Defaulting to $PACKAGE_ID_INT"
    }
    set ParamsInt(package) $PACKAGE_ID_INT

} else {
    set PACKAGE_ID_INT $PACKAGE_ID
    puts "Info: Creating project with PACKAGE_ID $PACKAGE_ID"
}


if {[string compare $SPEED_ID {} ]==0} {
    if {[info exists CfgDataArrayInt(SpeedGradeTested)]} {
        if {${CfgDataArrayInt(SpeedGradeTested)}!=""} {
            set SPEED_ID_INT $CfgDataArrayInt(SpeedGradeTested)
        } else {
            set SPEED_ID_INT -1
            puts "Info: No SPEED_ID Specified in the  CfgFile....Defaulting to $SPEED_ID_INT"
        }
    } else {
        set SPEED_ID_INT -1
        puts "Info: No SPEED_ID Specified in the arguments....Defaulting to $SPEED_ID_INT"
    }
    set ParamsInt(speed) $SPEED_ID_INT

} else {
    set SPEED_ID_INT $SPEED_ID
    puts "Info: Creating project with SPEED_ID $SPEED_ID"
}


if {[string compare $DIE_VOLTAGE_ID {} ]==0} {
    if {[info exists CfgDataArrayInt(DieVoltageTested)]} {
        if {${CfgDataArrayInt(DieVoltageTested)}!=""} {
            set DIE_VOLTAGE_ID_INT $CfgDataArrayInt(DieVoltageTested)
        } elseif {${FAMILY_ID_INT}=="SmartFusion2"} {
            set DIE_VOLTAGE_ID_INT 1.2
            puts "Info: No DIE_VOLTAGE_ID Specified in the  CfgFile....Defaulting to $DIE_VOLTAGE_ID_INT"
        } else {
            set DIE_VOLTAGE_ID_INT 1.0
            puts "Info: No DIE_VOLTAGE_ID Specified in the  CfgFile....Defaulting to $DIE_VOLTAGE_ID_INT"
        }
    } else {
        if {${FAMILY_ID_INT}=="SmartFusion2"} {
            set DIE_VOLTAGE_ID_INT 1.2
            puts "Info: No DIE_VOLTAGE_ID Specified in the arguments ....Defaulting to $DIE_VOLTAGE_ID_INT"
        } else {
            set DIE_VOLTAGE_ID_INT 1.0
            puts "Info: No DIE_VOLTAGE_ID Specified in the arguments ....Defaulting to $DIE_VOLTAGE_ID_INT"
        }
    }
    set ParamsInt(die_voltage) $DIE_VOLTAGE_ID_INT

} else {
    set DIE_VOLTAGE_ID_INT $DIE_VOLTAGE_ID
    puts "Info: Creating project with DIE_VOLTAGE_ID $DIE_VOLTAGE_ID"
}


if {[string compare $PART_RANGE_ID {} ]==0} {
    if {[info exists CfgDataArrayInt(PartRangeTested)]} {
        if {${CfgDataArrayInt(PartRangeTested)}!=""} {
            set PART_RANGE_ID_INT $CfgDataArrayInt(PartRangeTested)
        } else {
            set PART_RANGE_ID_INT EXT
            puts "Info: No PART_RANGE_ID Specified in the CfgFile....Defaulting to $PART_RANGE_ID_INT"
        }
    } else {
        set PART_RANGE_ID_INT EXT
        puts "Info: No PART_RANGE_ID Specified in the arguments ....Defaulting to $PART_RANGE_ID_INT"
    }
    set ParamsInt(range) $PART_RANGE_ID_INT

} else {
    set PART_RANGE_ID_INT $PART_RANGE_ID
    puts "Info: Creating project with PART_RANGE_ID $PART_RANGE_ID"
}


if {[file isdirectory $iPRJPATH] } {

    puts "Warning: build directory already exist, closing project and deleting previous build...................."
    if {[catch {close_project} err]} {
        puts "Info: Project not opened....deleting only...YOU CAN SAFELY IGNORE THE ERROR ISSUED BY LIBERO WHILE ATTEMPTING TO CLOSE THE PROJECT"
        after 3000 ms
    }
    file delete -force $iPRJPATH

}


new_project \
    -location $iPRJPATH \
    -name $CfgDataArrayInt(project_name) \
    -project_description {} \
    -block_mode 0 \
    -standalone_peripheral_initialization 0 \
    -instantiate_in_smartdesign 1 \
    -ondemand_build_dh 1 \
    -use_relative_path 0 \
    -linked_files_root_dir_env {} \
    -hdl {VERILOG} \
    -family "$FAMILY_ID_INT" \
    -die "$DIE_ID_INT" \
    -package "$PACKAGE_ID_INT" \
    -speed "$SPEED_ID_INT" \
    -die_voltage "$DIE_VOLTAGE_ID_INT" \
    -part_range "$PART_RANGE_ID_INT" \
    -adv_options "IO_DEFT_STD:$CfgDataArrayInt(IoDeftStd)" \
    -adv_options "PLL_SUPPLY:$CfgDataArrayInt(PllSupply)" \
    -adv_options "DSW_VCCA_VOLTAGE_RAMP_RATE:$CfgDataArrayInt(VddSupplyRampTime)" \
    -adv_options "RESERVEMIGRATIONPINS:$CfgDataArrayInt(ReserveMigrationPins)" \
    -adv_options "RESTRICTPROBEPINS:$CfgDataArrayInt(RestrictProbePins)" \
    -adv_options "RESTRICTSPIPINS:$CfgDataArrayInt(RestrictSpiPins)" \
    -adv_options "SYSTEM_CONTROLLER_SUSPEND_MODE:$CfgDataArrayInt(SysCtrlSuspendMode)"

}

proc ::LiberoUtils::PickTopLevel { iCfgDataArray iTopList oTopLevelName } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

upvar 1 $oTopLevelName TopLevelNameInt
upvar 1 $iCfgDataArray CfgDataArrayInt

set TopLevelField [array names CfgDataArrayInt TopLevelName ]
if {$TopLevelField != ""} {

    if {[lsearch $iTopList $CfgDataArrayInt(TopLevelName)] != -1} {
        set TopLevelNameInt $CfgDataArrayInt(TopLevelName)
    } else {
        error " Desired top level $CfgDataArrayInt(TopLevelName) not available in the list $iTopList"
    }

} else {
    error " No Top Level specified in configuration file to be chosen among the available ones $iTopList"
}


}

proc ::LiberoUtils::SourceRecursiveTcl { iMainScriptFolder iSrcFilesFolder oTopLevelNameList } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

variable ::LiberoUtils::currentTop

upvar 1 $oTopLevelNameList TopLevelNameInt


cd $iSrcFilesFolder
set TclList [glob -nocomplain *.tcl]
DEBUG_MSG $DebugThisScript "Tcl scripts found $TclList"
set listlen [llength $TclList]
DEBUG_MSG $DebugThisScript "listlen $listlen"
if {${listlen}==0} {
    cd $iMainScriptFolder
    error " No tcl files available in the resource folder, please export in there the hierarchical tcl"
}


foreach s $TclList {
    set SplitName [split $s "_."]
    DEBUG_MSG $DebugThisScript "Splitted Filename $SplitName"
    set KeyWord [lindex $SplitName end-1]
    DEBUG_MSG $DebugThisScript "Keyword $KeyWord"

    #search for recursive keyword in tcl script
    if {[string compare $KeyWord "recursive" ]==0} {

        set TopLevelNameFragments [lrange $SplitName 0 end-2]
        DEBUG_MSG $DebugThisScript "TopLevelNameFragments $TopLevelNameFragments"
        set ToplevelRangeLen [llength $TopLevelNameFragments]
        DEBUG_MSG $DebugThisScript "ToplevelRangeLen $ToplevelRangeLen"
        puts "Info: Sourcing $s"
        set currentTop $s
        source $s
        puts "Info: Sourced $s"

        #get topmodule name from script name (this is how libero automatically names it)
        set TopLevelName [lindex $TopLevelNameFragments 0]
        DEBUG_MSG $DebugThisScript "TopLevelName $TopLevelName"

        set idx 1
        foreach i $TopLevelNameFragments {
            DEBUG_MSG $DebugThisScript "TopLevelName $TopLevelName"
            if {${ToplevelRangeLen}==1 || $idx==$ToplevelRangeLen} {
                DEBUG_MSG $DebugThisScript "Breaking Loop at i=$i"
                break
            } else {
                lappend TopLevelName _ [lindex $TopLevelNameFragments $idx]
                DEBUG_MSG $DebugThisScript "Appended Top Level Name state $TopLevelName"
            }
            set idx [expr {$idx+1}]
            DEBUG_MSG $DebugThisScript "Incremented idx to $idx"
        }

        lappend TopLevelNameInt [join $TopLevelName ""]
    }
}

#if not found (list empty and reached last tcl file)
if {[string compare [lindex $TclList end] $s ]==0 && [llength $TopLevelNameInt]==0 } {
    cd $iMainScriptFolder
    error "Source Recursive Tcl not found........Tcl script found $TclList"
} else {
    DEBUG_MSG $DebugThisScript "TopLevelNameInt $TopLevelNameInt"
    cd $iMainScriptFolder
}

}

proc ::LiberoUtils::LoadConfiguration {cfg_file prop_array {src_dir "../src"}} {

upvar 1 $prop_array props
global DebugThisScript
global mylog
global logfname

set cfg_relpath [file join $src_dir $cfg_file]
set max_char_limit 1048576

uplevel 1 { set DebugThisScript 0 }
uplevel 1 { set mylog "stdout" }
set prop_line_toks_idx_tmname_len 0

if {[file exists $cfg_relpath]} {
    set fd_prop [open $cfg_relpath r]
    set prop_data [string trim [read $fd_prop $max_char_limit]]
    catch {close $fd_prop}
    set prop_lst [split $prop_data \n]
    foreach prop_line $prop_lst {
        set trimmed_line [string trim $prop_line]
        if {$trimmed_line eq "" || [string index $trimmed_line 0] eq "#" } {
            continue
        }
        set prop_line_toks_split [split $prop_line {=}]
        set prop_line_toks $prop_line_toks_split
        #removing white spaces
        set prop_line_toks_idx0 [string trim [lindex $prop_line_toks 0] " "]

        #removing white spaces and curly braces
        set prop_line_toks_idx1 [string trim [lindex $prop_line_toks 1] " \{\}"]

        set prop_line_toks_idx_splitted [split $prop_line_toks_idx1 ",;"]
        set prop_line_toks_idx_splitted_len [llength $prop_line_toks_idx_splitted]

        #####SOME SANITY CHECK#########
        if {[string compare $prop_line_toks_idx0 "project_name"]==0 } {
            if {${prop_line_toks_idx1}==""} {
                error "project_name must be an NOT empty field"
            }
        }
        #save number of timing constraints files
        if {[string compare $prop_line_toks_idx0 "TMCON_FNAME"]==0 } {

            set prop_line_toks_idx_tmname_len $prop_line_toks_idx_splitted_len

        }

        #check timing tool list has same length as constraints files
        if {[string compare $prop_line_toks_idx0 "TMCON_TOOL"]==0 } {
            if {${prop_line_toks_idx_splitted_len} != $prop_line_toks_idx_tmname_len} {
                error "Number of argumnets for TMCON_FNAME and TMCON_TOOL MUST be equal"
            }
        }
        #####END OF SOME SANITY CHECK#########
        #if multiple values in a single property (i.e timing constraints)
        if {${prop_line_toks_idx_splitted_len}>1} {
            set mult_property_len [join "$prop_line_toks_idx0 _length" ""]
            set props($mult_property_len) $prop_line_toks_idx_splitted_len

            set val_idx 0
            foreach values $prop_line_toks_idx_splitted {

                set mult_property $prop_line_toks_idx0$val_idx

                set props($mult_property) [string trim $values]

                set val_idx [expr {$val_idx + 1}]

            }

        } else {

            #create array with names as indexes and values (single value case)
            set props($prop_line_toks_idx0) $prop_line_toks_idx1
            #setting global debug variable
            if {[string compare $prop_line_toks_idx0 "DebugThisScript"]==0 } {
                if {${prop_line_toks_idx1}==1} {
                    uplevel 1 {set DebugThisScript 1}
                } else {
                    uplevel 1 {set DebugThisScript 0}
                }
            }
            if {[string compare $prop_line_toks_idx0 "Logfile"]== 0 } {
                if {${prop_line_toks_idx1}==""} {
                    uplevel 1 { set mylog "stdout" }
                    puts "set mylog stdout "
                } else {
                    set logfname [file normalize $prop_line_toks_idx1]
                    puts "set logfname $logfname"
                    uplevel 1 { set mylog $::logfname }
                }
            }

        }

    }
    return 1
} else {
    return 0
}
}

#should be private
proc CollectSDCConstraints { iCfgDataArray SYNList PARList TIMList} {
global DebugThisScript
::LiberoUtils::DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iCfgDataArray CfgDataArrayInt
upvar 1 $SYNList SYNListInt
upvar 1 $PARList PARListInt
upvar 1 $TIMList TIMListInt

set Keyword TMCON
set FNAME [join "$Keyword _FNAME" ""]
set FNAMELEN [join "$FNAME _length" ""]
set FNAME0 [join "$Keyword _FNAME0" ""]
set FTOOL [join "$Keyword _TOOL" ""]

set checkelement1 [array names CfgDataArrayInt $FNAME ]
set checkelement2 [array names CfgDataArrayInt $FNAME0 ]

if {${checkelement1} != "" || ${checkelement2} != ""} {
    #if we have one only constraint
    if {[ llength [array names CfgDataArrayInt $FNAME] ] == 1 && ${CfgDataArrayInt($FNAME)} != ""} {
        puts "Info: Loading single SDC Constraints"

        set ParIdx [string first P $CfgDataArrayInt($FTOOL) ]
        set SynIdx [string first S $CfgDataArrayInt($FTOOL) ]
        set TimIdx [string first V $CfgDataArrayInt($FTOOL) ]

        if {${ParIdx}!=-1} {
            lappend PARListInt $CfgDataArrayInt($FNAME)
        }
        if {${SynIdx}!=-1} {
            lappend SYNListInt $CfgDataArrayInt($FNAME)
        }
        if {${TimIdx}!=-1} {
            lappend TIMListInt $CfgDataArrayInt($FNAME)
        }

    #if we have more constraints (when suffixed with 0,1,... means that we have more than 1 constraints...we check first one
    } elseif {[ llength [array names CfgDataArrayInt $FNAME0] ] == 1 && ${CfgDataArrayInt($FNAMELEN)}>1} {

        puts "Info: Loading Multiple  SDC Constraints"

        set looplen $CfgDataArrayInt($FNAMELEN)

        for {set i 0} {$i < $looplen} {incr i} {

            set FTOOLi $FTOOL$i
            set FNAMEi $FNAME$i

            set ParIdx [string first P $CfgDataArrayInt($FTOOLi)]
            set SynIdx [string first S $CfgDataArrayInt($FTOOLi)]
            set TimIdx [string first V $CfgDataArrayInt($FTOOLi)]

            if {${ParIdx}!=-1} {
                lappend PARListInt $CfgDataArrayInt($FNAMEi)
            }
            if {${SynIdx}!=-1} {
                lappend SYNListInt $CfgDataArrayInt($FNAMEi)
            }
            if {${TimIdx}!=-1} {
                lappend TIMListInt $CfgDataArrayInt($FNAMEi)
            }

        }

    } else {
        puts "Info: No TIMING CONSTRAINTS specified........you can add it in the constraints folder and specify it in the BuildCFG file"
    }

}

}

proc CollectConstraints { iCfgDataArray ConstrList iKeyword} {
global DebugThisScript
::LiberoUtils::DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

upvar 1 $iCfgDataArray CfgDataArrayInt
upvar 1 $ConstrList ConstrListInt

#error checking
if {${iKeyword} != "IOCON" && ${iKeyword} != "FPCON" } {

    error " private procedure invalid contraint keyword"

}

set FNAME [join "$iKeyword _FNAME" ""]
set FNAMELEN [join "$FNAME _length" ""]
set FNAME0 [join "$iKeyword _FNAME0" ""]
set FTOOL [join "$iKeyword _TOOL" ""]

set checkelement1 [array names CfgDataArrayInt $FNAME ]
set checkelement2 [array names CfgDataArrayInt $FNAME0 ]

if {${checkelement1} != "" || ${checkelement2} != ""} {
    #if we have one only constraint
    if {[ llength [array names CfgDataArrayInt $FNAME] ] == 1 && ${CfgDataArrayInt($FNAME)} != ""} {
        puts "Info: Loading single $iKeyword Constraints"

        lappend ConstrListInt $CfgDataArrayInt($FNAME)

    #if we have more constraints (when suffixed with 0,1,... means that we have more than 1 constraints...we check first one
    } elseif {[ llength [array names CfgDataArrayInt $FNAME0] ] == 1 && ${CfgDataArrayInt($FNAMELEN)}>1} {

        puts "Info: Loading Multiple $iKeyword Constraints"

        set looplen $CfgDataArrayInt($FNAMELEN)

        for {set i 0} {$i < $looplen} {incr i} {

            set FNAMEi $FNAME$i
            lappend ConstrListInt $CfgDataArrayInt($FNAMEi)

        }

    } else {
        puts "Info: No $iKeyword CONSTRAINTS specified........you can add it in the constraints folder and specify it in the BuildCFG file"
    }

}

}

proc ::LiberoUtils::LoadConstraints { iParamsArray iCfgDataArray iConstraintPath iBuildDir iTopLib } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iParamsArray ParamsArrayInt
upvar 1 $iCfgDataArray CfgDataArrayInt

parray ParamsArrayInt
parray CfgDataArrayInt

set pdc_par_filelist {}
set sdc_syn_filelist {}
set sdc_par_filelist {}
set sdc_tim_filelist {}
set fpc_par_filelist {}
set pdc_filelist {}
set sdc_filelist {}
set fpc_filelist {}
set par_filelist {}
set syn_filelist {}
set ver_filelist {}


####COLLECT IO_PDCs
CollectConstraints CfgDataArrayInt pdc_par_filelist IOCON
DEBUG_MSG $DebugThisScript "pdc_par_filelist $pdc_par_filelist"
# ####COLLECT SDCs
CollectSDCConstraints CfgDataArrayInt sdc_syn_filelist sdc_par_filelist sdc_tim_filelist
DEBUG_MSG $DebugThisScript "sdc_syn_filelist $sdc_syn_filelist"
DEBUG_MSG $DebugThisScript "sdc_par_filelist $sdc_par_filelist"
DEBUG_MSG $DebugThisScript "sdc_tim_filelist $sdc_tim_filelist"

# ####COLLECT FPs
CollectConstraints CfgDataArrayInt fpc_par_filelist FPCON
DEBUG_MSG $DebugThisScript "fpc_par_filelist $fpc_par_filelist"
# ######## IMPORTING ######################

foreach fname $pdc_par_filelist {
    lappend pdc_filelist "-io_pdc $iConstraintPath/$fname"
}
DEBUG_MSG $DebugThisScript "pdc_filelist $pdc_filelist"

foreach fname $sdc_syn_filelist {
    lappend sdc_filelist "-sdc $iConstraintPath/$fname"
}
foreach fname $sdc_par_filelist {
    lappend sdc_filelist "-sdc $iConstraintPath/$fname"
}
foreach fname $sdc_tim_filelist {
    lappend sdc_filelist "-sdc $iConstraintPath/$fname"
}
foreach element $sdc_filelist {dict set tmp $element 1}
if {[info exists tmp]} {
    set sdc_filelist [dict keys $tmp]
}
DEBUG_MSG $DebugThisScript "sdc_filelist $sdc_filelist"

foreach fname $fpc_par_filelist {
    lappend fpc_filelist "-fp_pdc $iConstraintPath/$fname"
}
DEBUG_MSG $DebugThisScript "fpc_filelist $fpc_filelist"

set pdc_opt [join $pdc_filelist]
DEBUG_MSG $DebugThisScript "pdc_opt $pdc_opt"
set sdc_opt [join $sdc_filelist]
set fpc_opt [join $fpc_filelist]

if {${pdc_opt}!="" || ${sdc_opt}!="" || ${fpc_opt}!=""} {

    set import_string "import_files -convert_EDN_to_HDL 0 $pdc_opt $sdc_opt $fpc_opt"
    DEBUG_MSG $DebugThisScript "import_string $import_string"
    eval $import_string

}
###########ORGANIZING ##############################
#place route
foreach fname $sdc_par_filelist {
    lappend par_filelist "-file $iBuildDir/constraint/$fname"
}
foreach fname $pdc_par_filelist {
    lappend par_filelist "-file $iBuildDir/constraint/io/$fname"
}
foreach fname $fpc_par_filelist {
    lappend par_filelist "-file $iBuildDir/constraint/fp/$fname"
}

set par_opt [join $par_filelist]

if {${par_opt}!=""} {

    set organize_par_string "organize_tool_files -tool {PLACEROUTE} $par_opt -module $iTopLib -input_type {constraint} "
    DEBUG_MSG $DebugThisScript "organize_par_string $organize_par_string"
    eval $organize_par_string

}

#synthesis
foreach fname $sdc_syn_filelist {
    lappend syn_filelist "-file $iBuildDir/constraint/$fname"
}

set syn_opt [join $syn_filelist]

if {${syn_opt}!=""} {

    set organize_syn_string "organize_tool_files -tool {SYNTHESIZE} $syn_opt -module $iTopLib -input_type {constraint} "
    DEBUG_MSG $DebugThisScript "organize_syn_string $organize_syn_string"
    eval $organize_syn_string

}

#VERIFYTIMING
foreach fname $sdc_tim_filelist {
    lappend ver_filelist "-file $iBuildDir/constraint/$fname"
}

set ver_opt [join $ver_filelist]

if {${ver_opt}!=""} {

    set organize_ver_string "organize_tool_files -tool {VERIFYTIMING} $ver_opt -module $iTopLib -input_type {constraint} "
    DEBUG_MSG $DebugThisScript "organize_ver_string $organize_ver_string"
    eval $organize_ver_string

}

}

proc ::LiberoUtils::LoadRefKitConstraints { iVariables } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


DEBUG_MSG $DebugThisScript "iVariables $iVariables"
set IsIcicle [lsearch -exact $iVariables ICICLE_KIT]
DEBUG_MSG $DebugThisScript "IsIcicle $IsIcicle"
set IsKIT300T [lsearch -exact $iVariables KIT300T]
DEBUG_MSG $DebugThisScript "IsKIT300T $IsKIT300T"
set IsSplash [lsearch -exact $iVariables SPLASHKIT]
DEBUG_MSG $DebugThisScript "IsSplash $IsSplash"

if {${IsSplash} >= 0 } {
    import_files \
    -convert_EDN_to_HDL 0 \
    -io_pdc "SplashRefPinout.pdc"
}

}

proc ::LiberoUtils::SourceScript { iCfgDataArray iScriptType iResourceFolder} {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iCfgDataArray CfgDataArrayInt

set checkelement1 [array names CfgDataArrayInt $iScriptType ]

if {${checkelement1} != "" } {

    if {${CfgDataArrayInt($iScriptType)} != ""} {
        puts "Info: Sourcing $CfgDataArrayInt($iScriptType) script"
        source $iResourceFolder/userscripts/$CfgDataArrayInt($iScriptType)
    }

}

}

proc ::LiberoUtils::DeriveConstraints { iCfgDataArray } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iCfgDataArray CfgDataArrayInt
if {${CfgDataArrayInt(derive_constraints)} == 1} {
    derive_constraints_sdc
} else {

    puts "Info: Not deriving constraints"
}

}

proc ::LiberoUtils::FindTbName {iTbTcl ioTbName} {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


set max_char_lim 1048576
upvar 1 $ioTbName TbNameInt

set fd [open $iTbTcl r]
set filecontent [read $fd $max_char_lim]
catch {close $fd}
regexp {^new_testbench_file_for_design(?::.*) -name \{([^\}]+)\}} $filecontent MatchCore Sub1
DEBUG_MSG $DebugThisScript "TbName = $Sub1"


set TbNameInt $Sub1


}

proc rglob {dirlist globlist} {

global DebugThisScript
::LiberoUtils::DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

    set result {}
    set recurse {}
    foreach dir $dirlist {
        if {![file isdirectory $dir]} {
            return -code error "'$dir' is not a directory"
        }
        foreach pattern $globlist {
            lappend result {*}[glob -nocomplain -directory $dir -- $pattern]
        }
        foreach file [glob -nocomplain -directory $dir -- *] {
            set file [file join $dir $file]
            if {[file isdirectory $file]} {
                set fileTail [file tail $file]
                if {!($fileTail eq "." || $fileTail eq "..")} {
                    lappend recurse $file
                }
            }
        }
    }
    if {[llength $recurse] > 0} {
        lappend result {*}[rglob $recurse $globlist]
    }
    return $result

}

proc ::LiberoUtils::FindTbComponents { ioCompList iBuildDir} {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $ioCompList CompListInt

set dirlist "$iBuildDir/component/Actel/Simulation"
set globlist {*.v *.vhd}

set CompListIntTmp [rglob $dirlist $globlist]

#removing some files
set idx2rem [lsearch -all $CompListIntTmp *param* ]
DEBUG_MSG $DebugThisScript "idx2rem = $idx2rem"

foreach elem $idx2rem {

    set CompListIntTmp [lreplace $CompListIntTmp $elem $elem]
    DEBUG_MSG $DebugThisScript "replacing = $CompListIntTmp $elem"

}

set CompListInt $CompListIntTmp

DEBUG_MSG $DebugThisScript "CompListInt = $CompListInt"

}

proc ::LiberoUtils::GenerateTclTestbench { iCfgDataArray iResourceDir iBuildDir iTopLevel} {
# ######################TOFIX : THIS FUNCTION TO BE REVIEWED AND TESTED ##################
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iCfgDataArray CfgDataArrayInt

set this_proc_name [lindex [info level 0] 0]
set script_path [ file dirname [ file normalize [ info script ] ] ]

set checkelement1 [array names CfgDataArrayInt TbScript ]
if {${checkelement1} != ""} {

    if {${CfgDataArrayInt(TbScript)} != ""} {
        set fname $iResourceDir/$CfgDataArrayInt(TbScript)

        source $fname
        set tbname ""
        ::LiberoUtils::FindTbName $fname tbname

        generate_component -component_name ${tbname} -recursive 0


        set ioCompList {}
        ::LiberoUtils::FindTbComponents ioCompList $iBuildDir

        set CompDir "$iBuildDir/component/work/$tbname"
        if {[file isdirectory $CompDir]} {
            if {[file exists $CompDir/$tbname.v]} {
                lappend ioCompList $CompDir/$tbname.v
            } elseif {[file exists $CompDir/$tbname.vhd] } {
                lappend ioCompList $CompDir/$tbname.vhd
            } elseif {[file exists $CompDir/$tbname.sv ]} {
                lappend ioCompList $CompDir/$tbname.sv
            } else {
                error "test bench file not found"
            }

        } else {
            error "Missing component/$tbname"
        }
        foreach element $ioCompList {
            lappend filelist " -file $element "
        }

        #todo generalize library name
        set TopPlusLib [join [list $iTopLevel :: work] ""]

        set filelist2 [join $filelist ""]

        set organize_string_pre "organize_tool_files -tool {SIM_PRESYNTH} $filelist2 -module $TopPlusLib -input_type {stimulus} "
        set organize_string_post "organize_tool_files -tool {SIM_POSTSYNTH} $filelist2 -module $TopPlusLib -input_type {stimulus} "

        DEBUG_MSG $DebugThisScript "organize_string_pre = $organize_string_pre"
        DEBUG_MSG $DebugThisScript "organize_string_post = $organize_string_post"

        eval $organize_string_pre
        eval $organize_string_post
    }
} else {
    set info_line_num [lindex [info frame 0] 3]
    puts "Info: No Tcl Testbenchfound in $script_path/LiberoUtils.tcl $this_proc_name @line$info_line_num"
}


}

proc ::LiberoUtils::GenerateSimTestbench { iCfgDataArray iResourceDir iBuildDir iTopLevel} {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iCfgDataArray CfgDataArrayInt

set this_proc_name [lindex [info level 0] 0]
set script_path [ file dirname [ file normalize [ info script ] ] ]

set checkelement1 [array names CfgDataArrayInt TbFiles ]
set checkelement2 [array names CfgDataArrayInt TbFiles0 ]


#if we have one or more field (need to differentiate cases because fields are renamed
# by appending index by config parser
if {${checkelement1} != "" || ${checkelement2} != ""} {

    if {[ llength [array names CfgDataArrayInt TbFiles] ] == 1 && ${CfgDataArrayInt(TbFiles)} != ""} {

        DEBUG_MSG $DebugThisScript "bb"
        set Find_extension [split $CfgDataArrayInt(TbFiles) .]
        set file_ext [lindex $Find_extension end]

        if {${file_ext}=="v" || ${file_ext}=="sv" || ${file_ext}=="hdl" || ${file_ext}=="vhd"} {

            set err_line_num [lindex [info frame 0] 3]
            error "\n We should not fall into this branch, you are adding a hdl source code as simulation file \n
Please check $script_path/LiberoUtils.tcl $this_proc_name @line$err_line_num \n"

        } else {

            import_files \
            -convert_EDN_to_HDL 0 \
            -library {work} \
            -simulation $iResourceDir/simulation/$CfgDataArrayInt(TbFiles)

        }

    } elseif {[ llength [array names CfgDataArrayInt TbFiles0] ] == 1 && ${CfgDataArrayInt(TbFiles_length)} > 1} {

        set looplen $CfgDataArrayInt(TbFiles_length)
        set imp_list {}
        for {set i 0} {$i < $looplen} {incr i} {
            set Find_extension [split $CfgDataArrayInt(TbFiles$i) .]
            set file_ext [lindex $Find_extension end]
            if {${file_ext}=="v" || ${file_ext}=="sv" || ${file_ext}=="hdl" || ${file_ext}=="vhd"} {
                set err_line_num [lindex [info frame 0] 3]
                error "\n We should not fall into this branch, you are adding a hdl source code as simulation file \n
Please check $script_path/LiberoUtils.tcl $this_proc_name @line$err_line_num \n"
            } else {
                lappend imp_list " -simulation $iResourceDir/simulation/$CfgDataArrayInt(TbFiles$i)"
            }
        }
        set imp_list2 [join $imp_list ""]
        set imp_string "import_files -convert_EDN_to_HDL 0 -library {work} $imp_list2 "
        DEBUG_MSG $DebugThisScript "$imp_string"
        eval $imp_string
    }
} else {
    set info_line_num [lindex [info frame 0] 3]
    puts "Info: No TbFiles specified in configuration $this_proc_name @line$info_line_num"
}
}

proc ::LiberoUtils::GenerateStimuliTestbench { iCfgDataArray iResourceDir iBuildDir iTopLevel} {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iCfgDataArray CfgDataArrayInt

set this_proc_name [lindex [info level 0] 0]
set script_path [ file dirname [ file normalize [ info script ] ] ]

set BuildStimuliDir "$iBuildDir/stimulus"
set ResourceStimuliDir "$iResourceDir/stimulus"

set checkelement1 [array names CfgDataArrayInt TbStimuli ]
set checkelement2 [array names CfgDataArrayInt TbStimuli0 ]

DEBUG_MSG $DebugThisScript "check stimuli element $checkelement1"

#if we have one or more field (need to differentiate cases because fields are renamed
# by appending index by config parser
if {${checkelement1} != "" || ${checkelement2} != ""} {
#IF we have any 1 stimulus we import it and organize simulation files
    if {[ llength [array names CfgDataArrayInt TbStimuli] ] == 1 && ${CfgDataArrayInt(TbStimuli)} != ""} {


        set TopPlusLib [join [list $iTopLevel :: work] ""]

        set Find_extension [split $CfgDataArrayInt(TbStimuli) .]

        set file_ext [lindex $Find_extension 1]

        if {${file_ext}=="v" || ${file_ext}=="sv" || ${file_ext}=="hdl"} {

            import_files \
            -convert_EDN_to_HDL 0 \
            -library {work} \
            -stimulus $ResourceStimuliDir/$CfgDataArrayInt(TbStimuli)

        } else {

            set err_line_num [lindex [info frame 0] 3]
            error "\n We should not fall into this branch, you are adding a not hdl source code as stimulus \n
Please check $script_path/LiberoUtils.tcl $this_proc_name @line$err_line_num\n"

        }

        try {
            organize_tool_files \
            -tool {SIM_PRESYNTH} \
            -file $BuildStimuliDir/$CfgDataArrayInt(TbStimuliPassed) \
            -module $TopPlusLib \
            -input_type {stimulus}
        } on error {result options} {
            set err_line_num [lindex [info frame 0] 3]
            error "\n $result \n
Please check $script_path/LiberoUtils.tcl $this_proc_name @line$err_line_num \n"
        }

        organize_tool_files \
        -tool {SIM_POSTSYNTH} \
        -file $BuildStimuliDir/$CfgDataArrayInt(TbStimuliPassed) \
        -module $TopPlusLib \
        -input_type {stimulus}

    } elseif {[ llength [array names CfgDataArrayInt TbStimuli0 ] ] == 1 && ${CfgDataArrayInt(TbStimuli_length)}>1} {

        set looplen $CfgDataArrayInt(TbStimuli_length)
        set imp_list {}
        set org_list {}
        DEBUG_MSG $DebugThisScript "$looplen"
        for {set i 0} {$i < $looplen} {incr i} {
            set Find_extension [split $CfgDataArrayInt(TbStimuli$i) .]
            set file_ext [lindex $Find_extension 1]
            DEBUG_MSG $DebugThisScript "$file_ext"
            if {${file_ext}=="v" || ${file_ext}=="sv" || ${file_ext}=="hdl" || ${file_ext}=="vhd" || ${file_ext}=="svp"} {
                lappend imp_list " -stimulus $ResourceStimuliDir/$CfgDataArrayInt(TbStimuli$i)"
            } else {
                set err_line_num [lindex [info frame 0] 3]
                error "\n We should not fall into this branch, you are adding a not hdl source code as stimulus \n
Please check $script_path/LiberoUtils.tcl $this_proc_name @line$err_line_num loopIndex$i \n"
            }


            if {[ llength [array names CfgDataArrayInt TbStimuliPassed$i] ] == 1} {
                lappend org_list " -file $BuildStimuliDir/$CfgDataArrayInt(TbStimuliPassed$i)"
            }

        }
        #if it is only one there is no appended index
        if {[ llength [array names CfgDataArrayInt TbStimuliPassed] ] == 1} {
            lappend org_list " -file $BuildStimuliDir/$CfgDataArrayInt(TbStimuliPassed)"
        }

        set imp_list2 [join $imp_list ""]
        set org_list2 [join $org_list ""]

        set TopPlusLib [join [list $iTopLevel :: work] ""]

        set imp_string "import_files -convert_EDN_to_HDL 0 -library {work} $imp_list2 "
        set org_string "organize_tool_files -tool {SIM_PRESYNTH} $org_list2 -module $TopPlusLib -input_type {stimulus}"
        set org_string2 "organize_tool_files -tool {SIM_POSTSYNTH} $org_list2 -module $TopPlusLib -input_type {stimulus}"

        DEBUG_MSG $DebugThisScript "$imp_string"
        DEBUG_MSG $DebugThisScript "$org_string"
        DEBUG_MSG $DebugThisScript "$org_string2"

        eval $imp_string
        eval $org_string
        eval $org_string2

    } else {
        set info_line_num [lindex [info frame 0] 3]
        puts "Info: No stimuli  found in $script_path/LiberoUtils.tcl $this_proc_name @line$info_line_num"
    }

} else {
    set info_line_num [lindex [info frame 0] 3]
    puts "Info: No TbStimuli specified in configuration $this_proc_name @line$info_line_num"
}


}

proc ::LiberoUtils::GenerateModelsimOptions { iCfgDataArray iResourceDir iBuildDir iTopLevel} {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iCfgDataArray CfgDataArrayInt

set BuildSimDir "$iBuildDir/simulation"

set mod_opt {}

if {[info exists CfgDataArrayInt(TbCustomDo)] && ${CfgDataArrayInt(TbCustomDo)} != ""} {
    lappend mod_opt " -use_automatic_do_file 0"
    lappend mod_opt " -user_do_file $BuildSimDir/$CfgDataArrayInt(TbCustomDo)"
} else {
    lappend mod_opt " -use_automatic_do_file 1"
}

if {[info exists CfgDataArrayInt(TbIncludeDo)] && ${CfgDataArrayInt(TbIncludeDo)} != ""} {
    lappend mod_opt " -include_do_file TRUE"
    lappend mod_opt " -included_do_file $BuildSimDir/$CfgDataArrayInt(TbIncludeDo)"
} else {
    lappend mod_opt " -include_do_file FALSE"
}

if {[info exists CfgDataArrayInt(TbModuleName)] && ${CfgDataArrayInt(TbModuleName)} != ""} {
    lappend mod_opt " -tb_module_name $CfgDataArrayInt(TbModuleName)"
}

if {[info exists CfgDataArrayInt(TbLogAll)] && ${CfgDataArrayInt(TbLogAll)} != ""} {
    lappend mod_opt " -log_all_signals $CfgDataArrayInt(TbLogAll)"
}

if {[info exists CfgDataArrayInt(TbTimeUnit)] && ${CfgDataArrayInt(TbTimeUnit)} != ""} {
    lappend mod_opt " -timeunit $CfgDataArrayInt(TbTimeUnit)"
}

if {[info exists CfgDataArrayInt(TbTimeUnitBase)] && ${CfgDataArrayInt(TbTimeUnitBase)} != ""} {
    lappend mod_opt " -timeunit_base $CfgDataArrayInt(TbTimeUnitBase)"
}

if {[info exists CfgDataArrayInt(TbPrecision)] && ${CfgDataArrayInt(TbPrecision)} != ""} {
    lappend mod_opt " -precision $CfgDataArrayInt(TbPrecision)"
}

if {[info exists CfgDataArrayInt(TbPrecisionBase)] && ${CfgDataArrayInt(TbPrecisionBase)} != ""} {
    lappend mod_opt " -precision_base $CfgDataArrayInt(TbPrecisionBase)"
}

if {[info exists CfgDataArrayInt(TbSimRuntime)] && ${CfgDataArrayInt(TbSimRuntime)} != ""} {
    lappend mod_opt " -sim_runtime $CfgDataArrayInt(TbSimRuntime)"
}

if {[llength $mod_opt]} {
    set mod_opt2 [join $mod_opt ""]
    set modstr "set_modelsim_options $mod_opt2"
    DEBUG_MSG $DebugThisScript "modelsim options $modstr"
    eval $modstr
}

}

proc ::LiberoUtils::ConfigTool { iCfgDataArray iTOOLName} {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iCfgDataArray CfgDataArrayInt

DEBUG_MSG $DebugThisScript "tool name $iTOOLName"

if {${iTOOLName}=="PLACEROUTE"} {

    if {[ llength [array names CfgDataArrayInt Pr_PowDriven] ] == 1 && ${CfgDataArrayInt(Pr_PowDriven)} != ""} {
        configure_tool -name $iTOOLName -params "PDPR:$CfgDataArrayInt(Pr_PowDriven)"
    }
    if {[ llength [array names CfgDataArrayInt Pr_TimingDriven] ] == 1 && ${CfgDataArrayInt(Pr_TimingDriven)} != ""} {
        configure_tool -name $iTOOLName -params "TDPR:$CfgDataArrayInt(Pr_TimingDriven)"
    }
    if {[ llength [array names CfgDataArrayInt Pr_IORegComb] ] == 1 && ${CfgDataArrayInt(Pr_IORegComb)} != ""} {
        configure_tool -name $iTOOLName -params "IOREG_COMBINING:$CfgDataArrayInt(Pr_IORegComb)"
    }
    if {[ llength [array names CfgDataArrayInt Pr_GlobPinDem] ] == 1 && ${CfgDataArrayInt(Pr_GlobPinDem)} != ""} {
        configure_tool -name $iTOOLName -params "GB_DEMOTION:$CfgDataArrayInt(Pr_GlobPinDem)"
    }
    if {[ llength [array names CfgDataArrayInt Pr_DriverRepl] ] == 1 && ${CfgDataArrayInt(Pr_DriverRepl)} != ""} {
        configure_tool -name $iTOOLName -params "REPLICATION:$CfgDataArrayInt(Pr_DriverRepl)"
    }
    if {[ llength [array names CfgDataArrayInt Pr_HighEffLay] ] == 1 && ${CfgDataArrayInt(Pr_HighEffLay)} != ""} {
        configure_tool -name $iTOOLName -params "EFFORT_LEVEL:$CfgDataArrayInt(Pr_HighEffLay)"
    }
    if {[ llength [array names CfgDataArrayInt Pr_RepMinDel] ] == 1 && ${CfgDataArrayInt(Pr_RepMinDel)} != ""} {
        configure_tool -name $iTOOLName -params "REPAIR_MIN_DELAY:$CfgDataArrayInt(Pr_RepMinDel)"
    }

}
if {${iTOOLName}=="SYNTHESIZE"} {

    if {[ llength [array names CfgDataArrayInt Sy_ActiveImplName] ] == 1 && ${CfgDataArrayInt(Sy_ActiveImplName)} != ""} {
        configure_tool -name $iTOOLName -params "ACTIVE_IMPLEMENTATION:$CfgDataArrayInt(Sy_ActiveImplName)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_AutoCompilePoint] ] == 1 && ${CfgDataArrayInt(Sy_AutoCompilePoint)} != ""} {
        configure_tool -name $iTOOLName -params "AUTO_COMPILE_POINT:$CfgDataArrayInt(Sy_AutoCompilePoint)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_BlockMode] ] == 1 && ${CfgDataArrayInt(Sy_BlockMode)} != ""} {
        configure_tool -name $iTOOLName -params "BLOCK_MODE:$CfgDataArrayInt(Sy_BlockMode)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_CdcMinReg] ] == 1 && ${CfgDataArrayInt(Sy_CdcMinReg)} != ""} {
        configure_tool -name $iTOOLName -params "CDC_MIN_NUM_SYNC_REGS:$CfgDataArrayInt(Sy_CdcMinReg)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_CdcReport] ] == 1 && ${CfgDataArrayInt(Sy_CdcReport)} != ""} {
        configure_tool -name $iTOOLName -params "CDC_REPORT:$CfgDataArrayInt(Sy_CdcReport)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_ClkAsync] ] == 1 && ${CfgDataArrayInt(Sy_ClkAsync)} != ""} {
        configure_tool -name $iTOOLName -params "CLOCK_ASYNC:$CfgDataArrayInt(Sy_ClkAsync)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_ClkData] ] == 1 && ${CfgDataArrayInt(Sy_ClkData)} != ""} {
        configure_tool -name $iTOOLName -params "CLOCK_DATA:$CfgDataArrayInt(Sy_ClkData)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_ClkGateEnable] ] == 1 && ${CfgDataArrayInt(Sy_ClkGateEnable)} != ""} {
        configure_tool -name $iTOOLName -params "CLOCK_GATE_ENABLE:$CfgDataArrayInt(Sy_ClkGateEnable)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_ClkGateEnableThreshGlob] ] == 1 && ${CfgDataArrayInt(Sy_ClkGateEnableThreshGlob)} != ""} {
        configure_tool -name $iTOOLName -params "CLOCK_GATE_ENABLE_THRESHOLD_GLOBAL:$CfgDataArrayInt(Sy_ClkGateEnableThreshGlob)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_ClkGateEnableThreshRow] ] == 1 && ${CfgDataArrayInt(Sy_ClkGateEnableThreshRow)} != ""} {
        configure_tool -name $iTOOLName -params "CLOCK_GATE_ENABLE_THRESHOLD_ROW:$CfgDataArrayInt(Sy_ClkGateEnableThreshRow)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_ClkGlob] ] == 1 && ${CfgDataArrayInt(Sy_ClkGlob)} != ""} {
        configure_tool -name $iTOOLName -params "CLOCK_GLOBAL:$CfgDataArrayInt(Sy_ClkGlob)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_GbCount] ] == 1 && ${CfgDataArrayInt(Sy_GbCount)} != ""} {
        configure_tool -name $iTOOLName -params "PA4_GB_COUNT:$CfgDataArrayInt(Sy_GbCount)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_GbMaxRclkintInsertion] ] == 1 && ${CfgDataArrayInt(Sy_GbMaxRclkintInsertion)} != ""} {
        configure_tool -name $iTOOLName -params "PA4_GB_MAX_RCLKINT_INSERTION:$CfgDataArrayInt(Sy_GbMaxRclkintInsertion)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_MinFanoutToUseRclkint] ] == 1 && ${CfgDataArrayInt(Sy_MinFanoutToUseRclkint)} != ""} {
        configure_tool -name $iTOOLName -params "PA4_GB_MIN_GB_FANOUT_TO_USE_RCLKINT:$CfgDataArrayInt(Sy_MinFanoutToUseRclkint)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_RamOptimizedForPow] ] == 1 && ${CfgDataArrayInt(Sy_RamOptimizedForPow)} != ""} {
        configure_tool -name $iTOOLName -params "RAM_OPTIMIZED_FOR_POWER:$CfgDataArrayInt(Sy_RamOptimizedForPow)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_Retiming] ] == 1 && ${CfgDataArrayInt(Sy_Retiming)} != ""} {
        configure_tool -name $iTOOLName -params "RETIMING:$CfgDataArrayInt(Sy_Retiming)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_RomToLogic] ] == 1 && ${CfgDataArrayInt(Sy_RomToLogic)} != ""} {
        configure_tool -name $iTOOLName -params "ROM_TO_LOGIC:$CfgDataArrayInt(Sy_RomToLogic)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_SeqShiftToUram] ] == 1 && ${CfgDataArrayInt(Sy_SeqShiftToUram)} != ""} {
        configure_tool -name $iTOOLName -params "SEQSHIFT_TO_URAM:$CfgDataArrayInt(Sy_SeqShiftToUram)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_SynplifyOptions] ] == 1 && ${CfgDataArrayInt(Sy_SynplifyOptions)} != ""} {
        configure_tool -name $iTOOLName -params "SYNPLIFY_OPTIONS:$CfgDataArrayInt(Sy_SynplifyOptions)"
    }
    if {[ llength [array names CfgDataArrayInt Sy_SynplifyTclFile] ] == 1 && ${CfgDataArrayInt(Sy_SynplifyTclFile)} != ""} {
        configure_tool -name $iTOOLName -params "SYNPLIFY_TCL_FILE:$CfgDataArrayInt(Sy_SynplifyTclFile)"
    }

}
if {${iTOOLName}=="VERIFYTIMING"} {

    if {[ llength [array names CfgDataArrayInt Vt_ConstrCov] ] == 1 && ${CfgDataArrayInt(Vt_ConstrCov)} != ""} {
        configure_tool -name $iTOOLName -params "CONSTRAINTS_COVERAGE:$CfgDataArrayInt(Vt_ConstrCov)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_Format] ] == 1 && ${CfgDataArrayInt(Vt_Format)} != ""} {
        configure_tool -name $iTOOLName -params "FORMAT:$CfgDataArrayInt(Vt_Format)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxExpPathTiming] ] == 1 && ${CfgDataArrayInt(Vt_MaxExpPathTiming)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_EXPANDED_PATHS_TIMING:$CfgDataArrayInt(Vt_MaxExpPathTiming)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxExpPathTimingViolations] ] == 1 && ${CfgDataArrayInt(Vt_MaxExpPathTimingViolations)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_EXPANDED_PATHS_VIOLATION:$CfgDataArrayInt(Vt_MaxExpPathTimingViolations)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxParallelPathTiming] ] == 1 && ${CfgDataArrayInt(Vt_MaxParallelPathTiming)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_PARALLEL_PATHS_TIMING:$CfgDataArrayInt(Vt_MaxParallelPathTiming)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxParallelPathTimingViolations] ] == 1 && ${CfgDataArrayInt(Vt_MaxParallelPathTimingViolations)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_PARALLEL_PATHS_VIOLATION:$CfgDataArrayInt(Vt_MaxParallelPathTimingViolations)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxPathsInteractiveReports] ] == 1 && ${CfgDataArrayInt(Vt_MaxPathsInteractiveReports)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_PATHS_INTERACTIVE_REPORT:$CfgDataArrayInt(Vt_MaxPathsInteractiveReports)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxPathsTiming] ] == 1 && ${CfgDataArrayInt(Vt_MaxPathsTiming)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_PATHS_TIMING:$CfgDataArrayInt(Vt_MaxPathsTiming)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxPathsViolation] ] == 1 && ${CfgDataArrayInt(Vt_MaxPathsViolation)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_PATHS_VIOLATION:$CfgDataArrayInt(Vt_MaxPathsViolation)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxTimingFastHvLt] ] == 1 && ${CfgDataArrayInt(Vt_MaxTimingFastHvLt)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_TIMING_FAST_HV_LT:$CfgDataArrayInt(Vt_MaxTimingFastHvLt)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxTimingMultiCorner] ] == 1 && ${CfgDataArrayInt(Vt_MaxTimingMultiCorner)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_TIMING_MULTI_CORNER:$CfgDataArrayInt(Vt_MaxTimingMultiCorner)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxTimingSlowLvHt] ] == 1 && ${CfgDataArrayInt(Vt_MaxTimingSlowLvHt)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_TIMING_SLOW_LV_HT:$CfgDataArrayInt(Vt_MaxTimingSlowLvHt)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxTimingSlowLvLt] ] == 1 && ${CfgDataArrayInt(Vt_MaxTimingSlowLvLt)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_TIMING_SLOW_LV_LT:$CfgDataArrayInt(Vt_MaxTimingSlowLvLt)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxTimingViolationFastHvLt] ] == 1 && ${CfgDataArrayInt(Vt_MaxTimingViolationFastHvLt)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_TIMING_VIOLATIONS_FAST_HV_LT:$CfgDataArrayInt(Vt_MaxTimingViolationFastHvLt)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxTimingViolationMultiCorner] ] == 1 && ${CfgDataArrayInt(Vt_MaxTimingViolationMultiCorner)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_TIMING_VIOLATIONS_MULTI_CORNER:$CfgDataArrayInt(Vt_MaxTimingViolationMultiCorner)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxTimingViolationSlowLvHt] ] == 1 && ${CfgDataArrayInt(Vt_MaxTimingViolationSlowLvHt)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_TIMING_VIOLATIONS_SLOW_LV_HT:$CfgDataArrayInt(Vt_MaxTimingViolationSlowLvHt)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MaxTimingViolationSlowLvLt] ] == 1 && ${CfgDataArrayInt(Vt_MaxTimingViolationSlowLvLt)} != ""} {
        configure_tool -name $iTOOLName -params "MAX_TIMING_VIOLATIONS_SLOW_LV_LT:$CfgDataArrayInt(Vt_MaxTimingViolationSlowLvLt)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MinTimingFastHvLt] ] == 1 && ${CfgDataArrayInt(Vt_MinTimingFastHvLt)} != ""} {
        configure_tool -name $iTOOLName -params "MIN_TIMING_FAST_HV_LT:$CfgDataArrayInt(Vt_MinTimingFastHvLt)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MinTimingMultiCorner] ] == 1 && ${CfgDataArrayInt(Vt_MinTimingMultiCorner)} != ""} {
        configure_tool -name $iTOOLName -params "MIN_TIMING_MULTI_CORNER:$CfgDataArrayInt(Vt_MinTimingMultiCorner)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MinTimingSlowLvHt] ] == 1 && ${CfgDataArrayInt(Vt_MinTimingSlowLvHt)} != ""} {
        configure_tool -name $iTOOLName -params "MIN_TIMING_SLOW_LV_HT:$CfgDataArrayInt(Vt_MinTimingSlowLvHt)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MinTimingSlowLvLt] ] == 1 && ${CfgDataArrayInt(Vt_MinTimingSlowLvLt)} != ""} {
        configure_tool -name $iTOOLName -params "MIN_TIMING_SLOW_LV_LT:$CfgDataArrayInt(Vt_MinTimingSlowLvLt)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MinTimingViolationFastHvLt] ] == 1 && ${CfgDataArrayInt(Vt_MinTimingViolationFastHvLt)} != ""} {
        configure_tool -name $iTOOLName -params "MIN_TIMING_VIOLATIONS_FAST_HV_LT:$CfgDataArrayInt(Vt_MinTimingViolationFastHvLt)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MinTimingViolationMultiCorner] ] == 1 && ${CfgDataArrayInt(Vt_MinTimingViolationMultiCorner)} != ""} {
        configure_tool -name $iTOOLName -params "MIN_TIMING_VIOLATIONS_MULTI_CORNER:$CfgDataArrayInt(Vt_MinTimingViolationMultiCorner)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MinTimingViolationSlowLvHt] ] == 1 && ${CfgDataArrayInt(Vt_MinTimingViolationSlowLvHt)} != ""} {
        configure_tool -name $iTOOLName -params "MIN_TIMING_VIOLATIONS_SLOW_LV_HT:$CfgDataArrayInt(Vt_MinTimingViolationSlowLvHt)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_MinTimingViolationSlowLvLt] ] == 1 && ${CfgDataArrayInt(Vt_MinTimingViolationSlowLvLt)} != ""} {
        configure_tool -name $iTOOLName -params "MIN_TIMING_VIOLATIONS_SLOW_LV_LT:$CfgDataArrayInt(Vt_MinTimingViolationSlowLvLt)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_SlackThreshViolation] ] == 1 && ${CfgDataArrayInt(Vt_SlackThreshViolation)} != ""} {
        configure_tool -name $iTOOLName -params "SLACK_THRESHOLD_VIOLATION:$CfgDataArrayInt(Vt_SlackThreshViolation)"
    }
    if {[ llength [array names CfgDataArrayInt Vt_SmartInteractive] ] == 1 && ${CfgDataArrayInt(Vt_SmartInteractive)} != ""} {
        configure_tool -name $iTOOLName -params "SMART_INTERACTIVE:$CfgDataArrayInt(Vt_SmartInteractive)"
    }

}

}

proc ::LiberoUtils::RunTool { iCfgDataArray iTOOLName} {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iCfgDataArray CfgDataArrayInt

#if we have one only tool

set checkelement1 [array names CfgDataArrayInt FlowCommands ]
set checkelement2 [array names CfgDataArrayInt FlowCommands0 ]


if {${checkelement1} != "" || ${checkelement2} != ""} {

    if {[ llength [array names CfgDataArrayInt FlowCommands] ] == 1 && ${CfgDataArrayInt(FlowCommands)} != ""} {
        if {${CfgDataArrayInt(FlowCommands)}==$iTOOLName} {
            run_tool -name $iTOOLName
        }
    #if we have more tools
    } elseif {[ llength [array names CfgDataArrayInt FlowCommands0] ] == 1 && ${CfgDataArrayInt(FlowCommands_length)}>1} {

        set looplen $CfgDataArrayInt(FlowCommands_length)

        for {set i 0} {$i < $looplen} {incr i} {

            if {${CfgDataArrayInt(FlowCommands$i)}==$iTOOLName} {
                run_tool -name $iTOOLName
            }
        }

    }

}


}

proc ::LiberoUtils::ImportMss { iCfgDataArray iResourceDir iMssCfgExe} {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iCfgDataArray CfgDataArrayInt

set this_proc_name [lindex [info level 0] 0]
set script_path [ file dirname [ file normalize [ info script ] ] ]

set MssResDir "$iResourceDir/MSS"

set MssFileList [glob -nocomplain -dir $MssResDir *]

set checkelement1 [array names CfgDataArrayInt Mss ]

set normexepath [file join $iMssCfgExe]

if {${checkelement1} != ""} {

    if {[ llength [array names CfgDataArrayInt Mss] ] == 1 && ${CfgDataArrayInt(Mss)} != ""} {

        if {[llength $MssFileList] > 0} {

            exec $normexepath -GENERATE -CONFIGURATION_FILE:$MssResDir/$CfgDataArrayInt(Mss).cfg -OUTPUT_DIR:$MssResDir
            DEBUG_MSG $DebugThisScript "exec $normexepath -GENERATE -CONFIGURATION_FILE:$MssResDir/$CfgDataArrayInt(Mss).cfg -OUTPUT_DIR:$MssResDir"
            DEBUG_MSG $DebugThisScript "import_mss_component -file $MssResDir/$CfgDataArrayInt(Mss).cxz"
            import_mss_component -file "$MssResDir/$CfgDataArrayInt(Mss).cxz"

        } else {
            set err_line_num [lindex [info frame 0] 3]
            error "\n Mss Folder Empty  \n
Please check $script_path/LiberoUtils.tcl $this_proc_name @line$err_line_num \n"
        }

    }

}


}

proc stuck_on_gitadd { iFile iIteration} {

global DebugThisScript
::LiberoUtils::DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"

    set ntries [expr $iIteration-1]
    if {$ntries==1} {
        puts "Warning: Git operation timeout" ;
    } elseif {[file exists $iFile]} {
        puts "Info: Git operation completed ntries=$ntries" ;
    } else {
        after 3000 stuck_on_gitadd $iFile $ntries;
    }

}

proc get_changelog_last_version {iChangeLog ioVer} {

global DebugThisScript
::LiberoUtils::DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


set max_char_lim 1048576
upvar 1 $ioVer ioVerInt

set fd [open $iChangeLog r]
set filecontent [read $fd $max_char_lim]
catch {close $fd}

set matchlis [regexp -all -inline -- {\#\#\ ([0-9]{4}\.[0-9]{2})} "$filecontent" ]
puts "Info: changelog list = $matchlis"

#take last version
set ioVerInt [lindex $matchlis 1]

}

proc ::LiberoUtils::PullHssSubtree {iCfgDataArray iMainScriptFolder iResourceDir} {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iCfgDataArray CfgDataArrayInt

set checkelement1 [array names CfgDataArrayInt HssTag ]

DEBUG_MSG $DebugThisScript "Info: Pulling HSS Sub Tree check=$checkelement1"

if {${checkelement1} != ""} {

    if {[ llength [array names CfgDataArrayInt HssTag] ] == 1 && ${CfgDataArrayInt(HssTag)} != ""} {

        DEBUG_MSG $DebugThisScript "Pulling subtree"

        cd $iResourceDir/..

        set hss_relpath ./src/softconsole/hss
        set githss_relpath src/softconsole/hss
        set readmepath $hss_relpath/README.md
        set changelogpath $hss_relpath/CHANGELOG.md

        set HssVersion ""

        DEBUG_MSG $DebugThisScript "check hss version existence"
        if {![file exists $readmepath]} {

            DEBUG_MSG $DebugThisScript "catch {exec -ignorestderr -- git subtree add --prefix=src/softconsole/hss https://github.com/polarfire-soc/hart-software-services.git tags/$CfgDataArrayInt(HssTag) --squash} results options"
            if {[catch {exec -ignorestderr -- git subtree add --prefix=src/softconsole/hss https://github.com/polarfire-soc/hart-software-services.git tags/$CfgDataArrayInt(HssTag) --squash} results options]} {
                set details [dict get $options -errorcode]
                DEBUG_MSG $DebugThisScript "Info: Error detail $details"
                cd $iMainScriptFolder
                error "git subtree not added, probably the working copy status is not clean"
            }

        } else {

            DEBUG_MSG $DebugThisScript "checking hss version available in the tree  "
            get_changelog_last_version $changelogpath HssVersion
            if {"v$HssVersion"==$CfgDataArrayInt(HssTag)} {

                DEBUG_MSG $DebugThisScript "Info : Hss subtree , version $HssVersion already added"
            } else {
                #THIS WAY WE TRY TO MERGE A DIFFERENT HSS VERSION
                if {0} {
                    DEBUG_MSG $DebugThisScript "Merging HSS"
                    if {[catch {exec -ignorestderr -- git subtree pull --prefix=src/softconsole/hss https://github.com/polarfire-soc/hart-software-services.git tags/$CfgDataArrayInt(HssTag) --squash} results options]} {
                        set details [dict get $options -errorcode]
                        DEBUG_MSG $DebugThisScript "Info: Error detail $details"
                        DEBUG_MSG $DebugThisScript "git subtree not pulled, probably the working copy status is not clean"
                        cd $iMainScriptFolder
                        error "git subtree not pulled, probably the working copy status is not clean"
                    }
                    DEBUG_MSG $DebugThisScript "Committing after having tried to merge a new hss tag in the subtree"
                    set comstr "git commit -m \" Merging new $CfgDataArrayInt(HssTag) tag into v$HssVersion tag \" "
                    if {[catch {exec $comstr} results options]} {
                        set details [dict get $options -errorcode]
                        DEBUG_MSG $DebugThisScript "Info:   Error in committing merge...detail $details"
                        DEBUG_MSG $DebugThisScript "git subtree merge commit message failed"
                        cd $iMainScriptFolder
                        error "git subtree merge commit message failed"
                    }
                } else {
                    DEBUG_MSG $DebugThisScript "Deleting and re-adding HSS"
                    #THIS WAY WE DELETE THE VERSION, REMOVE FROM GIT, CLEAN THE STATUS BY COMMITTING AND THEN WE ADD NEW HSS
                    file delete -force $hss_relpath
                    set rmstr "-ignorestderr -- git rm -r $githss_relpath"
                    DEBUG_MSG $DebugThisScript "$rmstr"
                    if {[catch "exec $rmstr" results options]} {
                        set details [dict get $options -errorcode]
                        set infos [dict get $options -errorinfo]
                        DEBUG_MSG $DebugThisScript "Info: Error detail $details $infos"
                        DEBUG_MSG $DebugThisScript "git rm $githss_relpath not worked out"
                        cd $iMainScriptFolder
                        error "git rm not worked out"
                    }
                    DEBUG_MSG $DebugThisScript "Git removed  HSS"
                    set commstr "-ignorestderr -- git commit -m \" Removed  old  v$HssVersion  \" "
                    if {[catch "exec $commstr" results options]} {
                        set details [dict get $options -errorcode]
                        set infos [dict get $options -errorinfo]
                        DEBUG_MSG $DebugThisScript "Info: Error detail $details $infos"
                        DEBUG_MSG $DebugThisScript "Error in committing hss removal"
                        cd $iMainScriptFolder
                        error "git commit not worked out"
                    }
                    set addstr "-ignorestderr -- git subtree add --prefix=$githss_relpath https://github.com/polarfire-soc/hart-software-services.git tags/$CfgDataArrayInt(HssTag) --squash"
                    DEBUG_MSG $DebugThisScript "Git committed HSS removal"
                    if {[catch "exec $addstr" results options]} {
                        set details [dict get $options -errorcode]
                        set infos [dict get $options -errorinfo]
                        DEBUG_MSG $DebugThisScript "Info: Error detail $details $infos"
                        cd $iMainScriptFolder
                        error "git subtree not added, probably the working copy status is not clean"
                    }
                    DEBUG_MSG $DebugThisScript "Git HSS re-added"
                }

            }

        }

        stuck_on_gitadd $readmepath 5
        DEBUG_MSG $DebugThisScript "Waiting for pull operation to finish"
        cd $iMainScriptFolder

    } else {

        DEBUG_MSG $DebugThisScript "Tag available but length=[ llength [array names CfgDataArrayInt HssTag] ] looks longer than 1 or empty value"

    }

} else {

    DEBUG_MSG $DebugThisScript "No HSS to pull"

}

}

proc ::LiberoUtils::CheckVault { iCfgDataArray iDefaultVault } {
global DebugThisScript
DEBUG_MSG $DebugThisScript "Entering [dict get [info frame [info frame]] proc]"


upvar 1 $iCfgDataArray CfgDataArrayInt

DEBUG_MSG $DebugThisScript "INFO : Vault Location $CfgDataArrayInt(VaultLocation)   Default $iDefaultVault"

set checkelement1 [array names CfgDataArrayInt VaultLocation ]

DEBUG_MSG $DebugThisScript "INFO : checkelement1 $checkelement1"

if {${checkelement1} != ""} {

    if {${CfgDataArrayInt(VaultLocation)} != "" && ${CfgDataArrayInt(VaultLocation)}!=$iDefaultVault} {
        change_vault_location -location $CfgDataArrayInt(VaultLocation)
    } else {
        DEBUG_MSG $DebugThisScript "INFO : Vault Location $CfgDataArrayInt(VaultLocation) same as Default $iDefaultVault"
    }

}


}

package provide LiberoUtils $LiberoUtils::version
package require Tcl 8.6