for i in $(seq 10); do
  echo "$i" > /tmp/requests
  read -r reply < /tmp/replies
  [ "$reply" = saved ] || exit 1
  ack "value $i"
  sleep 0.2
done
