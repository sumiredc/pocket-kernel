# DRAFT_PRD.md — Linux トラブルシューティング実戦道場（モバイルアプリ）

## 1. プロダクト概要

### 1.1 コンセプト
**「ポケットの中のインフラ実験室 — オフラインで壊して学べる Linux トラブルシューティング実戦道場」**

本物の Linux カーネルを Go プロセス内で直接実行できるライブラリ **`goccy/go-linux`** をコアエンジンとして採用し、**API サーバー・インターネット接続・外部 VM を一切必要とせず、スマートフォン端末内だけで完結するインフラエンジニア育成用モバイルアプリ**を構築する。

### 1.2 解決する課題と目的
* **目的:** コマンドの構文暗記ではなく、Linux を扱うインフラエンジニアに不可欠な**「症状から仮説を立て、ログ・プロセス・ネットワーク・ストレージを調査し、根本原因（Root Cause）を特定・復旧するトラブルシューティング能力」**を実践形式で育成する。
* **ターゲットユーザー:** Linux 基礎〜実務レベルのインフラエンジニア、SRE、バックエンドエンジニア志望者・学習者。

### 1.3 コア制約・非機能要件
1. **完全ローカル完結（Serverless / Offline-First）:**
   * 外部 API サーバーやクラウド上のコンテナ環境を一切使用しない。
   * **アプリ実行時に LLM / AI API を呼び出さない**（通信遅延・API コスト・ハルシネーションによる問題破綻をゼロにする）。
2. **開発時 AI 活用 ＋ 実行時決定論ロジック:**
   * 問題テンプレート（JSON/YAML）や故障注入パターンの設計・量産は**開発フェーズで AI を活用**して行う。
   * アプリ実行時は、事前定義された問題テンプレートに対し **Go の決定論的乱数ロジック（`math/rand` + Seed）** でパラメータを動的に注入し、検証済みのお題環境をミリ秒単位で構築する。
3. **単一バイナリ・アセット同梱:**
   * `goccy/go-linux` 用の `linux/arm64` ベースイメージを事前変換（`golinux save`）し、Go の `//go:embed` でバイナリ内に完全埋め込みする。

---

## 2. システムアーキテクチャ

### 2.1 全体構成図
```text
+-----------------------------------------------------------------------+
|  モバイルアプリ層 (Flutter または React Native / Swift & Kotlin)       |
|                                                                       |
|  +-------------------------------+  +------------------------------+  |
|  |  インタラクティブターミナルUI  |  |  チケット・ヒント・採点UI    |  |
|  |  ・xterm.js (WebView)         |  |  ・症状チケット表示          |  |
|  |  ・特殊キー補助バー           |  |  ・段階的ヒント開示          |  |
|  |    (|, /, ~, Tab, Ctrl+C等)   |  |  ・根本原因の選択 & 採点実行 |  |
|  +---------------+---------------+  +--------------+---------------+  |
|                  |                                 |                  |
|                  |  PTY I/O ストリーム (bytes)     |  RPC / Method    |
|  ================|=================================|================  |
|                  v        gomobile bind            v                  |
|  +-----------------------------------------------------------------+  |
|  |  Go コアエンジン層 (pkg/engine & pkg/scenario)                  |  |
|  |                                                                 |  |
|  |  [ //go:embed base-linux.img ] (OCI linux/arm64 イメージ)       |  |
|  |  [ //go:embed scenarios/*.json ] (検証済み問題定義データ)       |  |
|  |                                                                 |  |
|  |  ┌───────────────────────────────────────────────────────────┐  |  |
|  |  │ goccy/go-linux ランタイム                                 │  |  |
|  |  │  ・linux.New() による隔離 VM 起動 (約23〜50ms)            │  |  |
|  |  │  ・Parameterized Fault Injector (動的環境破壊ロジック)    │  |  |
|  |  │  ・vm.Snapshot() / linux.Restore() (2〜3ms 秒速リセット)  │  |  |
|  |  │  ・linux.Network (複数VM仮想ネットワーク・名前解決)       │  |  |
|  |  │  ・Auto Verifier (vm.Exec による状態・疎通の自動採点)     │  |  |
|  |  └───────────────────────────────────────────────────────────┘  |  |
|  +-----------------------------------------------------------------+  |
+-----------------------------------------------------------------------+
```

