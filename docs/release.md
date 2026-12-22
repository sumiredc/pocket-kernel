# リリースの手順

製品のアプリを配るまでの、人が行う手順。リリースのワークフローが何を確かめて何を添付するかは [設計文書](design.md) 10 章、`scripts/archive-release.sh` と `scripts/upload-testflight.sh` が何を確かめるかは 2.5。

```mermaid
flowchart LR
  V["1. project.yml の版を上げる PR"] --> M["main にマージ"]
  M --> T["2. タグを push"]
  T --> W["release.yml"]
  W --> Q["3. 品質テスト<br/>（リリースの base.img）"]
  Q --> A["4. archive-release.sh"]
  A --> U["5. upload-testflight.sh か<br/>Organizer で App Store Connect へ"]
```

使う道具: `git`・`gh`・`jq`・`shasum`・`plutil`・`xcodegen`・Xcode（`xcodebuild`・`PlistBuddy`）・Go。

前提（1 度だけ）: Xcode のアカウントで署名するときは、Xcode の「Settings > Accounts」に、チームの Apple ID を足しておく。`archive-release.sh` は署名の証明書とプロファイルを Xcode に作らせるので、アカウントが無いと `No Accounts` で止まる（API キーで署名するときは要らない。5 章）。あわせて、Apple Developer サイトの App ID `com.sumiredc.pocketkernel` で Capability「Extended Virtual Addressing」を有効にしておく。アプリはこのエンタイトルメントを付けて署名し（`app/project.yml`）、`archive-release.sh` は署名に入っていなければ止まる。

## 1. 版を上げる

`app/project.yml` の `CURRENT_PROJECT_VERSION`（ビルド番号）を上げ、必要なら `MARKETING_VERSION` も変えて、PR で `main` に入れる。チケットだけを変えた製品のビルドでも、ビルド番号は上げる。

```sh
scripts/release-tag.sh   # project.yml から組み立てたタグ（例: v0.1.0-2）
```

## 2. タグを push する

```sh
git fetch origin && git tag "$(scripts/release-tag.sh)" origin/main
git push origin "$(scripts/release-tag.sh)"
gh run list --workflow release.yml --limit 1
```

- **公開の途中で失敗して draft が残ったら、draft を消して Re-run する。** タグはルールセットで消せないので残す

  ```sh
  gh release delete <タグ> --yes   # draft のときだけ。公開したリリースは消さない
  gh run rerun <run-id>
  ```

- **タグは消せないので、検査で失敗したタグや使わなかった版も残る。** 配るコミットを変えたら、ビルド番号を上げて新しいタグにする
- 公開前に手順を確かめるには、dry-run を使う

  ```sh
  gh workflow run release.yml -f tag="$(scripts/release-tag.sh)"
  gh run download <run-id> -n release-assets -D /tmp/rel && (cd /tmp/rel && shasum -a 256 -c SHA256SUMS)
  ```

## 3. 品質テストを回す

製品のチケットの品質テスト（設計 9 章）を、タグのコミットで、`SHA256SUMS` で照合したリリースの `base.img` を使って回す（設計 2.5）。

```sh
git checkout <タグ> &&
  gh release download <タグ> -R sumiredc/pocket-kernel -p base.img -p SHA256SUMS -D /tmp/rel-<タグ> &&
  (cd /tmp/rel-<タグ> && grep '  base.img$' SHA256SUMS | shasum -a 256 -c -) &&
  (cd core && PK_IMAGE=/tmp/rel-<タグ>/base.img PK_TICKETS_DIR=/path/to/private-tickets go test -count=1 ./ticket/...)
```

## 4. アーカイブを作る

タグのコミットをチェックアウトし、作業ツリーに変更が無い状態で回す。出力は `build/PocketKernel-<版>-<ビルド番号>.xcarchive`。

```sh
git checkout <タグ>
unset PK_GUEST_MEMORY_MB PK_BUNDLE_ID_SUFFIX PK_ASC_KEY_PATH PK_ASC_KEY_ID PK_ASC_ISSUER_ID
PK_TEAM_ID=<チーム ID> scripts/archive-release.sh /path/to/private-tickets
```

署名とアップロードの前に手順だけを確かめるには、dry-run の成果物を `--assets-dir` で渡す。HEAD は dry-run を動かしたコミットにする。できるアーカイブは配れない。

```sh
scripts/archive-release.sh --assets-dir /tmp/rel /path/to/tickets
```

実機の計測（TestFlight の内部テスター）のためのアーカイブは `--measure <MB>` を足して作る。出力は `build/PocketKernel-<版>-<ビルド番号>-measure-<MB>.xcarchive` で、上げる順と入れ方は[実測値](measurements.md)の「計測の手順」。

