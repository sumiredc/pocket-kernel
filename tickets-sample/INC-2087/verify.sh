[ -r /etc/app/app.conf ] || exit 1
. /etc/app/app.conf
[ "$DB_HOST" = db.internal ] || exit 1
nc -z -w 2 "$DB_HOST" "$DB_PORT" </dev/null >/dev/null 2>&1 || exit 1