### 2.2 プラットフォーム固有の制約事項（重要）
* **OCI イメージのアーキテクチャ:** `goccy/go-linux` のカーネルは内部で 64-bit ARM（`kwemu`）をエミュレートするため、同梱する OCI イメージは必ず **`linux/arm64`** バリアントでビルドすること。
* **iOS JIT 制限への対応:** iOS では実行時の動的コード生成（JIT）が OS レベルで禁止されているため、`go-linux` の JIT オプションは有効化せず、デフォルトのインタプリタモードで動作させること。
* **メモリ上限の保護:** モバイル端末のメモリ制限（Jetsam 等）による強制終了を防ぐため、`linux.Config.Limits.MemoryBytes` でゲスト VM の最大メモリ（例: `128MB` 〜 `256MB`）を明示的に制限すること。

---

## 3. 学習カリキュラム・難易度設計

### 3.1 難易度レベル定義（Easy / Medium / Hard）
| レベル | 調査の特徴（手がかりの近さ） | 原因の階層・複合度 | 目標時間 |
| :--- | :--- | :--- | :--- |
| **Easy** | エラーメッセージやログに原因が直接出力されている。確認すべき対象が1箇所に絞られる。 | 単一要因・1〜2コマンドの調査で特定・解決可能。 | 1〜3分 |
| **Medium** | 表面的な現象と真の原因が1段階離れている。複数候補の中から絞り込みが必要。 | プロセス・ポート・設定・ログの**2要素以上を突合**して特定。 | 3〜7分 |
| **Hard** | 表面上は正常に見える／別のエラーに見える（ミスリードがある）。または複数要因が複合している。 | `/proc` 深掘り、Deleted FD、inode枯渇、複数VM間の通信・DNS不整合など仮説検証が必要。 | 7〜15分 |

### 3.2 対象トラブルシューティング領域（5ジャンル）
1. **ログ解析（Log Investigation）:** 大量ログ・ローテーション済み `.gz` ログからのエラー抽出、タイムスタンプ突合（`grep`, `zgrep`, `tail`, `awk`, `sed`）。
2. **プロセス・リソース管理（Process & Resource）:** ポート占拠プロセスの特定、暴走・孤児プロセス、`/proc/[pid]/cmdline`・`cwd`・`environ` 調査（`ps`, `top`, `pstree`, `lsof`, `ss`, `kill`）。
3. **サービス・設定不備（Configuration & Daemon）:** Nginx / Webアプリ等の構文エラー、パス誤り、環境変数不整合の修正と再起動（`nginx -t` 等）。
4. **ストレージ・権限（Storage & Permission）:** パーミッション・所有権エラー、親ディレクトリ実行権限（`x`）欠落、**inode 枯渇（`df -i`）**、**削除済みオープンファイル（`lsof +L1`）**。
5. **ネットワーク切り分け（Network Troubleshooting）:** `linux.Network` による複数 VM 構成での `/etc/hosts` 誤記、`/etc/resolv.conf` 不備、待ち受けポート不一致の切り分け（`ip`, `ss`, `curl -v`, `dig`, `ping`）。

---

## 4. コア機能仕様

### 4.1 動的お題生成エンジン（Parameterized Fault Injection）
* 1つの問題テンプレートにつき、以下のランダム要素を `seed` 値に基づいて動的に注入する：
  * **識別子・数値:** ポート番号（`8080`, `3000`, `5000`, `8888`等）、ディレクトリパス（`/tmp/.cache`, `/opt/worker`等）、サービス名、エラーコード。
  * **ノイズデータ（干草の山）:** 正常ログ（500〜3,000行）のランダム行へのエラー挿入、無関係なダミープロセス（2〜5個）の同時起動。
  * **故障パターン分岐:** 同一テーマ内の複数不具合パターン（例：Nginx起動失敗なら「セミコロン抜け」「存在しないログパス」「権限不足」からランダム抽選）。
* **再現性の担保:** ユーザーが「同じ条件でもう一度やり直す」を選んだ場合、同一の `seed` を渡すことで全く同じランダム環境を再構築できること。

