#!/bin/sh
# scripts/ と .github/workflows/ に、EXIT（と同じ意味の 0）を対象にした trap が無いことを確かめる。
# macOS の /bin/sh と /bin/bash（bash 3.2）は、set -e と EXIT の trap があると、未定義の変数などの
# 致命的なエラーで中断しても終了コード 0 で終わる。trap の中で見る $? も 0 になっているので、trap では直せない。
#
# 行の中の trap（行頭・; & | { ( の後・then・do・run: の後）を見つけ、引用符の外の語だけを読む。
# 1 つ目の語（実行するコマンド。- は解除）を飛ばし、残りに EXIT か 0（大文字小文字を問わない）があれば捕まえる。
# 「trap 'exit 0' INT TERM」は、exit 0 が引用符の中なので捕まえない。解除の「trap - EXIT」は捕まえる。
# 引用符が行の終わりまでに閉じない trap と、行末の \ で続く trap は読めないので、それも捕まえる（1 行で書く）。
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

found=$(git ls-files scripts .github/workflows | while read -r f; do
	awk -v f="$f" '
	/^[[:space:]]*#/ { next }
	{
		line = $0
		if (!match(line, /(^|[;&|{(]|then[[:space:]]|do[[:space:]]|run:)[[:space:]]*trap[[:space:]]/)) next
		rest = substr(line, RSTART + RLENGTH)
		n = 0; word = ""; inword = 0; q = ""; quoted = 0; prev = " "
		for (i = 1; i <= length(rest); i++) {
			c = substr(rest, i, 1)
			if (q != "") {
				if (c == q) q = ""
				prev = c
				continue
			}
			if (c == "\047" || c == "\"") { q = c; inword = 1; quoted = 1; prev = c; continue }
			if (c == "#" && (prev == " " || prev == "\t")) break
			if (c ~ /[;&|})]/) break
			if (c == " " || c == "\t") {
				if (inword) { n++; words[n] = quoted ? "" : word }
				word = ""; inword = 0; quoted = 0; prev = c
				continue
			}
			word = word c; inword = 1; prev = c
		}
		if (inword) { n++; words[n] = quoted ? "" : word }
		bad = (q != "") || (substr(rest, length(rest), 1) == "\\")
		start = 1
		if (words[1] == "--") start = 2
		if (words[start] == "-p" || words[start] == "-l") next
		for (k = start + 1; k <= n; k++) if (tolower(words[k]) ~ /^(exit|0+)$/) bad = 1
		if (bad) print f ":" NR ":" line
	}' "$f"
done)

if [ -n "$found" ]; then
	echo "$found"
	echo "EXIT の trap は使わない。macOS の bash 3.2 では、失敗しても終了コードが 0 になる。" >&2
	echo "一時ディレクトリは build/ の下の決まった場所に置き、始めと終わりに rm -rf する（scripts/build-image.sh など）。" >&2
	exit 1
fi
echo "EXIT の trap は無い"
