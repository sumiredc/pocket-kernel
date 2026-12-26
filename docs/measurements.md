# 実測値 — 製品のコアを iOS で動かしたときの時間とメモリ

製品のコア（`core/`）を、アプリと同じ経路（`app/` の計測の画面から `Core` の公開 API を呼ぶ）で測った値の正。
性能の目標値とメモリ上限は [PRD](../PRD.md)、タイムアウトは [設計](design.md) 5 章、技術検証のときの値は [spikes/go-linux](../spikes/go-linux/README.md) が持ち、ここには書き写さない。

## 測るもの

計測の画面は、アプリに同梱したチケットそれぞれ（シミュレータでは見本のチケット、実機では製品のチケット）について、seed 1〜5 で次の順に `Core` を呼び、時間の中央値と最大、メモリを出す。seed ごとの値も 1 行ずつ出す。

```mermaid
flowchart LR
  S["Start"] --> M["MemTotal を読む<br/>（最初の 1 回だけ）"] --> R["Report<br/>（修復前・rejected）"] --> X["Reset"] --> G["GiveUp"] --> D["Discard"]
```

| 値 | 中身 | 使い道 |
|---|---|---|
| `Start` | 起動・故障の注入・スナップショット | 開始の目標値、`Setup` のタイムアウト |
| `Report(rejected)` | 履歴の回収と `verify.sh`（修復前） | `Verify` のタイムアウト |
| `Reset` | 今の VM を閉じて復元し、シェルを起動（下の表の値は、リセットの前に履歴を回収していたときのもの） | リセットの目標値 |
| `GiveUp` | 履歴の回収 | `History` のタイムアウト |
| `guest MemTotal` | ゲストの `/proc/meminfo` をターミナルから読んだ値 | ビルド時に埋め込んだゲストのメモリが効いているかの確認 |
| `peak phys_footprint` / `min available` | 50ms ごとに取った、アプリのメモリの最大と、使える残りの最小 | ゲストのメモリ（PRD 2 章のメモリ上限） |

- 修復後（`resolved`）の採点は測らない。修復には variant と正解が要り、Swift はそれを知ってはならないため（設計 1 章）。修復後の `verify.sh` の時間は、下の「品質テストでの `verify.sh` の時間」から見積もる
- 選ぶ原因は、`SessionView` の選択肢の先頭にする。環境が直っていないので、原因が合っていても `rejected` になる
- `Report`・`GiveUp` に含まれる履歴の回収は、ほとんどコマンドを打っていないときの値。利用者が多く打った後は長くなるので、タイムアウトはその分の余裕を見て決める
- 結果の先頭に、版とビルド番号（`build: 0.1.0 (2.128)` のように）を出す。計測のビルド番号の後ろはゲストのメモリ（MiB）
- 結果は 1 行ごとに `Documents/result.txt` に追記する。強制終了されたときも、どこまで進んだかが残る。エラーの行には、チケット・seed・操作が出る。次に起動したとき、計測の画面は前回の結果を出し、共有ボタンで書き出せる（「計測」を押すと消える）

## 計測の手順

実機では、計測の画面を入れた構成 `Measure` のアーカイブを TestFlight（内部テスター）で入れて測る。`Measure` は Release を元にした構成で、起動すると製品の画面の代わりに計測の画面が出る。製品の `Core` を作らないので、VM が同時に 2 台動くことはない。製品の Release には計測の画面が入らない（CI とアーカイブのスクリプトが確かめる）。

### 実機（TestFlight）

ゲストのメモリの値ごとに 1 つずつビルドを作る。ビルド番号は `<タグのビルド番号>.<MB>` で、App Store Connect は同じ版の中で前より大きい番号を求めることがあるので、**小さい MB から順に上げる**（例: タグ `v0.1.0-3` なら `3.128` → `3.256`）。同じタグの製品のビルド（番号 `3`）は、計測のビルドより小さいので上げない。値を決めた後の製品は、さらに新しいタグで上げる。

