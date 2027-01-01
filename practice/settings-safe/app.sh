# Keeps one number in a settings file. Each request is a new number, and the reply is "saved".
file=/data/settings

if [ -e $file ]; then
  grep -qx 'value=[0-9][0-9]*' $file || { echo "the settings file is damaged"; exit 1; }
fi

save() {
  echo "value=$1" > $file.tmp || exit 1
  fsync $file.tmp || exit 1
  mv $file.tmp $file || exit 1
  fsync /data || exit 1
}

mkfifo /tmp/requests /tmp/replies
touch /tmp/ready
while :; do
  read -r value < /tmp/requests
  save "$value"
  echo saved > /tmp/replies
done
