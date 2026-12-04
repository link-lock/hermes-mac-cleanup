#!/usr/bin/env bash
#
# Tests for hermes-cleanup.sh.
# Run: bash tests/run-tests.sh
#
# The tests use a temporary HOME/TMPDIR and disable system scans, so they
# never touch real processes, launchd, /Library, or cfprefsd.

set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
SCRIPT="$SCRIPT_DIR/hermes-cleanup.sh"

ORIG_HOME="$HOME"
ORIG_TMP="${TMPDIR:-}"

PASS=0
FAIL=0
RC=0
ROOT=""
FAKE_HOME=""
FAKE_TMP=""

pass() {
    PASS=$((PASS + 1))
    printf '  ok   %s\n' "$1"
}

fail() {
    FAIL=$((FAIL + 1))
    printf '  FAIL %s\n' "$1"
}

assert_exists() {
    if [ -e "$1" ]; then
        pass "$2"
    else
        fail "$2"
    fi
}

assert_not_exists() {
    if [ ! -e "$1" ]; then
        pass "$2"
    else
        fail "$2"
    fi
}

assert_contains() {
    if [ -f "$1" ] && grep -Fq -- "$2" "$1"; then
        pass "$3"
    else
        fail "$3"
        printf '       missing line: %s\n' "$2"
    fi
}

assert_not_contains() {
    if [ -f "$1" ] && grep -Fq -- "$2" "$1"; then
        fail "$3"
        printf '       found line: %s\n' "$2"
    else
        pass "$3"
    fi
}

run_script() {
    local label="$1"
    shift
    "$SCRIPT" "$@" > "$ROOT/$label.out" 2>&1
    RC=$?
}

setup_empty() {
    ROOT="$(mktemp -d "${TMPDIR:-/tmp}/hermes-cleanup-test.XXXXXX")"
    FAKE_HOME="$ROOT/home"
    FAKE_TMP="$ROOT/tmp"
    mkdir -p "$FAKE_HOME" "$FAKE_TMP"
    export HOME="$FAKE_HOME"
    export TMPDIR="$FAKE_TMP/"
    export HERMES_CLEANUP_NO_SYSTEM=1
    export HERMES_CLEANUP_NO_PREFS=1
}

setup_fake() {
    setup_empty
    mkdir -p \
        "$FAKE_HOME/.hermes/sub" \
        "$FAKE_HOME/.local/bin" \
        "$FAKE_HOME/.local/state/hermes" \
        "$FAKE_HOME/Library/Preferences" \
        "$FAKE_HOME/Library/Caches/com.nousresearch.hermes" \
        "$FAKE_HOME/Library/Logs/Hermes" \
        "$FAKE_TMP/hermes-dm-501" \
        "$FAKE_TMP/com.nousresearch.hermes.setup"

    printf 'data\n' > "$FAKE_HOME/.hermes/sub/file"
    printf '#!/bin/sh\nexec %s/.hermes/hermes-agent/.hermes/bin/hermes "$@"\n' "$FAKE_HOME" \
        > "$FAKE_HOME/.local/bin/hermes"
    chmod +x "$FAKE_HOME/.local/bin/hermes"

    printf '\n# Hermes Agent command\ncase ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac\n' \
        > "$FAKE_HOME/.zshrc"
    printf '\n\n# Added by Toolbox\nexport PATH="$PATH:/x"\n\ncase ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac\n' \
        > "$FAKE_HOME/.zprofile"

    printf '{}\n' > "$FAKE_HOME/Library/Preferences/com.nousresearch.hermes.plist"
    printf 'old\n' > "$FAKE_TMP/uv-test.lock"
}

teardown() {
    [ -n "$ROOT" ] && rm -rf "$ROOT"
    ROOT=""
    export HOME="$ORIG_HOME"
    if [ -n "$ORIG_TMP" ]; then
        export TMPDIR="$ORIG_TMP"
    else
        unset TMPDIR
    fi
    unset HERMES_CLEANUP_NO_SYSTEM HERMES_CLEANUP_NO_PREFS
}

test_syntax() {
    printf '\n[1] Syntax and permissions\n'
    if /bin/bash -n "$SCRIPT" 2>/dev/null; then
        pass "bash -n"
    else
        fail "bash -n"
    fi
    if [ -x "$SCRIPT" ]; then
        pass "script is executable"
    else
        fail "script is not executable"
    fi
}

test_help() {
    printf '\n[2] --help\n'
    setup_empty
    run_script help --help
    if [ "$RC" -eq 0 ]; then
        pass "--help exited with code 0"
    else
        fail "--help exited with code $RC"
    fi
    assert_contains "$ROOT/help.out" "--aggressive" "--help mentions --aggressive"
    assert_contains "$ROOT/help.out" "--dry-run" "--help mentions --dry-run"
    teardown
}

