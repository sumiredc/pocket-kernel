set -e
# アプリが開いたままの、削除された app.log を空にする。fd の番号は決め打ちせず、指す先で探す
for fd in /proc/[0-9]*/fd/*; do
  case "$(readlink "$fd" 2>/dev/null)" in
  "/var/log/app/app.log (deleted)") : > "$fd" ;;
  esac
done
rm -rf /var/log/app/.cache
