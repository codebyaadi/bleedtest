# Each line on standard input is a note that the app said was saved.
while read -r note; do
  grep -qxF "$note" /data/notes 2>/dev/null || { echo "\"$note\" is missing"; exit 1; }
done