### 4.2 秒速リセット機能（Snapshot & Restore）
* 問題環境の `Setup()` 完了直後に `vm.Snapshot(ctx)` をメモリ上に取得しておく。
* ユーザーが環境を壊しすぎた場合、「初期状態にリセット」操作で `linux.Restore(snap)` を呼び出し、**2〜3ミリ秒**で問題開始直後の状態へ復元する。

### 4.3 ダブル自動採点システム（環境検証 ＋ 根本原因確認）
* **ステップ 1（環境状態の自動検証）:** ユーザーが「完了」を押下すると、Go エンジンが裏側から `vm.Exec()` または `backend.Dial()` を実行し、対象サービスの疎通・ポート解放・ファイル権限・プロセス状態が正常化しているかを自動判定する。
* **ステップ 2（根本原因の選択）:** 「たまたま再起動したら直った」を防ぐため、チケットに紐づく選択肢（`RootCauses`）から真の原因を選択させ、両方正解して初めてクリアとする。
* **ステップ 3（振り返りフィードバック）:** ユーザーが実行したコマンド履歴と、模範的な調査コマンド手順・解説を表示する。

---

## 5. Go コアパッケージ設計（実装仕様）

### 5.1 ディレクトリ構成案
```text
/
├── cmd/
│   └── imgbuilder/          # 開発用: ベースOCIイメージの変換・検証CLI
├── assets/
│   └── base-linux.img       # golinux save で生成した linux/arm64 イメージ
├── scenarios/               # 問題定義データ (JSON) と検証テスト
│   ├── easy/
│   ├── medium/
│   └── hard/
├── pkg/
│   ├── engine/              # go-linux VM ライフサイクル・PTY・Snapshot 管理
│   ├── scenario/            # シナリオローダー、ランダム注入、自動採点ロジック
│   └── mobile/              # gomobile bind 用の公開インターフェース層
└── mobile_app/              # モバイルUI実装 (Flutter / React Native / Native)
```

### 5.2 `pkg/scenario` コアインターフェース定義
```go
package scenario

import (
	"context"
	"math/rand"
	linux "github.com/goccy/go-linux"
)

type Difficulty string

const (
	Easy   Difficulty = "easy"
	Medium Difficulty = "medium"
	Hard   Difficulty = "hard"
)

// Scenario は1つの演習問題ロジックを表す
type Scenario interface {
	ID() string
	Title() string
	Category() string
	Difficulty() Difficulty
	// Setup は rng に基づきランダム要素を注入してトラブル環境を構築し、表示用チケットを返す
	Setup(ctx context.Context, rng *rand.Rand, vm *linux.Machine) (Ticket, error)
	// Verify はユーザーの修復後に環境が正常復旧しているかを検証する
	Verify(ctx context.Context, vm *linux.Machine) (VerifyResult, error)
}

type Ticket struct {
	ScenarioID  string   `json:"scenario_id"`
	Seed        int64    `json:"seed"`
	Title       string   `json:"title"`
	Difficulty  string   `json:"difficulty"`
	Symptom     string   `json:"symptom"`      // ユーザーに提示する症状・アラート文
	Hints       []string `json:"hints"`        // 段階的ヒント（1〜3段階）
	RootCauses  []string `json:"root_causes"`  // 根本原因の選択肢
	CorrectIdx  int      `json:"correct_idx"`  // 正解インデックス
	Explanation string   `json:"explanation"`  // クリア後の解説・模範調査手順
}

type VerifyResult struct {
	Passed   bool   `json:"passed"`
	Feedback string `json:"feedback"`
}
```

### 5.3 `pkg/mobile` ブリッジ API 仕様（`gomobile bind` 対象）
`gomobile` の型制約（基本型・`[]byte`・インターフェースのみ公開可能）に準拠した API を提供する。

