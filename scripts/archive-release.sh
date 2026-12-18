#!/bin/sh
# 製品のアプリのアーカイブを、公開済みのリリースの base.img と licenses.json で作る（docs/design.md 2.5・10 章、手順は docs/release.md）。
# App Store Connect へのアップロードは、Xcode の Organizer で人が行うか、scripts/upload-testflight.sh で API キーを使って行う。
# 署名は Xcode にログインしたアカウントで行う。PK_ASC_KEY_PATH・PK_ASC_KEY_ID・PK_ASC_ISSUER_ID の 3 つがそろっていれば、
# App Store Connect の API キーで行う（CI のため）。
#
#   PK_TEAM_ID=<チーム ID> scripts/archive-release.sh [--measure <MB>] <製品のチケットのディレクトリ>
#   scripts/archive-release.sh --assets-dir <dry-run の成果物を展開したディレクトリ> [--measure <MB>] <チケットのディレクトリ>
#
# 出力は build/PocketKernel-<版>-<ビルド番号>.xcarchive。HEAD がタグ v<版>-<ビルド番号> を指し、作業ツリーに変更が無いこと。
# --measure は、計測の画面を入れた構成 Measure で、ゲストのメモリを <MB> にしたアーカイブを作る（TestFlight で実機の数字を取る。
# docs/measurements.md）。ビルド番号は <ビルド番号>.<MB> にし、出力は build/PocketKernel-<版>-<ビルド番号>-measure-<MB>.xcarchive。
# タグ・リリース・チケットの検査は製品と同じ。
# --assets-dir は確かめるためのもので、リリースのダウンロードとタグの検査を飛ばし、署名せず、bundle id を
# com.sumiredc.pocketkernel.check に替えて、名前に -not-for-distribution を付ける。このアーカイブは配れない。
# 使う道具: git・gh（リリースのダウンロード）・jq・plutil・shasum・PlistBuddy・strings・codesign・xcodegen・xcodebuild。
# 確かめる内容は docs/design.md 2.5、手順は docs/release.md。
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
repo=sumiredc/pocket-kernel
bundle_id_want=com.sumiredc.pocketkernel
check_bundle_id=com.sumiredc.pocketkernel.check

die() {
	echo "archive-release: $*" >&2
	exit 1
}

assets_dir=""
measure_mb=""
while [ $# -gt 1 ]; do
	case $1 in
	--assets-dir)
		[ -z "$assets_dir" ] || die "--assets-dir を 2 回渡している"
		[ $# -ge 3 ] || die "--assets-dir にディレクトリと、チケットのディレクトリを渡す"
		assets_dir=$(cd "$2" && pwd)
		shift 2
		;;
	--measure)
		[ -z "$measure_mb" ] || die "--measure を 2 回渡している"
		[ $# -ge 3 ] || die "--measure にゲストのメモリ（MiB）と、チケットのディレクトリを渡す"
		case $2 in
		'' | *[!0-9]* | 0*) die "--measure の値 $2 は正の整数（MiB）ではない" ;;
		esac
		measure_mb=$2
		shift 2
		;;
	*) break ;;
	esac
done
[ $# -eq 1 ] || {
	echo "使い方: PK_TEAM_ID=<チーム ID> $0 [--measure <MB>] <チケットのディレクトリ>" >&2
	echo "        $0 --assets-dir <ディレクトリ> [--measure <MB>] <チケットのディレクトリ>" >&2
	exit 2
}
[ -d "$1" ] || die "チケットのディレクトリが無い: $1"
tickets=$(cd "$1" && pwd)

# 製品のメモリ上限を黙って変えないため（scripts/build-xcframework.sh が読む）。計測では --measure で渡し、下で設定する
if [ -n "${PK_GUEST_MEMORY_MB+x}" ]; then
	die "シェルに PK_GUEST_MEMORY_MB が残っている。unset してから回す"
fi
# 製品の bundle id を黙って変えないため（Xcode のスクリプトとビルド設定は xcodebuild の環境変数を受け継ぐ）
if [ -n "${PK_BUNDLE_ID_SUFFIX+x}" ]; then
	die "シェルに PK_BUNDLE_ID_SUFFIX が残っている。unset してから回す"
fi
if [ -n "$assets_dir" ]; then
	if [ -n "${PK_TEAM_ID+x}" ]; then
		die "--assets-dir では署名しないので、PK_TEAM_ID を渡さない"
	fi
else
	[ -n "${PK_TEAM_ID:-}" ] || die "PK_TEAM_ID に署名のチーム ID を渡す"
