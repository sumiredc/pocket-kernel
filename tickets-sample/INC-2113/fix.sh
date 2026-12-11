set -e
pid=$(pgrep -f /usr/local/bin/app-writer | head -n 1)
: > "/proc/$pid/fd/3"
for p in $(pgrep sleep); do
  [ -e "/proc/$p/fd/3" ] && : > "/proc/$p/fd/3" || true
done
rm -rf /var/log/app/.cache
