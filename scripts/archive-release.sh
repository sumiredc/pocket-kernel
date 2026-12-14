#!/bin/sh
# 製品のアプリのアーカイブを、公開済みのリリースの base.img と licenses.json で作る（docs/design.md 2.5・10 章、手順は docs/release.md）。
# App Store Connect へのアップロードは、できたアーカイブを Xcode の Organizer で人が行う。
#
#   PK_TEAM_ID=<チーム ID> scripts/archive-release.sh <製品のチケットのディレクトリ>
#   scripts/archive-release.sh --assets-dir <dry-run の成果物を展開したディレクトリ> <チケットのディレクトリ>
#
# 出力は build/PocketKernel-<版>-<ビルド番号>.xcarchive。HEAD がタグ v<版>-<ビルド番号> を指し、作業ツリーに変更が無いこと。
# --assets-dir は確かめるためのもので、リリースのダウンロードとタグの検査を飛ばし、署名せず、bundle id を
# dev.pocketkernel.app.check に替えて、名前に -not-for-distribution を付ける。このアーカイブは配れない。
# 使う道具: git・gh（リリースのダウンロード）・jq・plutil・shasum・PlistBuddy・xcodegen・xcodebuild。
# 確かめる内容は docs/design.md 2.5、手順は docs/release.md。
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
repo=sumiredc/pocket-kernel
bundle_id_want=dev.pocketkernel.app
check_bundle_id=dev.pocketkernel.app.check

die() {
	echo "archive-release: $*" >&2
	exit 1
}

assets_dir=""
if [ "${1:-}" = --assets-dir ]; then
	[ $# -ge 2 ] || die "--assets-dir にディレクトリを渡す"
	assets_dir=$(cd "$2" && pwd)
	shift 2
fi
[ $# -eq 1 ] || {
	echo "使い方: PK_TEAM_ID=<チーム ID> $0 <チケットのディレクトリ>" >&2
	echo "        $0 --assets-dir <ディレクトリ> <チケットのディレクトリ>" >&2
	exit 2
}
[ -d "$1" ] || die "チケットのディレクトリが無い: $1"
tickets=$(cd "$1" && pwd)

# 製品のメモリ上限を黙って変えないため（scripts/build-xcframework.sh が読む）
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

if [ -n "$assets_dir" ]; then
	assets=$assets_dir
	archive=$root/build/PocketKernel-$version-not-for-distribution.xcarchive
else
	tag_commit=$(git rev-parse -q --verify "refs/tags/$tag^{commit}") || die "タグ $tag が無い"
	[ "$tag_commit" = "$head" ] || die "HEAD（${head}）がタグ ${tag}（${tag_commit}）を指していない"
	draft=$(gh release view "$tag" -R "$repo" --json isDraft --jq .isDraft) || die "タグ $tag のリリースを読めない"
	[ "$draft" = false ] || die "タグ $tag のリリースが公開されていない（draft）"
	assets=$work/assets
	gh release download "$tag" -R "$repo" -D "$assets" -p SHA256SUMS -p release-info.json -p base.img -p licenses.json
	archive=$root/build/PocketKernel-$version.xcarchive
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

scripts/build-xcframework.sh
scripts/gen-xcodeproj.sh

rm -rf "$archive"
set -- -project app/PocketKernel.xcodeproj -scheme PocketKernel -configuration Release \
	-destination 'generic/platform=iOS' -archivePath "$archive" -derivedDataPath build/DerivedData-archive \
	-onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation \
	PK_TICKETS_SRC="$tickets"
if [ -n "$assets_dir" ]; then
	set -- "$@" CODE_SIGNING_ALLOWED=NO PK_BUNDLE_ID_SUFFIX=.check
else
	set -- "$@" -allowProvisioningUpdates DEVELOPMENT_TEAM="$PK_TEAM_ID"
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
echo "できた: ${archive}（bundle id ${bundle_id}、タグ ${tag}、コミット ${head}）"
if [ -n "$assets_dir" ]; then
	echo "確かめるためのアーカイブで、署名しておらず配れない"
fi
rm -rf "$work"
