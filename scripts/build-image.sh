#!/bin/sh
# 同梱イメージ base.img を作る（docs/design.md 8 章）。
# 使い方: scripts/build-image.sh [出力先]   出力先の既定は build/base.img
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
out=${1:-$root/build/base.img}
tag=pocket-kernel-base:build
mkdir -p "$(dirname "$out")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

docker build --platform linux/arm64 -t "$tag" "$root/image"
docker save "$tag" -o "$work/base.tar"
(cd "$root/core" && go run ./cmd/imagebuild -tar "$work/base.tar" -out "$out")
echo "wrote $out"
