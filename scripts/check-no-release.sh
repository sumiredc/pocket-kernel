#!/bin/sh
# タグに対するリリースが（draft も含めて）まだ無いことを確かめる（docs/design.md 10 章）。release.yml が呼ぶ。
# draft は書き込みの権限が無いと見えないので、GH_TOKEN に contents: write のトークンを渡す。gh を使う。
# 使い方: GH_TOKEN=… scripts/check-no-release.sh <owner/repo> <タグ>
set -eu

if [ $# -ne 2 ]; then
	echo "使い方: $0 <owner/repo> <タグ>" >&2
	exit 2
fi
found=$(TAG=$2 gh api "repos/$1/releases" --paginate --jq '.[] | select(.tag_name == env.TAG) | "\(.id) draft=\(.draft)"')
if [ -n "$found" ]; then
	echo "::error::タグ $2 のリリースが既にある（${found}）。draft なら消してから Re-run する（docs/release.md）"
	exit 1
fi
echo "タグ $2 のリリースはまだ無い"
