#!/usr/bin/env bash
# Builds the small Linux system that runs apps in Bleedtest's virtual machines.
# usage: build.sh FOLDER   (creates FOLDER/vmlinuz and FOLDER/base.cpio)
# Needs: busybox-static cpio e2fsprogs xfsprogs kmod zstd
set -euo pipefail
here=$(dirname "$(realpath "$0")")
mkdir -p "$1"
cd "$1"
bash "$here/get-kernel.sh" kernel
cp kernel/vmlinuz vmlinuz
mkdir -p root/{bin,dev,proc,sys,tmp,etc,disk,data}
cp "$(command -v busybox)" root/bin/busybox
cp -r kernel/modules root/modules
cp "$here/init" root/init
cp "$here/ack" root/bin/ack
chmod +x root/init root/bin/ack
# add PROGRAM NAME: copies a program and its libraries.
add() {
  cp "$1" "root/bin/$2"
  ldd "$1" | grep -oE '/[^ ]+' | while read -r lib; do cp --parents -L "$lib" root; done
}
add "$(command -v mkfs.xfs || echo /sbin/mkfs.xfs)" mkfs.xfs
# BusyBox has its own, smaller `mke2fs`, so this one needs another name.
add "$(command -v mke2fs || echo /sbin/mke2fs)" make-ext4
cp /etc/mke2fs.conf root/etc/
# Ubuntu's BusyBox has no `fsync`. The full `sync` does the same when it is given files or folders.
add "$(command -v sync)" fsync
(cd root && find . | cpio --quiet -o -H newc) > base.cpio
rm -r root kernel
