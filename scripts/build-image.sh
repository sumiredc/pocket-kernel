#!/bin/sh
# 同梱イメージ base.img と、その中のパッケージの記録 apk-installed を作る（docs/design.md 8 章）。
# 使い方: scripts/build-image.sh [出力先]   出力先の既定は build/base.img
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
out=${1:-$root/build/base.img}
tag=pocket-kernel-base:build
mkdir -p "$(dirname "$out")"
# 一時ディレクトリは build/ の下の決まった場所に置き、EXIT の trap は使わない（scripts/check-no-exit-trap.sh）
work=$root/build/image-work
rm -rf "$work"
mkdir -p "$work"

docker build --platform linux/arm64 -t "$tag" "$root/image"
docker save "$tag" -o "$work/base.tar"
(cd "$root/core" && go run ./cmd/imagebuild -tar "$work/base.tar" -out "$out")
# ライセンスの一覧（licenses.json）を作るために、イメージに入ったパッケージの記録を書き出す（docs/design.md 10 章）
docker run --rm --platform linux/arm64 "$tag" cat /lib/apk/db/installed > "$(dirname "$out")/apk-installed"
rm -rf "$work"
