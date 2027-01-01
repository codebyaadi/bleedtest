#!/usr/bin/env bash
# Builds Valkey twice: as released, and with the missing fsync from issue 5984 added.
# usage: build.sh FOLDER   (creates FOLDER/original and FOLDER/fixed)
set -euo pipefail
version=9.2.2
commit=c949477343c6fcdd984530d905f8b73f35951da8
mkdir -p "$1"
cd "$1"
git -c advice.detachedHead=false clone -q --depth 1 --branch "$version" https://github.com/valkey-io/valkey source
[ "$(git -C source rev-parse HEAD)" = "$commit" ] || { echo "FAIL: the $version tag has moved"; exit 1; }

build() {
  make -C source/src -j"$(nproc)" MALLOC=libc OPTIMIZATION=-O2 valkey-server valkey-cli > "$1.log" 2>&1 \
    || { tail -40 "$1.log"; exit 1; }
  mkdir "$1"
  cp source/src/valkey-server source/src/valkey-cli "$1"
  strip "$1"/*
}
build original
# The fix suggested in the issue: sync the temporary file on every save, not only on some.
python3 - source/src/cluster_legacy.c <<'PY'
import sys
path = sys.argv[1]
text = open(path).read()
old = "    if (do_fsync) {\n        latencyStartMonitor(latency);\n        if (valkey_fsync(fd) == -1) {"
assert text.count(old) == 1, "the code to fix has changed"
open(path, "w").write(text.replace(old, old.replace("if (do_fsync)", "if (true)")))
PY
git -C source diff --stat
build fixed
if cmp -s original/valkey-server fixed/valkey-server; then echo "FAIL: both builds are the same"; exit 1; fi
