#!/usr/bin/env bash
# Follows the steps in Valkey issue 5984 without Bleedtest, as a result to compare ours with.
# Needs root. usage: reference.sh FOLDER_WITH_VALKEY lost|safe PORT
set -euo pipefail
programs=$(realpath "$1")
expect=$2
port=$3
work=$(mktemp -d)
mnt=$work/mnt
mkdir "$mnt"
server() {
  "$programs/valkey-server" --port "$port" --dir "$mnt" --cluster-enabled yes --appendonly yes \
    --daemonize yes --logfile "$work/$1.log" > /dev/null
  for _ in $(seq 100); do cli ping 2>/dev/null | grep -q PONG && return; sleep 0.05; done
  echo "FAIL: Valkey didn't start"; cat "$work/$1.log"; exit 1
}
cli() { "$programs/valkey-cli" -p "$port" "$@"; }
pid() { cli info server | tr -d '\r' | awk -F: '/^process_id:/ { print $2 }'; }

truncate -s 1G "$work/disk.img"
loop=$(losetup -f --show "$work/disk.img")
mkfs.xfs -q -f "$loop"
mount "$loop" "$mnt"
server before
cli cluster addslotsrange 0 16383 > /dev/null
cli cluster saveconfig > /dev/null
sync -f "$mnt"
before=$(cli cluster myid)
old=$(pid)
cli cluster delslots 16000 > /dev/null
cli cluster addslots 16000 > /dev/null
until cli cluster info | grep -q cluster_state:ok; do sleep 0.1; done
cli set k3 v > /dev/null
sleep 2
xfs_io -x -c shutdown "$mnt"
kill -9 "$old"
while kill -0 "$old" 2>/dev/null; do sleep 0.05; done
umount "$mnt"
mount "$loop" "$mnt"
size=$(stat -c %s "$mnt/nodes.conf")
server after
after=$(cli cluster myid)
kill -9 "$(pid)"
sleep 0.2
umount "$mnt"
losetup -d "$loop"

result=safe
if [ "$before" != "$after" ]; then result=lost; fi
echo "reference: nodes.conf has $size bytes, identity $result ($before -> $after)"
[ "$result" = "$expect" ] || { echo "FAIL: expected $expect"; exit 1; }
