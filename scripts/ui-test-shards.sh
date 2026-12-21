#!/bin/bash
# CI の UI テストを分ける組。組ごとに別の runner（シミュレータ 1 台）で流す。
# 1 台の runner でシミュレータを複数動かす並列は、メモリ（7GB）が足りず、1 件ずつより遅くなった。
#
#   scripts/ui-test-shards.sh args <組の番号>  # その組の xcodebuild の -only-testing を 1 行に 1 つ出す
#   scripts/ui-test-shards.sh check            # app/UITests のテストのクラスが、どれか 1 つの組にだけ入っているか、ci.yml の matrix と組の数が合うかを確かめる
#
# 組の合計の時間がそろうように分ける（クラスの中は 1 台で順に流れる）。テストのクラスを足したら、どこかの組に入れる。
set -eu

shard() {
  case "$1" in
  1) echo SessionUITests ResultResetUITests LicenseUITests DailyRecordUITests ;;
  2) echo ResultUITests CopyUITests ;;
  3) echo TerminalUITests SessionResetUITests ;;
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
  root=$(cd "$(dirname "$0")/.." && pwd)
  # 継承のあるクラスを、属性や修飾子の書き方によらず、下の階層も含めて全部取る。テストを持たない基底のクラスは除く。
  # 基底のクラスを足したら、ここに足す（足さないと「組に無い」で止まる）
  bases="SessionTestCase ResultTestCase"
  actual=$(find "$root/app/UITests" -name '*.swift' -print0 | xargs -0 cat |
    sed -nE 's/^[[:space:]]*(@[A-Za-z]+[[:space:]]+)*(((final|public|open|internal)[[:space:]]+)*)class[[:space:]]+([A-Za-z0-9_]+)[[:space:]]*:.*/\5/p' |
    grep -vxF -f <(echo "$bases" | tr ' ' '\n') | sort)
  listed=$(for n in $(seq 1 "$count"); do shard "$n" | tr ' ' '\n'; done | sort)
  dup=$(echo "$listed" | uniq -d)
  if [ -n "$dup" ]; then echo "2 つ以上の組に入っているクラスがある: $dup" >&2; exit 1; fi
  missing=$(comm -23 <(echo "$actual") <(echo "$listed"))
  extra=$(comm -13 <(echo "$actual") <(echo "$listed"))
  if [ -n "$missing$extra" ]; then
    [ -z "$missing" ] || echo "どの組にも入っていないテストのクラス: $(echo "$missing" | tr "\n" " ")" >&2
    [ -z "$extra" ] || echo "組にあるが app/UITests に無いクラス: $(echo "$extra" | tr "\n" " ")" >&2
    exit 1
  fi
  # CI の matrix の組と、ここの組の数がそろっているか
  matrix=$(sed -nE 's/^[[:space:]]*shard:[[:space:]]*\[([0-9, ]+)\].*/\1/p' "$root/.github/workflows/ci.yml" | tr -d ' ')
  want=$(seq 1 "$count" | paste -sd, -)
  if [ "$matrix" != "$want" ]; then
    echo "ci.yml の matrix の組（${matrix}）が、ここの組（${want}）と合わない" >&2
    exit 1
  fi
  echo "UI テストの $(echo "$actual" | wc -l | tr -d ' ') クラスが、$count 組のどれか 1 つに入っている（ci.yml の matrix とも一致）"
  ;;
*)
  echo "使い方: $0 args <組の番号> | check" >&2
  exit 2
  ;;
esac
