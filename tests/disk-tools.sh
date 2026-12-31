#!/usr/bin/env bash
# Uses the disk server with QEMU's own disk tools, then checks the recording.
# usage: disk-tools.sh PATH_TO_BLEED_HOST
set -euo pipefail
host=$(realpath "$1")
work=$(mktemp -d)
cd "$work"
size=$((8 * 1024 * 1024))
fail() { echo "FAIL: $1"; exit 1; }

# serve NAME: starts a recording into folder NAME, and sets `uri` and `server`.
serve() {
  mkdir "$1"
  timeout 60 "$host" serve "$work/$1.sock" "$size" "$1" &
  server=$!
  for _ in $(seq 100); do [ -S "$1.sock" ] && break; sleep 0.05; done
  [ -S "$1.sock" ] || fail "the server didn't start"
  uri="nbd+unix:///disk?socket=$work/$1.sock"
}

echo "== writes, a flush, a forced write and reads"
serve small
# Without `writeback`, qemu-io forces every write.
qemu-io -t writeback -f raw "$uri" \
  -c 'write -P 0xaa 0 16k' -c 'flush' -c 'write -f -P 0xbb 4k 4k' \
  -c 'read -P 0xaa 0 4k' -c 'read -P 0xbb 4k 4k' -c 'read -P 0xaa 8k 8k' -c 'read -P 0 1M 64k' | tee io.txt
wait "$server"
if grep -qi 'verification failed\|error' io.txt; then fail "wrong data was read back"; fi
cat small/events.txt
printf '%s\n' "bleedtest 1 4096 $size" 'W 1 0 - 0 1 2 3' 'w 1' 'F 2' 'f 2' 'W 3 1 f 4' 'w 3' > want.txt
head -7 small/events.txt | cmp - want.txt || fail "the recording is wrong"

echo "== power cuts"
byte() { od -An -tx1 -j "$2" -N1 "$1" | tr -d ' '; }
# Before the flush finished, the first write may be lost.
"$host" image small 2 none lost.img
"$host" image small 2 all kept.img
[ "$(byte lost.img 0) $(byte kept.img 0)" = "00 aa" ] || fail "an unprotected write is wrong"
# After it, the write must survive. The forced write is still optional until it finishes.
"$host" image small 5 none flushed.img
[ "$(byte flushed.img 0) $(byte flushed.img 4096)" = "aa aa" ] || fail "a flushed write is wrong"
"$host" image small 6 none forced.img
[ "$(byte forced.img 4096)" = "bb" ] || fail "a forced write is wrong"

echo "== a whole random disk"
head -c "$size" /dev/urandom > source.img
serve big
qemu-img convert -n -f raw -O raw source.img "$uri"
wait "$server"
"$host" image big all all rebuilt.img
cmp source.img rebuilt.img || fail "the rebuilt disk differs"

echo "== a second NBD client, from a different project, reads the disk's size"
serve info
[ "$(nbdinfo --size "$uri")" = "$size" ] || fail "nbdinfo got the wrong size"
# It only looked, so nothing was recorded and the server says so.
if wait "$server"; then fail "the server took a look for a recording"; fi

echo "PASS: disk tools"
