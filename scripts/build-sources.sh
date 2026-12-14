#!/bin/sh
# リリースに添付するソースのアーカイブを作る（docs/design.md 10 章）。
#   app-source.tar.gz     コミットの git archive（中は pocket-kernel-<タグ名>/）
#   go-linux-sources.tar  licenses/manifest.yaml の go_linux.sources（中は go-linux-sources/<名前>/）
#   alpine-sources.tar    apk-installed の各 origin の aports のディレクトリと配布物（中は alpine-sources/<origin>/）
# 取るものの一覧と、作ったアーカイブの検査は core/cmd/sources が行う。取れないものが 1 つでもあれば失敗する。
# 先に scripts/build-image.sh で build/apk-installed を作っておく。docker・curl・git・xz を使う。
# 使い方: scripts/build-sources.sh <出力先> <タグ名> <コミット>
set -eu

if [ $# -ne 3 ]; then
	echo "使い方: $0 <出力先> <タグ名> <コミット>" >&2
	exit 2
fi
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1"
out=$(cd "$1" && pwd)
tag=$2
commit=$3
apk=$root/build/apk-installed
# aports は GitHub の公式の写しから git で取る。コミットの SHA が中身を決めるので、どこから取っても同じ。
# gitlab.alpinelinux.org の archive は、GitHub Actions のランナーからは拒まれる（HTTP 418）
aports_git=https://github.com/alpinelinux/aports.git
# abuild は、ここを上流より先に試す。Alpine が配布物を写しておく場所で、上流から消えたものもある
distfiles_mirror=https://distfiles.alpinelinux.org/distfiles/v3.22
tab=$(printf '\t')
# macOS の tar が拡張属性を ._* のファイルとして入れないようにする
COPYFILE_DISABLE=1
export COPYFILE_DISABLE
# 一時ディレクトリは build/ の下の決まった場所に置き、EXIT の trap は使わない（scripts/check-no-exit-trap.sh）
work=$root/build/sources-work
rm -rf "$work"
mkdir -p "$work"

sha256_of() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | cut -d' ' -f1
	else
		shasum -a 256 "$1" | cut -d' ' -f1
	fi
}

# aports: 要るコミットの tree だけをまとめて取り（blob は取らない）、要るディレクトリの blob をまとめて取る
aports=$work/aports.git
aports_init() {
	git init -q --bare "$aports"
	git -C "$aports" remote add origin "$aports_git"
	echo "aports: $(wc -l <"$1" | tr -d ' ') 件のコミットを取る"
	git -C "$aports" fetch -q --depth=1 --filter=blob:none --no-tags origin $(cat "$1")
}
# aports_has <コミット> <main/名前 など>: そのコミットにディレクトリがあるか
aports_has() {
	[ "$(git -C "$aports" cat-file -t "$1:$2" 2>/dev/null)" = tree ]
}
# aports_prefetch <「コミット ディレクトリ」の行のファイル>: ディレクトリの blob をまとめて取る（1 つずつ取ると遅い）
aports_prefetch() {
	while read -r c dir; do
		git -C "$aports" ls-tree -r "$c" -- "$dir"
	done <"$1" | awk '$2 == "blob" { print $3 }' | sort -u >"$work/blobs"
	echo "aports: $(wc -l <"$work/blobs" | tr -d ' ') 件のファイルを取る"
	git -C "$aports" -c fetch.negotiationAlgorithm=noop fetch -q --no-tags --no-write-fetch-head --recurse-submodules=no --filter=blob:none --stdin origin <"$work/blobs"
}
# aports_extract <コミット> <ディレクトリ> <展開先>
aports_extract() {
	mkdir -p "$3"
	git -C "$aports" archive --format=tar "$1" -- "$2" | tar xf - -C "$3" --strip-components=2
	test -f "$3/APKBUILD" || {
		echo "aports $1 の $2 に APKBUILD が無い" >&2
		exit 1
	}
}

(cd "$root/core" && go run ./cmd/sources plan -root "$root" -apk "$apk") >"$work/plan"

# app
git -C "$root" archive --format=tar.gz --prefix="pocket-kernel-$tag/" -o "$out/app-source.tar.gz" "$commit"