品質テストは 256MB で回している（`core/ticket/quality_test.go`）。256MB 以外のビルドの結果は、そのメモリでチケットが通るかを確かめたものではない。その値を採るなら、品質テストもそのメモリで回す。

前提（持ち主が 1 度だけ行う）: Apple Developer Program への登録、App Store Connect でのアプリ（bundle id `com.sumiredc.pocketkernel`）の登録、TestFlight の内部テスターに自分を入れる。Xcode のアカウントの前提は[リリースの手順](release.md)の冒頭。

1. 公開済みのリリースのタグのコミットで、非公開リポジトリの `scripts/archive.sh --measure <MB> <タグ>` を MB ごとに回す（品質テストを回してから、`scripts/archive-release.sh --measure <MB>` を呼ぶ。docs/release.md）。出力は非公開リポジトリの `.pocket-kernel/build/PocketKernel-<版>-<ビルド番号>-measure-<MB>.xcarchive`
2. 小さい MB のアーカイブから、[リリースの手順](release.md)の「5. アップロードする」で上げる。行き先は「TestFlight Internal Only」。ビルド番号は MB との対応を表すので、書き換えさせない
3. iPhone の自動ロックを「なし」にする（計測の画面も、計測中は自動ロックを止める）
4. TestFlight アプリで計測のビルドを入れて起動し、「計測」を押す。終わったら右上の共有ボタンで結果の文字列を書き出す。途中で落ちたら、もう一度起動すると前回の結果が出るので、それを書き出す
5. TestFlight アプリの「以前のビルド」で次の MB のビルドに入れ替え、4 を行う。結果の先頭のビルド番号で、どのビルドの結果かを確かめる
6. 強制終了されたかは、「設定 > プライバシーとセキュリティ > 解析と改善 > 解析データ」の `JetsamEvent-*.ips` で確かめる

アプリはエンタイトルメント Extended Virtual Addressing を付けて署名する。go-linux v0.1.1 が VM 1 台ごとに予約する約 8 GiB の仮想アドレス空間が、iOS の既定の上限では通らなかったため（下の「結果」）。v0.3.0 の予約は「ゲストのメモリ + 約 4 GiB」に減ったが、既定の上限で通るかは確かめていないので、付けたままにする。

### シミュレータ

Debug ビルドで起動引数 `-measure` を付けると計測の画面が出て、`-autorun`（`-measure` を含む）を付けると計測が自動で始まる。結果はアプリの `Documents/result.txt` にも書かれる。

```sh
scripts/build-image.sh
PK_GUEST_MEMORY_MB=256 scripts/build-xcframework.sh
scripts/gen-xcodeproj.sh
xcodebuild -project app/PocketKernel.xcodeproj -scheme PocketKernel -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
xcrun simctl install <UDID> build/DerivedData/Build/Products/Debug-iphonesimulator/PocketKernel.app
```

```sh
xcrun simctl launch <UDID> com.sumiredc.pocketkernel -autorun
cat "$(xcrun simctl get_app_container <UDID> com.sumiredc.pocketkernel data)/Documents/result.txt"
```

## 結果

### iPhone SE（第 3 世代、実機）

- 計測日: `4.128`・`4.256`・`5.256` は 2026-12-17、`12.256`・`13.256` は 2026-12-26
- go-linux: `4.128`・`4.256`・`5.256` は v0.1.1、`12.256`・`13.256` は v0.3.0
- 端末: iPhone SE（第 3 世代、`iPhone12,8`）、iOS 27.2.1、RAM 2957MB（計測の画面が端末から読んだ値）
- ビルド: `v0.1.0-4` の計測用ビルド `4.128`・`4.256`、`v0.1.0-5` の `5.256`、`v1.0.1-12` の `12.256`、`v1.0.1-13` の `13.256`（どれも TestFlight、エンタイトルメントあり）。`5.256` は、開始が目標を超えた 2 件のチケットの準備を軽くした後のビルド。`13.256` は、復元のときにメモリの中身を一時ファイルに書き出させないようにした後のビルド
- チケット: 製品の 15 件。チケットごとの値は、チケットと同じく非公開リポジトリにある

