#!/usr/bin/env bash
# Plants one mistake at a time in the power-cut rules. The tests must catch every one.
set -euo pipefail
cd "$(dirname "$0")"
source ../tools/plant-mistakes.sh
file=cut.blood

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

file=search.blood
mutant "notes count before they are written" \
  'after: i + 1 })' \
  'after: i })'
mutant "notes end up on the app's disk" \
  'changes.retain { c => c.block < reserved }' \
  ''
mutant "power cuts before the test count" \
  'for i in from..to {' \
  'for i in 0..to {'
mutant "power cuts after the test count" \
  'for i in from..to {' \
  'for i in from..log.len() {'
mutant "repeated disks are tested again" \
  'same = last.changes == point.changes' \
  ''
mutant "new promises on the same disk are skipped" \
  'note.after <= point.events { same = false }' \
  'note.after <= point.events { same = same }'
mutant "the power is cut just before the flush" \
  'log.point(i + 1, reserved, false)' \
  'log.point(i, reserved, false)'
mutant "unprotected blocks survive" \
  'log.point(i + 1, reserved, false)' \
  'log.point(i + 1, reserved, true)'
mutant "overlapping notes make a point unclear" \
  'if block < reserved { unclear = true }' \
  'unclear = true'

finish
