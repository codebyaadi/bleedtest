# Adds each request to a file of notes, and replies "saved" without an fsync.
mkfifo /tmp/requests /tmp/replies
touch /tmp/ready
while :; do
  read -r note < /tmp/requests
  echo "note $note" >> /data/notes
  echo saved > /tmp/replies
done