時間は ms で、15 件それぞれの seed 1〜5 の中央値の範囲と、全体の最大。

| ビルド（ゲストのメモリ、MemTotal） | Start | Report(rejected) | Reset | GiveUp | peak phys_footprint | min available |
|---|---:|---:|---:|---:|---:|---:|
| `4.128`（128MB、115MB） | 522〜6890 / 6910 | 73〜2785 / 2790 | 31〜77 / 80 | 52〜84 / 100 | 239MB | 1859MB |
| `4.256`（256MB、241MB） | 513〜8880 / 8999 | 78〜2785 / 2797 | 31〜76 / 84 | 51〜76 / 93 | 278MB | 1820MB |
| `5.256`（256MB、241MB） | 573〜3699 / 3745 | 78〜2778 / 2780 | 31〜87 / 97 | 51〜89 / 98 | 221MB | 1877MB |
| `12.256`（256MB、240MB） | 568〜3736 / 3776 | 79〜2806 / 2812 | 37〜229 / 272 | 47〜84 / 89 | 248MB | 1850MB |
| `13.256`（256MB、240MB） | 515〜3687 / 3714 | 72〜2774 / 2777 | 25〜65 / 69 | 48〜86 / 92 | 236MB | 1862MB |

- どのビルドでも 15 件が最後まで動き、アプリは強制終了されなかった
- `4.256`・`4.128` では、Start の最大が 5 秒を超えたのは 256MB で 2 件、128MB で 1 件。ほかは 3.3 秒以下
- `5.256` では 15 件すべてが PRD 3 章の性能の目標に収まった。peak phys_footprint が下がったのは準備を軽くした効果とは言えない（下のシミュレータでも、同じ構成で実行ごとに 200MB 台で揺れる）
- `12.256`（go-linux v0.3.0）では、**Reset が PRD 3 章の目標（最大 0.2 秒以内）を超えた**。15 件のうち 6 件で最大が 0.2 秒を超え、75 回のうち 19 回が超えた。Start と GiveUp は目標に収まり、peak phys_footprint は v0.1.1 で出た範囲（221〜278MB）に入る
- Reset が遅くなった原因は、go-linux v0.3.0 が最初の復元でスナップショットを一時ファイルに書き出すようになったこと。計測の Reset は、どれも開始の後の 1 回目に当たる。Mac（seed 1、1 回ずつ）では、1 回目の Reset が 21〜61ms、2 回目が 15〜27ms だった。一時ファイルを作れないようにして、v0.1.1 と同じくメモリにコピーさせると、1 回目は 15〜32ms だった
- `13.256` では、一時ファイルに書き出させないようにして（[設計](design.md)）、15 件すべてが PRD 3 章の性能の目標に収まった。Reset の最大は 272ms から 69ms に下がり、v0.1.1 の `5.256`（97ms）より短い
- どのビルドでも、Report が約 2.8 秒になるのは採点で待つ 3 件だけで、ほかは `12.256` で最大 0.23 秒、それより前のビルドでは 0.2 秒以下
- `4.256` の同じチケットの Start は、Mac（Apple M3 Max で `core/mobile` の `Start` を seed 1〜3 で測った中央値）の約 1.1〜2.2 倍

この結果から決めた目標・メモリ上限・タイムアウトは PRD Q-08。

エンタイトルメントを付ける前のビルド（iOS 27.2.1、ゲストのメモリ 128MB）は、最初の VM の起動で止まった。物理メモリは空いていて（`available=2074MB`）、足りなかったのは仮想アドレス空間。

```text
error: <最初のチケット> seed=1 Start: session: 起動できない: linux: kernel: cannot make the guest's memory: wasm2go: reserving linear memory: cannot allocate memory
```

### シミュレータ（参考値）

