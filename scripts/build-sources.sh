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
aports_url=https://gitlab.alpinelinux.org/alpine/aports
# abuild は、ここを上流より先に試す。Alpine が配布物を写しておく場所で、上流から消えたものもある
distfiles_mirror=https://distfiles.alpinelinux.org/distfiles/v3.22
tab=$(printf '\t')
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

sha256_of() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | cut -d' ' -f1
	else
		shasum -a 256 "$1" | cut -d' ' -f1
	fi
}

# fetch_aports <コミット> <main/名前 か community/名前> <展開先>: aports のコミットの 1 つのディレクトリを取る。
# 無ければ（404）1 を返し、ほかの失敗では止まる
fetch_aports() {
	tgz=$work/aports.tar.gz
	code=$(curl -sSL --retry 3 --retry-all-errors -o "$tgz" -w '%{http_code}' "$aports_url/-/archive/$1/aports-$1.tar.gz?path=$2")
	case $code in
	200) ;;
	404) return 1 ;;
	*)
		echo "aports $1 の $2 を取れない（HTTP ${code}）" >&2
		exit 1
		;;
	esac
	mkdir -p "$3"
	# 中は aports-<コミット>-<repo>-<名前>/<repo>/<名前>/…
	tar xzf "$tgz" -C "$3" --strip-components=3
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
	curl -fsSL --retry 3 --retry-all-errors -o "$dst" "$url"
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
grep "^aports$tab" "$work/plan" >"$work/aports" || true
while IFS=$tab read -r _ name c dir; do
	echo "go-linux: $name/aports（$c の ${dir}）"
	fetch_aports "$c" "$dir" "$gl/$name/aports" || {
		echo "aports $c に $dir が無い" >&2
		exit 1
	}
done <"$work/aports"
tar cf "$out/go-linux-sources.tar" -C "$work" go-linux-sources

# alpine: aports のディレクトリはここで取り、配布物は alpine:3.22 のコンテナで abuild に取らせて sha512sums と照合する
al=$work/alpine-sources
grep "^alpine$tab" "$work/plan" >"$work/origins"
while IFS=$tab read -r _ origin c; do
	for repo in main community; do
		if fetch_aports "$c" "$repo/$origin" "$al/$origin/aports"; then
			break
		fi
		if [ "$repo" = community ]; then
			echo "aports $c に main/$origin も community/$origin も無い" >&2
			exit 1
		fi
	done
	echo "$repo" >"$al/$origin/REPO"
	echo "$c" >"$al/$origin/COMMIT"
	echo "alpine: ${origin}（$c の ${repo}）"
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
