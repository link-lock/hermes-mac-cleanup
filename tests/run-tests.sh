#!/usr/bin/env bash
#
# Автотесты hermes-cleanup.sh.
# Запуск: bash tests/run-tests.sh
#
# Тесты используют временный HOME/TMPDIR и отключают системные проверки,
# поэтому не трогают реальные процессы, launchd, /Library и cfprefsd.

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
        printf '       нет строки: %s\n' "$2"
    fi
}

assert_not_contains() {
    if [ -f "$1" ] && grep -Fq -- "$2" "$1"; then
        fail "$3"
        printf '       найдена строка: %s\n' "$2"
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
    printf '\n[1] Синтаксис и права\n'
    if /bin/bash -n "$SCRIPT" 2>/dev/null; then
        pass "bash -n"
    else
        fail "bash -n"
    fi
    if [ -x "$SCRIPT" ]; then
        pass "скрипт исполняемый"
    else
        fail "скрипт не исполняемый"
    fi
}

test_help() {
    printf '\n[2] --help\n'
    setup_empty
    run_script help --help
    if [ "$RC" -eq 0 ]; then
        pass "--help завершился с кодом 0"
    else
        fail "--help завершился с кодом $RC"
    fi
    assert_contains "$ROOT/help.out" "--aggressive" "--help упоминает --aggressive"
    assert_contains "$ROOT/help.out" "--dry-run" "--help упоминает --dry-run"
    teardown
}

test_dry_run_then_clean() {
    printf '\n[3] Dry-run не меняет файлы, затем реальная очистка\n'
    setup_fake

    run_script dry --dry-run
    if [ "$RC" -eq 0 ]; then
        pass "dry-run завершился с кодом 0"
    else
        fail "dry-run завершился с кодом $RC"
    fi
    assert_contains "$ROOT/dry.out" "~/.hermes" "dry-run показывает ~/.hermes"
    assert_contains "$ROOT/dry.out" ".zshrc:2" "dry-run показывает .zshrc:2"
    assert_contains "$ROOT/dry.out" ".zprofile:6" "dry-run показывает .zprofile:6"
    assert_contains "$ROOT/dry.out" "Похоже, Hermes ещё установлен" "dry-run предупреждает о рабочей установке"
    assert_exists "$FAKE_HOME/.hermes" "dry-run не удалил ~/.hermes"
    assert_exists "$FAKE_HOME/.zshrc" "dry-run не удалил .zshrc"

    run_script clean --yes
    if [ "$RC" -eq 0 ]; then
        pass "очистка завершилась с кодом 0"
    else
        fail "очистка завершилась с кодом $RC"
    fi
    assert_not_exists "$FAKE_HOME/.hermes" "удалён ~/.hermes"
    assert_not_exists "$FAKE_HOME/.local/state/hermes" "удалён ~/.local/state/hermes"
    assert_not_exists "$FAKE_HOME/.local/bin/hermes" "удалена обёртка hermes"
    assert_not_exists "$FAKE_HOME/Library/Preferences/com.nousresearch.hermes.plist" "удалён prefs plist"
    assert_not_exists "$FAKE_HOME/Library/Caches/com.nousresearch.hermes" "удалён Library/Caches"
    assert_not_exists "$FAKE_TMP/hermes-dm-501" "удалён временный каталог hermes-dm"
    assert_not_exists "$FAKE_TMP/com.nousresearch.hermes.setup" "удалён временный каталог setup"

    if grep -q '\.local/bin' "$FAKE_HOME/.zshrc" "$FAKE_HOME/.zprofile" 2>/dev/null; then
        fail "PATH-строки Hermes остались в rc-файлах"
    else
        pass "PATH-строки Hermes удалены из rc-файлов"
    fi
    assert_contains "$FAKE_HOME/.zprofile" "Added by Toolbox" "чужие строки в .zprofile сохранены"

    if ls -d "$FAKE_TMP"/.hermes-cleanup-backup-* >/dev/null 2>&1; then
        pass "создан backup shell-конфигов"
    else
        fail "backup shell-конфигов не создан"
    fi

    run_script after --dry-run
    assert_contains "$ROOT/after.out" "Основных остатков нет" "повторный dry-run: основных остатков нет"
    teardown
}

