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

# プッシュ通知の apsd を止める。CI では接続に失敗し続けて大量のログを出し、ログを扱う diagnosticd と合わせて
# CPU を使い続ける（失敗した回のシミュレータのログの約 6 割が apsd だった）。アプリはプッシュ通知を使わない
xcrun simctl spawn "$udid" launchctl disable user/foreground/com.apple.apsd
xcrun simctl spawn "$udid" launchctl bootout user/foreground/com.apple.apsd
if xcrun simctl spawn "$udid" launchctl list | grep -q 'com\.apple\.apsd$'; then
  echo "::warning::シミュレータの apsd を止められなかった"
fi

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
