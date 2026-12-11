code=$(cat /tmp/pk-verify 2>/dev/null || echo 1)
[ "$code" = sleep ] && sleep 60
exit "$code"
