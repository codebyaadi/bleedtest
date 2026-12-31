#!/usr/bin/env bash
# Boots a Linux VM that formats and uses the recording disk, then checks the recording (M1).
# usage: disk-vm.sh PATH_TO_BLEED_HOST PATH_TO_KERNEL
set -euo pipefail
host=$(realpath "$1")
kernel=$(realpath "$2")
work=$(mktemp -d)
cd "$work"
size=$((256 * 1024 * 1024))
files=20
fail() { echo "FAIL: $1"; exit 1; }

echo "== build the VM's system"
mkdir -p root/{bin,dev,proc,sys,mnt,tmp,etc}
cp "$(command -v busybox)" root/bin/busybox
mke2fs=$(command -v mke2fs || echo /sbin/mke2fs)
# BusyBox has its own, smaller `mke2fs`, so this one needs another name.
cp "$mke2fs" root/bin/make-ext4
ldd "$mke2fs" | grep -oE '/[^ ]+' | while read -r lib; do cp --parents -L "$lib" root; done
cp /etc/mke2fs.conf root/etc/
cat > root/init <<GUEST
#!/bin/busybox sh
/bin/busybox --install -s /bin
export PATH=/bin
mount -t devtmpfs dev /dev
mount -t proc proc /proc
mount -t sysfs sys /sys
exec > /dev/ttyS0 2>&1
die() { echo "GUEST_FAIL \$1"; sync; poweroff -f; }
flushes() { awk '{ print \$16 }' /sys/block/vda/stat; }

echo
echo "CACHE \$(cat /sys/block/vda/queue/write_cache)"
echo "BLOCK \$(cat /sys/block/vda/queue/logical_block_size)"
echo "DISCARD \$(cat /sys/block/vda/queue/discard_max_bytes)"
make-ext4 -q -t ext4 /dev/vda || die mkfs
mount -t ext4 /dev/vda /mnt || die mount
for i in \$(seq $files); do
  before=\$(flushes)
  dd if=/dev/urandom of=/mnt/file\$i bs=1024 count=\$((i * 7)) conv=fsync 2>/dev/null || die write
  [ "\$(flushes)" -gt "\$before" ] || die "fsync \$i sent no flush"
done
cd /mnt && sha256sum file* > /tmp/sums; cd /
umount /mnt || die umount
echo 3 > /proc/sys/vm/drop_caches
mount -t ext4 /dev/vda /mnt || die remount
cd /mnt && sha256sum -c -s /tmp/sums || die "files changed after a remount"
cd /
sed 's/^/SUM /' /tmp/sums
umount /mnt || die "second umount"
echo "FLUSHES \$(flushes)"
echo GUEST_OK
poweroff -f
GUEST
chmod +x root/init
(cd root && find . | cpio --quiet -o -H newc | gzip -1) > initrd.gz

echo "== run it"
mkdir recording
timeout 120 "$host" serve "$work/disk.sock" "$size" recording &
server=$!
for _ in $(seq 100); do [ -S disk.sock ] && break; sleep 0.05; done
timeout --kill-after=5 90 qemu-system-x86_64 \
  -machine q35,accel=kvm -cpu host -smp 2 -m 512 \
  -kernel "$kernel" -initrd initrd.gz -append "console=ttyS0 panic=-1 quiet" \
  -blockdev "driver=nbd,node-name=net,server.type=unix,server.path=$work/disk.sock,export=disk,cache.direct=on,cache.no-flush=off" \
  -blockdev driver=raw,node-name=test,file=net,cache.direct=on,cache.no-flush=off \
  -device virtio-blk-pci,drive=test,write-cache=on,logical_block_size=4096,physical_block_size=4096,discard=off,write-zeroes=off \
  -display none -monitor none -serial stdio -nic none -no-reboot < /dev/null 2>&1 | tr -d '\r' | tee vm.log
wait "$server" || fail "the disk server reported a problem"

echo "== check what the VM saw"
grep -q '^GUEST_OK' vm.log || fail "the VM didn't finish"
grep -q '^CACHE write back' vm.log || fail "the disk has no write-back cache"
grep -q '^BLOCK 4096' vm.log || fail "the block size isn't 4096"
grep -q '^DISCARD 0' vm.log || fail "discard is on"

echo "== check the recording"
events=$(($(wc -l < recording/events.txt) - 1))
guest_flushes=$(awk '$1 == "FLUSHES" { print $2 }' vm.log)
our_flushes=$(grep -c '^F ' recording/events.txt)
echo "$events events; flushes: $guest_flushes sent by the VM, $our_flushes recorded"
# QEMU may add its own when it closes the disk, but none may go missing.
[ "$our_flushes" -ge "$guest_flushes" ] || fail "flushes went missing"

# files_match IMAGE: every file has the contents that the VM saw.
files_match() {
  while read -r _ sum name; do
    debugfs -R "dump /$name out.bin" "$1" 2>/dev/null
    [ "$(sha256sum < out.bin | cut -d' ' -f1)" = "$sum" ] || { echo "$name differs"; return 1; }
  done < <(grep '^SUM ' vm.log)
}
"$host" image recording all all final.img
e2fsck -fn final.img > fsck.txt 2>&1 || { cat fsck.txt; fail "the rebuilt disk is damaged"; }
files_match final.img || fail "the rebuilt disk has wrong files"
# The VM unmounted the disk, so nothing that matters may still be optional.
"$host" image recording all none flushed.img
e2fsck -fn flushed.img > fsck.txt 2>&1 || { cat fsck.txt; fail "the disk is damaged after losing optional blocks"; }
files_match flushed.img || fail "files are wrong after losing optional blocks"

echo "== cut the power around the last $files flushes, losing everything optional"
# ext4 promises to recover from any of these by replaying its journal. Just before a flush finishes,
# everything since the previous flush can be lost. Just after, those writes must be there.
checked=0
lost=0
for line in $(grep -n '^f ' recording/events.txt | tail -"$files" | cut -d: -f1); do
  for event in $((line - 2)) $((line - 1)); do
    optional=$("$host" image recording "$event" none cut.img | grep -oE '[0-9]+ optional' | cut -d' ' -f1)
    lost=$((lost + optional))
    status=0
    e2fsck -fp cut.img > fsck.txt 2>&1 || status=$?
    [ "$status" -le 1 ] || { cat fsck.txt; fail "ext4 didn't recover after event $event (e2fsck $status)"; }
    checked=$((checked + 1))
  done
done
echo "ext4 recovered from $checked power cuts, which lost $lost blocks in total"
[ "$lost" -gt 0 ] || fail "no power cut lost anything, so this proved nothing"
echo "PASS: disk in a VM"
