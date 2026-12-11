set -e
case "$PK_VARIANT" in
wrong-hosts) sed -i 's/^127\.0\.0\.[0-9]* db\.internal$/127.0.0.1 db.internal/' /etc/hosts ;;
wrong-port) sed -i "s/^DB_PORT=.*/DB_PORT=$PK_PARAM_DB_PORT/" /etc/app/app.conf ;;
db-stopped) /usr/local/bin/start-db; sleep 0.3 ;;
esac
