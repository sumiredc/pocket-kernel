#!/bin/bash
# CI の UI テストの前に、シミュレータの起動を待ち、落ち着かせる。
#   scripts/ci-sim-settle.sh <udid>
# 起動に失敗したときだけ失敗する。落ち着かなくても、上限の時間でテストに進む。
set -u

udid=${1:?シミュレータの udid}
limit=${PK_SETTLE_LIMIT:-180} # 待つ上限の秒数
idle_min=30                   # CPU の空き（%）がこれ以上の計測が
need=3                        # 続けてこの回数あれば、落ち着いたとみなす

start=$SECONDS
xcrun simctl bootstatus "$udid" || exit 1
echo "起動を待った時間: $((SECONDS - start)) 秒"

# stop <launchd の名前>: シミュレータの中のサービスを止め、起動し直されないようにする
stop() {
  xcrun simctl spawn "$udid" launchctl disable "user/foreground/$1"
  xcrun simctl spawn "$udid" launchctl bootout "user/foreground/$1"
  # bootout は終わるのを待たずに戻ることがあるので、一覧から消えるまで少し待つ
  local n
  for n in 1 2 3 4 5 6 7 8 9 10; do
    xcrun simctl spawn "$udid" launchctl list | awk -v l="$1" '$3 == l { f = 1 } END { exit !f }' || return 0
    [ "$n" -eq 10 ] || sleep 1
  done
  echo "::warning::シミュレータの $1 を止められなかった"
}
memory() {
  echo "$1: $(top -l 1 -n 0 | grep '^PhysMem')、逼迫の段階 $(sysctl -n kern.memorystatus_vm_pressure_level)（1 普通、2 警告、4 危険）"
}

memory "止める前のメモリ"
# プッシュ通知の apsd を止める。CI では接続に失敗し続けて大量のログを出し、ログを扱う diagnosticd と合わせて
# CPU を使い続ける（失敗した回のシミュレータのログの約 6 割が apsd だった）。アプリはプッシュ通知を使わない
stop com.apple.apsd
# 壁紙（PosterBoard）とウィジェット（chronod）を止める。それぞれが数十個の拡張を動かし、合わせて約 1.5GB を使う。
# CI の Mac はメモリが 7GB しか無く、足りなくなるとアプリの読み込みが待たされる。アプリはどちらも使わない
stop com.apple.PosterBoard
stop com.apple.chronod
memory "止めた後のメモリ"

# Mac の Spotlight の索引作りを止める。テストの間も mds と mds_stores がディスクを読み書きし続け、アプリの読み込みを待たせる。
# 使い捨ての CI の Mac だけで行う。手元で動かしたときに、その Mac の設定を変えないため
if [ "${GITHUB_ACTIONS:-}" = true ]; then
  sudo -n mdutil -a -i off > /dev/null || echo "::warning::Spotlight の索引作りを止められなかった"
fi

# load average は使わない。ディスクを待つプロセスも数えるので、CPU が空いていても数百のまま下がらない
start=$SECONDS
ok=0
while [ $((SECONDS - start)) -lt "$limit" ]; do
  # 1 回目の値は起動からの平均なので、2 回目を使う
  idle=$(top -l 2 -s 3 -n 0 | sed -nE 's/^CPU usage:.* ([0-9]+)(\.[0-9]+)?% idle.*/\1/p' | tail -1)
  echo "$((SECONDS - start)) 秒: CPU の空き ${idle:-不明}%"
  if [ "${idle:-0}" -ge "$idle_min" ]; then ok=$((ok + 1)); else ok=0; fi
  [ "$ok" -lt "$need" ] || { echo "落ち着いた: $((SECONDS - start)) 秒"; exit 0; }
  sleep 2
done
echo "::warning::$limit 秒待っても、シミュレータの CPU の負荷が下がらない。このままテストを始める"
