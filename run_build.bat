@echo off
setlocal EnableExtensions EnableDelayedExpansion
REM ============================================================================
REM run_build.bat — Turnkey Headless CLI Builder (Libero SoC + SoftConsole)
REM ============================================================================
REM Runs the entire FPGA + External-Repos + Headless SoftConsole compilation
REM from a standard Windows terminal without opening the Libero or SoftConsole GUI.
REM
REM Usage examples:
REM   scripts\run_build.bat                         (Full flow configured in src/BuildCfg.tcl)
REM   scripts\run_build.bat SKIP_BUILD SKIP_PROG    (Create project + ext_repos + build SoftConsole)
REM   scripts\run_build.bat ONLY_SC                 (Rebuild SoftConsole firmware headlessly only)
REM   scripts\run_build.bat SKIP_SC                 (Run Libero FPGA flow without SoftConsole)
REM ============================================================================

if /i "%~1"=="-h"     goto :show_help
if /i "%~1"=="--help" goto :show_help
if /i "%~1"=="/?"     goto :show_help

set "SCRIPTS_DIR=%~dp0"
if "!SCRIPTS_DIR:~-1!"=="\" set "SCRIPTS_DIR=!SCRIPTS_DIR:~0,-1!"
for %%R in ("!SCRIPTS_DIR!\..") do set "REPO_ROOT=%%~fR"

set "PROJECT_TCL=!SCRIPTS_DIR!\LiberoProject.tcl"
if not exist "!PROJECT_TCL!" (
    echo [ERROR] LiberoProject.tcl not found at "!PROJECT_TCL!".
    exit /b 1
)

REM 1. Locate libero.exe (LIBERO_EXE / LIBERO_BIN -> ACTEL_SW_DIR -> C:\Microchip\Libero_SoC_*)
set "RESOLVED_LIBERO="
if defined LIBERO_EXE if exist "!LIBERO_EXE!" set "RESOLVED_LIBERO=!LIBERO_EXE!"
if not defined RESOLVED_LIBERO if defined LIBERO_BIN if exist "!LIBERO_BIN!" set "RESOLVED_LIBERO=!LIBERO_BIN!"

if not defined RESOLVED_LIBERO if defined ACTEL_SW_DIR (
    if exist "!ACTEL_SW_DIR!\bin\libero.exe" set "RESOLVED_LIBERO=!ACTEL_SW_DIR!\bin\libero.exe"
    if not defined RESOLVED_LIBERO if exist "!ACTEL_SW_DIR!\Designer\bin\libero.exe" set "RESOLVED_LIBERO=!ACTEL_SW_DIR!\Designer\bin\libero.exe"
)

if not defined RESOLVED_LIBERO (
    for %%B in ("C:\Microchip" "C:\Microsemi") do (
        if exist "%%~B" (
            for /f "delims=" %%D in ('dir /b /ad /o-n "%%~B\Libero_SoC*" 2^>nul') do (
                if not defined RESOLVED_LIBERO if exist "%%~B\%%D\Libero_SoC\Designer\bin\libero.exe" (
                    set "RESOLVED_LIBERO=%%~B\%%D\Libero_SoC\Designer\bin\libero.exe"
                )
                if not defined RESOLVED_LIBERO if exist "%%~B\%%D\Designer\bin\libero.exe" (
                    set "RESOLVED_LIBERO=%%~B\%%D\Designer\bin\libero.exe"
                )
            )
        )
    )
)

if not defined RESOLVED_LIBERO (
    for /f "delims=" %%P in ('where libero.exe 2^>nul') do if not defined RESOLVED_LIBERO set "RESOLVED_LIBERO=%%P"
)

if not defined RESOLVED_LIBERO (
    echo [ERROR] Could not locate Microchip Libero SoC ^(libero.exe^).
    echo [TIP  ] Set LIBERO_EXE="C:\Microchip\Libero_SoC_2025.1\Libero_SoC\Designer\bin\libero.exe" and retry.
    exit /b 1
)

set "BATCH_LOG=!REPO_ROOT!\libero_cli_batch.log"
if exist "!BATCH_LOG!" del /f /q "!BATCH_LOG!" 2>nul

set "PROJECT_TCL_FWD=!PROJECT_TCL:\=/!"
set "BATCH_LOG_FWD=!BATCH_LOG:\=/!"
set "CLI_ARGS=%*"

echo ======================================================================
echo  Libero CLI   : !RESOLVED_LIBERO!
echo  Project Root : !REPO_ROOT!
echo  Entry Script : !PROJECT_TCL_FWD!
if defined CLI_ARGS (
    echo  Script Args  : !CLI_ARGS!
) else (
    echo  Script Args  : ^(none - executing full src/BuildCfg.tcl flow^)
)
echo  Batch Log    : !BATCH_LOG_FWD!
echo ======================================================================
echo [RUN ] Executing headless build ^(please wait^)...

pushd "!SCRIPTS_DIR!" || exit /b 1
if defined CLI_ARGS (
    start "" /wait "!RESOLVED_LIBERO!" "SCRIPT:!PROJECT_TCL_FWD!" "SCRIPT_ARGS:!CLI_ARGS!" "LOGFILE:!BATCH_LOG_FWD!"
) else (
    start "" /wait "!RESOLVED_LIBERO!" "SCRIPT:!PROJECT_TCL_FWD!" "LOGFILE:!BATCH_LOG_FWD!"
)
set "LIBERO_RC=!ERRORLEVEL!"
popd

if exist "!BATCH_LOG!" (
    echo.
    echo --- Build Summary ^(!BATCH_LOG!^) ---
    findstr /i /c:"[STAGE]" /c:"Error:" /c:"Verified SoftConsole output" /c:"Added external repo" /c:"External repo" "!BATCH_LOG!"
    echo ----------------------------------------------------------------------
)

if not "!LIBERO_RC!"=="0" (
    echo [FAIL] Headless build failed with exit code !LIBERO_RC!. Inspect "!BATCH_LOG!".
    exit /b !LIBERO_RC!
)

if exist "!BATCH_LOG!" (
    findstr /c:"Build Flow Completed Successfully" "!BATCH_LOG!" >nul 2>&1
    if errorlevel 1 (
        echo [FAIL] Build did not reach completion banner. Inspect "!BATCH_LOG!".
        exit /b 1
    )
)

echo [PASS] Headless build completed successfully.
exit /b 0

:show_help
echo.
echo Usage:
echo   %~nx0 [LiberoProject.tcl CLI args...]
echo.
echo Examples:
echo   %~nx0                         Run full flow defined in src/BuildCfg.tcl
echo   %~nx0 SKIP_BUILD SKIP_PROG    Create Libero project, sync ext_repos ^& build SoftConsole
echo   %~nx0 ONLY_SC                 Build SoftConsole firmware projects headlessly only
echo   %~nx0 SKIP_SC                 Run FPGA flow only ^(skip SoftConsole build^)
echo   %~nx0 UPDATE_EXT_REPOS        Pull latest updates for ext_repos before building
echo.
exit /b 0
