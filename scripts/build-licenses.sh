#!/bin/sh
# アプリに入るソフトウェアのライセンスの一覧 build/licenses.json を作る（docs/design.md 10 章）。
# 先に scripts/build-image.sh で build/apk-installed を作っておく。
# 使い方: scripts/build-licenses.sh
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
(cd "$root/core" && go run ./cmd/licenses -root "$root")
