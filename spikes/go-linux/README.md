# go-linux の技術検証（PRD Q-01）

`goccy/go-linux` を PRD の前提どおりに iOS で使えるかを確かめた結果と、その再現手順。
対象は `github.com/goccy/go-linux` v0.1.1（commit `90e8e0d`、2026-12-09）。検証日は 2026-12-10。

## 結論

- **ライブラリは実在し、draft に書かれた API はそのまま使える。** `linux.New` / `Exec` / `Command`（PTY）/ `Snapshot` / `Restore` / `Network` / `Limits.MemoryBytes` / `oci.Read` / `golinux save` のすべてがある。
- **iOS シミュレータで、PRD の 1 件分の流れが最後まで動いた。** 故障の注入 → 採点で不合格 → 模範修復 → 採点で合格 → スナップショットから復元 → 故障が元に戻る、まで確認した。
- **Phase 2 の構成でも動いた。** `gomobile bind` で作った `.xcframework` を SwiftUI アプリから呼ぶ形で、iPhone 16・17 のシミュレータで動いた。実機向けのビルドとリンクも通る。
- **VM は同時に 1 台だけ動かす（PRD 3 章）。** リセットも、今の VM を閉じてから復元する。この手順で計測した。
- **実機での確認は Phase 2 に回した**（その後、PRD の Phase 5 に移した）。iOS の仮想アドレス空間と jetsam の制限は実機でしか確かめられない（[実機での検証](#実機での検証)）。
- **ライセンス上の制約がある。** カーネルと BusyBox は GPL-2.0 で、アプリのバイナリに含まれる。対応方針は PRD の Q-17。

## 検証の対象とする端末

| 端末 | 位置付け | 確かめ方 |
|---|---|---|
| iPhone SE（第 3 世代） | 実機で確かめる。RAM が 4GB と少なく、メモリの制限が最も厳しい想定 | 実機（Phase 2 の予定だったが、PRD の Phase 5 に移した） |
| iPhone 16 系 | 利用者が多い想定 | シミュレータのみ |
| iPhone 17 系 | 利用者が多い想定 | シミュレータのみ |

シミュレータは Mac の CPU とメモリで動くため、速度・jetsam・仮想アドレス空間の制限は実機と違う。シミュレータで確かめられるのは、iOS 向けにビルドしたコードが動くことまで。

## 計測結果

計測した環境は、MacBook Pro（Apple M3 Max）の macOS と、同じ Mac 上の iOS シミュレータ。
ゲストのメモリは 128MB、イメージは下の「同梱イメージ」のもの。シミュレータの 2 列は、どちらも計測アプリ（SwiftUI から `gomobile bind` の `.xcframework` を呼ぶ形）での値。

| 項目 | macOS | iPhone 16 シミュレータ（iOS 18.5） | iPhone 17 シミュレータ（iOS 26.4） | PRD での意味 |
|---|---:|---:|---:|---|
| ベースシステムの起動 → 最初の Exec | 31 ms | 35 ms | 35 ms | — |
| イメージでの起動 → 最初の Exec | 61 ms | 71 ms | 80 ms | 対応の開始（UC-2） |
| 故障の注入（3,000 行のログ生成を含む） | 512 ms | 531 ms | 532 ms | 対応の開始（UC-2） |
| `Exec` 1 回（`sh -c true`） | 4.3 ms | 4.8 ms | 6.2 ms | 採点 1 項目あたり |
| スナップショットの取得 | 2.8 ms | 4.4 ms | 3.8 ms | 対応開始の直後に 1 回 |
| 今の VM を閉じる → 復元 → 最初の Exec | 41 ms | 43 ms | 46 ms | リセット（UC-4） |
| PTY: 1 文字のエコー | 0.1 ms | 0.1 ms | 0.1 ms | ターミナルの打鍵 |
| PTY: コマンドの往復 | 1.3 ms | 1.1 ms | 0.9 ms | ターミナルの操作 |
| `python3 -c 'print(1)'` | 202 ms | 約 220 ms ※ | 約 220 ms ※ | ゲストのインタプリタは遅い |
| アプリのメモリのピーク（phys_footprint） | — | 153 MB | 151 MB | jetsam の判定に使われる値 |

時間はどれも 5 回（`Exec` は 20 回）の中央値。※ は前の版の計測（同じ処理で、VM を 1 台に限る前の手順）。

その他の結果:

- PTY は `Resize` が効き、`stty size` に反映される
- go-linux の README にある「復元 2〜3 ms」はベースシステムの値。イメージを使い、メモリ 128MB の場合は 40 ms 台だった。それでも利用者には一瞬
- VM を 1 台に限ったことで、アプリのメモリのピークは 195MB（前の版。リセット中に 2 台並べ、複数台の確認もしていた）から約 150MB に下がった
- ゲストのメモリを 128MB から 256MB に増やしても、ホスト側の使用量はほぼ変わらない（ゲストが実際に触ったページだけが確保されるため）
- 複数台の VM を名前でつなぐ通信も、前の版では macOS とシミュレータで動いた。VM を 1 台に限ったので、計測からは外した

### アプリとイメージの大きさ（Q-11）

| もの | 大きさ |
|---|---:|
| `docker image ls` で見たイメージ | 134 MB |
| アプリに埋め込む形のイメージ（go-linux の変換後） | 93 MB |
| アプリの実行ファイル（Release、go-linux を含む） | 61 MB |
| アプリ全体（`.app`） | 154 MB |
| アプリ全体を zip で圧縮した大きさ（ダウンロードの目安） | 47 MB |

イメージは PRD 9 章のパッケージを入れた `alpine:3.22`（`linux/arm64`）。当初の目標「30〜50MB」は、埋め込む形では超える。

## 実機での検証

検証の後、実機での確認はアプリの完成後に TestFlight で行うことにした（PRD 10 章の Phase 5）。製品のコアの実測値は [docs/measurements.md](../../docs/measurements.md) にある。この節は検証時点の記録として残す。

Phase 2 で、iPhone SE（第 3 世代）で次を確かめる。シミュレータでは、どれも確かめられない。

| 確かめること | 見る値 | 合格の目安 |
|---|---|---|
| 仮想アドレス空間 | VM の起動（`New→Exec` の行）が失敗しないこと | VM 1 台分（約 8 GiB）の予約が通る |
| jetsam | `peak phys_footprint` と `available` | 計測が最後まで終わり、アプリが強制終了されない |
| 速度 | 起動・故障の注入・復元の各行 | PRD Q-08 の目標値を決める材料にする |

Phase 5 の実機で、エンタイトルメントを付けないと VM の起動が仮想アドレス空間の不足で失敗したので、アプリには `com.apple.developer.kernel.extended-virtual-addressing` を付けた（[docs/measurements.md](../../docs/measurements.md)）。

手順:

1. 下の「再現手順」で `build/Probe.xcframework` と `build/base.img` を作り、`ios/ProbeApp.xcodeproj` を生成する
2. Xcode で `ios/ProbeApp.xcodeproj` を開き、ターゲット ProbeApp の Signing & Capabilities で Team を選ぶ
3. iPhone SE を Mac につなぎ、実行先に選んで Run する
4. アプリで「128MB」を選んで「計測」を押す。終わったら右上の共有ボタンで結果を書き出す
5. 「256MB」でも同じことをする

## リスク

- **GPL-2.0**: go-linux 自体は MIT だが、カーネル（`goccy/linuxwasm2go`）と BusyBox は GPL-2.0-only で、アプリのバイナリに含まれる。対応方針は PRD の Q-17
- **成熟度**: リポジトリの作成は 2026-11-30 で、検証時点で 10 日しかたっていない。v0.1 系で API が変わる可能性がある。バージョンを固定し、更新は検証してから行う
- **イメージとバージョンの結び付き**: `WriteTo` で書いたイメージファイルは、書いたときと同じバージョンの go-linux でしか読めない。go-linux を更新するたびにイメージを作り直す手順をビルドに入れる必要がある
- **Go のバージョン**: `golang.org/x/mobile` が Go 1.26 以上を要求するため、この検証の `go.mod` は Go 1.26 になっている

## 構成

| パス | 役割 |
|---|---|
| `probe/` | 計測の本体（`probe.Run`）。コマンドとアプリの両方から呼ぶ |
| `cmd/probe/` | macOS とシミュレータで動かすコマンド |
| `mobile/` | `gomobile bind` の入口（`RunProbe`） |
| `ios/` | 計測アプリ（SwiftUI）。`project.yml` から xcodegen で Xcode プロジェクトを作る |
| `image/` | 同梱イメージの Dockerfile |
| `build/` | 生成物（イメージ、`.xcframework`、Xcode のビルド結果）。リポジトリには入れない |

## 再現手順

必要なもの: Go 1.26 以上、Docker、Xcode、xcodegen。

イメージを作る:

```sh
docker build --platform linux/arm64 -t pk-probe-base:dev image
mkdir -p build && docker save pk-probe-base:dev -o build/base.tar
```

macOS で計測する（1 回目で `build/base.img` に変換し、以降は `-img` だけで動く）:

```sh
go run ./cmd/probe -tar build/base.tar -img build/base.img
```

iOS シミュレータでコマンドとして計測する:

```sh
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
GOOS=ios GOARCH=arm64 CGO_ENABLED=1 \
  CC="$(xcrun --sdk iphonesimulator -f clang)" \
  CGO_CFLAGS="-isysroot $SDK -target arm64-apple-ios17.0-simulator" \
  CGO_LDFLAGS="-isysroot $SDK -target arm64-apple-ios17.0-simulator" \
  go build -o build/probe-iossim ./cmd/probe
xcrun simctl list devices available   # 使う iPhone の UDID を選ぶ
xcrun simctl boot <UDID>
xcrun simctl spawn <UDID> "$PWD/build/probe-iossim" -img "$PWD/build/base.img"
```

計測アプリを作る:

```sh
go install golang.org/x/mobile/cmd/gomobile@latest golang.org/x/mobile/cmd/gobind@latest
gomobile init
gomobile bind -target ios,iossimulator -iosversion 17.0 -o build/Probe.xcframework ./mobile
(cd ios && xcodegen generate)
```

計測アプリをシミュレータで自動実行し、結果を取り出す:

```sh
xcodebuild -project ios/ProbeApp.xcodeproj -scheme ProbeApp -destination "id=<UDID>" -derivedDataPath build/dd build
xcrun simctl install <UDID> build/dd/Build/Products/Debug-iphonesimulator/ProbeApp.app
xcrun simctl launch <UDID> dev.pocketkernel.spike.probe -autorun
cat "$(xcrun simctl get_app_container <UDID> dev.pocketkernel.spike.probe data)/Documents/result.txt"
```
