# Keeps one number in a settings file. Each request is a new number, and the reply is "saved".
file=/data/settings

if [ -e $file ]; then
  grep -qx 'value=[0-9][0-9]*' $file || { echo "the settings file is damaged"; exit 1; }
fi

save() {
  echo "value=$1" > $file.tmp
  fsync $file.tmp
  mv $file.tmp $file
  fsync /data
}

mkfifo /tmp/requests /tmp/replies
touch /tmp/ready
while :; do
  read -r value < /tmp/requests
  save "$value"
  echo saved > /tmp/replies
done
