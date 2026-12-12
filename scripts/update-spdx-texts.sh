#!/bin/sh
# SPDX の license-list-data の固定した版から、ライセンス文を licenses/spdx/<識別子>.txt に取る（docs/design.md 10 章）。
# licenses.json の生成が「文が無い」で止まったときに、その識別子を渡して動かす。
# 使い方: scripts/update-spdx-texts.sh MIT GPL-2.0-only ...
set -eu

version=v3.29.0
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$root/licenses/spdx"
for id in "$@"; do
	curl -fsSL "https://raw.githubusercontent.com/spdx/license-list-data/$version/text/$id.txt" -o "$root/licenses/spdx/$id.txt"
	echo "licenses/spdx/$id.txt"
done