fi
# API キーは 3 つそろって渡す。一部だけだと Xcode のアカウントに黙って戻り、CI では分かりにくい失敗になる
asc_n=0
[ -z "${PK_ASC_KEY_PATH+x}" ] || asc_n=$((asc_n + 1))
[ -z "${PK_ASC_KEY_ID+x}" ] || asc_n=$((asc_n + 1))
[ -z "${PK_ASC_ISSUER_ID+x}" ] || asc_n=$((asc_n + 1))
if [ -n "$assets_dir" ]; then
	[ "$asc_n" -eq 0 ] || die "--assets-dir では署名しないので、PK_ASC_KEY_PATH・PK_ASC_KEY_ID・PK_ASC_ISSUER_ID を渡さない"
elif [ "$asc_n" -eq 3 ]; then
	[ -n "$PK_ASC_KEY_PATH" ] && [ -n "$PK_ASC_KEY_ID" ] && [ -n "$PK_ASC_ISSUER_ID" ] ||
		die "PK_ASC_KEY_PATH・PK_ASC_KEY_ID・PK_ASC_ISSUER_ID のどれかが空"
	[ -f "$PK_ASC_KEY_PATH" ] || die "PK_ASC_KEY_PATH の API キーのファイルが無い: $PK_ASC_KEY_PATH"
	# 下で cd するので、絶対パスにしておく
	asc_key=$(cd "$(dirname "$PK_ASC_KEY_PATH")" && pwd)/$(basename "$PK_ASC_KEY_PATH")
elif [ "$asc_n" -ne 0 ]; then
	die "PK_ASC_KEY_PATH・PK_ASC_KEY_ID・PK_ASC_ISSUER_ID は 3 つそろえて渡す（1 つも渡さなければ Xcode のアカウントで署名する）"
fi