test_optional() {
    printf '\n[4] Необязательные остатки и --aggressive\n'
    setup_empty
    mkdir -p "$FAKE_HOME/.cache/uv" "$FAKE_HOME/.local/bin"
    printf 'cache\n' > "$FAKE_HOME/.cache/uv/file"
    printf 'lock\n' > "$FAKE_TMP/uv-test.lock"

    run_script no_aggr --yes
    if [ "$RC" -eq 0 ]; then
        pass "--yes без --aggressive завершился с кодом 0"
    else
        fail "--yes без --aggressive завершился с кодом $RC"
    fi
    assert_contains "$ROOT/no_aggr.out" "Основных остатков нет" "сообщает об отсутствии основных остатков"
    assert_exists "$FAKE_HOME/.cache/uv" "~/.cache/uv не удалён без --aggressive"
    assert_exists "$FAKE_TMP/uv-test.lock" "uv-lock не удалён без --aggressive"

    run_script aggr --aggressive --yes
    if [ "$RC" -eq 0 ]; then
        pass "--aggressive --yes завершился с кодом 0"
    else
        fail "--aggressive --yes завершился с кодом $RC"
    fi
    assert_not_exists "$FAKE_HOME/.cache/uv" "удалён ~/.cache/uv"
    assert_not_exists "$FAKE_HOME/.local/bin" "удалён пустой ~/.local/bin"
    assert_not_exists "$FAKE_TMP/uv-test.lock" "удалён uv-lock"
    teardown
}

test_deep() {
    printf '\n[5] --deep только показывает, но не удаляет\n'
    setup_fake
    mkdir -p "$FAKE_HOME/notes"
    printf 'note\n' > "$FAKE_HOME/notes/hermes-note.txt"

    run_script deep --dry-run --deep
    assert_contains "$ROOT/deep.out" "DEEP" "--deep выводит секцию DEEP"
    assert_contains "$ROOT/deep.out" "hermes-note.txt" "--deep находит вложенный файл"
    assert_exists "$FAKE_HOME/notes/hermes-note.txt" "--deep не удаляет найденное"
    teardown
}

test_symlink_rc() {
    printf '\n[6] Симлинк в rc-файле не ломается\n'
    setup_fake
    rm -f "$FAKE_HOME/.zshrc"
    printf '\n# Hermes Agent command\ncase ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac\n' \
        > "$FAKE_HOME/.zshrc.real"
    ln -s ".zshrc.real" "$FAKE_HOME/.zshrc"

    run_script symlink --yes
    assert_contains "$ROOT/symlink.out" "символическая ссылка" "предупреждает о симлинке"
    if [ -L "$FAKE_HOME/.zshrc" ]; then
        pass "симлинк .zshrc сохранён"
    else
        fail "симлинк .zshrc заменён обычным файлом"
    fi
    assert_contains "$FAKE_HOME/.zshrc.real" "Hermes Agent command" "цель симлинка не изменена"
    teardown
}

test_empty_home() {
    printf '\n[7] Пустой HOME: ничего не найдено\n'
    setup_empty
    run_script empty --dry-run
    if [ "$RC" -eq 0 ]; then
        pass "пустой dry-run завершился с кодом 0"
    else
        fail "пустой dry-run завершился с кодом $RC"
    fi
    assert_contains "$ROOT/empty.out" "Остатков Hermes не найдено" "сообщает, что остатков нет"
    teardown
}

printf 'Тесты hermes-cleanup.sh\n'
test_syntax
test_help
test_dry_run_then_clean
test_optional
test_deep
test_symlink_rc
test_empty_home

printf '\nИтог: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
