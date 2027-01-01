# Runs in the VM: starts Valkey on a disk that lost power.
mount -t xfs /dev/vda /data || finish "RESULT no-mount - -"
size=$(stat -c %s /data/nodes.conf 2>/dev/null || echo missing)
id=no-start
if start_valkey; then id=$(cli cluster myid); fi
grep -E 'No cluster configuration found|Taking responsibility|corrupted cluster' /tmp/valkey.log | sed 's/^/LOG /'
finish "RESULT mounted $size $id"
