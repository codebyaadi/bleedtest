# Each line on standard input is something the app said was saved.
want=0
while read -r _ value; do want=$value; done
have=$(sed -n 's/^value=//p' /data/settings 2>/dev/null)
# A newer value is fine: the power can go out between saving and saying so.
[ "${have:-0}" -ge "$want" ] && exit 0
echo "the app said $want was saved, but the file has ${have:-nothing}"
exit 1
