#!/bin/sh
# CI で回す必要のあるジョブを決め、go=true|false と ios=true|false を標準出力に出す（.github/workflows/ci.yml から呼ぶ）。
#   scripts/ci-changes.sh <比べる元のコミット>
# 元のコミットから HEAD までの変更が、結果に関わらないと分かっている場所だけのときに false にする。
# 知らない場所の変更が 1 つでもあるとき、変更が無いとき、差分を取れないときは true にする。理由は標準エラーに出す。
set -eu

cd "$(dirname "$0")/.."
base=${1:-}

# どのビルドもテストも読まない場所。LICENSE と licenses/ はライセンスの一覧の元なので入れない
docs='[^/]+\.md|docs/.*|site/.*|mock/.*|appstore/.*|spikes/.*\.md|\.github/dependabot\.yml|\.github/workflows/(pages|release)\.yml'
# app/ は Go のテストが読まない（ライセンスの一覧が読む app/Package.resolved は、Image のジョブが確かめる）
no_go="^($docs|app/.*)\$"
# Go のテストと技術検証は、アプリに入らない
no_ios="^($docs|spikes/.*|core/.*_test\.go|core/(.*/)?testdata/.*)\$"

# -c core.quotePath=false: 日本語のファイル名を引用符付きにしない。--no-renames: 移す前のパスも出す
if [ -z "$base" ] || ! files=$(git -c core.quotePath=false diff --name-only --no-renames "$base" HEAD --) || [ -z "$files" ]; then
	echo "差分を取れないか、変更が無い（元のコミット: ${base:-なし}）ので、すべて回す" >&2
	echo go=true
	echo ios=true
	exit 0
fi

decide() { # <名前> <関わらない場所の正規表現>
	hit=$(printf '%s\n' "$files" | grep -vE "$2" || true)
	if [ -n "$hit" ]; then
		echo "$1 に関わりうる変更:" >&2
		printf '%s\n' "$hit" | sed 's/^/  /' >&2
		echo "$1=true"
	else
		echo "$1 に関わる変更は無い" >&2
		echo "$1=false"
	fi
}
decide go "$no_go"
decide ios "$no_ios"
