#!/bin/bash
# CI の UI テストの間、マシンとアプリの様子を記録し、失敗したときにログを集める。
# UI テストが VM の起動中に応答しなくなる失敗の原因を見分けるための材料で、テストの結果には影響させない。
#
#   scripts/ci-ui-diagnostics.sh record <dir>                 # 止められるまで、数秒おきに記録する（裏で動かす）
#   scripts/ci-ui-diagnostics.sh collect <dir> <udid> <start>  # <start>（エポック秒）から今までのログを集める
#
# 記録（<dir>/samples.log）の読み方。各記録は「=== <エポック秒>」で始まり、xcresult の操作の時刻と照らし合わせられる。
# - app threads: アプリのスレッドごとの CPU。最初の行がメインスレッド。Go のコアも同じプロセスにあるので、
#   メインスレッドが高ければメインスレッドの詰まり、メインスレッド以外（主に Go）が高ければ VM、
#   全部ほぼ 0 なら待っているかシミュレータの停止。%CPU は時間で減衰する平均なので、TIME（累積）の差もあわせて見る
# - top: マシン全体で CPU を多く使うプロセス。シミュレータの中の裏の処理（Apple Intelligence の準備など）もここに出る
# - sysctl: スワップの量、負荷の平均、メモリの逼迫の段階（kern.memorystatus_vm_pressure_level: 1 普通、2 警告、4 危険）
set -u

cmd=${1:-}
dir=${2:?出力先のディレクトリ}
mkdir -p "$dir"

case "$cmd" in
record)
  trap 'exit 0' INT TERM
  while :; do
    {
      echo "=== $(date +%s)"
      echo "--- sysctl"
      sysctl vm.swapusage vm.loadavg kern.memorystatus_vm_pressure_level 2>&1
      echo "--- app threads"
      # UI テストはテストごとにアプリを起動し直すので、pid は毎回引き直す
      pid=$(pgrep -n -f 'PocketKernel\.app/PocketKernel( |$)' || true)
      if [ -n "$pid" ]; then ps -M -p "$pid" 2>&1; else echo "(アプリは動いていない)"; fi
      echo "--- top"
      # 1 回目の %CPU は正しくないので、2 回目だけを残す
      top -l 2 -s 1 -o cpu -n 12 -stats pid,command,cpu,time,mem 2>&1 | awk '/^Processes:/ { n++ } n == 2'
    } >> "$dir/samples.log"
    sleep 4
  done
  ;;
collect)
  udid=${3:?シミュレータの udid}
  start=${4:?開始のエポック秒}
  from=$(date -r "$start" '+%Y-%m-%d %H:%M:%S')
  to=$(date '+%Y-%m-%d %H:%M:%S')
  # アプリは何もログを出さないので、シミュレータ全体を残す
  if xcrun simctl list devices booted | grep -q "$udid"; then
    xcrun simctl spawn "$udid" log show --style compact --start "$from" --end "$to" 2>&1 | gzip > "$dir/simulator.log.gz"
  else
    echo "シミュレータが起動していないので、シミュレータのログは集めなかった" > "$dir/simulator.log.skipped"
  fi
  log show --style compact --start "$from" --end "$to" \
    --predicate 'process == "testmanagerd" OR process == "CoreSimulatorService" OR subsystem BEGINSWITH "com.apple.CoreSimulator"' \
    2>&1 | gzip > "$dir/host.log.gz"
  # UI テストの間にできたクラッシュとハングの報告
  mkdir -p "$dir/DiagnosticReports"
  for d in "$HOME/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports; do
    [ -d "$d" ] || continue
    find "$d" -type f -newermt "$from" -exec cp {} "$dir/DiagnosticReports/" \; 2>/dev/null
  done
  echo "$from から $to までを集めた" > "$dir/collected.txt"
  ;;
*)
  echo "使い方: $0 record <dir> | collect <dir> <udid> <start>" >&2
  exit 2
  ;;
esac
