set -e
case "$PK_VARIANT" in
missing-semicolon) sed -i "s/listen $PK_PARAM_PORT\$/listen $PK_PARAM_PORT;/" /etc/nginx/http.d/default.conf ;;
bad-log-path) mkdir -p /var/log/nginx-app ;;
port-squatter) pkill -x nc ;;
esac
sleep 0.2
nginx </dev/null
sleep 0.3
