# ログ領域が元の 32MB の tmpfs のままで、アプリが動いていて、
# アプリが開いているログが空き容量を食っておらず、空きが 24MB 以上ある
grep -q '^tmpfs /var/log/app tmpfs .*size=32768k' /proc/mounts || exit 1
[ "$(grep -c ' /var/log/app ' /proc/mounts)" = 1 ] || exit 1
pid=$(pgrep -f /usr/local/bin/app-writer | head -n 1)
[ -n "$pid" ] || exit 1
for fd in /proc/"$pid"/fd/*; do
  case "$(readlink "$fd" 2>/dev/null)" in
  /var/log/app/app.log*)
    size=$(stat -L -c %s "$fd" 2>/dev/null)
    [ "${size:-99999999}" -lt 1048576 ] || exit 1
    ;;
  esac
done
avail=$(df -k /var/log/app 2>/dev/null | awk 'NR == 2 { print $4 }')
[ "${avail:-0}" -ge $((24 * 1024)) ] || exit 1