# 見本のチケットが製品に入らないよう、tickets-sample/ の id を 1 つも含まないことを先に確かめる
ids_of() {
	for f in "$1"/*/ticket.yaml; do
		[ -f "$f" ] || continue
		sed -n 's/^id:[[:space:]]*["'\'']\{0,1\}\([^"'\''[:space:]]*\).*$/\1/p' "$f"
	done | sort -u
}
sample_ids=$(ids_of "$root/tickets-sample")
[ -n "$sample_ids" ] || die "tickets-sample/ の id を読めない"
check_no_sample_ids() {
	common=$(ids_of "$1" | comm -12 - "$work/sample-ids")
	[ -z "$common" ] || die "$2 に tickets-sample/ のチケットがある: $(echo "$common" | tr '\n' ' ')"
}

cd "$root"
[ -z "$(git status --porcelain)" ] || die "作業ツリーに変更がある（git status）"
head=$(git rev-parse HEAD)
tag=$(scripts/release-tag.sh)
version=${tag#v}

# 一時ディレクトリは build/ の下の決まった場所に置き、EXIT の trap は使わない（scripts/check-no-exit-trap.sh）
work=$root/build/archive-release-work
rm -rf "$work"
mkdir -p "$work"
echo "$sample_ids" >"$work/sample-ids"
check_no_sample_ids "$tickets" "$tickets"

# 構成とビルド番号。計測のビルド番号は、同じ版の中で製品と重ならず、メモリの値ごとに分かれる（docs/measurements.md）
if [ -n "$measure_mb" ]; then
	config=Measure
	name=$version-measure-$measure_mb
	build_number=${version##*-}.$measure_mb
else
	config=Release
	name=$version
	build_number=${version##*-}
fi
if [ -n "$assets_dir" ]; then
	assets=$assets_dir
	archive=$root/build/PocketKernel-$name-not-for-distribution.xcarchive
else
	tag_commit=$(git rev-parse -q --verify "refs/tags/$tag^{commit}") || die "タグ $tag が無い"
	[ "$tag_commit" = "$head" ] || die "HEAD（${head}）がタグ ${tag}（${tag_commit}）を指していない"
	draft=$(gh release view "$tag" -R "$repo" --json isDraft --jq .isDraft) || die "タグ $tag のリリースを読めない"
	[ "$draft" = false ] || die "タグ $tag のリリースが公開されていない（draft）"
	assets=$work/assets
	gh release download "$tag" -R "$repo" -D "$assets" -p SHA256SUMS -p release-info.json -p base.img -p licenses.json
	archive=$root/build/PocketKernel-$name.xcarchive
fi

# 添付の欠けと破損を確かめ、リリースが HEAD から作られたことを確かめる
for f in SHA256SUMS release-info.json base.img licenses.json; do
	[ -f "$assets/$f" ] || die "$assets に $f が無い"
done
for f in release-info.json base.img licenses.json; do
	grep -q "  $f\$" "$assets/SHA256SUMS" || die "SHA256SUMS に $f が無い"
done
# 使う 3 つだけを照合する（本物のモードでは、要る添付だけをダウンロードする）
(cd "$assets" && grep -E '  (release-info\.json|base\.img|licenses\.json)$' SHA256SUMS | shasum -a 256 -c -) || die "SHA256SUMS と合わない"
info() { plutil -extract "$1" raw -o - "$assets/release-info.json"; }
[ "$(info commit)" = "$head" ] || die "release-info.json のコミット $(info commit) が HEAD（${head}）と違う"
if [ -n "$assets_dir" ]; then
	case $(info tag) in
	"$tag" | "dry-run:$tag") ;;
	*) die "release-info.json のタグ $(info tag) が $tag と違う" ;;
	esac
else
	[ "$(info tag)" = "$tag" ] || die "release-info.json のタグ $(info tag) が $tag と違う"
fi

cp "$assets/base.img" build/base.img
cp "$assets/licenses.json" build/licenses.json

# licenses.json に書いた Go の版でビルドする
go_version=$(jq -r '.items[] | select(.category == "go-runtime") | .version' build/licenses.json)
case $go_version in
go1.*) ;;
*) die "licenses.json から Go の版を読めない（${go_version}）" ;;
esac
GOTOOLCHAIN=$go_version
export GOTOOLCHAIN
echo "Go: $GOTOOLCHAIN"

if [ -n "$measure_mb" ]; then
	PK_GUEST_MEMORY_MB=$measure_mb scripts/build-xcframework.sh
else
	scripts/build-xcframework.sh
fi
scripts/gen-xcodeproj.sh

rm -rf "$archive"
set -- -project app/PocketKernel.xcodeproj -scheme PocketKernel -configuration "$config" \
	-destination 'generic/platform=iOS' -archivePath "$archive" -derivedDataPath build/DerivedData-archive \
	-onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation \
	PK_TICKETS_SRC="$tickets" CURRENT_PROJECT_VERSION="$build_number"
if [ -n "$assets_dir" ]; then
	set -- "$@" CODE_SIGNING_ALLOWED=NO PK_BUNDLE_ID_SUFFIX=.check
else
	set -- "$@" -allowProvisioningUpdates DEVELOPMENT_TEAM="$PK_TEAM_ID"
	if [ "$asc_n" -eq 3 ]; then
		set -- "$@" -authenticationKeyPath "$asc_key" -authenticationKeyID "$PK_ASC_KEY_ID" \
			-authenticationKeyIssuerID "$PK_ASC_ISSUER_ID"
	fi
fi
xcodebuild archive "$@"

# できたアプリの中身を確かめる
app=$archive/Products/Applications/PocketKernel.app
[ -d "$app" ] || die "$app が無い"
for f in base.img licenses.json; do
	want=$(shasum -a 256 "$assets/$f" | cut -d' ' -f1)
	got=$(shasum -a 256 "$app/$f" | cut -d' ' -f1)
	[ "$want" = "$got" ] || die "アプリの $f がリリースのものと違う"
done
diff -r "$tickets" "$app/Tickets" || die "アプリの Tickets/ が $tickets と違う"
check_no_sample_ids "$app/Tickets" "アプリの Tickets/"
bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
if [ -n "$assets_dir" ]; then
	bundle_id_want=$check_bundle_id
	[ ! -e "$app/embedded.mobileprovision" ] || die "署名しないはずが embedded.mobileprovision がある"
fi
[ "$bundle_id" = "$bundle_id_want" ] || die "bundle id が ${bundle_id} で、${bundle_id_want} のはず"
# 仮想アドレス空間を広げるエンタイトルメントが署名に入っていること。無いと実機で VM のメモリを予約できない（app/project.yml）。
# App ID に Capability が無いときにどう失敗するか（署名で止まるか、入らないか）は確かめていないので、できたものを見る
if [ -z "$assets_dir" ]; then
	ents=$(codesign -d --entitlements - --xml "$app") || die "$app の署名のエンタイトルメントを読めない"
	printf '%s' "$ents" | grep -q 'com.apple.developer.kernel.extended-virtual-addressing' ||
		die "署名に extended-virtual-addressing のエンタイトルメントが無い。App ID の Capability を確かめる（docs/release.md）"
fi
got_build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Info.plist")
[ "$got_build" = "$build_number" ] || die "ビルド番号が ${got_build} で、${build_number} のはず"
# 計測の画面は Measure にだけ入る。Swift の型の名前は実行ファイルに残る（.github/workflows/ci.yml と同じ名前で探す）
[ -f "$app/PocketKernel" ] || die "$app/PocketKernel が無い"
names=$(strings "$app/PocketKernel") || die "$app/PocketKernel の文字列を読めない"
if printf '%s\n' "$names" | grep -qE 'MeasureView|Measurement|TerminalBuffer'; then
	[ -n "$measure_mb" ] || die "製品のアーカイブに計測の画面のコードがある"
else
	[ -z "$measure_mb" ] || die "計測のアーカイブに計測の画面のコードが無い"
fi
echo "できた: ${archive}（bundle id ${bundle_id}、構成 ${config}、ビルド番号 ${build_number}、タグ ${tag}、コミット ${head}）"
if [ -n "$assets_dir" ]; then
	echo "確かめるためのアーカイブで、署名しておらず配れない"
fi
rm -rf "$work"