test_dry_run_then_clean() {
    printf '\n[3] Dry-run leaves files intact, then real cleanup\n'
    setup_fake

    run_script dry --dry-run
    if [ "$RC" -eq 0 ]; then
        pass "dry-run exited with code 0"
    else
        fail "dry-run exited with code $RC"
    fi
    assert_contains "$ROOT/dry.out" "~/.hermes" "dry-run shows ~/.hermes"
    assert_contains "$ROOT/dry.out" ".zshrc:2" "dry-run shows .zshrc:2"
    assert_contains "$ROOT/dry.out" ".zprofile:6" "dry-run shows .zprofile:6"
    assert_contains "$ROOT/dry.out" "Looks like Hermes is still installed" "dry-run warns about a working installation"
    assert_exists "$FAKE_HOME/.hermes" "dry-run did not remove ~/.hermes"
    assert_exists "$FAKE_HOME/.zshrc" "dry-run did not remove .zshrc"

    run_script clean --yes
    if [ "$RC" -eq 0 ]; then
        pass "cleanup exited with code 0"
    else
        fail "cleanup exited with code $RC"
    fi
    assert_not_exists "$FAKE_HOME/.hermes" "removed ~/.hermes"
    assert_not_exists "$FAKE_HOME/.local/state/hermes" "removed ~/.local/state/hermes"
    assert_not_exists "$FAKE_HOME/.local/bin/hermes" "removed the hermes wrapper"
    assert_not_exists "$FAKE_HOME/Library/Preferences/com.nousresearch.hermes.plist" "removed the prefs plist"
    assert_not_exists "$FAKE_HOME/Library/Caches/com.nousresearch.hermes" "removed Library/Caches entry"
    assert_not_exists "$FAKE_TMP/hermes-dm-501" "removed the hermes-dm temp directory"
    assert_not_exists "$FAKE_TMP/com.nousresearch.hermes.setup" "removed the setup temp directory"

    if grep -q '\.local/bin' "$FAKE_HOME/.zshrc" "$FAKE_HOME/.zprofile" 2>/dev/null; then
        fail "Hermes PATH lines remain in shell configs"
    else
        pass "removed Hermes PATH lines from shell configs"
    fi
    assert_contains "$FAKE_HOME/.zprofile" "Added by Toolbox" "kept unrelated lines in .zprofile"

    if ls -d "$FAKE_TMP"/.hermes-cleanup-backup-* >/dev/null 2>&1; then
        pass "created a shell config backup"
    else
        fail "shell config backup was not created"
    fi

    run_script after --dry-run
    assert_contains "$ROOT/after.out" "No main leftovers" "second dry-run: no main leftovers"
    teardown
}

test_optional() {
    printf '\n[4] Optional leftovers and --aggressive\n'
    setup_empty
    mkdir -p "$FAKE_HOME/.cache/uv" "$FAKE_HOME/.local/bin"
    printf 'cache\n' > "$FAKE_HOME/.cache/uv/file"
    printf 'lock\n' > "$FAKE_TMP/uv-test.lock"

    run_script no_aggr --yes
    if [ "$RC" -eq 0 ]; then
        pass "--yes without --aggressive exited with code 0"
    else
        fail "--yes without --aggressive exited with code $RC"
    fi
    assert_contains "$ROOT/no_aggr.out" "No main leftovers" "reports that there are no main leftovers"
    assert_exists "$FAKE_HOME/.cache/uv" "kept ~/.cache/uv without --aggressive"
    assert_exists "$FAKE_TMP/uv-test.lock" "kept the uv lock file without --aggressive"

    run_script aggr --aggressive --yes
    if [ "$RC" -eq 0 ]; then
        pass "--aggressive --yes exited with code 0"
    else
        fail "--aggressive --yes exited with code $RC"
    fi
    assert_not_exists "$FAKE_HOME/.cache/uv" "removed ~/.cache/uv"
    assert_not_exists "$FAKE_HOME/.local/bin" "removed the empty ~/.local/bin"
    assert_not_exists "$FAKE_TMP/uv-test.lock" "removed the uv lock file"
    teardown
}

test_deep() {
    printf '\n[5] --deep only reports, does not delete\n'
    setup_fake
    mkdir -p "$FAKE_HOME/notes"
    printf 'note\n' > "$FAKE_HOME/notes/hermes-note.txt"

    run_script deep --dry-run --deep
    assert_contains "$ROOT/deep.out" "DEEP" "--deep prints a DEEP section"
    assert_contains "$ROOT/deep.out" "hermes-note.txt" "--deep finds a nested file"
    assert_exists "$FAKE_HOME/notes/hermes-note.txt" "--deep does not delete what it finds"
    teardown
}

test_symlink_rc() {
    printf '\n[6] A symlinked shell config is not broken\n'
    setup_fake
    rm -f "$FAKE_HOME/.zshrc"
    printf '\n# Hermes Agent command\ncase ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac\n' \
        > "$FAKE_HOME/.zshrc.real"
    ln -s ".zshrc.real" "$FAKE_HOME/.zshrc"

    run_script symlink --yes
    assert_contains "$ROOT/symlink.out" "is a symlink" "warns about the symlink"
    if [ -L "$FAKE_HOME/.zshrc" ]; then
        pass "kept the .zshrc symlink"
    else
        fail "replaced the .zshrc symlink with a regular file"
    fi
    assert_contains "$FAKE_HOME/.zshrc.real" "Hermes Agent command" "did not change the symlink target"
    teardown
}

test_empty_home() {
    printf '\n[7] Empty HOME: nothing found\n'
    setup_empty
    run_script empty --dry-run
    if [ "$RC" -eq 0 ]; then
        pass "empty dry-run exited with code 0"
    else
        fail "empty dry-run exited with code $RC"
    fi
    assert_contains "$ROOT/empty.out" "No Hermes leftovers found" "reports that no leftovers were found"
    teardown
}

printf 'Tests for hermes-cleanup.sh\n'
test_syntax
test_help
test_dry_run_then_clean
test_optional
test_deep
test_symlink_rc
test_empty_home

printf '\nResult: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
