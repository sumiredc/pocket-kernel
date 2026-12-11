# アプリが動いていて、空きが 24MB 以上ある
pgrep -f /usr/local/bin/app-writer >/dev/null || exit 1
avail=$(df -k /var/log/app | awk 'NR == 2 { print $4 }')
[ "$avail" -ge $((24 * 1024)) ] || exit 1
