#!/bin/bash
# CI の UI テストの間、マシンとアプリの様子を記録し、失敗したときにログを集める。
# UI テストが VM の起動中に応答しなくなる失敗の原因を見分けるための材料で、テストの結果には影響させない。
#
#   scripts/ci-ui-diagnostics.sh record <dir>                 # 止められるまで、数秒おきに記録する（裏で動かす）
#   scripts/ci-ui-diagnostics.sh collect <dir> <udid> <start>  # <start>（エポック秒）から今までのログを集める
#
# 記録の読み方は、CI のワークフローの UI tests の手順のコメントにある。
set -u

cmd=${1:-}
case "$cmd" in
record | collect) ;;
*)
  echo "使い方: $0 record <dir> | collect <dir> <udid> <start>" >&2
  exit 2
  ;;
esac
dir=${2:?出力先のディレクトリ}
mkdir -p "$dir"

# limit <秒> <コマンド...>: 時間を超えたら止める。ログの収集でジョブの時間切れを招かないため
limit() {
  local secs=$1
  shift
  "$@" &
  local p=$!
  (sleep "$secs" && kill "$p" 2>/dev/null && echo "${secs} 秒で打ち切った: $*" >> "$dir/collected.txt") 2>/dev/null &
  local w=$!
  wait "$p" 2>/dev/null
  local rc=$?
  pkill -P "$w" 2>/dev/null
  kill "$w" 2>/dev/null
  wait "$w" 2>/dev/null
  return "$rc"
}

# main_thread: ps -M の出力から、メインスレッドの「pid 状態 累積の CPU 時間（1/100 秒）」を出す
main_thread() {
  awk 'NR == 2 {
    n = split($7 ":" $8, t, ":")
    print $2, substr($5, 1, 1), int((t[1] * 60 + t[2] + t[3] * 60 + t[4]) * 100 + 0.5)
  }'
}

# is_stalled <前の main_thread> <今の main_thread>: 同じプロセスが U のまま、その間の CPU 時間が 0.2 秒以下か
is_stalled() {
  local pid0 stat0 cpu0 pid1 stat1 cpu1
  read -r pid0 stat0 cpu0 <<< "$1"
  read -r pid1 stat1 cpu1 <<< "$2"
  [ -n "$pid1" ] && [ "$pid0" = "$pid1" ] && [ "$stat1" = U ] && [ $((cpu1 - cpu0)) -le 20 ]
}

case "$cmd" in
record)
  trap 'exit 0' INT TERM
  stalled=0 # メインスレッドが止まっている記録が続いた回数
  last=     # 前の記録の pid と、メインスレッドの累積の CPU 時間
  stacks=0  # 残したスタックの数
  max_stacks=5
  # 呼び出した手順のシェルが無くなったら終わる。キャンセルや時間切れでは、手順の後の kill まで届かないため
  while kill -0 "$PPID" 2>/dev/null; do
    {
      echo "=== $(date +%s)"
      echo "--- sysctl"
      sysctl vm.swapusage vm.loadavg kern.memorystatus_vm_pressure_level 2>&1
      echo "--- app threads"
      # UI テストはテストごとにアプリを起動し直すので、pid は毎回引き直す
      pid=$(pgrep -n -f 'PocketKernel\.app/PocketKernel( |$)' || true)
      threads=
      if [ -n "$pid" ]; then threads=$(ps -M -p "$pid" 2>&1); echo "$threads"; else echo "(アプリは動いていない)"; fi
      echo "--- top"
      # 1 回目の %CPU は正しくないので、2 回目だけを残す
      top -l 2 -s 1 -o cpu -n 12 -stats pid,command,cpu,time,mem 2>&1 | awk '/^Processes:/ { n++ } n == 2'
    } >> "$dir/samples.log"
    # 2 行目がメインスレッド。割り込めない待ち（U）で、前の記録から CPU をほとんど使っていないことが 2 回続いたら、
    # 止まっている間にスタックを残す。CPU 時間も見るのは、読み書きの合間に見えただけの、動いているものを数えないため。
    # 止まるたびに 1 つ。sample は調べる間アプリを何度も止めるので、続いているときは取り直さない
    now=$(main_thread <<< "$threads")
    if is_stalled "$last" "$now"; then stalled=$((stalled + 1)); else stalled=0; fi
    last=$now
    if [ "$stalled" -eq 2 ] && [ "$stacks" -lt "$max_stacks" ]; then
      stacks=$((stacks + 1))
      echo "$(date +%s) メインスレッドが止まっている。スタック: main-stall-$stacks.txt" >> "$dir/collected.txt"
      # マシンが詰まっていると、1 秒の採取にも 30 秒では足りなかった
      limit 90 sample "$pid" 1 -mayDie -file "$dir/main-stall-$stacks.txt" > /dev/null 2>&1
    fi
    sleep 4
  done
  ;;
collect)
  udid=${3:?シミュレータの udid}
  start=${4:?開始のエポック秒}
  from=$(date -r "$start" '+%Y-%m-%d %H:%M:%S')
  to=$(date '+%Y-%m-%d %H:%M:%S')
  # アプリは何もログを出さないので、シミュレータ全体を残す。xcodebuild は終わるとシミュレータを止めるが、
  # ログはシミュレータの中に残っているので、起動し直して読む
  booted=yes
  if ! xcrun simctl list devices booted | grep -q "$udid"; then
    booted=no
    limit 180 xcrun simctl bootstatus "$udid" -b > /dev/null 2>&1
  fi
  if xcrun simctl list devices booted | grep -q "$udid"; then
    limit 300 xcrun simctl spawn "$udid" log show --style compact --start "$from" --end "$to" > "$dir/simulator.log" 2>&1
    gzip -f "$dir/simulator.log"
    [ "$booted" = yes ] || xcrun simctl shutdown "$udid" > /dev/null 2>&1
  else
    echo "シミュレータを起動できなかったので、シミュレータのログは集めなかった" > "$dir/simulator.log.skipped"
  fi
  limit 120 log show --style compact --start "$from" --end "$to" \
    --predicate 'process == "testmanagerd" OR process == "CoreSimulatorService" OR subsystem BEGINSWITH "com.apple.CoreSimulator"' \
    > "$dir/host.log" 2>&1
  gzip -f "$dir/host.log"
  # UI テストの間にできたクラッシュとハングの報告
  mkdir -p "$dir/DiagnosticReports"
  for d in "$HOME/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports; do
    [ -d "$d" ] || continue
    find "$d" -type f -newermt "$from" -exec cp {} "$dir/DiagnosticReports/" \; 2>/dev/null
  done
  echo "$from から $to までを集めた" >> "$dir/collected.txt"
  ;;
esac
