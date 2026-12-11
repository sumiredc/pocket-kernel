set -e
mkdir -p /var/log/app
mount -t tmpfs -o size=32m tmpfs /var/log/app

cat > /usr/local/bin/app-writer <<'SH'
#!/bin/sh
# アプリ: ログを開いたまま、5 秒ごとに 1 行書く
exec 3>>/var/log/app/app.log
while :; do
  echo "$(date '+%F %T') INFO batch step done" >&3
  sleep 5 3>&-
done
SH
chmod +x /usr/local/bin/app-writer
setsid /usr/local/bin/app-writer </dev/null >/dev/null 2>&1 &
sleep 0.3

# 大きくなったログ。アプリが開いたまま削除される
big=$PK_PARAM_BIG_MB
[ "$PK_VARIANT" = deleted-only ] && big=$((big + 14))
yes "2026-12-01 03:00:00 INFO batch step done (verbose trace)" | head -c "$((big * 1024 * 1024))" >> /var/log/app/app.log
rm /var/log/app/app.log

if [ "$PK_VARIANT" = deleted-and-dump ]; then
  mkdir -p /var/log/app/.cache
  yes "heap" | head -c "$((PK_PARAM_DUMP_MB * 1024 * 1024))" > /var/log/app/.cache/heap.dump
fi
