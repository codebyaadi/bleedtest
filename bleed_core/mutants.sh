#!/usr/bin/env bash
# Plants one mistake at a time in the power-cut rules. The tests must catch every one.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
running=0

# mutant NAME OLD NEW: replaces OLD, which must appear exactly once in cut.blood, with NEW.
mutant() {
  local name=$1 old=$2 new=$3 dir
  dir=$(mktemp -d "$work/XXXXXX")
  cp ./*.blood "$dir"
  # Several at once, each in its own folder. The result goes to a file.
  if [ "$running" -ge "$(nproc)" ]; then wait -n || true; running=$((running - 1)); fi
  try_mutant "$name" "$old" "$new" "$dir" > "$dir/result" 2>&1 &
  running=$((running + 1))
}

try_mutant() {
  local name=$1 old=$2 new=$3 dir=$4
  OLD=$old NEW=$new python3 - "$dir/cut.blood" <<'PY'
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
  elif (cd "$dir" && blood test) > "$dir/log" 2>&1; then
    echo "MISSED   $name"
  elif grep -qE 'failed=[1-9]' "$dir/log"; then
    echo "caught   $name ($(grep -oE 'failed=[0-9]+' "$dir/log" | tail -1))"
  else
    echo "INVALID  $name (the tests did not run)"
    cat "$dir/log"
  fi
}

mutant "a flush protects writes still in progress" \
  'covered_by.insert(id, finished)' 'covered_by.insert(id, writes.len())'
mutant "a flush counts before it finishes" \
  'covered_by.insert(id, finished)' 'covered_by.insert(id, finished)
                permanent = finished'
mutant "an older flush takes protection back" \
  'std.num.max(permanent, covered_by.get(id) ?? 0)' 'covered_by.get(id) ?? 0'
mutant "a flush misses the last finished write" \
  'w.finished <= permanent' 'w.finished < permanent'
mutant "forced writes are ignored" \
  '(w.fua || w.finished <= permanent)' '(w.finished <= permanent)'
mutant "forced writes are protected before they finish" \
  'w.finished > 0 && (w.fua || w.finished <= permanent)' 'w.fua || (w.finished > 0 && w.finished <= permanent)'
mutant "writes after the cut exist" \
  'for i in 0..n {' 'for i in 0..log.len() {'
mutant "overlapping writes are not noticed" \
  'if from < to {' 'if from > to {'
mutant "finished writes still count as in progress" \
  'in_progress.retain { other => other != which }' ''
mutant "the earlier write to a block wins" \
  'if kept { contents' 'if kept && !contents.contains(unit.block) { contents'
mutant "protected blocks can be lost" \
  'let kept = unit.required' 'let kept = false'

wait
cat "$work"/*/result
planted=$(find "$work" -name result | wc -l)
caught=$(cat "$work"/*/result | grep -c '^caught' || true)
echo "$caught of $planted planted mistakes caught"
[ "$planted" -gt 0 ] && [ "$caught" -eq "$planted" ]
