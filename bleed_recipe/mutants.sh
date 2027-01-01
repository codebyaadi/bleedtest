#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source ../tools/plant-mistakes.sh
file=answer.blood
mutant "an unknown answer counts as good" \
  "    .NoAnswer
}" "    .Good
}"
finish
