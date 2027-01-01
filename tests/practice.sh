#!/usr/bin/env bash
# Runs Bleedtest on apps whose bugs are known, and checks what it says.
# usage: practice.sh PATH_TO_BLEEDTEST CASE     (with BLEEDTEST_SYSTEM set)
set -euo pipefail
bleedtest=$(realpath "$1")
name=$2
cd "$(dirname "$(realpath "$0")")/.."
work=$(mktemp -d)
fail() { echo "FAIL: $1"; tail -n 20 "$work"/out/*.console 2>/dev/null || true; exit 1; }

# expect CODE TEXT...: runs the recipe and checks the exit code and that the report says each TEXT.
expect() {
  local want=$1 code=0
  shift
  "$bleedtest" run "$recipe" "$work/out" > "$work/report" 2>&1 || code=$?
  cat "$work/report"
  [ "$code" = "$want" ] || fail "the exit code is $code, not $want"
  for text in "$@"; do grep -qF -- "$text" "$work/report" || fail "the report doesn't say: $text"; done
}

recipe=practice/$name
case $name in
  settings-safe) expect 0 "Controls      passed" "PASS: no bug found" ;;
  settings-unsafe) expect 1 "The app did not start" "Empty     settings" "the settings file is damaged" ;;
  # Two failures: early on the file is missing, and later it is empty.
  notes-early) expect 1 "[1] The app started, but lost saved data" '" is missing' ;;
  broken-recipe)
    # An app that keeps its data off the test disk looks as if it loses everything. That must be
    # blamed on the recipe, not on the app.
    recipe=$work/recipe
    cp -r practice/settings-safe "$recipe"
    mkdir "$recipe/elsewhere"
    sed -i 's#/data#/recipe/elsewhere#' "$recipe"/*.sh
    expect 2 "lost saved data after a clean stop" "The recipe is wrong, not the app" ;;
  *) fail "no such case" ;;
esac
echo "PASS: $name"
