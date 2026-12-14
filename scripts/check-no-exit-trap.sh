#!/bin/sh
# scripts/ と .github/workflows/ に、EXIT（と同じ意味の 0）を対象にした trap が無いことを確かめる。
# macOS の /bin/sh と /bin/bash（bash 3.2）は、set -e と EXIT の trap があると、未定義の変数などの
# 致命的なエラーで中断しても終了コード 0 で終わる。trap の中で見る $? も 0 になっているので、trap では直せない。
# 代わりに、一時ディレクトリは build/ の下の決まった場所に置いて始めと終わりに消す（scripts/build-image.sh など）。
# 解除の「trap - EXIT」も捕まえる。対象はシグナルの並び（最後の引用符より後）だけで、「trap 'exit 0' INT TERM」は捕まえない。
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

found=$(git ls-files scripts .github/workflows | while read -r f; do
	grep -nE '^[[:space:]]*trap[[:space:]]' "$f" | while IFS= read -r line; do
		# 引用符があれば最後の引用符より後、無ければ「trap」より後がシグナルの並び
		if printf '%s\n' "$line" | grep -q "[\"']"; then
			sigs=$(printf '%s\n' "$line" | sed -E "s/^.*[\"']//")
		else
			sigs=$(printf '%s\n' "$line" | sed -E 's/^[0-9]+:[[:space:]]*trap[[:space:]]+//')
		fi
		if printf ' %s \n' "$sigs" | grep -qE '[[:space:]](EXIT|0)[[:space:]]'; then
			echo "$f:$line"
		fi
	done
done)

if [ -n "$found" ]; then
	echo "$found"
	echo "EXIT の trap は使わない。macOS の bash 3.2 では、失敗しても終了コードが 0 になる（このスクリプトの冒頭）" >&2
	exit 1
fi
echo "EXIT の trap は無い"
