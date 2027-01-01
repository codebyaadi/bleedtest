#!/usr/bin/env bash
# Records Valkey in a VM, cuts the power at every flush, and starts Valkey again on each disk (M2).
# usage: vm.sh PATH_TO_BLEED_HOST KERNEL_FOLDER FOLDER_WITH_VALKEY lost|safe
set -euo pipefail
here=$(dirname "$(realpath "$0")")
host=$(realpath "$1")
kernel=$(realpath "$2")
programs=$(realpath "$3")
expect=$4
work=$(mktemp -d)
cd "$work"
size=$((512 * 1024 * 1024))
fail() { echo "FAIL: $1"; exit 1; }

mkdir -p root/{bin,dev,proc,sys,data,tmp,etc}
cp "$(command -v busybox)" root/bin/busybox
cp -r "$kernel/modules" root/modules
cp "$here"/{init,record.sh,check.sh} root/
chmod +x root/init
for program in "$programs/valkey-server" "$programs/valkey-cli" "$(command -v mkfs.xfs || echo /sbin/mkfs.xfs)"; do
  cp "$program" root/bin/
  ldd "$program" | grep -oE '/[^ ]+' | while read -r lib; do cp --parents -L "$lib" root; done
done
(cd root && find . | cpio --quiet -o -H newc | gzip -1) > initrd.gz

# boot TASK SECONDS BLOCKDEV...: runs the VM and prints what it says.
boot() {
  local task=$1 seconds=$2
  shift 2
  timeout --kill-after=5 "$seconds" qemu-system-x86_64 \
    -machine q35,accel=kvm -cpu host -smp 2 -m 768 \
    -kernel "$kernel/vmlinuz" -initrd initrd.gz -append "console=ttyS0 panic=-1 quiet TASK=$task" "$@" \
    -device virtio-blk-pci,drive=test,write-cache=on,logical_block_size=4096,physical_block_size=4096,discard=off,write-zeroes=off \
    -display none -monitor none -serial stdio -nic none -no-reboot < /dev/null 2>&1 | tr -d '\r'
}

mkdir recording
timeout 120 "$host" serve "$work/disk.sock" "$size" recording &
server=$!
for _ in $(seq 100); do [ -S disk.sock ] && break; sleep 0.05; done
boot record 90 \
  -blockdev "driver=nbd,node-name=net,server.type=unix,server.path=$work/disk.sock,export=disk,cache.direct=on,cache.no-flush=off" \
  -blockdev driver=raw,node-name=test,file=net,cache.direct=on,cache.no-flush=off | tee record.log
wait "$server" || fail "the disk server reported a problem"
grep -q '^GUEST_OK' record.log || fail "the recording didn't finish"
id=$(awk '$1 == "ID" { print $2 }' record.log)
[ "${#id}" = 40 ] || fail "no node ID"

# marked NAME: the line of the recording on which the VM wrote that mark.
marked() {
  local at
  at=$(grep -abo -m1 "BLEEDTEST MARK $1" recording/blocks.bin | head -1 | cut -d: -f1)
  awk -v c=$((at / 4096)) '$1 == "W" { for (i = 5; i <= NF; i++) if ($i == c) print NR }' recording/events.txt
}
from=$(marked START)
to=$(marked END)
[ -n "$from" ] && [ -n "$to" ] || fail "the marks are missing"
events=$(($(wc -l < recording/events.txt) - 1))

# check NAME EVENTS: what Valkey finds if the power is cut after that many events.
check() {
  "$host" image recording "$2" none "$1.img" > /dev/null
  boot check 40 -blockdev "driver=file,node-name=file,filename=$1.img" -blockdev driver=raw,node-name=test,file=file > "$1.log"
  rm "$1.img"
}
# The line of a flush that finished is also how many events there are, plus one for the header.
mapfile -t cuts < <(awk -v a="$from" -v b="$to" '$1 == "f" && NR > a && NR < b { print NR - 1 }' recording/events.txt)
echo "$events events; cutting the power after ${#cuts[@]} flushes"
check end "$events" &
for cut in "${cuts[@]}"; do
  while [ "$(jobs -rp | wc -l)" -ge 4 ]; do wait -n; done
  check "cut-$cut" "$cut" &
done
wait

lost=0
empty=0
for cut in "${cuts[@]}"; do
  read -r _ mounted bytes now < <(grep '^RESULT' "cut-$cut.log") || { cat "cut-$cut.log"; fail "no result for event $cut"; }
  verdict=same
  if [ "$now" != "$id" ]; then verdict=LOST; lost=$((lost + 1)); fi
  if [ "$bytes" = 0 ]; then empty=$((empty + 1)); fi
  echo "after event $cut: $mounted, nodes.conf has $bytes bytes, identity $verdict ($now)"
done
grep -h '^LOG' cut-*.log | sort | uniq -c | sort -rn | head -3 || true
# A control: with no power cut, both versions must keep their identity.
grep -q "^RESULT mounted [1-9][0-9]* $id\$" end.log || { cat end.log; fail "Valkey lost its identity without a power cut"; }
echo "TOTAL: identity lost in $lost of ${#cuts[@]} power cuts, nodes.conf empty in $empty"
[ "${#cuts[@]}" -ge 5 ] || fail "too few power cuts to prove anything"
if [ "$expect" = lost ]; then
  { [ "$lost" -gt 0 ] && [ "$empty" -gt 0 ]; } || fail "the bug didn't show up"
else
  { [ "$lost" = 0 ] && [ "$empty" = 0 ]; } || fail "the fixed version lost data too"
fi
echo "PASS: $expect, as expected"
