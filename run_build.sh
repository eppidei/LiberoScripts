#!/usr/bin/env bash
# ==============================================================================
# run_build.sh — Turnkey Headless CLI Builder (Libero SoC + SoftConsole)
# ==============================================================================
set -uo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<EOF

Usage:
  $(basename "$0") [LiberoProject.tcl CLI args...]

Examples:
  $(basename "$0")                                  Run full flow defined in default src/BuildCfg.tcl
  $(basename "$0") cfg:BuildCfg_mpf300_video.tcl    Run flow using an alternate board/flavour BuildCfg
  $(basename "$0") SKIP_BUILD SKIP_PROG             Create Libero project, sync ext_repos & build SoftConsole
  $(basename "$0") ONLY_SC                 Build SoftConsole firmware projects headlessly only
  $(basename "$0") SKIP_SC                 Run FPGA flow only (skip SoftConsole build)
  $(basename "$0") UPDATE_EXT_REPOS        Pull latest updates for ext_repos before building

EOF
    exit 0
fi

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPTS_DIR/.." && pwd)"
PROJECT_TCL="$SCRIPTS_DIR/LiberoProject.tcl"

if [[ ! -f "$PROJECT_TCL" ]]; then
    echo "[ERROR] LiberoProject.tcl not found at \"$PROJECT_TCL\"." >&2
    exit 1
fi

RESOLVED_LIBERO="${LIBERO_EXE:-${LIBERO_BIN:-}}"
REQ_CFG=""
for arg in "$@"; do
    case "${arg,,}" in
        cfg:*)      REQ_CFG="${arg#*:}" ;;
        config:*)   REQ_CFG="${arg#*:}" ;;
        buildcfg:*) REQ_CFG="${arg#*:}" ;;
    esac
done

CFG_FILE=""
if [[ -n "$REQ_CFG" ]]; then
    for cand in "$REQ_CFG" "${REQ_CFG}.tcl" "$REPO_ROOT/src/$REQ_CFG" "$REPO_ROOT/src/${REQ_CFG}.tcl" "$REPO_ROOT/$REQ_CFG" "$REPO_ROOT/${REQ_CFG}.tcl"; do
        [[ -z "$CFG_FILE" && -f "$cand" ]] && CFG_FILE="$cand"
    done
else
    [[ -f "$REPO_ROOT/src/BuildCfg.tcl" ]] && CFG_FILE="$REPO_ROOT/src/BuildCfg.tcl"
    [[ -z "$CFG_FILE" && -f "$REPO_ROOT/src/BuildCfg" ]] && CFG_FILE="$REPO_ROOT/src/BuildCfg"
fi

TARGET_VER=""
if [[ -n "$CFG_FILE" ]]; then
    TARGET_VER="$(sed -nE 's/^[[:space:]]*version_tested[[:space:]]+"?v?([0-9]+\.[0-9]+)"?[[:space:]]*$/\1/p' "$CFG_FILE" | head -n 1)"
fi
if [[ -z "$RESOLVED_LIBERO" && -n "$TARGET_VER" ]]; then
    for base in /usr/local/microchip /opt/microchip; do
        for dir in "Libero_SoC_${TARGET_VER}" "Libero_SoC_v${TARGET_VER}"; do
            for sub in "Libero_SoC/bin/libero" "Libero/bin/libero" "bin/libero"; do
                [[ -z "$RESOLVED_LIBERO" && -x "$base/$dir/$sub" ]] && RESOLVED_LIBERO="$base/$dir/$sub"
            done
        done
    done
fi
if [[ -z "$RESOLVED_LIBERO" && -n "${ACTEL_SW_DIR:-}" ]]; then
    [[ -x "$ACTEL_SW_DIR/bin/libero" ]] && RESOLVED_LIBERO="$ACTEL_SW_DIR/bin/libero"
fi
if [[ -z "$RESOLVED_LIBERO" ]] && command -v libero >/dev/null 2>&1; then
    RESOLVED_LIBERO="$(command -v libero)"
fi
if [[ -z "$RESOLVED_LIBERO" ]]; then
    while IFS= read -r cand; do
        [[ -x "$cand" ]] && { RESOLVED_LIBERO="$cand"; break; }
    done < <(ls -1d /usr/local/microchip/Libero_SoC_*/Libero*/bin/libero /opt/microchip/Libero_SoC_*/Libero*/bin/libero 2>/dev/null | sort -V -r)
fi

if [[ -z "$RESOLVED_LIBERO" || ! -x "$RESOLVED_LIBERO" ]]; then
    echo "[ERROR] Could not locate Microchip Libero SoC ('libero'). Set LIBERO_EXE and retry." >&2
    exit 1
fi

BATCH_LOG="$REPO_ROOT/libero_cli_batch.log"
rm -f "$BATCH_LOG"

CLI_ARGS="$*"
echo "======================================================================"
echo " Libero CLI   : $RESOLVED_LIBERO"
echo " Project Root : $REPO_ROOT"
echo " Entry Script : $PROJECT_TCL"
[[ -n "$CFG_FILE" ]] && echo " BuildCfg     : $CFG_FILE"
echo " Script Args  : ${CLI_ARGS:-(none - executing full src/BuildCfg.tcl flow)}"
echo " Batch Log    : $BATCH_LOG"
echo "======================================================================"

pushd "$SCRIPTS_DIR" >/dev/null || exit 1
if [[ -n "$CLI_ARGS" ]]; then
    "$RESOLVED_LIBERO" "SCRIPT:$PROJECT_TCL" "SCRIPT_ARGS:$CLI_ARGS" "LOGFILE:$BATCH_LOG"
else
    "$RESOLVED_LIBERO" "SCRIPT:$PROJECT_TCL" "LOGFILE:$BATCH_LOG"
fi
RC=$?
popd >/dev/null || true

if [[ -f "$BATCH_LOG" ]]; then
    echo ""
    echo "--- Build Summary ($BATCH_LOG) ---"
    grep -E "\[STAGE\]|Error:|Verified SoftConsole output|Added external repo|External repo" "$BATCH_LOG" || true
    echo "----------------------------------------------------------------------"
fi

if [[ "$RC" -ne 0 ]] || ! grep -q "Build Flow Completed Successfully" "$BATCH_LOG" 2>/dev/null; then
    echo "[FAIL] Headless build failed (rc=$RC). Inspect \"$BATCH_LOG\"." >&2
    exit 1
fi

echo "[PASS] Headless build completed successfully."
exit 0