# go-linux
gl=$work/go-linux-sources
grep "^file$tab" "$work/plan" >"$work/files"
while IFS=$tab read -r _ name file url sha git_commit; do
	dst=$gl/$name/$file
	mkdir -p "$gl/$name"
	echo "go-linux: $name/$file"
	# 同じ中身のファイル（musl の tarball）は 1 度だけ取る
	same=$(find "$gl" -type f -name "$file" | head -n 1)
	if [ -n "$same" ] && [ "$(sha256_of "$same")" = "$sha" ]; then
		cp "$same" "$dst"
	else
		curl -fsSL --retry 3 --retry-all-errors -o "$dst" "$url"
	fi
	got=$(sha256_of "$dst")
	if [ "$got" != "$sha" ]; then
		echo "$url の SHA-256 が $got で、manifest の $sha と違う" >&2
		exit 1
	fi
	if [ "$git_commit" != - ]; then
		case $file in
		*.tar.xz) got=$(xz -dc "$dst" | git get-tar-commit-id) ;;
		*.tar.gz) got=$(gzip -dc "$dst" | git get-tar-commit-id) ;;
		*)
			echo "$file から git のコミットを読めない（.tar.xz か .tar.gz だけ）" >&2
			exit 1
			;;
		esac
		if [ "$got" != "$git_commit" ]; then
			echo "$file のコミットが $got で、manifest の $git_commit と違う" >&2
			exit 1
		fi
	fi
done <"$work/files"
grep "^aports$tab" "$work/plan" | cut -f3,4 | tr '\t' ' ' >"$work/gl-dirs" || true
grep "^alpine$tab" "$work/plan" | cut -f2,3 | tr '\t' ' ' >"$work/origins"
{
	cut -d' ' -f1 "$work/gl-dirs"
	cut -d' ' -f2 "$work/origins"
} | sort -u >"$work/commits"
aports_init "$work/commits"

# alpine の origin が main か community かを決める
al=$work/alpine-sources
cp "$work/gl-dirs" "$work/dirs"
while read -r origin c; do
	if aports_has "$c" "main/$origin"; then
		repo=main
	elif aports_has "$c" "community/$origin"; then
		repo=community
	else
		echo "aports $c に main/$origin も community/$origin も無い" >&2
		exit 1
	fi
	mkdir -p "$al/$origin"
	echo "$repo" >"$al/$origin/REPO"
	echo "$c" >"$al/$origin/COMMIT"
	echo "$c $repo/$origin" >>"$work/dirs"
done <"$work/origins"
aports_prefetch "$work/dirs"

grep "^aports$tab" "$work/plan" >"$work/gl-aports" || true
while IFS=$tab read -r _ name c dir; do
	echo "go-linux: $name/aports（$c の ${dir}）"
	aports_has "$c" "$dir" || {
		echo "aports $c に $dir が無い" >&2
		exit 1
	}
	aports_extract "$c" "$dir" "$gl/$name/aports"
done <"$work/gl-aports"
tar cf "$out/go-linux-sources.tar" -C "$work" go-linux-sources

# alpine: aports のディレクトリはここで取り、配布物は alpine:3.22 のコンテナで abuild に取らせて sha512sums と照合する
while read -r origin c; do
	repo=$(cat "$al/$origin/REPO")
	echo "alpine: ${origin}（$c の ${repo}）"
	aports_extract "$c" "$repo/$origin" "$al/$origin/aports"
done <"$work/origins"
# abuild は APKBUILD のディレクトリに src/ を作るので、写しで動かし、添付する aports/ は取ったままにする。
# コンテナは root で書くので、最後に持ち主をこのユーザーに戻す（後片付けで消せるように）
docker run --rm --platform linux/arm64 -e DISTFILES_MIRROR="$distfiles_mirror" -v "$al:/work" alpine:3.22 sh -euc '
	apk add --no-cache abuild curl >/dev/null
	for d in /work/*/; do
		o=$(basename "$d")
		mkdir -p "/tmp/build/$o" "$d/distfiles"
		cp -R "$d/aports/." "/tmp/build/$o/"
		echo "alpine: $o の配布物"
		(cd "/tmp/build/$o" && SRCDEST="$d/distfiles" abuild -F fetch verify)
	done
	chown -R "$1" /work
' sh "$(id -u):$(id -g)"
tar cf "$out/alpine-sources.tar" -C "$work" alpine-sources

(cd "$root/core" && go run ./cmd/sources check -root "$root" -apk "$apk" \
	-go-linux "$out/go-linux-sources.tar" -alpine "$out/alpine-sources.tar")
rm -rf "$work"
