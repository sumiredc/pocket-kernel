#!/bin/sh
# リリースのタグ v<版>-<ビルド番号> を、app/project.yml の MARKETING_VERSION と CURRENT_PROJECT_VERSION から組み立てる（docs/design.md 10 章）。
# アプリはこの 2 つからライセンスの画面のリンクを組み立てるので、タグはこれと一致しなければならない。
# 使い方: scripts/release-tag.sh          組み立てたタグを出す
#         scripts/release-tag.sh <タグ>    タグの形と、project.yml の版と一致することを確かめる
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
yml=$root/app/project.yml

# setting <名前>: プロジェクト全体の settings.base にある値を 1 つだけ読む
setting() {
	v=$(sed -n "s/^    $1: \"\\(.*\\)\"\$/\\1/p" "$yml")
	if [ -z "$v" ] || [ "$(printf '%s\n' "$v" | wc -l)" -ne 1 ]; then
		echo "app/project.yml の $1 を 1 つに読めない" >&2
		exit 1
	fi
	printf '%s\n' "$v"
}

# is_tag <文字列>: v<数>.<数>.<数>-<数> の形か
is_tag() {
	case $1 in
	*[!0-9v.-]* | '') return 1 ;;
	esac
	printf '%s\n' "$1" | grep -Eqx 'v[0-9]+\.[0-9]+\.[0-9]+-[0-9]+'
}

want="v$(setting MARKETING_VERSION)-$(setting CURRENT_PROJECT_VERSION)"
if ! is_tag "$want"; then
	echo "app/project.yml の版から組み立てたタグ $want が v<数>.<数>.<数>-<数> の形でない" >&2
	exit 1
fi
case $# in
0)
	echo "$want"
	;;
1)
	if ! is_tag "$1"; then
		echo "タグ $1 が v<数>.<数>.<数>-<数> の形でない" >&2
		exit 1
	fi
	if [ "$1" != "$want" ]; then
		echo "タグ $1 が app/project.yml の版（${want}）と違う" >&2
		exit 1
	fi
	echo "タグ $1 は app/project.yml の版と一致する"
	;;
*)
	echo "使い方: $0 [タグ]" >&2
	exit 2
	;;
esac
