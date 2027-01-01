#!/usr/bin/env bash
# Plants one mistake at a time in the recording disk. The tests must catch every one.
set -euo pipefail
cd "$(dirname "$0")"
source ../tools/plant-mistakes.sh
file=disk.blood

mutant "a flush protects writes that arrived with it" \
  'finished.push(bleed_core.Event.WriteDone { id })' \
  'disk.record(bleed_core.Event.WriteDone { id })?'
mutant "the forced flag isn't recorded" \
  'contents, fua })?' \
  'contents, fua: false })?'
mutant "reads return the first version of a block" \
  'disk.latest.insert(block + i, first + i)' \
  'if !disk.latest.contains(block + i) { disk.latest.insert(block + i, first + i) }'
mutant "later writes replace earlier data" \
  'disk.next_content = first + contents.len()' \
  'disk.next_content = first + 1'
mutant "blocks that were never written aren't zero" \
  'bleed_nbd.BLOCK_SIZE, 0)' \
  'bleed_nbd.BLOCK_SIZE, 1)'
mutant "a request that can't be recorded is ignored" \
  'stop = .Some(Stop.CannotRecord { command })' \
  ''
mutant "events are saved twice" \
  'disk.lines = ""' \
  ''
mutant "a full recording carries on" \
  'if disk.next_content + count > MAX_BLOCKS {' \
  'if false {'

file=run.blood
mutant "later promises count too early" \
  'if ack.after <= events {' \
  'if true {'
mutant "different failures are merged" \
  'bugs[i].verdict == answer.verdict && bugs[i].empty == empty' \
  'bugs[i].empty == empty'
mutant "files that are always empty are reported" \
  'if !normal { empty.push(file.clone()) }' \
  'empty.push(file.clone())'
mutant "one repeat is enough" \
  'if answer.verdict != verdict { return false }' \
  'if answer.verdict == verdict { return true }'
mutant "an answer about another disk counts" \
  'answer.verdict != .NoAnswer && answer.state == .Some(pick)' \
  'answer.verdict != .NoAnswer'

finish
