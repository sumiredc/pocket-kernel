#!/bin/sh
# 製品のアーカイブを、App Store Connect の API キーで TestFlight に上げる（docs/release.md 5 章）。
# 内部テスト専用にはしない。専用で上げたビルドは App Store の審査に出せないため。内部テストのグループには、専用でなくても配られる。
# 非公開リポジトリの CI が使う。手で上げるときは、今までどおり Organizer でもよい。
#
#   PK_TEAM_ID=… PK_ASC_KEY_PATH=… PK_ASC_KEY_ID=… PK_ASC_ISSUER_ID=… scripts/upload-testflight.sh <xcarchive>
#   PK_TEAM_ID=… scripts/upload-testflight.sh --print-export-options      書き出しの設定を表示するだけで、上げない
#
# 上げる前に、アーカイブの bundle id・版・ビルド番号が、HEAD を指すタグ v<版>-<ビルド番号> と合うことを確かめる。
# 計測用のアーカイブ（ビルド番号 <ビルド番号>.<MB>）と、確かめるためのアーカイブ（bundle id が .check）はここで止まる。
# 同じビルド番号は App Store Connect に 2 回上げられないので、2 回目は xcodebuild が失敗する。
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
bundle_id_want=com.sumiredc.pocketkernel

die() {
	echo "upload-testflight: $*" >&2
	exit 1
}
usage() {
	echo "使い方: PK_TEAM_ID=… PK_ASC_KEY_PATH=… PK_ASC_KEY_ID=… PK_ASC_ISSUER_ID=… $0 <xcarchive>" >&2
	echo "        PK_TEAM_ID=… $0 --print-export-options" >&2
	exit 2
}

# export_options <出力先>: 書き出しの設定。Organizer の「App Store Connect」で、
# 「Manage Version and Build Number」を外すことに合わせる（外さないとビルド番号が書き換わり、タグと合わなくなる）
export_options() {
	cat >"$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>upload</string>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>$PK_TEAM_ID</string>
</dict>
</plist>
PLIST
	plutil -lint -s "$1" || die "書き出しの設定が plist として読めない"
}

[ $# -eq 1 ] || usage
[ -n "${PK_TEAM_ID:-}" ] || die "PK_TEAM_ID に署名のチーム ID を渡す"
# plist に埋め込むので、チーム ID の形（英大文字と数字）だけを通す
case $PK_TEAM_ID in
*[!A-Z0-9]*) die "PK_TEAM_ID が英大文字と数字だけでない: $PK_TEAM_ID" ;;
esac

# 一時ディレクトリは build/ の下の決まった場所に置き、EXIT の trap は使わない（scripts/check-no-exit-trap.sh）
work=$root/build/upload-testflight-work
rm -rf "$work"

if [ "$1" = --print-export-options ]; then
	mkdir -p "$work"
	export_options "$work/ExportOptions.plist"
	cat "$work/ExportOptions.plist"
	rm -rf "$work"
	exit 0
fi
case $1 in
-*) usage ;;
esac
[ -n "${PK_ASC_KEY_PATH:-}" ] && [ -n "${PK_ASC_KEY_ID:-}" ] && [ -n "${PK_ASC_ISSUER_ID:-}" ] ||
	die "PK_ASC_KEY_PATH・PK_ASC_KEY_ID・PK_ASC_ISSUER_ID に App Store Connect の API キーを渡す"
[ -f "$PK_ASC_KEY_PATH" ] || die "PK_ASC_KEY_PATH の API キーのファイルが無い: $PK_ASC_KEY_PATH"
# 下で cd するので、絶対パスにしておく
asc_key=$(cd "$(dirname "$PK_ASC_KEY_PATH")" && pwd)/$(basename "$PK_ASC_KEY_PATH")
[ -d "$1" ] || die "アーカイブが無い: $1"
archive=$(cd "$1" && pwd)

# アーカイブがタグと合うこと。archive-release.sh と同じく、HEAD がタグを指していることを求める
cd "$root"
tag=$(scripts/release-tag.sh)
tag_commit=$(git rev-parse -q --verify "refs/tags/$tag^{commit}") || die "タグ $tag が無い"
head=$(git rev-parse HEAD)
[ "$tag_commit" = "$head" ] || die "HEAD（${head}）がタグ ${tag}（${tag_commit}）を指していない"
version=${tag#v}
app=$archive/Products/Applications/PocketKernel.app
[ -f "$app/Info.plist" ] || die "$app/Info.plist が無い"
plist() {
	/usr/libexec/PlistBuddy -c "Print :$1" "$app/Info.plist" || die "$app/Info.plist の $1 を読めない"
}
bundle_id=$(plist CFBundleIdentifier)
[ "$bundle_id" = "$bundle_id_want" ] || die "bundle id が ${bundle_id} で、${bundle_id_want} のはず（確かめるためのアーカイブは上げない）"
got_version=$(plist CFBundleShortVersionString)
[ "$got_version" = "${version%-*}" ] || die "版が ${got_version} で、タグ ${tag} の ${version%-*} のはず"
got_build=$(plist CFBundleVersion)
[ "$got_build" = "${version##*-}" ] || die "ビルド番号が ${got_build} で、タグ ${tag} の ${version##*-} のはず（計測用のアーカイブは上げない）"

mkdir -p "$work"
export_options "$work/ExportOptions.plist"
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$work/ExportOptions.plist" \
	-exportPath "$work/export" -allowProvisioningUpdates \
	-authenticationKeyPath "$asc_key" -authenticationKeyID "$PK_ASC_KEY_ID" \
	-authenticationKeyIssuerID "$PK_ASC_ISSUER_ID"
rm -rf "$work"
echo "上げた: ${archive}（bundle id ${bundle_id}、版 ${got_version}、ビルド番号 ${got_build}、タグ ${tag}）"
