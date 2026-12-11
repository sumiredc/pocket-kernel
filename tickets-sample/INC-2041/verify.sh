pidof nginx >/dev/null || exit 1
body=$(curl -s -m 2 "http://localhost:$PK_PARAM_PORT/" </dev/null) || exit 1
case "$body" in
*"app is running"*) exit 0 ;;
esac
exit 1
