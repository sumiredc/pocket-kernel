set -e
port=$PK_PARAM_DB_PORT
mkdir -p /etc/app /var/log/app

cat > /usr/local/bin/start-db <<SH
#!/bin/sh
# 練習用の DB（接続を受け付けるだけ）
setsid nc -lk 127.0.0.1 $port </dev/null >/dev/null 2>&1 &
SH
chmod +x /usr/local/bin/start-db

cat > /usr/local/bin/app-worker <<'SH'
#!/bin/sh
# アプリ: 5 秒ごとに DB へ接続を試し、結果をログに書く
while :; do
  . /etc/app/app.conf
  if nc -z -w 2 "$DB_HOST" "$DB_PORT" </dev/null >/dev/null 2>&1; then
    echo "$(date '+%F %T') INFO connected to $DB_HOST:$DB_PORT"
  else
    addr=$(getent hosts "$DB_HOST" | awk '{print $1}')
    echo "$(date '+%F %T') ERROR could not connect to $DB_HOST ($addr):$DB_PORT: connection refused"
  fi
  sleep 5
done >> /var/log/app/app.log
SH
chmod +x /usr/local/bin/app-worker

conf_port=$port
[ "$PK_VARIANT" = wrong-port ] && conf_port=$((port + 1))
printf 'DB_HOST=db.internal\nDB_PORT=%s\n' "$conf_port" > /etc/app/app.conf

db_addr=127.0.0.1
[ "$PK_VARIANT" = wrong-hosts ] && db_addr=127.0.0.$PK_PARAM_WRONG_OCTET
echo "$db_addr db.internal" >> /etc/hosts

[ "$PK_VARIANT" = db-stopped ] || /usr/local/bin/start-db
sleep 0.3
setsid /usr/local/bin/app-worker </dev/null >/dev/null 2>&1 &
sleep 0.5
