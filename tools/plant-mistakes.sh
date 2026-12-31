#!/usr/bin/env bash
# Shared by each package's mutants.sh, which sets `file`, calls `mutant` for each mistake and ends
# with `finish`. The package's tests must catch every mistake.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
running=0
package=$(basename "$PWD")

# mutant NAME OLD NEW: replaces OLD, which must appear exactly once in $file, with NEW.
mutant() {
  local name=$1 old=$2 new=$3 dir
  dir=$(mktemp -d "$work/XXXXXX")
  # The whole workspace, because packages depend on each other.
  cp ../workspace.blood "$dir"
  cp -r ../bleed_* "$dir"
  # Several at once, each in its own folder. The result goes to a file.
  if [ "$running" -ge "$(nproc)" ]; then wait -n || true; running=$((running - 1)); fi
  try_mutant "$name" "$old" "$new" "$dir" > "$dir/result" 2>&1 &
  running=$((running + 1))
}

try_mutant() {
  local name=$1 old=$2 new=$3 dir=$4
  OLD=$old NEW=$new python3 - "$dir/$package/$file" <<'PY'
import os, sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = os.environ["OLD"]
if text.count(old) != 1:
    sys.exit(f"INVALID  expected exactly one match for: {old}")
open(path, "w", encoding="utf-8").write(text.replace(old, os.environ["NEW"]))
PY
  if ! (cd "$dir" && blood check) > "$dir/log" 2>&1; then
    echo "INVALID  $name (does not compile)"
    cat "$dir/log"
  elif (cd "$dir" && blood test "$package") > "$dir/log" 2>&1; then
    echo "MISSED   $name"
  elif grep -qE 'failed=[1-9]' "$dir/log"; then
    echo "caught   $name ($(grep -oE 'failed=[0-9]+' "$dir/log" | tail -1))"
  else
    echo "INVALID  $name (the tests did not run)"
    cat "$dir/log"
  fi
}

finish() {
  wait
  cat "$work"/*/result
  planted=$(find "$work" -name result | wc -l)
  caught=$(cat "$work"/*/result | grep -c '^caught' || true)
  echo "$caught of $planted planted mistakes caught"
  [ "$planted" -gt 0 ] && [ "$caught" -eq "$planted" ]
}
