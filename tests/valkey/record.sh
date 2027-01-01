# Runs in the VM: uses Valkey as issue 5984 describes, with its default settings.
must() { [ "$(cli "$@")" = OK ] || finish "GUEST_FAIL $*"; }
# Marks a moment in the recording. It goes straight to the disk, but doesn't flush it.
mark() {
  printf '%-4096s' "BLEEDTEST MARK $1" > /tmp/mark
  dd if=/tmp/mark of=/data/mark-$1 bs=4096 count=1 oflag=direct 2>/dev/null || finish "GUEST_FAIL mark"
}

mkfs.xfs -q -K /dev/vda || finish "GUEST_FAIL mkfs"
mount -t xfs /dev/vda /data || finish "GUEST_FAIL mount"
start_valkey || { cat /tmp/valkey.log; finish "GUEST_FAIL start"; }
must cluster addslotsrange 0 16383
must cluster saveconfig
sync
echo "ID $(cli cluster myid)"
# From here on, a good nodes.conf is safely on the disk.
mark START
for i in 1 2 3 4 5 6 7 8 9 10; do
  must cluster delslots 16000
  must cluster addslots 16000
  for _ in $(seq 50); do cli cluster info | grep -q cluster_state:ok && break; sleep 0.1; done
  must set k3 "$i"
  # By default, Valkey flushes its data once a second.
  sleep 1.2
done
mark END
kill -9 $server
wait $server
umount /data || finish "GUEST_FAIL umount"
finish GUEST_OK
