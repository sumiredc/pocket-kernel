set -e
port=$PK_PARAM_PORT
mkdir -p /run/nginx /var/www/app /var/log/nginx
echo '<h1>app is running</h1>' > /var/www/app/index.html

listen="listen $port;"
error_log=""
case "$PK_VARIANT" in
missing-semicolon) listen="listen $port" ;;
bad-log-path) error_log="    error_log /var/log/nginx-app/error.log;" ;;
esac
cat > /etc/nginx/http.d/default.conf <<CONF
server {
    $listen
    server_name _;
$error_log
    root /var/www/app;
}
CONF

if [ "$PK_VARIANT" = port-squatter ]; then
  setsid nc -lk 127.0.0.1 "$port" </dev/null >/dev/null 2>&1 &
  sleep 0.3
fi

# 関係の無いプロセスを動かしておく
i=0
while [ "$i" -lt "$PK_PARAM_WORKERS" ]; do
  setsid sleep 86400 </dev/null >/dev/null 2>&1 &
  i=$((i + 1))
done

# nginx を起動して失敗させ、エラーをログに残す
nginx </dev/null >/dev/null 2>&1 || true
