#!/bin/bash
# CI の UI テストを分ける組。組ごとに別の runner（シミュレータ 1 台）で流す。
# 1 台の runner でシミュレータを複数動かす並列は、メモリ（7GB）が足りず、1 件ずつより遅くなった。
#
#   scripts/ui-test-shards.sh args <組の番号>  # その組の xcodebuild の -only-testing を 1 行に 1 つ出す
#   scripts/ui-test-shards.sh check            # app/UITests のテストのクラスが、どれか 1 つの組にだけ入っているかを確かめる
#
# 組の合計の時間がそろうように分ける（クラスの中は 1 台で順に流れる）。テストのクラスを足したら、どこかの組に入れる。
set -eu

shard() {
  case "$1" in
  1) echo SessionUITests ResultResetUITests LicenseUITests DailyRecordUITests ;;
  2) echo SessionResetUITests ResultUITests ;;
  3) echo TerminalUITests CopyUITests ;;
  *) return 1 ;;
  esac
}
count=3

case "${1:-}" in
args)
  n=${2:?組の番号}
  classes=$(shard "$n") || { echo "組 $n は無い（1〜$count）" >&2; exit 2; }
  for c in $classes; do echo "-only-testing:PocketKernelUITests/$c"; done
  ;;
check)
  dir=$(cd "$(dirname "$0")/.." && pwd)/app/UITests
  # テストを持つクラス（XCTestCase か、その基底のクラスを継ぐ final class）
  actual=$(grep -hoE '^final class [A-Za-z0-9_]+UITests\b' "$dir"/*.swift | awk '{print $3}' | sort)
  listed=$(for n in $(seq 1 "$count"); do shard "$n" | tr ' ' '\n'; done | sort)
  dup=$(echo "$listed" | uniq -d)
  if [ -n "$dup" ]; then echo "2 つ以上の組に入っているクラスがある: $dup" >&2; exit 1; fi
  if [ "$actual" != "$listed" ]; then
    echo "組とテストのクラスが合わない" >&2
    diff <(echo "$actual") <(echo "$listed") | sed 's/^< /組に無い: /; s/^> /テストに無い: /' >&2
    exit 1
  fi
  echo "UI テストの $(echo "$actual" | wc -l | tr -d ' ') クラスが、$count 組のどれか 1 つに入っている"
  ;;
*)
  echo "使い方: $0 args <組の番号> | check" >&2
  exit 2
  ;;
esac
