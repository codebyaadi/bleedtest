#!/usr/bin/env bash
# Plants one mistake at a time. The tests must catch every one.
set -euo pipefail
cd "$(dirname "$0")"
source ../tools/plant-mistakes.sh

file=answer.blood
mutant "an unknown answer counts as good" \
  '    .NoAnswer
}' \
  '    .Good
}'
mutant "the state's number is ignored" \
  'answer.state = try std.num.parse_u64(line[6..])' \
  ''
mutant "lost data counts as good" \
  '"lost" { return .Lost }' \
  '"lost" { return .Good }'

file=recipe.blood
mutant "unknown settings are ignored" \
  'else { fail BadRecipe { message: "line $at: unknown setting $key" } }' \
  ''
mutant "a setting can be given twice" \
  'seen.push(key.clone())' \
  ''
mutant "sections are ignored" \
  'if !section.is_empty() { key = "$section.$key" }' \
  ''
mutant "text after a closing quote is ignored" \
  'if !closed || (!after.is_empty() && !after.starts_with("#"))' \
  'if !closed'
mutant "limits are not checked" \
  'if n < least || n > most' \
  'if n > most'
mutant "a start command isn't needed" \
  'if r.start.is_empty() { fail missing("start, in [app]") }' \
  ''

file=archive.blood
mutant "files are not aligned" \
  'while archive.bytes.len() % 4 != 0' \
  'while archive.bytes.len() % 2 != 0'
mutant "names have no ending" \
  'name.len() + 1, 0]' \
  'name.len(), 0]'

finish
