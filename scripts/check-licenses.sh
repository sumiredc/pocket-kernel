#!/bin/sh
# build/licenses.json を、生成とは別の数え方で確かめる（docs/design.md 10 章）。CI とリリースのワークフローが呼ぶ。
# 先に scripts/build-image.sh と scripts/build-licenses.sh を回しておく。jq を使う。
# 使い方: scripts/check-licenses.sh
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
apk=$root/build/apk-installed
json=$root/build/licenses.json

# Alpine の件数を、apk-installed の P: の行と突き合わせる
want=$(grep -c '^P:' "$apk")
got=$(jq '[.items[] | select(.category == "alpine")] | length' "$json")
echo "alpine: licenses.json $got / apk-installed $want"
test "$got" -eq "$want"
# 7 つの分類すべてに 1 件以上あり、linuxwasm2go は go の分類に無い
jq -e '[.items[].category] as $c | ["app","go-linux","go","gomobile","go-runtime","swift","alpine"] | all(. as $k | $c | index($k))' "$json"
jq -e '[.items[] | select(.category == "go" and .name == "github.com/goccy/linuxwasm2go")] | length == 0' "$json"
# app・go-linux・alpine はソースがリリース、それ以外は URL がある
jq -e '[.items[] | select((.category | IN("app","go-linux","alpine")) != (.source == "release"))] | length == 0' "$json"
jq -e '[.items[] | select(.source == "url" and ((.source_url // "") == ""))] | length == 0' "$json"
