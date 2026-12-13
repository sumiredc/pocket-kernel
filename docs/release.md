# リリースの手順

製品のアプリを配るまでの手順。リリースの仕組みと添付するものは [設計文書](design.md) 10 章、製品のチケットとの関係は 2.5。

```mermaid
flowchart LR
  V["1. project.yml の版を上げる PR"] --> M["main にマージ"]
  M --> T["2. タグを push"]
  T --> W["release.yml<br/>draft → 添付 → 公開"]
  W --> Q["3. 品質テスト<br/>（リリースの base.img）"]
  Q --> A["4. archive-release.sh"]
  A --> U["5. Organizer で<br/>App Store Connect へ"]
```

## 1. 版を上げる

`app/project.yml` の `CURRENT_PROJECT_VERSION`（ビルド番号）を上げ、必要なら `MARKETING_VERSION` も変えて、PR で `main` に入れる。チケットだけを変えた製品のビルドでも、ビルド番号は上げる。アプリは自分の版からソースのリリースの URL を組み立てるので、版はタグと一致しなければならない。

```sh
scripts/release-tag.sh   # project.yml から組み立てたタグ（例: v0.1.0-2）
```

## 2. タグを push する

```sh
git fetch origin && git tag "$(scripts/release-tag.sh)" origin/main
git push origin "$(scripts/release-tag.sh)"
gh run list --workflow release.yml --limit 1
```

`release.yml` が、タグの形・版の一致・`main` に含まれること・リリースがまだ無いことを確かめてから、キャッシュを使わずにイメージとソースを作り、draft のリリースに添付して公開する。

- **公開の途中で失敗して draft が残ったら、draft を消して Re-run する。** タグに対するリリースが draft でもあると、ワークフローはビルドの前に止まる。タグはルールセットで消せないので残す

  ```sh
  gh release delete <タグ> --yes   # draft のときだけ。公開したリリースは消さない
  gh run rerun <run-id>
  ```

- **タグは消せないので、検査で失敗したタグや使わなかった版も残る。** 配るコミットを変えたら、ビルド番号を上げて新しいタグにする
- 公開前に手順を確かめるには、dry-run を使う。リリースを作らず、同じ添付を成果物 `release-assets` に出す

  ```sh
  gh workflow run release.yml -f tag="$(scripts/release-tag.sh)"
  gh run download <run-id> -n release-assets -D /tmp/rel && (cd /tmp/rel && shasum -a 256 -c SHA256SUMS)
  ```

## 3. 品質テストを回す

製品のチケットの品質テスト（設計 9 章）を、リリースの `base.img` で回す。配るイメージと同じ中身で確かめるため。

```sh
gh release download <タグ> -R sumiredc/pocket-kernel -p base.img -D /tmp/rel
(cd core && PK_IMAGE=/tmp/rel/base.img PK_TICKETS_DIR=/path/to/private-tickets go test ./ticket/...)
```

## 4. アーカイブを作る

タグのコミットをチェックアウトし、作業ツリーに変更が無い状態で回す。リリースの `base.img`・`licenses.json` をダウンロードして `SHA256SUMS` と照合し、`licenses.json` に書いた版の Go で `.xcframework` を作り、Release の構成でアーカイブする。

```sh
git checkout <タグ>
unset PK_GUEST_MEMORY_MB
PK_TEAM_ID=<チーム ID> scripts/archive-release.sh /path/to/private-tickets
```

出力は `build/PocketKernel-<版>-<ビルド番号>.xcarchive`。スクリプトは、アプリの `base.img`・`licenses.json` がリリースのものと同じこと、`Tickets/` が渡したディレクトリと一致し `tickets-sample/` の id を含まないことを確かめる。

署名とアップロードの前に手順だけを確かめるには、dry-run の成果物を `--assets-dir` で渡す。HEAD は dry-run を動かしたコミットにする。署名せず、bundle id を `dev.pocketkernel.app.check` に替え、名前に `-not-for-distribution` を付ける。App Store Connect にこの bundle id のアプリは無いので、このアーカイブは配れない。

```sh
scripts/archive-release.sh --assets-dir /tmp/rel /path/to/tickets
```

## 5. アップロードする

Xcode の Organizer（Window → Organizer）で、できたアーカイブを選び、Distribute App から App Store Connect に上げる。署名とアップロードには Apple のアカウントが要るので、CI では行わない。
