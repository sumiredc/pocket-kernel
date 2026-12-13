# 実測値 — 製品のコアを iOS で動かしたときの時間とメモリ

製品のコア（`core/`）を、アプリと同じ経路（`app/` の計測の画面から `Core` の公開 API を呼ぶ）で測った値の正。
性能の目標値とメモリ上限は [PRD](../PRD.md)、タイムアウトは [設計](design.md) 5 章、技術検証のときの値は [spikes/go-linux](../spikes/go-linux/README.md) が持ち、ここには書き写さない。

## 測るもの

計測の画面は、見本のチケット 3 件それぞれについて、seed 1〜5 で次の順に `Core` を呼び、時間の中央値と最大、メモリを出す。seed ごとの値も 1 行ずつ出す。

```mermaid
flowchart LR
  S["Start"] --> M["MemTotal を読む<br/>（最初の 1 回だけ）"] --> R["Report<br/>（修復前・rejected）"] --> X["Reset"] --> G["GiveUp"] --> D["Discard"]
```

| 値 | 中身 | 使い道 |
|---|---|---|
| `Start` | 起動・故障の注入・スナップショット | 開始の目標値、`Setup` のタイムアウト |
| `Report(rejected)` | 履歴の回収と `verify.sh`（修復前） | `Verify` のタイムアウト |
| `Reset` | 履歴の回収、今の VM を閉じて復元し、シェルを起動 | リセットの目標値 |
| `GiveUp` | 履歴の回収 | `History` のタイムアウト |
| `guest MemTotal` | ゲストの `/proc/meminfo` をターミナルから読んだ値 | ビルド時に埋め込んだゲストのメモリが効いているかの確認 |
| `peak phys_footprint` / `min available` | 50ms ごとに取った、アプリのメモリの最大と、使える残りの最小 | ゲストのメモリ（PRD 2 章のメモリ上限） |

- 修復後（`resolved`）の採点は測らない。修復には variant と正解が要り、Swift はそれを知ってはならないため（設計 1 章）。修復後の `verify.sh` の時間は、下の「品質テストでの `verify.sh` の時間」から見積もる
- 選ぶ原因は、`SessionView` の選択肢の先頭にする。環境が直っていないので、原因が合っていても `rejected` になる
- `Report`・`Reset`・`GiveUp` に含まれる履歴の回収は、ほとんどコマンドを打っていないときの値。利用者が多く打った後は長くなるので、タイムアウトはその分の余裕を見て決める
- 結果は 1 行ごとに `Documents/result.txt` に追記する。強制終了されたときも、どこまで進んだかが残る。エラーの行には、チケット・seed・操作が出る

## 計測の手順

実機に Xcode から直接入れて測る手順。計測の画面は Debug ビルドで起動引数 `-measure` を付けたときだけ、製品の画面の代わりに出る。そのときは製品の `Core` を作らないので、VM が同時に 2 台動くことはない。シミュレータでは、下の起動引数 `-autorun` で自動で動かせる。

必要なもの: Go 1.26 以上、Docker、Xcode、xcodegen、iPhone と USB ケーブル。

```sh
scripts/build-image.sh
PK_GUEST_MEMORY_MB=256 scripts/build-xcframework.sh
scripts/gen-xcodeproj.sh
open app/PocketKernel.xcodeproj
```

1. iPhone の自動ロックを「なし」にしておく（計測の画面も、計測中は自動ロックを止める）
2. Xcode で、ターゲット PocketKernel の Signing & Capabilities で Team を選ぶ
3. Product → Scheme → Edit Scheme の Run → Arguments で、起動引数に `-measure` を足す
4. iPhone を Mac につなぎ、実行先に選ぶ。スキームの構成は Debug のまま Run する
5. 計測の画面の「計測」を押す。終わったら右上の共有ボタンで結果の文字列を書き出す
6. `PK_GUEST_MEMORY_MB=128 scripts/build-xcframework.sh` で作り直し、4〜5 をもう一度行う

VM の起動が仮想アドレス空間の不足で失敗する場合は、Signing & Capabilities で Extended Virtual Addressing を足して試す。

シミュレータでは、起動引数 `-autorun`（`-measure` を含む）で計測の画面が出て計測が自動で始まり、結果がアプリの `Documents/result.txt` にも書かれる。

```sh
xcrun simctl launch <UDID> dev.pocketkernel.app -autorun
cat "$(xcrun simctl get_app_container <UDID> dev.pocketkernel.app data)/Documents/result.txt"
```

## 結果

### iPhone SE（第 3 世代、実機）

未計測。アプリの完成後に TestFlight で測る（PRD 10 章の Phase 5）。TestFlight に上げる Release ビルドには計測の画面が入らないので、測り方はそのときに決める。

### シミュレータ（参考値）

シミュレータはホストの Mac の CPU とメモリで動き、jetsam もかからない（`available` は 0 と出る）。iOS 向けのビルドが動くことの確認と、実機との速度の比を取るための参考値として扱う。

- 計測日: 2026-12-11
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
