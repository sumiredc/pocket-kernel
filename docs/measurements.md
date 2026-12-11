# 実測値 — 製品のコアを iOS で動かしたときの時間とメモリ

製品のコア（`core/`）を、アプリと同じ経路（`app/` の計測の画面から `Core` の公開 API を呼ぶ）で測った値の正。
性能の目標値とメモリ上限は [PRD](../PRD.md)、タイムアウトは [設計](design.md) 5 章、技術検証のときの値は [spikes/go-linux](../spikes/go-linux/README.md) が持ち、ここには書き写さない。

## 測るもの

計測の画面は、見本のチケット 3 件それぞれについて、seed 1〜5 で次の順に `Core` を呼び、時間の中央値とメモリを出す。

```mermaid
flowchart LR
  S["Start"] --> M["MemTotal を読む<br/>（最初の 1 回だけ）"] --> R["Report<br/>（修復前・rejected）"] --> X["Reset"] --> G["GiveUp"] --> D["Discard"]
```

| 値 | 中身 | 使い道 |
|---|---|---|
| `Start` | 起動・故障の注入・スナップショット | 開始の目標値、`Setup` のタイムアウト |
| `Report(rejected)` | 履歴の回収と `verify.sh`（修復前） | `Verify` のタイムアウト |
| `Reset` | 今の VM を閉じて復元し、シェルを起動 | リセットの目標値 |
| `GiveUp` | 履歴の回収 | `History` のタイムアウト |
| `guest MemTotal` | ゲストの `/proc/meminfo` をターミナルから読んだ値 | ビルド時に埋め込んだゲストのメモリが効いているかの確認 |
| `peak phys_footprint` / `min available` | 50ms ごとに取った、アプリのメモリの最大と、使える残りの最小 | ゲストのメモリ（PRD 2 章のメモリ上限） |

- 修復後（`resolved`）の採点は測らない。修復には variant と正解が要り、Swift はそれを知ってはならないため（設計 1 章）。修復後の `verify.sh` の時間は、下の「品質テストでの `verify.sh` の時間」から見積もる
- 選ぶ原因は、`SessionView` の選択肢の先頭にする。環境が直っていないので、原因が合っていても `rejected` になる

## 実機での手順

必要なもの: Go 1.26 以上、Docker、Xcode、xcodegen、iPhone と USB ケーブル。

```sh
scripts/build-image.sh
PK_GUEST_MEMORY_MB=256 scripts/build-xcframework.sh
(cd app && xcodegen generate)
open app/PocketKernel.xcodeproj
```

1. Xcode で、ターゲット PocketKernel の Signing & Capabilities で Team を選ぶ
2. iPhone を Mac につなぎ、実行先に選ぶ。スキームの構成は Debug のまま Run する
3. アプリの「計測」を押す。終わったら右上の共有ボタンで結果の文字列を書き出す
4. `PK_GUEST_MEMORY_MB=128 scripts/build-xcframework.sh` で作り直し、2〜3 をもう一度行う

VM の起動が仮想アドレス空間の不足で失敗する場合は、Signing & Capabilities で Extended Virtual Addressing を足して試す。

シミュレータでは、起動引数 `-autorun` で計測が自動で始まり、結果がアプリの `Documents/result.txt` にも書かれる。

```sh
xcrun simctl launch <UDID> dev.pocketkernel.app -autorun
cat "$(xcrun simctl get_app_container <UDID> dev.pocketkernel.app data)/Documents/result.txt"
```

## 結果

### iPhone SE（第 3 世代、実機）

未計測。

### シミュレータ（参考値）

シミュレータはホストの Mac の CPU とメモリで動き、jetsam もかからない（`available` は 0 と出る）。iOS 向けのビルドが動くことの確認と、実機との速度の比を取るための参考値として扱う。

- 計測日: 2026-12-11
- ホスト: MacBook Pro（Apple M3 Max）、Xcode 26.6
- ビルド: Debug、`Core.xcframework` は `ios-arm64-simulator`

時間は ms、seed 1〜5 の中央値。

| 端末 | ゲストのメモリ（MemTotal） | チケット | Start | Report(rejected) | Reset | GiveUp | peak phys_footprint |
|---|---|---|---:|---:|---:|---:|---:|
| iPhone 16（iOS 18.5） | 256MB（241MB） | INC-2041 | 166 | 53 | 24 | 37 | 231MB |
| | | INC-2087 | 929 | 59 | 22 | 38 | |
| | | INC-2113 | 512 | 90 | 28 | 41 | |
| iPhone 17（iOS 26.4） | 256MB（241MB） | INC-2041 | 211 | 57 | 24 | 44 | 259MB |
| | | INC-2087 | 940 | 54 | 23 | 38 | |
| | | INC-2113 | 513 | 83 | 25 | 39 | |
| iPhone 16（iOS 18.5） | 128MB（115MB） | INC-2041 | 171 | 55 | 23 | 41 | 242MB |
| | | INC-2087 | 934 | 58 | 23 | 41 | |
| | | INC-2113 | 500 | 87 | 25 | 39 | |
| iPhone 17（iOS 26.4） | 128MB（115MB） | INC-2041 | 160 | 50 | 23 | 36 | 219MB |
| | | INC-2087 | 931 | 63 | 22 | 37 | |
| | | INC-2113 | 505 | 88 | 26 | 40 | |

`peak phys_footprint` は 3 件を通したアプリ全体のピーク。

### 品質テストでの `verify.sh` の時間（macOS）

`go test ./ticket -run TestQuality -v` のログの `時間 <ID> verify.sh` の行から取った。品質テストは VM を 4 台まで並列に動かすので、1 台だけのときより遅めに出る。

- 計測日: 2026-12-11、ホストは上と同じ Mac。1 件につき 10 回（seed 1〜5 × 復元の前後）

| チケット | 修復前（終了コード 1）の中央値 / 最大 | 修復後（終了コード 0）の中央値 / 最大 |
|---|---:|---:|
| INC-2041 | 9 / 10 ms | 66 / 75 ms |
| INC-2087 | 8 / 9 ms | 8 / 32 ms |
| INC-2113 | 39 / 42 ms | 53 / 55 ms |
