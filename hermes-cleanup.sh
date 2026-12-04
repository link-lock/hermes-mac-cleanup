#!/usr/bin/env bash
#
# hermes-cleanup.sh — find and remove leftovers of Nous Research Hermes Agent on macOS.
#
# Workflow: scan first, print every path that was found, and delete only after
# the user confirms with "y".
#
# Usage:
#   ./hermes-cleanup.sh                 # scan, show, ask, and clean
#   ./hermes-cleanup.sh --dry-run       # scan and show only
#   ./hermes-cleanup.sh --yes           # delete without confirmation
#   ./hermes-cleanup.sh --aggressive    # also remove shared/optional leftovers
#   ./hermes-cleanup.sh --deep          # extra deep scan (informational only)
#   ./hermes-cleanup.sh --help
#
# The script does not require sudo and must run as your user.
# System paths (/Library/...) are reported but never removed automatically.

set -o pipefail

DRY_RUN=0
ASSUME_YES=0
AGGRESSIVE=0
DEEP=0

usage() {
    cat <<'EOF'
Usage: hermes-cleanup.sh [options]

Options:
  -n, --dry-run      Find and print leftovers; change nothing.
  -y, --yes          Do not ask for confirmation (for automation).
  -a, --aggressive   Also remove optional shared leftovers:
                     ~/.cache/uv, an empty ~/.local/bin, and uv lock files in TMPDIR.
      --deep         Extra deep scan of the home directory.
                     Results are shown only and are never deleted.
  -h, --help         Show this help.

By default the script:
  1) scans processes, launchd jobs, files, shell configs, and Keychain entries;
  2) prints every path it found;
  3) asks for permission and only then removes the main leftovers.

Examples:
  ./hermes-cleanup.sh --dry-run
  ./hermes-cleanup.sh
  ./hermes-cleanup.sh --aggressive
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        -n|--dry-run)   DRY_RUN=1 ;;
        -y|--yes)       ASSUME_YES=1 ;;
        -a|--aggressive) AGGRESSIVE=1 ;;
        --deep)         DEEP=1 ;;
        -h|--help)      usage; exit 0 ;;
        *)
            printf 'Unknown argument: %s\n\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

if [ "$(id -u)" -eq 0 ]; then
    printf 'Do not run this script through sudo/root: it must run as your user.\n' >&2
    exit 1
fi

HOME_DIR="$HOME"
TMP_ROOT="${TMPDIR:-/tmp}"
TMP_ROOT="${TMP_ROOT%/}"
SELF="$(cd "$(dirname "$0")" 2>/dev/null && pwd -P)/$(basename "$0")"

if [ -t 1 ]; then
    BOLD=$'\033[1m'
    DIM=$'\033[2m'
    RED=$'\033[0;31m'
    GREEN=$'\033[0;32m'
    YELLOW=$'\033[0;33m'
    CYAN=$'\033[0;36m'
    NC=$'\033[0m'
else
    BOLD='' DIM='' RED='' GREEN='' YELLOW='' CYAN='' NC=''
fi

MAIN_PATHS=()
MAIN_NOTES=()
OPT_PATHS=()
OPT_NOTES=()
SYSTEM_PATHS=()
SYSTEM_NOTES=()
PROC_LINES=()
PROC_PIDS=()
JOB_LINES=()
JOB_LABELS=()
RC_HITS=()
KEYCHAIN_HITS=()
DEEP_HITS=()
NOTES=()

array_contains() {
    local needle="$1"
    shift
    [ "$#" -gt 0 ] || return 1
    local item
    for item in "$@"; do
        [ "$item" = "$needle" ] && return 0
    done
    return 1
}