シミュレータはホストの Mac の CPU とメモリで動き、jetsam もかからない（`available` は 0 と出る）。iOS 向けのビルドが動くことの確認と、実機との速度の比を取るための参考値として扱う。

- 計測日: 2026-12-11
- go-linux: v0.1.1
- ホスト: MacBook Pro（Apple M3 Max）、Xcode 26.6
- ビルド: Debug、`Core.xcframework` は `ios-arm64-simulator`

時間は ms、seed 1〜5 の「中央値 / 最大」。

iOS 18.5 の行は、最低対応を iOS 26.0 に上げる前に測った参考値で、iPhone 16 と 17 のシミュレータの比較として残している（PRD Q-12）。

| 端末 | ゲストのメモリ（MemTotal） | チケット | Start | Report(rejected) | Reset | GiveUp | peak phys_footprint |
|---|---|---|---:|---:|---:|---:|---:|
| iPhone 16（iOS 18.5） | 256MB（241MB） | INC-2041 | 180 / 3131 | 52 / 62 | 25 / 27 | 40 / 42 | 278MB |
| | | INC-2087 | 939 / 962 | 56 / 65 | 24 / 27 | 42 / 42 | |
| | | INC-2113 | 510 / 516 | 82 / 87 | 25 / 26 | 36 / 40 | |
| iPhone 17（iOS 26.4） | 256MB（241MB） | INC-2041 | 180 / 3160 | 51 / 58 | 23 / 24 | 36 / 43 | 211MB |
| | | INC-2087 | 940 / 942 | 66 / 69 | 23 / 24 | 41 / 43 | |
| | | INC-2113 | 502 / 506 | 84 / 88 | 25 / 31 | 34 / 42 | |
| iPhone 16（iOS 18.5） | 128MB（115MB） | INC-2041 | 190 / 3118 | 55 / 65 | 22 / 24 | 39 / 41 | 271MB |
| | | INC-2087 | 938 / 944 | 66 / 69 | 22 / 25 | 38 / 39 | |
| | | INC-2113 | 512 / 532 | 88 / 88 | 26 / 27 | 34 / 43 | |
| iPhone 17（iOS 26.4） | 128MB（115MB） | INC-2041 | 161 / 3142 | 54 / 67 | 23 / 26 | 38 / 44 | 223MB |
| | | INC-2087 | 937 / 950 | 59 / 67 | 22 / 23 | 38 / 40 | |
| | | INC-2113 | 516 / 539 | 82 / 90 | 24 / 26 | 33 / 39 | |

- INC-2041 の `Start` の最大（約 3 秒）は、seed 1 と 5 の variant（`port-squatter`）で出る。`setup.sh` が起動する nginx が、使われているポートへの bind を 0.5 秒おきに 5 回試してから諦めるため。チケットの作りによって開始の時間が秒の単位で変わるので、目標値と `Setup` のタイムアウトは最大で見る
- `peak phys_footprint` は、同じ構成でも実行ごとに 200MB 台で揺れる。シミュレータでは、ゲストのメモリの違いは読み取れない

`peak phys_footprint` は 3 件を通したアプリ全体のピーク。

### 品質テストでの `verify.sh` の時間（macOS）

`go test ./ticket -run TestQuality -v` のログの `時間 <ID> verify.sh` の行から取った。品質テストは VM を 4 台まで並列に動かすので、1 台だけのときより遅めに出る。

- 計測日: 2026-12-11、ホストは上と同じ Mac。1 件につき「品質テストが使う seed の数（今は seed 1〜5。variant が出そろわなければ足す）× 復元の前後」回。今の見本では 10 回

| チケット | 修復前（終了コード 1）の中央値 / 最大 | 修復後（終了コード 0）の中央値 / 最大 |
|---|---:|---:|
| INC-2041 | 9 / 10 ms | 66 / 75 ms |
| INC-2087 | 8 / 9 ms | 8 / 32 ms |
| INC-2113 | 39 / 42 ms | 53 / 55 ms |
