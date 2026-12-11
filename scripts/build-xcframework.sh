#!/bin/sh
# core/mobile を gomobile bind して build/Core.xcframework を作る（docs/design.md 1 章）。
# 使い方: PK_GUEST_MEMORY_MB=128 scripts/build-xcframework.sh   PK_GUEST_MEMORY_MB の既定は core/mobile の値
# gomobile と gobind は core/go.mod の tool で版を固定したものを使う。gomobile init は使わない（iOS の bind に要らず、gobind@latest を入れて固定を崩すため）
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
out=$root/build/Core.xcframework
bin=$root/build/bin

ldflags=""
if [ -n "${PK_GUEST_MEMORY_MB+x}" ]; then
	case $PK_GUEST_MEMORY_MB in
	'' | *[!0-9]* | 0*)
		echo "PK_GUEST_MEMORY_MB=$PK_GUEST_MEMORY_MB は正の整数（MiB）ではない" >&2
		exit 1
		;;
	esac
	ldflags="-X github.com/sumiredc/pocket-kernel/core/mobile.guestMemoryMB=$PK_GUEST_MEMORY_MB"
fi

# gomobile bind は gobind を PATH から探す。GOBIN は絶対パスでなければならない
(cd "$root/core" && GOBIN=$bin go install tool)
PATH=$bin:$PATH
export PATH

rm -rf "$out"
# x86_64 のシミュレータは作らない（開発も CI も Apple Silicon の Mac だけで、slice ごとにビルドの時間が膨らむため）
(cd "$root/core" && gomobile bind -target ios/arm64,iossimulator/arm64 -iosversion 17.0 \
	-ldflags "$ldflags" -o "$out" ./mobile)