add_note() {
    local note="$1"
    if ! array_contains "$note" ${NOTES[@]+"${NOTES[@]}"}; then
        NOTES[${#NOTES[@]}]="$note"
    fi
}

add_main() {
    local path="$1" note="${2:-}"
    { [ -e "$path" ] || [ -L "$path" ]; } || return 0
    if ! array_contains "$path" ${MAIN_PATHS[@]+"${MAIN_PATHS[@]}"}; then
        MAIN_PATHS[${#MAIN_PATHS[@]}]="$path"
        MAIN_NOTES[${#MAIN_NOTES[@]}]="$note"
    fi
}

add_opt() {
    local path="$1" note="${2:-}"
    { [ -e "$path" ] || [ -L "$path" ]; } || return 0
    if ! array_contains "$path" ${OPT_PATHS[@]+"${OPT_PATHS[@]}"}; then
        OPT_PATHS[${#OPT_PATHS[@]}]="$path"
        OPT_NOTES[${#OPT_NOTES[@]}]="$note"
    fi
}

add_system() {
    local path="$1" note="${2:-}"
    { [ -e "$path" ] || [ -L "$path" ]; } || return 0
    if ! array_contains "$path" ${SYSTEM_PATHS[@]+"${SYSTEM_PATHS[@]}"}; then
        SYSTEM_PATHS[${#SYSTEM_PATHS[@]}]="$path"
        SYSTEM_NOTES[${#SYSTEM_NOTES[@]}]="$note"
    fi
}

add_deep() {
    local path="$1"
    if ! array_contains "$path" ${DEEP_HITS[@]+"${DEEP_HITS[@]}"}; then
        DEEP_HITS[${#DEEP_HITS[@]}]="$path"
    fi
}

display_path() {
    case "$1" in
        "$HOME_DIR"/*) printf '~%s' "${1#"$HOME_DIR"}" ;;
        "$TMP_ROOT"/*) printf '$TMPDIR%s' "${1#"$TMP_ROOT"}" ;;
        *) printf '%s' "$1" ;;
    esac
}

path_kind() {
    if [ -d "$1" ] && [ ! -L "$1" ]; then
        printf 'DIR'
    else
        printf 'FILE'
    fi
}

human_size() {
    local size
    size="$(du -sh "$1" 2>/dev/null | awk '{print $1}')"
    printf '%s' "${size:-?}"
}

add_wrapper() {
    local path="$1"
    if [ -L "$path" ] && [ ! -e "$path" ]; then
        add_main "$path" "broken command symlink"
        return 0
    fi
    [ -f "$path" ] || return 0
    if grep -Eqi 'hermes_cli|hermes-agent|\.hermes' "$path" 2>/dev/null; then
        add_main "$path" "command wrapper"
    else
        add_note "Skipped $path: content does not look like a Hermes wrapper"
    fi
}

scan_processes() {
    local pattern out line pid
    for pattern in \
        'hermes_cli\.main' \
        'Hermes\.app/Contents/MacOS/Hermes' \
        'CuaDriver\.app/Contents/MacOS'; do
        out="$(pgrep -fl "$pattern" 2>/dev/null || true)"
        [ -n "$out" ] || continue
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            pid="${line%% *}"
            if ! array_contains "$pid" ${PROC_PIDS[@]+"${PROC_PIDS[@]}"}; then
                PROC_PIDS[${#PROC_PIDS[@]}]="$pid"
                PROC_LINES[${#PROC_LINES[@]}]="$line"
            fi
        done <<EOF
$out
EOF
    done
}

scan_launchd() {
    local line pid status label
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        case "$line" in
            PID*Label*) continue ;;
        esac
        case "$line" in
            *hermes*|*Hermes*|*nousresearch*|*NousResearch*) ;;
            *) continue ;;
        esac
        set -- $line
        pid="${1:-}"
        status="${2:-}"
        label="${3:-}"
        [ -n "$label" ] || continue
        if ! array_contains "$label" ${JOB_LABELS[@]+"${JOB_LABELS[@]}"}; then
            JOB_LABELS[${#JOB_LABELS[@]}]="$label"
            JOB_LINES[${#JOB_LINES[@]}]="$pid"$'\t'"$status"$'\t'"$label"
        fi
    done < <(launchctl list 2>/dev/null || true)
}

scan_paths() {
    local path base

    # Home directory top level: ~/.hermes, ~/.hermes-clone-*, Hermes.app, etc.
    while IFS= read -r -d '' path; do
        [ "$path" = "$SELF" ] && continue
        add_main "$path" "in the home directory"
    done < <(find "$HOME_DIR" -maxdepth 1 -mindepth 1 \
        \( -iname '*hermes*' -o -iname '*nousresearch*' \) -print0 2>/dev/null)

    # Known installation paths.
    for path in \
        "$HOME_DIR/.hermes" \
        "$HOME_DIR/.local/state/hermes" \
        "$HOME_DIR/.local/share/hermes" \
        "$HOME_DIR/.cache/hermes" \
        "$HOME_DIR/.config/hermes" \
        "$HOME_DIR/Applications/Hermes.app" \
        "$HOME_DIR/Library/Preferences/com.nousresearch.hermes.plist" \
        "$HOME_DIR/Library/Application Support/Hermes" \
        "$HOME_DIR/Library/Application Support/com.nousresearch.hermes" \
        "$HOME_DIR/Library/Caches/com.nousresearch.hermes" \
        "$HOME_DIR/Library/Caches/com.nousresearch.hermes.setup" \
        "$HOME_DIR/Library/Logs/Hermes" \
        "$HOME_DIR/Library/Logs/com.nousresearch.hermes" \
        "$HOME_DIR/Library/WebKit/com.nousresearch.hermes" \
        "$HOME_DIR/Library/HTTPStorages/com.nousresearch.hermes" \
        "$HOME_DIR/Library/Saved Application State/com.nousresearch.hermes.savedState" \
        "$HOME_DIR/Library/Containers/com.nousresearch.hermes"; do
        add_main "$path" "known Hermes path"
    done

    # Command wrappers.
    for path in \
        "$HOME_DIR/.local/bin/hermes" \
        "$HOME_DIR/.local/bin/hermes-acp" \
        "$HOME_DIR/.local/bin/hermes-agent"; do
        add_wrapper "$path"
    done

    if [ "${HERMES_CLEANUP_NO_SYSTEM:-0}" != "1" ]; then
        add_main "/Applications/Hermes.app" "known Hermes path"
        for path in \
            "/usr/local/bin/hermes" \
            "/usr/local/bin/hermes-acp" \
            "/usr/local/bin/hermes-agent"; do
            add_wrapper "$path"
        done
    fi

    # Direct children of well-known directories: catches name variants that
    # are not listed above but live in standard macOS locations.
    for base in \
        "$HOME_DIR/Library/Caches" \
        "$HOME_DIR/Library/Logs" \
        "$HOME_DIR/Library/WebKit" \
        "$HOME_DIR/Library/HTTPStorages" \
        "$HOME_DIR/Library/Saved Application State" \
        "$HOME_DIR/Library/Preferences" \
        "$HOME_DIR/Library/Preferences/ByHost" \
        "$HOME_DIR/Library/Application Support" \
        "$HOME_DIR/Library/Containers" \
        "$HOME_DIR/Library/Application Scripts" \
        "$HOME_DIR/Library/LaunchAgents" \
        "$HOME_DIR/.local/bin" \
        "$HOME_DIR/.local/state" \
        "$HOME_DIR/.local/share" \
        "$HOME_DIR/.cache" \
        "$HOME_DIR/.config" \
        "$HOME_DIR/Applications"; do
        [ -d "$base" ] || continue
        while IFS= read -r -d '' path; do
            add_main "$path" "found in $(display_path "$base")"
        done < <(find "$base" -maxdepth 1 -mindepth 1 \
            \( -iname '*hermes*' -o -iname '*nousresearch*' \) -print0 2>/dev/null)
    done

    if [ "${HERMES_CLEANUP_NO_SYSTEM:-0}" != "1" ] && [ -d /Applications ]; then
        while IFS= read -r -d '' path; do
            add_main "$path" "found in /Applications"
        done < <(find /Applications -maxdepth 1 -mindepth 1 \
            \( -iname '*hermes*' -o -iname '*nousresearch*' \) -print0 2>/dev/null)
    fi

    # Temporary installer files.
    if [ -d "$TMP_ROOT" ]; then
        while IFS= read -r -d '' path; do
            [ "$path" = "$SELF" ] && continue
            add_main "$path" "temporary Hermes file"
        done < <(find "$TMP_ROOT" -maxdepth 1 -mindepth 1 \
            \( -iname 'hermes*' -o -iname 'com.nousresearch.hermes*' \) -print0 2>/dev/null)
    fi

    # Optional shared leftovers: not removed without --aggressive.
    if [ -e "$HOME_DIR/.cache/uv" ]; then
        add_opt "$HOME_DIR/.cache/uv" "shared uv cache (may be used by other projects)"
    fi
    if [ -d "$HOME_DIR/.local/bin" ] && [ -z "$(ls -A "$HOME_DIR/.local/bin" 2>/dev/null)" ]; then
        add_opt "$HOME_DIR/.local/bin" "empty directory created by the installer"
    fi
    if [ -d "$TMP_ROOT" ]; then
        while IFS= read -r -d '' path; do
            add_opt "$path" "shared uv lock file"
        done < <(find "$TMP_ROOT" -maxdepth 1 -mindepth 1 \
            \( -name 'uv-*.lock' -o -name 'uv-setuptools-*.lock' \) -print0 2>/dev/null)
    fi
}

scan_rc_files() {
    local file line lineno
    local files=(
        "$HOME_DIR/.zshrc"
        "$HOME_DIR/.zprofile"
        "$HOME_DIR/.bashrc"
        "$HOME_DIR/.bash_profile"
        "$HOME_DIR/.profile"
        "$HOME_DIR/.config/fish/config.fish"
    )

    for file in "${files[@]}"; do
        [ -f "$file" ] || continue
        lineno=0
        while IFS= read -r line || [ -n "$line" ]; do
            lineno=$((lineno + 1))
            if printf '%s' "$line" | grep -Eqi '^[[:space:]]*#[[:space:]]*(Hermes Agent command|hermes-agent)[[:space:]]*$'; then
                RC_HITS[${#RC_HITS[@]}]="$file"$'\t'"$lineno"$'\t'"$line"
                continue
            fi
            if printf '%s' "$line" | grep -Eq '^[[:space:]]*case ":\$PATH:" in .*\.local/bin'; then
                RC_HITS[${#RC_HITS[@]}]="$file"$'\t'"$lineno"$'\t'"$line"
                continue
            fi
            if printf '%s' "$line" | grep -Eiq 'hermes.*(PATH=|path=)|(PATH=|path=).*hermes'; then
                RC_HITS[${#RC_HITS[@]}]="$file"$'\t'"$lineno"$'\t'"$line"
                continue
            fi
            if printf '%s' "$line" | grep -Eq '^[[:space:]]*fish_add_path.*\.local/bin'; then
                RC_HITS[${#RC_HITS[@]}]="$file"$'\t'"$lineno"$'\t'"$line"
                continue
            fi
        done < "$file"
    done
}

scan_system() {
    local base path
    for base in /Library/LaunchAgents /Library/LaunchDaemons /Library/PrivilegedHelperTools; do
        [ -d "$base" ] || continue
        while IFS= read -r -d '' path; do
            add_system "$path" "system level (sudo required)"
        done < <(find "$base" -maxdepth 1 -mindepth 1 \
            \( -iname '*hermes*' -o -iname '*nousresearch*' \) -print0 2>/dev/null)
    done
}

scan_keychain() {
    local service
    for service in com.nousresearch.hermes hermes Hermes nousresearch; do
        if security find-generic-password -s "$service" >/dev/null 2>&1; then
            KEYCHAIN_HITS[${#KEYCHAIN_HITS[@]}]="$service"
        fi
    done
}

scan_deep() {
    [ "$DEEP" -eq 1 ] || return 0
    local path
    while IFS= read -r -d '' path; do
        [ "$path" = "$SELF" ] && continue
        if ! array_contains "$path" ${MAIN_PATHS[@]+"${MAIN_PATHS[@]}"} \
            && ! array_contains "$path" ${OPT_PATHS[@]+"${OPT_PATHS[@]}"}; then
            add_deep "$path"
        fi
    done < <(find "$HOME_DIR" -maxdepth 5 \
        \( -path '*/node_modules' -o -path '*/.git' \
           -o -path "$HOME_DIR/Library/Application Support/Firefox" \
           -o -path "$HOME_DIR/Library/Caches/ms-playwright" \
           -o -path "$HOME_DIR/.Trash" \) -prune -o \
        \( -iname '*hermes*' -o -iname '*nousresearch*' \) -print0 2>/dev/null)
}

scan_all() {
    # HERMES_CLEANUP_NO_SYSTEM=1 disables everything that could touch the real
    # system: processes, launchd, /Library, and Keychain. Used by tests.
    if [ "${HERMES_CLEANUP_NO_SYSTEM:-0}" != "1" ]; then
        scan_processes
        scan_launchd
        scan_system
        scan_keychain
    fi
    scan_rc_files
    scan_paths
    scan_deep

    if [ -e "$HOME_DIR/.hermes" ] || [ -e "$HOME_DIR/.local/bin/hermes" ]; then
        add_note "Looks like Hermes is still installed (~/.hermes or the hermes command exists). The script will remove a working installation, not just leftovers."
    fi
    if [ -x /usr/bin/tccutil ]; then
        add_note "TCC permissions are not scanned. If needed: tccutil reset All com.nousresearch.hermes"
    fi
}

print_findings() {
    local i path note size kind line pid status label hit file lineno text service
    local main_count=$(( ${#MAIN_PATHS[@]} + ${#PROC_LINES[@]} + ${#JOB_LINES[@]} + ${#RC_HITS[@]} ))

    printf '\n%sMain leftovers found:%s %d\n' "$BOLD" "$NC" "$main_count"

    if [ ${#MAIN_PATHS[@]} -gt 0 ]; then
        printf '\n%sFiles and directories (will be removed):%s\n' "$BOLD" "$NC"
        i=0
        while [ "$i" -lt ${#MAIN_PATHS[@]} ]; do
            path="${MAIN_PATHS[$i]}"
            note="${MAIN_NOTES[$i]}"
            kind="$(path_kind "$path")"
            size="$(human_size "$path")"
            printf '  %-5s %-56s %8s  %s\n' "$kind" "$(display_path "$path")" "$size" "$note"
            i=$((i + 1))
        done
    fi

    if [ ${#PROC_LINES[@]} -gt 0 ]; then
        printf '\n%sProcesses (will be stopped):%s\n' "$BOLD" "$NC"
        for line in "${PROC_LINES[@]}"; do
            printf '  PROC  %s\n' "$line"
        done
    fi

    if [ ${#JOB_LINES[@]} -gt 0 ]; then
        printf '\n%slaunchd jobs (will be unloaded):%s\n' "$BOLD" "$NC"
        for line in "${JOB_LINES[@]}"; do
            pid="$(printf '%s' "$line" | cut -f1)"
            status="$(printf '%s' "$line" | cut -f2)"
            label="$(printf '%s' "$line" | cut -f3)"
            printf '  JOB   %s (PID %s, status %s)\n' "$label" "$pid" "$status"
        done
    fi

    if [ ${#RC_HITS[@]} -gt 0 ]; then
        printf '\n%sShell configs (lines will be removed):%s\n' "$BOLD" "$NC"
        for hit in "${RC_HITS[@]}"; do
            file="$(printf '%s' "$hit" | cut -f1)"
            lineno="$(printf '%s' "$hit" | cut -f2)"
            text="$(printf '%s' "$hit" | cut -f3-)"
            printf '  RC    %s:%s  %s\n' "$(display_path "$file")" "$lineno" "$text"
        done
    fi

    if [ ${#KEYCHAIN_HITS[@]} -gt 0 ]; then
        printf '\n%sKeychain (information only; not removed automatically):%s\n' "$BOLD" "$NC"
        for service in "${KEYCHAIN_HITS[@]}"; do
            printf '  KEY   %s\n' "$service"
        done
    fi

    if [ ${#SYSTEM_PATHS[@]} -gt 0 ]; then
        printf '\n%sSystem-level leftovers (remove manually with sudo):%s\n' "$BOLD" "$NC"
        for path in "${SYSTEM_PATHS[@]}"; do
            printf '  SYS   %s\n' "$(display_path "$path")"
        done
    fi

    if [ ${#OPT_PATHS[@]} -gt 0 ]; then
        printf '\n%sOptional shared leftovers (removed only with --aggressive):%s\n' "$BOLD" "$NC"
        i=0
        while [ "$i" -lt ${#OPT_PATHS[@]} ]; do
            path="${OPT_PATHS[$i]}"
            note="${OPT_NOTES[$i]}"
            size="$(human_size "$path")"
            printf '  %-5s %-56s %8s  %s\n' "$(path_kind "$path")" "$(display_path "$path")" "$size" "$note"
            i=$((i + 1))
        done
    fi

    if [ ${#DEEP_HITS[@]} -gt 0 ]; then
        printf '\n%sDeep scan — information only; not removed:%s\n' "$BOLD" "$NC"
        for path in "${DEEP_HITS[@]}"; do
            printf '  DEEP  %s\n' "$(display_path "$path")"
        done
    fi

    if [ ${#NOTES[@]} -gt 0 ]; then
        printf '\n%sNotes:%s\n' "$BOLD" "$NC"
        for note in "${NOTES[@]}"; do
            printf '  • %s\n' "$note"
        done
    fi
}

safe_rm() {
    local path="$1"
    [ -n "$path" ] || return 1
    case "$path" in
        "$HOME_DIR"/*) ;;
        /Applications/*[Hh]ermes*.app) ;;
        /usr/local/bin/hermes|/usr/local/bin/hermes-acp|/usr/local/bin/hermes-agent) ;;
        "$TMP_ROOT"/*) ;;
        *)
            printf '  ⚠ skipping unsafe path: %s\n' "$path" >&2
            return 1
            ;;
    esac
    [ "$path" != "$HOME_DIR" ] || return 1
    rm -rf -- "$path" 2>/dev/null || {
        printf '  ⚠ failed to remove: %s\n' "$path" >&2
        return 1
    }
    return 0
}

process_is_hermes() {
    ps -p "$1" -o command= 2>/dev/null \
        | grep -Eq 'hermes_cli\.main|Hermes\.app/Contents/MacOS/Hermes|CuaDriver\.app/Contents/MacOS'
}

stop_processes() {
    local line pid i alive
    [ ${#PROC_LINES[@]} -gt 0 ] || return 0
    printf '\n%sStopping processes...%s\n' "$BOLD" "$NC"
    for line in "${PROC_LINES[@]}"; do
        pid="${line%% *}"
        if process_is_hermes "$pid"; then
            kill -TERM "$pid" 2>/dev/null || true
            printf '  TERM  %s\n' "$pid"
        else
            printf '  • PID %s is no longer Hermes, skipping\n' "$pid"
        fi
    done

    i=0
    while [ "$i" -lt 10 ]; do
        sleep 0.5
        alive=0
        for line in "${PROC_LINES[@]}"; do
            pid="${line%% *}"
            if process_is_hermes "$pid" && kill -0 "$pid" 2>/dev/null; then
                alive=1
            fi
        done
        [ "$alive" -eq 0 ] && break
        i=$((i + 1))
    done

    for line in "${PROC_LINES[@]}"; do
        pid="${line%% *}"
        if process_is_hermes "$pid" && kill -0 "$pid" 2>/dev/null; then
            kill -KILL "$pid" 2>/dev/null || true
            printf '  KILL  %s\n' "$pid"
        fi
    done
}

remove_jobs() {
    local line label
    [ ${#JOB_LINES[@]} -gt 0 ] || return 0
    printf '\n%sUnloading launchd jobs...%s\n' "$BOLD" "$NC"
    for line in "${JOB_LINES[@]}"; do
        label="$(printf '%s' "$line" | cut -f3)"
        [ -n "$label" ] || continue
        launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 \
            || launchctl remove "$label" >/dev/null 2>&1 \
            || true
        printf '  ✓ %s\n' "$label"
    done
}

clean_paths() {
    local path i
    [ ${#MAIN_PATHS[@]} -gt 0 ] || return 0
    printf '\n%sRemoving files and directories...%s\n' "$BOLD" "$NC"
    i=0
    while [ "$i" -lt ${#MAIN_PATHS[@]} ]; do
        path="${MAIN_PATHS[$i]}"
        if safe_rm "$path"; then
            printf '  ✓ %s\n' "$(display_path "$path")"
        fi
        i=$((i + 1))
    done
}

clean_preferences_domain() {
    # Reset the cfprefsd cache and remove the plist once more just in case.
    # HERMES_CLEANUP_NO_PREFS=1 keeps tests away from the real cfprefsd.
    if [ "${HERMES_CLEANUP_NO_PREFS:-0}" != "1" ]; then
        defaults delete com.nousresearch.hermes >/dev/null 2>&1 || true
    fi
    rm -f "$HOME_DIR/Library/Preferences/com.nousresearch.hermes.plist" 2>/dev/null || true
}

clean_rc_files() {
    local hit file lineno text stamp backup_dir tmp mode
    local files=()
    [ ${#RC_HITS[@]} -gt 0 ] || return 0

    printf '\n%sCleaning shell configs...%s\n' "$BOLD" "$NC"
    stamp="$(date +%Y%m%d-%H%M%S)"
    backup_dir="$TMP_ROOT/.hermes-cleanup-backup-$stamp"
    mkdir -p "$backup_dir" 2>/dev/null || backup_dir=""

    for hit in "${RC_HITS[@]}"; do
        file="$(printf '%s' "$hit" | cut -f1)"
        if ! array_contains "$file" ${files[@]+"${files[@]}"}; then
            files[${#files[@]}]="$file"
        fi
    done

    for file in "${files[@]}"; do
        [ -f "$file" ] || continue
        if [ -L "$file" ]; then
            printf '  ⚠ %s is a symlink; edit it manually\n' "$(display_path "$file")" >&2
            continue
        fi
        if [ -n "$backup_dir" ]; then
            cp -p "$file" "$backup_dir/$(basename "$file")" 2>/dev/null || true
        fi

        tmp="$(mktemp "${file}.hermes-cleanup.XXXXXX" 2>/dev/null)" || {
            printf '  ⚠ could not create a temporary file for %s\n' "$(display_path "$file")" >&2
            continue
        }

        awk '
            {
                line=$0
                low=tolower(line)
                if (line ~ /^[[:space:]]*#[[:space:]]*(Hermes Agent command|hermes-agent)[[:space:]]*$/) next
                if (line ~ /^[[:space:]]*case ":\$PATH:" in .*\.local\/bin/) next
                if (low ~ /hermes/ && low ~ /path/) next
                if (low ~ /fish_add_path/ && line ~ /\.local\/bin/) next
                print
            }
        ' "$file" > "$tmp"

        if cmp -s "$file" "$tmp"; then
            rm -f "$tmp"
            printf '  • %s: nothing to change\n' "$(display_path "$file")"
            continue
        fi

        mode="$(stat -f '%Mp%Lp' "$file" 2>/dev/null || printf '600')"
        chmod "$mode" "$tmp" 2>/dev/null || true
        if mv "$tmp" "$file" 2>/dev/null; then
            if [ -n "$backup_dir" ]; then
                printf '  ✓ %s (backup: %s)\n' "$(display_path "$file")" "$(display_path "$backup_dir/$(basename "$file")")"
            else
                printf '  ✓ %s\n' "$(display_path "$file")"
            fi
        else
            printf '  ⚠ could not write %s\n' "$(display_path "$file")" >&2
            rm -f "$tmp"
        fi
    done
}

clean_optional() {
    local path i
    [ "$AGGRESSIVE" -eq 1 ] || return 0
    [ ${#OPT_PATHS[@]} -gt 0 ] || return 0
    printf '\n%sRemoving optional leftovers...%s\n' "$BOLD" "$NC"
    i=0
    while [ "$i" -lt ${#OPT_PATHS[@]} ]; do
        path="${OPT_PATHS[$i]}"
        if safe_rm "$path"; then
            printf '  ✓ %s\n' "$(display_path "$path")"
        fi
        i=$((i + 1))
    done
}

print_system_manual() {
    local path
    [ ${#SYSTEM_PATHS[@]} -gt 0 ] || return 0
    printf '\n%sSystem-level leftovers are not removed automatically. Remove them manually:%s\n' "$BOLD" "$NC"
    for path in "${SYSTEM_PATHS[@]}"; do
        printf '  sudo rm -rf -- %q\n' "$path"
    done
}

print_keychain_manual() {
    local service
    [ ${#KEYCHAIN_HITS[@]} -gt 0 ] || return 0
    printf '\n%sKeychain entries are not removed automatically. Remove them manually:%s\n' "$BOLD" "$NC"
    for service in "${KEYCHAIN_HITS[@]}"; do
        printf '  security delete-generic-password -s %q\n' "$service"
    done
}

main() {
    local main_count opt_count answer

    printf '\n%s☤ Hermes Agent cleanup%s\n' "$BOLD$CYAN" "$NC"
    printf '%sScanning for Nous Research Hermes Agent leftovers on macOS%s\n' "$DIM" "$NC"
    [ "$DEEP" -eq 1 ] && printf '%sMode: deep scan (results are shown only)%s\n' "$DIM" "$NC"
    printf '\n%sScanning the system...%s\n' "$DIM" "$NC"

    scan_all
    print_findings

    main_count=$(( ${#MAIN_PATHS[@]} + ${#PROC_LINES[@]} + ${#JOB_LINES[@]} + ${#RC_HITS[@]} ))
    opt_count=${#OPT_PATHS[@]}

    if [ "$main_count" -eq 0 ] && [ "$opt_count" -eq 0 ]; then
        printf '\n%sNo Hermes leftovers found.%s\n' "$GREEN" "$NC"
        exit 0
    fi

    if [ "$main_count" -eq 0 ] && [ "$AGGRESSIVE" -eq 0 ]; then
        printf '\n%sNo main leftovers.%s Optional leftovers are not removed without --aggressive.\n' "$GREEN" "$NC"
        if [ "$DRY_RUN" -eq 1 ]; then
            printf '%sDry run: nothing changed.%s\n' "$YELLOW" "$NC"
        fi
        exit 0
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        printf '\n%sDry run: nothing changed.%s\n' "$YELLOW" "$NC"
        exit 0
    fi

    if [ "$ASSUME_YES" -eq 0 ]; then
        if [ ! -t 0 ]; then
            printf '\nNo interactive terminal. Use --yes to delete without confirmation.\n' >&2
            exit 1
        fi
        if [ "$main_count" -eq 0 ]; then
            printf '\n%sDelete optional leftovers?%s [y/N] ' "$BOLD" "$NC"
        elif [ "$AGGRESSIVE" -eq 1 ]; then
            printf '\n%sDelete main and optional leftovers?%s [y/N] ' "$BOLD" "$NC"
        else
            printf '\n%sDelete main leftovers?%s [y/N] ' "$BOLD" "$NC"
        fi
        read -r answer || answer=""
        case "$answer" in
            y|Y|yes|YES|Yes) ;;
            *)
                printf 'Cancelled; nothing changed.\n'
                exit 0
                ;;
        esac
    fi

    stop_processes
    remove_jobs
    clean_paths
    clean_preferences_domain
    clean_rc_files
    clean_optional
    print_system_manual
    print_keychain_manual

    if [ "$opt_count" -gt 0 ] && [ "$AGGRESSIVE" -eq 0 ]; then
        printf '\nOptional leftovers were left untouched. Use: %s --aggressive\n' "$(basename "$0")"
    fi

    if [ "$main_count" -gt 0 ]; then
        printf '\n%sDone.%s Main leftovers cleaned.\n' "$GREEN" "$NC"
    else
        printf '\n%sDone.%s Optional leftovers cleaned.\n' "$GREEN" "$NC"
    fi
    printf 'To re-check: %s --dry-run\n' "$(basename "$0")"
}

main
