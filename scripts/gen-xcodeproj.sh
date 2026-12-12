#!/bin/sh
# app/project.yml から app/PocketKernel.xcodeproj を作り、Swift Package の版を app/Package.resolved に合わせる。
# .xcodeproj はリポジトリに入れないので、依存の版の正は app/Package.resolved に置き、生成したプロジェクトへ写す。
#
#   scripts/gen-xcodeproj.sh            # 生成して app/Package.resolved を写す
#   scripts/gen-xcodeproj.sh --resolve  # 生成して依存を解決し直し、結果を app/Package.resolved に書く（SwiftTerm の版を上げたとき）
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
app="$root/app"
resolved="$app/PocketKernel.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"

(cd "$app" && xcodegen generate --quiet)

case "${1:-}" in
--resolve)
  rm -f "$resolved"
  xcodebuild -resolvePackageDependencies -project "$app/PocketKernel.xcodeproj" -scheme PocketKernel -skipPackagePluginValidation >/dev/null
  cp "$resolved" "$app/Package.resolved"
  echo "app/Package.resolved を更新した"
  ;;
"")
  mkdir -p "$(dirname "$resolved")"
  cp "$app/Package.resolved" "$resolved"
  ;;
*)
  echo "使い方: $0 [--resolve]" >&2
  exit 1
  ;;
esac