```go
package mobile

// TerminalCallback は VM からの標準出力・標準エラーをモバイル UI へ非同期通知する
type TerminalCallback interface {
	OnOutput(data []byte)
	OnExit(exitCode int)
}

// Engine はモバイルアプリから操作されるシングルトン/セッション管理オブジェクト
type Engine struct { /* ... */ }

func NewEngine() (*Engine, error)

// ListScenariosJSON は収録されている全問題メタデータ一覧を JSON 文字列で返す
func (e *Engine) ListScenariosJSON() string

// StartScenario は指定された問題IDとシード値（0なら自動生成）で VM を起動・故障注入し、Ticket JSON を返す
func (e *Engine) StartScenario(scenarioID string, seed int64, cb TerminalCallback) (string, error)

// WriteInput はモバイルのターミナル UI からのキー入力をゲストの PTY Stdin へ送信する
func (e *Engine) WriteInput(data []byte) error

// ResizeTerminal は画面回転やキーボード表示に伴う PTY サイズ変更を通知する
func (e *Engine) ResizeTerminal(cols, rows int) error

// ResetScenario は保持している初期スナップショットから環境を即座に復元する
func (e *Engine) ResetScenario() error

// SubmitAnswer は環境の自動検証と選択された根本原因の採点を行い、VerifyResult JSON を返す
func (e *Engine) SubmitAnswer(selectedCauseIdx int) (string, error)

// CloseSession は現在の VM リソースを解放する
func (e *Engine) CloseSession() error
```

---

## 6. ベース OCI イメージ仕様（`base-linux.img`）

* **ベース:** `alpine:3.22` (`--platform=linux/arm64`)
* **収録パッケージ（調査・学習に必要な標準ツール群）:**
  * プロセス・システム調査: `procps` (`ps`, `top`, `pgrep`, `pkill`), `lsof`, `strace`, `util-linux`
  * ネットワーク調査: `iproute2` (`ip`, `ss`), `curl`, `bind-tools` (`dig`, `nslookup`), `netcat-openbsd`, `iputils`
  * サービス・スクリプト実行: `nginx`, `python3`, `bash`, `coreutils`, `grep`, `gawk`, `sed`, `gzip`
* **イメージ最適化:** `apk add --no-cache` を使用し、不要なドキュメント・キャッシュを削除してイメージサイズを最小化（目標: 変換後 `30〜50MB` 以内）した上で `golinux save -o assets/base-linux.img` で保存する。

---

## 7. 品質保証・開発時 AI ワークフロー

### 7.1 問題データの自動検証テスト（必須要件）
開発時に AI で生成・追加したすべての問題テンプレート・シナリオは、CI およびローカルの `go test ./...` にて以下の自動検証を通過しなければならない：
1. **初期状態検証（Fail 確認）:** `Setup()` 直後の状態で `Verify()` を実行し、必ず `Passed == false` になること。
2. **模範解答検証（Pass 確認）:** シナリオに定義された模範修復コマンドを `vm.Exec()` で実行した後、`Verify()` が `Passed == true` になること。
3. **複数シード検証:** 少なくとも 5 パターン以上の異なる `seed` 値で上記 1・2 が破綻なく動作すること。

---

## 8. 開発マイルストーン（MVP 計画）

* **Phase 1: Go コアエンジン & ベースイメージ構築**
  * `linux/arm64` ベースイメージのビルドと `//go:embed` 埋め込み確認。
  * `pkg/engine` による VM 起動・PTY 双方向通信・スナップショット復元の実装。
  * `Easy` / `Medium` / `Hard` 各1問ずつのサンプルシナリオ実装と `go test` 自動検証パイプライン構築。
* **Phase 2: `gomobile` ブリッジ実装 & 実機動作検証**
  * `pkg/mobile` の `gomobile bind`（`.xcframework` / `.aar`）ビルドスクリプト整備。
  * モバイル実機（iOS / Android）での起動速度・メモリ消費量・PTY 入出力の検証。
* **Phase 3: モバイル UI 実装（MVP）**
  * 問題一覧画面（Easy / Medium / Hard フィルタ）、チケット表示画面、ターミナル画面（`xterm.js` + 特殊キー補助バー）、ヒント・採点結果モーダルの実装。
* **Phase 4: シナリオ拡充（AI 支援による問題量産）**
  * 5ジャンル × 3難易度（計 15〜30 テーマ、ランダム展開により実質無限パターン）の問題データ生成と自動テスト完了。