```sh
PK_TEAM_ID=<チーム ID> scripts/archive-release.sh --measure 128 /path/to/private-tickets
```

前のリリースのタグから非公開リポジトリのチケットが変わっていれば、製品のアーカイブを上げる前に、ゲストのメモリを製品と同じ 256MB にした計測用のアーカイブ（`--measure 256`）で iPhone SE（第 3 世代）の開始の時間を測り、PRD 3 章の性能の目標に収まることを確かめる。手順は[実測値](measurements.md)の「計測の手順」。開始の時間はチケットの準備の重さで決まり、CI の runner は速さが実機と違うので、目標を確かめられるのは実機だけのため。

### プライバシーマニフェストを確かめる

`app/Sources/PrivacyInfo.xcprivacy` は、アプリが持つ理由の要る API（Apple の「Describing use of required reason API」）を申告する。go-linux や Go の版を上げたとき、Swift で新しい API を使ったときは、アーカイブの実行ファイルが持つ API の種類と、申告の種類が一致するかを確かめる。申告の無い API があると、アップロードで止まる。

```sh
app=build/PocketKernel-<版>-<ビルド番号>.xcarchive/Products/Applications/PocketKernel.app
for b in "$app/PocketKernel" "$app/Frameworks/PocketKernelKit.framework/PocketKernelKit"; do
	nm -u "$b" | grep -E '_(stat|fstat|fstatat|lstat|getattrlist|getattrlistbulk|fgetattrlist|getattrlistat|statfs|fstatfs|statvfs|fstatvfs|mach_absolute_time)$'
done
grep -rnE 'UserDefaults|AppStorage|systemUptime|attributesOfItem|modificationDate|creationDate|volumeAvailable' app/Sources app/Kit \
	build/DerivedData/SourcePackages/checkouts/SwiftTerm/Sources
plutil -p "$app/PrivacyInfo.xcprivacy"
```

SwiftTerm は静的にリンクされ、Swift の API は `nm -u` に名前で出ないので、ソースの grep で見る（今の版では `UserDefaults` は Mac 用のファイルにだけある）。`stat` の仲間はファイルの時刻、`statfs` の仲間と `volumeAvailable` はディスクの空き、`mach_absolute_time` と `systemUptime` は起動からの時間、`UserDefaults` と `AppStorage` は User Defaults の区分になる。

## 5. アップロードする

製品のアーカイブは、API キーを使って `scripts/upload-testflight.sh` で上げる（非公開リポジトリの CI はこちらを使う）か、Organizer で手で上げる。計測用のアーカイブは Organizer で上げる。製品のアーカイブは内部テスト専用にしない（専用で上げたビルドは App Store の審査に出せない。Apple Developer Forums の複数の報告による。Apple の文書では確かめていない。内部テストのグループには専用でなくても配られる）。計測用のアーカイブは審査に出さないので、内部テスト専用で上げる。どちらもビルド番号は書き換えない（書き換えるとリリースのタグと合わなくなる）。

### API キーで上げる

App Store Connect の API キー（`.p8`・キー ID・Issuer ID）を環境変数で渡す。`archive-release.sh` にも同じ 3 つを渡すと、署名も API キーで行う。2 本が何を確かめるかは[設計文書](design.md) 2.5。

```sh
PK_TEAM_ID=<チーム ID> PK_ASC_KEY_PATH=<.p8 のパス> PK_ASC_KEY_ID=<キー ID> PK_ASC_ISSUER_ID=<Issuer ID> \
	scripts/archive-release.sh /path/to/private-tickets
PK_TEAM_ID=<チーム ID> PK_ASC_KEY_PATH=<.p8 のパス> PK_ASC_KEY_ID=<キー ID> PK_ASC_ISSUER_ID=<Issuer ID> \
	scripts/upload-testflight.sh build/PocketKernel-<版>-<ビルド番号>.xcarchive
```

書き出しの設定は、次のコマンドで見られる。

```sh
PK_TEAM_ID=<チーム ID> scripts/upload-testflight.sh --print-export-options
```

API キーの権限は Admin が要る。署名を Xcode の自動の管理に任せていて、配布用の証明書を作るのに Admin が要るため（App Manager では、CI で「Cloud signing permission error」になった）。

### Organizer で上げる

できたアーカイブを `open` で開いて、Xcode の Organizer（Window → Organizer）に取り込む。Organizer は Xcode の既定の置き場所のアーカイブしか並べないため。取り込んだアーカイブを選び、Distribute App から App Store Connect に上げる。製品のアーカイブは「App Store Connect」、計測用のアーカイブは「TestFlight Internal Only」を選ぶ。どちらも「Manage Version and Build Number」は外す。
