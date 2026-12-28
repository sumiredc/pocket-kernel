# 設計 — Linux トラブルシューティング実戦道場（iOS アプリ）

[PRD](../PRD.md) の要件を「どう作るか」に落とした設計の正。構成・チケットのデータ形式・Go と Swift の間の API・状態遷移・採点・履歴・保存・ビルド・品質テスト・ライセンス表示・チケットの配信（v2）を決める。
要件（何を保証し、利用者が何をするか）は PRD、画面の見た目と流れはアプリ（[モック](../mock/index.html) は実装の前の見本で、更新しない）、製品のコアの実測値は [実測値](measurements.md)、技術検証のときの go-linux の値は [検証結果](../spikes/go-linux/README.md) が正で、ここには書き写さない。

- 状態: 初版。Phase 1 で確かめたことは各節に書いた

---

## 1. 全体構成

アプリは Swift の UI と Go のコアの 2 層で、Linux 環境（VM）とチケットの内容はコアだけが触る。

```mermaid
flowchart TB
  subgraph App["iOS アプリ"]
    UI["Swift UI<br/>SwiftUI・SwiftTerm"]
    Store["端末に保存する記録<br/>（7 章）"]
    subgraph Core["Go コア（gomobile bind の .xcframework）"]
      API["mobile: Swift に見せる API"]
      Session["session: 対応 1 件の状態と VM"]
      Ticket["ticket: チケットの読み込みと seed による具体化"]
    end
    UI --> API --> Session
    Session --> Ticket
    UI --> Store
  end
  subgraph Bundle["アプリに同梱するリソース"]
    Img["base.img<br/>Linux イメージ"]
    Tk["Tickets/<br/>チケットのデータ"]
    Lic["licenses.json"]
  end
  Session -->|"go-linux"| VM["Linux VM（同時に 1 台）"]
  Img --> VM
  Tk --> Ticket
  Lic --> UI
```

図から読み取ること: チケットのデータとイメージは Go のバイナリに埋め込まず、同梱リソースとしてファイルのまま読む。Swift はチケットの正解に触れる経路を持たない。

| 決定 | 理由 |
|---|---|
| チケットのデータとイメージは `//go:embed` せず、アプリの同梱リソースとして置き、コアにはそのパスを渡す | チケットのデータを GPL-2.0-only のバイナリと分けたファイルにしておくため（PRD Q-17）。イメージもファイルから `oci.Read` で読むと、ヒープに 93MB を載せずに済む（検証で確認済み） |
| 対応 1 件の状態（開いたヒント・報告回数・履歴）はコアが持ち、Swift は表示に徹する | 正解を Swift に渡さない作り（3 章）と、状態の正を 1 か所にするため |
| 端末に残す記録（解決済み・対応中・中断）は Swift が持つ | アプリの起動と終了をまたぐ扱いは iOS の都合で決まり、コアは 1 回の起動の中だけで完結させるため |
| アプリにリンクする依存（Go のモジュール・Swift のパッケージ）は、GPLv2 と両立するライセンスのものに限る。Apache-2.0 は FSF が GPLv2 と両立しないとしているので使わない | アプリ全体は、同じバイナリに入るカーネルに合わせて GPL-2.0-only で配る（PRD 2 章）。両立しない依存が入ると、配布の条件を満たせなくなる |
| VM はネットワークを与えずに起動する（go-linux の `Config.Network` を空のまま） | 空のときゲストにはループバックしか無く、端末の外と通信しない（PRD 3 章「オフライン」）。チケットのネットワークの問題はループバックと `/etc/hosts` の中で作る |

### リポジトリの構成

| パス | 中身 |
|---|---|
| `core/` | Go のコア（モジュール）。`mobile/`・`session/`・`ticket/`・`delivery/`（11 章）、イメージ変換のコマンド `cmd/imagebuild/`、配信のファイルを作る `cmd/ticketpack/` |
| `app/` | Swift のアプリ。`project.yml`（xcodegen）が正で、`.xcodeproj` は `scripts/gen-xcodeproj.sh` で作る。`Kit/` は画面のロジック（コアを `CoreService` の protocol 越しにだけ使い、偽物でユニットテストする）、`Sources/` は画面と本物のコアを包む実装、`KitTests/` と `UITests/` がテスト。Swift Package の依存の版は `Package.resolved` が正 |
| `image/` | 同梱イメージの Dockerfile |
| `tickets-sample/` | 公開してよい見本のチケット（Easy・Medium・Hard を 1 件ずつ）。開発と品質テストに使う |
| `scripts/` | イメージと `.xcframework` と Xcode プロジェクトを作るスクリプト、文書のリンクを確かめるスクリプト |
| `mock/` | 実装の前の画面の見本の HTML。更新せず、テストも持たない |
| `spikes/` | 技術検証。製品のコードからは参照しない |
| `.github/` | CI（GitHub Actions）と Dependabot の設定 |

製品に入れるチケットはこのリポジトリに置かず、非公開の別リポジトリで管理する（2.5）。

---

## 2. チケットのデータ形式

チケット 1 件は 1 つのディレクトリで、表示する内容を `ticket.yaml` に、故障の注入・採点・模範的な修復を 3 つのシェルスクリプトに書く。

```text
INC-2041/
  ticket.yaml   チケットの項目、seed で変える値、選択肢、故障の種類ごとの正解・ヒント・解説・模範手順
  setup.sh      故障を注入する
  verify.sh     環境が復旧したかを確かめる。復旧していれば終了コード 0、していなければ 1
  fix.sh        模範的な修復。品質テスト（9 章）だけが使い、アプリは実行しない
```

### 2.1 ticket.yaml

```yaml
id: INC-2041                  # 番号。ディレクトリ名と同じ
title: Nginx が応答しない
source: alert                 # alert（監視アラート）| inquiry（問い合わせ）| request（他チームからの依頼）
reporter: 監視システム
host: web-01                  # 対象ホスト。VM のホスト名にする
received_minutes: 12          # 受付からの時間（架空の固定値。PRD 4 章）
difficulty: easy              # easy | medium | hard
genre: service                # log | process | service | storage | network
target_minutes: [1, 3]        # 目安時間。難易度を揃える基準で、画面には出さない
revision: 1                   # 版。中身を変えたら上げる（11.1）。書かなければ 1

params:                       # seed で決める値。テンプレートとスクリプトから参照する
  port: { choice: [8080, 3000, 5000, 8888] }
  noise_procs: { int: [2, 5] }

symptom: |                    # 内容。{{.port}} のように params を埋め込める
  監視から localhost:{{.port}} への HTTP 応答が無いとアラートが来ています。

causes:                       # 根本原因の選択肢。どの故障の種類でも同じものを出す
  - id: semicolon
    text: 設定ファイルの listen 行末のセミコロンが抜け、nginx が起動できない
  - id: log-path
    text: 設定ファイルが存在しないログのパスを指し、nginx が起動できない
  - id: port-in-use
    text: 別のプロセスが {{.port}} 番ポートを使っている

variants:                     # 同じテーマの中での故障の種類。seed で 1 つ選ぶ
  - id: missing-semicolon
    correct: [semicolon]      # 正解の選択肢。1 つ以上
    hints:                    # 1〜3 段階
      - nginx は起動していますか？
      - 設定ファイルの文法は正しいですか？
    explanation: |
      ...
    steps: |                  # 模範的な調査・復旧の手順（結果画面に出す）
      ...

reproducible_paths:           # 同じ seed なら内容が一致すべきパス（9 章で確かめる）
  - /etc/nginx
  - /var/www/app
```

- **選択肢はチケットに 1 組だけ持たせ、故障の種類ごとに変えない。** 選択肢の組が種類ごとに違うと、組を見ただけで種類と正解が分かり、PRD 5.3 の「答えを覚えるだけでは解けない」が崩れるため。種類ごとに持つのは正解の `id` の集合だけにする
- **テキストは Go の `text/template` で具体化する。** `symptom`・`hints`・`causes[].text`・`explanation`・`steps` に `{{.port}}` のように `params` を埋め込める
- **`symptom`・`hints`・`explanation`・`steps` のバッククォートで囲んだ部分（コードスパン）は、等幅に背景色を付けて出し、コピーのボタンにする。** コマンド・エラーの文など、利用者が打つか検索に使うものを囲む。スマートフォンで打ち直す手間を省くため。地の文の中の絶対パスと URL（`http://`・`https://`・`localhost:番号`）は、囲まなくても同じ扱いになる（囲み忘れを拾い、チケットの文を書き直さずに済むため）。ホスト名や、ホストとポートの組は普通の語と見分けにくいので拾わず、要るものは囲む。バッククォートは画面に出さない。markdown としては読まない（`*` や `_` を解釈すると文が変わるため）。囲みは改行をまたいでもよい。コピーする文字は、前後の空白を除き、中の改行を空白 1 つにしたもの（改行が入ったまま貼ると、その場で実行されるため）。中が空か空白だけのもの、閉じていないバッククォートは、文字のまま残す。規則（パスと URL の見つけ方を含む）の正は `app/Kit/CodeSpan.swift`
- **選択肢には `id` を付ける。** Swift は選んだ選択肢を `id` で報告し、並び順や文に頼らない
- **ヒントの段階数は、チケットのすべての variant で揃える。** 段階数は開く前から画面に出る（`SessionView` の `hint_total`）ので、variant ごとに違うと種類と正解が分かってしまう。読み込みの時点で確かめる
- **書いたとおりの文字列として読めない値は、引用符で囲む。** 引用符の無い `0644`・`0x1F`・`1.10`・`.5`・`True` などは、YAML のライブラリが数や真偽値として読んでから文字列に直すため、`choice` やテキストに書いた値が黙って `420`・`1.1` などに変わる。読み込みの時点で、引用符の無い 10 進の整数と `true`・`false` 以外を断る。並びの中の空の値（`~`）も断る
- **アンカー・エイリアス・タグは使わない（読み込みで断る）。** `params` の中を読み直すときにアンカーが引き継がれず、使える場所と使えない場所が分かれてしまうため
- **`reproducible_paths` には、`setup.sh` だけが書くパスを挙げる。** nginx などが動きながら書くログは、時刻や PID を含み、同じ seed でも変わってよいため（PRD 4 章）

### 2.2 seed による具体化

seed から `params` の値・故障の種類・選択肢の並び順をコアが決め、スクリプトの先頭に変数として書き足して渡す。

```mermaid
flowchart LR
  S["seed"] --> R["コアの乱数<br/>（math/rand/v2 の PCG）"]
  R --> P["params の値"]
  R --> V["故障の種類（variant）"]
  R --> O["選択肢の並び順"]
  P --> T["テキストの具体化"]
  P --> E["スクリプト先頭の変数<br/>PK_SEED・PK_VARIANT・PK_PARAM_PORT など"]
  V --> E
```

図から読み取ること: seed から決まるものはすべてコアの乱数 1 本から出るので、同じ seed なら同じ順に同じ値が出る。

- 乱数を引く順序は `params` の定義順 → variant → 選択肢の並び順に固定する。順序を変えると、同じ seed で別の内容になるため
- スクリプトの中で値をばらつかせる（ログのどの行にエラーを入れるか、など）ときは、`PK_SEED` を種にする（例: `awk -v seed="$PK_SEED" 'BEGIN { srand(seed) } ...'`）。`$RANDOM` や時刻は使わない。PRD 3 章の再現性を保つため
- seed は 1 以上 2^31 未満の整数とする。画面には出さない（PRD 1.2）

### 2.3 スクリプトの実行

スクリプトはゲストのファイルにも環境変数にも残さず、`export` しない変数を先頭に書き足した本文を標準入力から `sh -s` に渡して、root で実行する。

```sh
# コアが setup.sh の前に書き足す行（例）
PK_SEED=18342 PK_VARIANT=missing-semicolon PK_PARAM_PORT=3000
```

- **ファイルに置かない理由:** `verify.sh` や `setup.sh` が VM の中に残ると、利用者が読んで答えを知れてしまうため（PRD 3 章「採点の公正さ」）
- **環境変数で渡さない理由:** `setup.sh` が起動したプロセスは環境変数を受け継ぎ、`/proc/<pid>/environ` から読める。PRD 5.2 で利用者が調べる場所そのものなので、`PK_VARIANT` が見えると答えが分かってしまう
- **終了コード:** `setup.sh` は 0 以外なら環境の起動の失敗として扱う。`verify.sh` は 0 なら復旧、1 なら未復旧、それ以外は確認できなかったものとする（5 章）

### 2.4 スクリプトを書く決まり

| 決まり | 理由 |
|---|---|
| 動き続けるプロセスは `setsid コマンド </dev/null >/dev/null 2>&1 &` で起動する | go-linux はスナップショットの復元で、`Exec` や `Cmd` につながったままのプログラムを終わらせる。切り離しておかないと、リセットした環境が開始直後と変わる（PRD 3 章「リセット」） |
| スクリプトの中で標準入力を読むコマンドには `</dev/null` を付ける | スクリプトの本文を標準入力で渡しているので、読むとスクリプトの残りが消費される |
| 故障として、止めたプロセス（`SIGSTOP`）を残さない | go-linux は止まったプロセスがあるとスナップショットを取れない（`ErrSnapshotBlocked`） |
| ファイル・プロセスの引数・環境変数に、答え（`PK_VARIANT` や故障の種類の名前）を書かない | 利用者が調べられる場所に答えを置かないため（PRD 3 章「採点の公正さ」） |

9 章のテストで、最後の決まり（答えが漏れていないこと）とリセットで環境が変わらないことを確かめる。

### 2.5 チケットのデータの置き場所

製品のチケットは非公開の別リポジトリに置き、アプリのビルド時に同梱リソース `Tickets/` にコピーする。

| 置き場所 | 中身 | ライセンス |
|---|---|---|
| 非公開リポジトリ | 製品に入れるチケット | アプリとは別で、非公開（PRD Q-17） |
| このリポジトリの `tickets-sample/` | 見本のチケット 1〜3 件（モックの INC-2041 など） | アプリと同じ GPL-2.0-only |

- コアは `Tickets/` の下のディレクトリを、見本か製品かを区別せずに読む

依存の向きは、非公開リポジトリからこのリポジトリへの一方だけにする。このリポジトリは非公開リポジトリを参照しないので、CI は非公開リポジトリの鍵を持たずに公開のまま回せる。

```mermaid
flowchart LR
  Q["非公開リポジトリ<br/>製品のチケット"] -->|リリースのタグのコミットを SHA で固定して取り込む| P["このリポジトリ<br/>コア・アプリ・見本"]
  Q --> T["品質テスト<br/>（9 章をそのまま回す）"]
  Q --> A["製品のアプリのビルド<br/>PK_TICKETS_SRC"]
```

取り込む側への約束は次のとおり。

- **このリポジトリのリリースのタグ（10 章の形 `v<版>-<ビルド番号>`）のコミットを、SHA で固定して取り込む。** このリポジトリの `main` が変わっても、取り込む側の結果が勝手に変わらないようにするため。また、品質テストに使うイメージを、そのリリースの `base.img` の 1 つに決めるため。上げるときは、固定した SHA を直して品質テストを回し直す。まだリリースしていない変更で試したいときは、先にリリースを作る
- **品質テストは、そのリリースの `base.img`（`SHA256SUMS` で照合したもの）を `PK_IMAGE` に、製品のチケットのディレクトリを `PK_TICKETS_DIR` に、どちらも絶対パスで渡し、タグのコミットの `core/` で `go test ./ticket/...` を回す**（9 章）
  - イメージ: 配るイメージそのもので確かめるため。手元や CI で作り直したイメージは、`apk add` の時点の版で中身が変わりうる（8 章）。イメージを作らないので、Docker の無い環境でも回せる
  - パス: 相対パスは `core/ticket/` を起点に解決されるので、絶対パスにする。品質テストのパスは自分の位置から決まるので、どこにチェックアウトしても動く
  - テスト: 9 章の品質テストをそのまま使い、テストを 2 か所に書かない
- **製品のアプリは、ビルド設定 `PK_TICKETS_SRC` に製品のチケットのディレクトリを絶対パスで渡してビルドする。** 渡さなければ `tickets-sample/` が入る。どちらでも、直下にある `ticket.yaml` を持つディレクトリだけを `Tickets/` にコピーし（`ticket.LoadAll` と同じ基準。ただし隠しディレクトリとシンボリックリンクは入れない）、リポジトリのルートを渡しても `.git` などは入らない。相対パス・存在しないディレクトリ・チケットが 0 件のときは、ビルドを失敗させる。空の値は、渡さなかったのと同じに扱われて見本が入る（Xcode は空のビルド設定をスクリプトに渡さず、区別できない）。相対パスは `app/` を起点に解決されて意図と違う場所を指し、空の `Tickets/` のアプリは作らないため
- **シェルに環境変数 `PK_TICKETS_SRC` が残っていると、それもビルドに使われる。** Xcode のスクリプトは xcodebuild の環境変数を受け継ぐため。見本でビルドするつもりなら、シェルに残っていないことを確かめる
- Release のビルドでも `PK_TICKETS_SRC` は必須にしない。このリポジトリの CI は Release も見本でビルドするため。製品のアプリに見本が入っていないことは、ビルドのログの「Tickets/ に〜から N 件を入れた」の行で確かめられる
- **製品のアプリのアーカイブは `scripts/archive-release.sh <製品のチケットのディレクトリ>` で作る。** 公開済みのリリース（10 章）の `base.img` と `licenses.json` を使うため。署名のチーム ID は `PK_TEAM_ID` で渡し、リポジトリには置かない。署名は Xcode にログインしたアカウントで行う。CI のために、App Store Connect の API キーを `PK_ASC_KEY_PATH`・`PK_ASC_KEY_ID`・`PK_ASC_ISSUER_ID` の 3 つで渡すこともできる（一部だけなら止まる。黙って Xcode のアカウントに戻らないため）。アップロードは `scripts/upload-testflight.sh` か Organizer で行う。`upload-testflight.sh` は `PK_TEAM_ID` と API キーの 3 つを必須にし、上げる前に、アーカイブの bundle id・版・ビルド番号が HEAD を指すタグ `v<版>-<ビルド番号>` と合うことを確かめる。計測用（ビルド番号が `<ビルド番号>.<MB>`）と確かめるためのアーカイブ（bundle id が `.check`）はここで止まり、TestFlight には製品のビルドしか上がらない。書き出しは内部テスト専用にせず（専用で上げたビルドは App Store の審査に出せない）、ビルド番号を書き換えない（書き換えるとタグと合わなくなる）。同じビルド番号は App Store Connect に 2 回上げられないので、2 回目は失敗する。手順は [リリースの手順](release.md)。`archive-release.sh` は次を確かめ、どれかが外れれば止まる
  - 作る前: 作業ツリーに変更が無い。HEAD がタグ `v<版>-<ビルド番号>` を指し、そのリリースが公開済み。ダウンロードした `base.img`・`licenses.json`・`release-info.json` が `SHA256SUMS` と合い、`release-info.json` のコミットが HEAD と同じ。渡したチケットに `tickets-sample/` の id が無い。シェルに `PK_GUEST_MEMORY_MB`・`PK_BUNDLE_ID_SUFFIX` が無い（製品のメモリ上限と bundle id を黙って変えるため）
  - 作るとき: Go は `licenses.json` の `go-runtime` と同じ版を `GOTOOLCHAIN` で使う（手元の Go の版が、一覧に書いた版とずれないように）
  - 作った後: アプリの `base.img`・`licenses.json` がリリースのものと同じ。`Tickets/` が渡したディレクトリと `diff -r` で一致し、`tickets-sample/` の id を含まない。bundle id が `com.sumiredc.pocketkernel`。署名に `com.apple.developer.kernel.extended-virtual-addressing` のエンタイトルメントが入っている（`codesign -d --entitlements -` で見る。署名に入っていないと実機で VM のメモリを予約できず、App ID に Capability が無いと入らないことがあるため。`--assets-dir` では署名しないので見ない）
  - `--measure <MB>` は、計測の画面を入れた構成 `Measure` で、ゲストのメモリを `<MB>` にしたアーカイブを作る（TestFlight で実機の数字を取るため。[実測値](measurements.md)の「計測の手順」）。MB はスクリプトの中で `PK_GUEST_MEMORY_MB` に設定し、シェルの変数で止める検査は残す。ビルド番号は `<ビルド番号>.<MB>` にし、メモリの値ごとのビルドが同じ版の中で重ならないようにする。作った後に、ビルド番号と、実行ファイルに計測の画面があることを確かめる（製品のアーカイブでは、無いことを確かめる）
  - `--assets-dir <dir>` は確かめるためのもので、リリースの代わりに dry-run の成果物を使う。リリースのダウンロードとタグの検査だけを飛ばし、署名せず（`CODE_SIGNING_ALLOWED=NO`。`PK_TEAM_ID` か `PK_ASC_*` があれば止まる）、bundle id を `com.sumiredc.pocketkernel.check` に替え、出力の名前に `-not-for-distribution` を付ける。App Store Connect にこの bundle id のアプリは無いので、Organizer で署名し直しても上げられない

---

## 3. Go コアと Swift の間の API

Swift から見えるのは `mobile` パッケージの `Core` だけで、正解を含む情報は、解決するかギブアップするまでコアの外に出ない。

`gomobile bind` が扱える型に合わせ、引数と戻り値は基本型・`[]byte`・JSON 文字列・インターフェースに限る。

```go
package mobile

// TerminalOutput は、ゲストのターミナルの出力と出来事を Swift に渡す。Go の goroutine から呼ばれる。
type TerminalOutput interface {
	OnOutput(data []byte)
	OnShellRestart()   // シェルが終了し、新しいシェルを起動した
	OnMachineStopped() // VM が止まった（4 章の「停止」）
}

func NewCore(imagePath, ticketsDir, deliveredDir string, build int) (*Core, error) // deliveredDir が空なら、同梱のチケットだけを使う（11 章）

func (c *Core) ListTicketsJSON() (string, error)                    // 一覧に出す項目だけ（2.1 の id〜target_minutes）と、版・公開した日
func (c *Core) PreviewJSON(ticketID string, seed int64, revision int) (string, error) // 環境を起動せずに具体化した SessionView（状態は空き）。起動前の画面に使う
func (c *Core) Start(ticketID string, seed int64, revision, rows, cols int, out TerminalOutput) (string, error) // SessionView。revision が 0 なら一覧に出している版
func (c *Core) SessionJSON() (string, error)                        // 今の SessionView。報告とリセットの後に取り直す
func (c *Core) OpenHint() (string, error)                           // 次の段階のヒントを開き、SessionView を返す。すべて開いた後はエラー
func (c *Core) WriteInput(data []byte) error
func (c *Core) Resize(rows, cols int) error
func (c *Core) Reset() error
func (c *Core) Report(causeIDsJSON string) (string, error)          // ReportResult
func (c *Core) GiveUp() (string, error)                             // Review
func (c *Core) Review() (string, error)                             // Review。終了の状態だけ
func (c *Core) Discard() error

// 配信の取り込み（11.7）
func (c *Core) AcceptsUpdates() bool
func (c *Core) PlanUpdate(index []byte) (string, error)
func (c *Core) AddTicket(sha256 string, data []byte) error
func (c *Core) ApplyUpdate(keepJSON string) error
func (c *Core) HasTicket(ticketID string, revision int) bool
```

| JSON | 中身 | 正解を含むか |
|---|---|---|
| SessionView | 状態（4 章）、番号・件名など一覧の項目、seed、具体化した内容、選択肢（`id` と文、並び順どおり）、ヒントの段階数と開いたヒントの文、報告回数。`PreviewJSON` では状態は空き、ヒントと報告は 0 | 含まない |
| ReportResult | `outcome`（`resolved` / `rejected` / `unverified`）、報告回数。`rejected` のときだけ `env_ok` と `cause_ok` | 含まない（どちらを満たしていないかだけ） |
| Review | 解決かギブアップか、開いたヒントの段階数、報告回数、正解の選択肢、解説、模範手順、コマンドの履歴 | 含む |

- **正解は構造で守る。** `SessionView` と `ReportResult` の型に正解の欄を持たせず、`Review` は終了の状態でなければエラーを返す。UI の作り方に頼らず PRD 3 章「採点の公正さ」を守るため
- **呼び出しはどれも完了まで戻らない。** Swift はメインスレッド以外から呼ぶ。`TerminalOutput` は Go の goroutine から呼ばれるので、Swift 側で UI のスレッドに移す
- **シェルを捨てる操作から戻った後は、そのシェルの出来事を `TerminalOutput` に渡さない。** `Start` がエラーを返した後と、`Discard`・`GiveUp`・解決した `Report` の後は、その対応の `TerminalOutput` を呼ばない。`Reset` の後は、リセット前のシェルの出来事を渡さない。Swift が「破棄の後に遅れて届いた出力」を見分けなくて済むようにするため
  - 出来事はシェルごとの口を通して渡し、口を閉じる操作は、渡し中の出来事が終わるまで待つ。口は Engine の状態を守る鍵とは別の鍵で守るので、`TerminalOutput` の中から `WriteInput`・`Resize`・`SessionJSON` を呼んでも固まらない
  - そのかわり、`TerminalOutput` の中から `Start`・`Discard`・`Reset`・`Report`・`GiveUp` を呼んではならない。自分の終わりを自分で待って固まる。この約束は `TerminalOutput` のコメントにも書く
  - `TerminalOutput` の処理は長く止めない。入力はゲストへの管を通るので、出力を受けている処理の中から大きな入力を書くと、ゲストの出力と待ち合って止まりうる
- **VM が止まったことは、`OnMachineStopped` で 1 回だけ知らせる。** 採点の途中で止まったと分かったとき（`Report` が `ErrStopped` を返すとき）も同じく知らせる。Swift は止まったことを 1 か所で受ければよい
- **シェルが終了したら、VM が動いている限り、コアが新しいシェルを起動する。** 利用者が `exit` しても環境は残っているので、ターミナルを使えない状態にしないため。ただし、起動して 1 秒以内に終わることが 3 回続いたら（利用者が bash を消した、など）、起動し直すのをやめて `OnMachineStopped` を知らせる。ターミナルを使えないので、リセットで戻ってもらう
- **リセット（UC-4）は、コアの `Reset` がスナップショットから戻し、ヒントの段階数・報告の回数・コマンドの履歴を `Start` と同じく空にする。** スナップショットは `Start` が同じ seed で、対話シェルを起動する前に取ったものなので、戻した環境は同じ seed で始め直した環境と変わらない（品質テストが、復元の前後で `verify.sh` と動き続けるプロセスが一致することを確かめている）。破棄して始め直すより速い
- **始め直す（中断からの再開と、リセットの失敗の後。同じ seed で始める）は、Swift が `Discard` と `Start` を続けて呼ぶ。** コアに専用の API は作らない
- **アクティビティはコアが持たない。** Swift が `Start`・`OpenHint`・`Report` の結果から組み立て、リセットで起票と対応の開始だけに戻す。保存せず、結果画面にも出さない表示だけの情報なので（PRD 4 章）、正を 2 か所にしないため

---

## 4. 対応 1 件の状態遷移

コアは VM を 1 つのフィールドでしか持たず、状態が「空き」のときにしか `Start` を受け付けないことで、VM を同時に 1 台に保つ。

```mermaid
stateDiagram-v2
  [*] --> 空き
  空き --> 起動中: Start
  起動中 --> 対応中: 起動・故障の注入・スナップショットに成功
  起動中 --> 空き: 失敗（VM を閉じる）
  対応中 --> 採点中: Report
  採点中 --> 対応中: 差し戻し / 確認できない
  採点中 --> 終了: 解決（VM を閉じる）
  対応中 --> 終了: GiveUp（VM を閉じる）
  対応中 --> 復元中: Reset（VM を閉じる）
  停止 --> 復元中: Reset
  復元中 --> 対応中: 復元に成功
  復元中 --> 壊れた: 復元に失敗
  対応中 --> 停止: VM が止まった
  採点中 --> 停止: VM が止まった
  停止 --> 終了: GiveUp
  対応中 --> 空き: Discard
  停止 --> 空き: Discard
  壊れた --> 空き: Discard
  終了 --> 空き: Discard
```

図から読み取ること: VM が動くのは「対応中」と「採点中」だけで、別の VM を作る「起動中」と「復元中」には、前の VM が必ず閉じられている。「終了」に入った時点で VM は閉じている。

チケットを開いてから「対応を開始」を押すまでの「起動前」は、Swift の画面だけの状態で、コアの状態には無い。Swift は開いたときに seed を決めて `PreviewJSON` で内容を出し、開始で同じ seed の `Start` を呼ぶ（PRD UC-2）。起動前のチケットは対応中ではないので、保存しない（7 章）。

| 操作 | 受け付ける状態 | それ以外の状態で呼ばれたら |
|---|---|---|
| `PreviewJSON` | すべて | ―（VM を使わず、状態を変えない） |
| `Start` | 空き | エラー。Swift は利用者に確認してから `Discard` を呼び、続けて `Start` を呼ぶ（PRD UC-2） |
| `Report` | 対応中 | 採点中ならエラー（PRD UC-5 の 2 回目を受け付けない） |
| `Reset` | 対応中・停止 | エラー |
| `GiveUp` | 対応中・停止 | エラー |
| `OpenHint` | 対応中・採点中・停止 | エラー |
| `WriteInput`・`Resize` | 対応中・採点中 | 何もしない |
| `SessionJSON` | 空き以外 | エラー |
| `Review` | 終了 | エラー |
| `Discard` | すべて | 空きなら何もしない。起動中・採点中・復元中なら、その処理を取り消してから VM を閉じる |

- **「停止」は、VM の中でプログラムを動かせなくなった状態。** 次の 2 つのどちらかで入る。シェルは起動し直さず、`OnMachineStopped` で Swift に知らせる。利用者はリセットで開始直後に戻れる（PRD 3 章「リセット」）
  - カーネルが止まった。go-linux が `ErrStopped` を返す
  - イメージの最初のプロセス（init）が終わった。利用者が `poweroff -f`・`reboot -f`・`halt -f` をするとこうなる。go-linux ではイメージのプログラムが別の PID 名前空間で動くので、カーネルは動き続ける。この状態の go-linux は、プログラムを動かそうとすると終了コード 126 を返すので、`true` を動かして 126 なら止まったとみなす
- **`-f` の無い `poweroff`・`reboot` では何も起きない。** init に合図を送るだけで、go-linux の init はそれを受け取らないため。VM もシェルもそのまま使える
- **「壊れた」は、リセットの復元に失敗した状態。** PRD UC-4 のとおり、利用者は同じ seed で始め直すか一覧に戻るかを選ぶ

### 起動の手順

```mermaid
sequenceDiagram
  participant S as Swift
  participant C as コア
  participant V as VM
  S->>C: Start(ticketID, seed, rows, cols, out)
  C->>C: seed からチケットを具体化（2.2）
  C->>V: linux.New（イメージ・メモリ上限・ネットワークなし）
  C->>V: ホスト名の設定、履歴の置き場所の作成（6 章）、setup.sh を実行
  C->>V: Snapshot
  C->>V: 対話シェルを Terminal 付きで起動
  C-->>S: SessionView
```

- **スナップショットは、対話シェルを起動する前に取る。** go-linux は、スナップショットの時点で `Exec` や `Cmd` が動かしていたプログラムを復元しないため。復元した後は新しい対話シェルを起動する
- **スナップショットが `ErrSnapshotBlocked` で失敗したら、1 回だけ取り直す。** go-linux は、ディスクの処理中などで一時的に断ることがあり、取り直せば通ると説明しているため。2 回目も失敗したら起動の失敗とする
- **復元では、メモリの中身を一時ファイルに書き出させない。** go-linux は v0.3.0 から、何台もの VM でメモリを共有するために、最初の復元で中身を一時ファイルに書く。VM が同時に 1 台だけのこのアプリでは得が無く、最初のリセットだけが遅くなる。iPhone SE（第 3 世代）では、書き出させるとリセットが PRD 3 章の目標を超え、書き出させないと収まった（[実測値](measurements.md)）。止める設定が無いので、復元の間だけ環境変数 `TMPDIR` を一時ファイルを作れない場所にし、go-linux が持つ、メモリへ直接コピーする動きを使う。go-linux に設定ができたら、そちらに替える
- **ホスト名は `ticket.yaml` の `host` にする。** 起動直後に root で `hostname` を設定し、`/etc/hostname` と `/etc/hosts` も書き換える。go-linux は起動時にベースシステムの名前（`unkernel`）を両方に書くので、置き換えないと名前が食い違う。`/etc/hosts` に書いておくと、ネットワークの無い VM でも名前を待たずに引ける。スナップショットから復元してもホスト名は変わらない

---

## 5. 採点

`Report` は `verify.sh` で環境の復旧を確かめ、確かめられたときだけ原因も確かめて、両方が満たされたときだけ解決にする。

| `verify.sh` の結果 | 原因が合っている | `outcome` | 報告回数 |
|---|---|---|---|
| 終了コード 0 | はい | `resolved` | 数える |
| 終了コード 0 | いいえ | `rejected` | 数える |
| 終了コード 1 | どちらでも | `rejected` | 数える |
| それ以外の終了コード、またはタイムアウト | 確かめない | `unverified` | 数えない |

- **原因が合っている条件:** 選ばれた `id` の集合が、その故障の種類の正解の `id` の集合と一致する（PRD UC-5）
- **`unverified` では原因を確かめず、結果も返さない。** 返すと、`verify.sh` を利用者がわざと止めて、報告回数に数えられずに原因を当てに行けてしまう（PRD Q-14）
- **`unverified` でも VM は残し、状態は「対応中」に戻す。** PRD UC-5 の例外フローのとおり
- **タイムアウトは `Report` の中で `context` に付け、go-linux の `Limits.ExecTimeout` は使わない。** `ExecTimeout` は VM のすべての `Exec` に同じ値を掛けるが、`setup.sh`・`verify.sh`・履歴の回収で許す時間は違うため。値と根拠は PRD Q-08

---

## 6. コマンドの履歴

利用者が実行したコマンドは、ゲストの bash の履歴をコアが回収して記録する。

| 方式 | 採否 | 理由 |
|---|---|---|
| ゲストの bash の履歴を回収する | 採る | Tab 補完や行の編集が済んだ後の、実際に実行されたコマンドが取れる。`vi` の中の入力はシェルのコマンドではないので、自然に入らない |
| Swift やコアがキー入力から行を組み立てる | 採らない | 補完・矢印キー・`vi` の中の入力を、ターミナルの外から正しく組み立てられない |

- **書き出し:** 起動時に `/run/pk` を作っておき、対話シェルを `HISTFILE=/run/pk/history`・`HISTFILESIZE=-1` で起動し、`trap 'history -a' DEBUG` を設定する。コマンドは実行される直前にファイルへ追記されるので、`tail -f` や `vi` のように動き続けているコマンドも取りこぼさない
- **回収:** `Report`・`GiveUp` のときに、ファイルを別の名前に移してから読んで消す（`mv history history.collect && cat history.collect && rm -f history.collect` を 1 回の `Exec` で）。読んでから空にする形にしないのは、その間に bash が書き足した行を失うため。読んだ行はコアのメモリの末尾に足す。ゲストから消すので、同じ行を 2 回足さない。回収の `Exec` にもタイムアウトを付ける
- **リセット:** 回収せず、コアの履歴を空にしてから VM を閉じる。スナップショットは対話シェルの前に取るので、戻した環境の履歴のファイルも空（PRD UC-4・UC-6）
- **取りこぼすもの:** `sh` など bash 以外のシェルで実行したコマンド、利用者が履歴の設定を変えた後のコマンド、VM が止まった（4 章の「停止」）ときの、最後の回収より後のコマンド。学習の振り返りには足りると判断し、追わない
- 履歴ファイルは利用者からも見えるが、中身は利用者自身のコマンドなので隠さない

---

## 7. 端末に保存するもの

Swift が、解決済みのチケット、対応中のチケット、中断したチケット、日ごとに解決した回数を 1 つの JSON ファイルに保存する。

```json
{ "version": 1, "resolved": ["INC-2041"], "active": { "ticket": "INC-2033", "seed": 18342, "revision": 1 }, "interrupted": null, "daily": { "2026-12-20": 2 } }
```

| 時点 | 書き込み |
|---|---|
| アプリが起動した | `active` が残っていれば `interrupted` に移し、`active` を消す。中断として扱う（PRD Q-07） |
| `Start` が成功した | `active` を書く。始めたのが `interrupted` と同じチケットなら `interrupted` を消す（PRD UC-2） |
| `Report` が `resolved` を返した、または `GiveUp` した | `active` を消す。`resolved` なら `resolved` に足し、`daily` のその日の回数を 1 増やす（解き直しも数える。PRD UC-9） |
| `Discard` した（別のチケットのための破棄・一覧に戻る前の破棄・始め直しの前） | `active` を消す |
| 中断の表示を閉じた、または取り込みが成功しても中断したチケットが無い（11.3） | `interrupted` を消す（PRD UC-1） |

- **中断は「対応中の記録が起動時に残っていること」で判定する。** iOS はアプリを終了するときに知らせないことがあるので、終了時に書く方式では取りこぼすため
- **`active` と `interrupted` を分ける。** 1 つにすると、中断が残ったまま別のチケットを始めたときに中断の記録が上書きされて消えるため（PRD 5.5 では、中断は始め直すか閉じるまで残る）
- **結果画面では `active` を持たない。** 「終了」の状態では VM が動いておらず、PRD 5.5 の「対応中」に当たらないため。結果画面でアプリが終了しても中断にはならない
- `Start` が失敗したときは何も書かない（PRD UC-2「どのチケットの状態も変わらない」）
- **`daily` は暦日の文字列（`yyyy-MM-dd`）ごとの回数で、時刻は残さない。** 日は端末のその時のタイムゾーンで決め、文字列はグレゴリオ暦で作る（端末の暦が和暦などでも西暦にそろえる）。草と連続日数は、画面を開いたときにここから計算する
- **`revision` の無い `active`・`interrupted` も読む。** 版を持つ前に保存した記録で、今の版で始め直す（11.3）
- **`daily` が無いファイルも読む。** `daily` を足す前に保存したファイルを、解決済みの記録を失わずに読むため。`version` は 1 のまま
- 置き場所は Application Support。アクティビティ・履歴・絞り込みの条件は保存しない（PRD 4 章）
- **環境を起動する前に、このファイルを書ける空きがあるかを確かめる。** 書けなくても利用者には見えず、`active` を失うと中断に気づけないため。空きが 10MB を切ると続けるかを聞き、読めないときは聞かずに起動する（PRD UC-2）。しきい値の理由は `app/Kit/StorageCheck.swift`。空きを読む API は、プライバシーマニフェストで E174.1 として申告する（[リリースの手順](release.md)の「プライバシーマニフェストを確かめる」）

---

## 8. 同梱イメージのビルド

`image/Dockerfile` から `linux/arm64` のイメージを作り、`core/cmd/imagebuild` で go-linux の形式に変換して、アプリのリソース `base.img` にする。

```mermaid
flowchart LR
  D["image/Dockerfile"] -->|"docker build --platform linux/arm64"| I["Docker イメージ"]
  I -->|"docker save"| T["base.tar"]
  T -->|"core/cmd/imagebuild<br/>（oci.Load → WriteTo）"| B["base.img"]
  I -->|"docker run … cat /lib/apk/db/installed"| K["apk-installed"]
  B --> A["アプリのリソース"]
  K -->|"core/cmd/licenses（10 章）"| L["licenses.json"]
```

```sh
scripts/build-image.sh
```

- **イメージは、書いたときと同じ版の go-linux でしか読めない。** 違う版で作ったものは `oci.Read` がエラーを返すので、コアは `NewCore` でそのエラーをそのまま返す。CI でも、ビルドした `base.img` を `oci.Read` で読めることを確かめる
- `base.img` は 93MB あり、リポジトリには入れない。出力先の既定は `build/base.img`（`.gitignore` 済み）
- `scripts/build-image.sh` は、イメージに入ったパッケージの記録 `/lib/apk/db/installed` も `build/apk-installed` に書き出す。`base.img` から中のファイルを読む API は go-linux に無いので、同じタグの Docker イメージから取り出す
- CI では、イメージのジョブが `base.img` と `apk-installed` を作り（キャッシュも 2 つ一緒）、`base.img` を成果物（artifact）として Go のジョブと、iOS のビルドをするジョブ（ビルドの検査のジョブと、テスト用のビルドを 1 回だけ作るジョブ）に渡す。テストは 3 組に分けて別の runner で流し（単体テストはそのうち 1 組）、各組はテスト用のビルドが成功してから始め、その出来上がりを取る（組が macOS の runner を持ったままビルドを待つと、runner が足りないときにビルドが始まれず、どちらも失敗するため）。作るのに使うファイル（`image/Dockerfile`・`scripts/build-image.sh`・`core/cmd/imagebuild/`・`core/go.mod`・`core/go.sum`）の中身をキーにキャッシュし、変わらなければビルドを飛ばす。go-linux の版は `go.mod` と `go.sum` に含まれる
- CI は、変更に関わらないジョブを飛ばす。文書・`site/`・`mock/`・`appstore/` だけの変更ではイメージ・Go・iOS を、`app/` だけの変更では Go を、Go のテストだけの変更では iOS を回さない。場所の一覧は `scripts/ci-changes.sh` が正で、一覧に無い場所の変更があればすべて回す。文書を置く場所をビルドやテストから読むようにしたときは、一覧から外す
- ベースの `alpine:3.22` のタグが指す中身が変わっても、キャッシュのキーは変わらない。キャッシュが残る間は、前に作ったイメージを使い続ける
- **製品のビルドの `base.img` は、リリース（10 章）に添付したものを使い、手元で作り直さない。** Dockerfile の `apk add` はビルドした時点の最新の版を入れるので、作り直すと、リリースに添付したソースと中身が合わないことがある。リリースのワークフローは、キャッシュを使わずに `base.img`・`apk-installed`・`licenses.json` を作り、ソースと一緒に添付する
- 収録するパッケージは PRD 9 章が正。Dockerfile はそれに合わせる

---

## 9. 問題の品質テスト

`go test ./...` で、チケットごとに 5 つの seed について、PRD 8 章の条件と、再現性・リセット・答えが漏れていないことを確かめる。

```sh
scripts/build-image.sh
(cd core && go test ./...)
```

製品のチケット（非公開のリポジトリ）の品質テストは、作ったイメージではなくリリースの `base.img` で回す（2.5）。イメージを使うテストは、環境変数 `PK_IMAGE` の `base.img` を読み、無ければ `build/base.img` を読む。品質テストが読むチケットは、環境変数 `PK_TICKETS_DIR` のディレクトリ、無ければ `tickets-sample/`（2.5）。

| 確かめること | 方法 | PRD |
|---|---|---|
| 開始直後は採点に通らない | `setup.sh` の後に `verify.sh` を実行し、終了コードが 1 | 8 章の 1 |
| 模範的な修復の後は通る | `fix.sh` の後に `verify.sh` を実行し、終了コードが 0 | 8 章の 2 |
| 5 つ以上の seed で成り立つ | seed 1〜5 で上の 2 つを繰り返す。variant がすべて 1 回以上選ばれるよう、足りなければ seed を足す | 8 章の 3 |
| リセットしても同じ | スナップショット → VM を閉じる → 復元した後も、`verify.sh` が 1 で、`fix.sh` の後に 0。動き続けるプロセス（`setsid` で起動したセッションの先頭）の引数の一覧が、復元の前後で一致する。一瞬だけ動くプロセスは数えない | 3 章のリセット |
| 同じ seed なら同じ内容 | 同じ seed で 2 回具体化した内容（`SessionView` の元になる、正解を含むすべて）と、2 回起動した VM の `reproducible_paths` の下のファイルの内容が一致する | 3 章の再現性 |
| 正解が漏れない | `SessionView` に正解・解説・模範手順が無い。`setup.sh` の後、どのプロセスの `/proc/*/environ`・`/proc/*/cmdline` にも `PK_` と variant の `id` が無い | 3 章の採点の公正さ |
| データの形が正しい | `ticket.yaml` の必須項目、テンプレートの参照先、各 variant の正解が 1 つ以上で `causes` の `id` だけを指すこと | — |

- CI では Linux（arm64）のランナーで動かし、手元では macOS でも動かせる。go-linux はカーネルも CPU も Go で書かれたエミュレーションで、ホストの OS で振る舞いが変わらないため（go-linux 自身も linux/arm64 と darwin/arm64 の両方でテストしている）。iOS のシミュレータでも見本の 3 件が、実機（iPhone SE 第 3 世代）でも製品の 15 件が動くことを確かめた（[実測値](measurements.md)）
- 同梱イメージが無いときは、テストを飛ばさずに失敗させる。飛ばすと、CI で品質テストが一度も動かないまま通ってしまうため
- テストでは VM を並列に動かしてよい。PRD 3 章の「同時に 1 つ」はアプリの約束で、テストには当てはまらない
- 1 件の確認に数秒かかるので、チケットごとに並列に動かす。同時に動かす VM は 4 台まで（VM 1 台の上限 256MB × 4 = 1GB で、CI のランナーにも手元の Mac にも収まる）
- 状態遷移と採点のテストは、`core/session/testdata/tickets/` の検査用のチケットで行う。`verify.sh` の終了コードをテストから決められるようにしてある

---

## 10. ライセンスの表示とソースの提供

アプリの「ライセンス」画面で、同梱するソフトウェアの一覧とライセンス文、対応するソースの入手先を見せる。一覧は、ビルドのたびに `core/cmd/licenses` が作る `licenses.json` から出す。

```mermaid
flowchart LR
  M["licenses/manifest.yaml<br/>人の判断"] --> C["core/cmd/licenses"]
  G["go list -deps ./mobile<br/>（GOOS=ios）"] --> C
  A["build/apk-installed"] --> C
  T["licenses/spdx・texts・swift"] --> C
  R["app/Package.resolved"] --> C
  C --> J["build/licenses.json"]
```

図から読み取ること: 機械で読めない判断（ライセンスの識別子、go-linux の同梱物、Swift のパッケージがリンクされるか）は `licenses/manifest.yaml` が正で、生成はそれと実際の依存を突き合わせる。

| 分類 | 対象 | 一覧の作り方 | ソースの入手先 |
|---|---|---|---|
| `app` | このアプリ（GPL-2.0-only） | 対応表とリポジトリの `LICENSE` | このリポジトリのリリース |
| `go-linux` | go-linux が同梱するもの（`goccy/linuxwasm2go` の中身）: Linux カーネル、BusyBox、unkernel のプログラム、musl、Zig の libc | 対応表に go-linux の `THIRD-PARTY.md` から書き写し、文は go-linux の `licenses/` から読む | このリポジトリのリリース |
| `go` | アプリにリンクされる Go のモジュール（主モジュールと linuxwasm2go を除く） | `GOOS=ios GOARCH=arm64 CGO_ENABLED=1 go list -deps ./mobile`。識別子は対応表、文は各モジュールの `LICENSE` | 上流のリポジトリ |
| `gomobile` | `gomobile bind` が入れる `golang.org/x/mobile` の `bind` | 対応表と x/mobile の `LICENSE` | 上流のリポジトリ |
| `go-runtime` | Go のランタイムと標準ライブラリ | `$(go env GOROOT)/LICENSE` | 上流 |
| `swift` | アプリにリンクされる Swift のパッケージ | `Package.resolved` の各パッケージを、対応表で「リンクする」か「リンクしない（理由）」に分ける。リンクするものの文は `licenses/swift/` に置く | 上流のリポジトリ |
| `alpine` | イメージの Alpine のパッケージ | `build/apk-installed`。`L:` を SPDX の式として読み、文は `licenses/spdx/`（SPDX の license-list-data の固定した版。`scripts/update-spdx-texts.sh` で取る）と `licenses/texts/`（SPDX でない値。対応表の別名で `LicenseRef-*` に置き換える） | このリポジトリのリリース |

- **生成は、対応表と実際の依存が合わないときに止まる。** リンクされるのに対応表に無い、対応表にあるのにリンクされない・`Package.resolved` に無い、go-linux・linuxwasm2go・リンクする Swift のパッケージの版が対応表と違う、ライセンスの文が無い、のどれでも止まる。依存が変わったときに、人の判断を必ず通すため
- **リンクされる依存（`go`・`gomobile`・`go-runtime`・`swift`）のライセンスは、対応表の `compatible` に無ければ止まる。** 1 章の「GPLv2 と両立するものに限る」を CI で守る。Alpine のパッケージは VM の中で別のプログラムとして動き、アプリにリンクされないので対象外
- **同じ識別子・同じファイルの文は 1 つだけ持つ。** Alpine の文は識別子ごと、go-linux の同梱物の文はファイルごとに持つ（出どころの違う GPLv2 の全文が、アプリ・go-linux・SPDX の 3 つとして残るのは許す）。127 パッケージの多くが同じ GPL の全文を持ち、go-linux の 3 項目が同じ `licenses/unkernel/LICENSE` を指すため
- **`app`・`go-linux`・`alpine` のソースは、上流へのリンクで済ませず、このリポジトリのリリースに添付する。** 上流の配布物は後で消えることがあり、配布した版のソースを渡せなくなるため。GPL・LGPL・MPL のものに限らずまとめて添付し、式ごとの判定をしない。これで足りるかは専門家に確認せず、持ち主が判断した（PRD Q-17）
- Swift のランタイムは iOS に入っていてアプリに同梱しないので、一覧に入れない
- チケットのデータは一覧に入れない。アプリのコードとは別のライセンスにする方針のため（2.5）
- CI では、イメージのジョブが毎回 `licenses.json` を作り、Alpine の件数を `apk-installed` の `P:` の行数と突き合わせ、成果物にする。iOS のビルドをするジョブはどれもそれを受け取ってからビルドする（テストの組は、それを含んだテスト用のビルドを受け取る）
- **アプリへの同梱:** `project.yml` の `postCompileScripts` で `build/licenses.json` を同梱リソースにコピーする。無いとき、Release と Measure の構成ではビルドを止め（一覧の無いアプリを配らない）、Debug では通して、画面に作り方を出す
- **ライセンスの画面:** チケットの一覧の最後の行から開く。対応の最中には使わない導線なので、ツールバーには置かない。分類ごとの一覧 → 1 件でライセンス文とソースの入手先
- **リリースの URL:** `https://github.com/sumiredc/pocket-kernel/releases/tag/v<CFBundleShortVersionString>-<CFBundleVersion>` を、アプリが自分の版から組み立てる。TestFlight では同じ版のままビルド番号だけを上げて配れるので、版だけのタグでは別のバイナリが同じタグを指してしまうため。版は `project.yml` のプロジェクト全体の `MARKETING_VERSION` と `CURRENT_PROJECT_VERSION`
- **計測のビルドは例外:** `Measure` の構成のビルド（`--measure`）は、ビルド番号が `<ビルド番号>.<MB>` で、タグと一致しない。計測の画面だけを出し、ライセンスの画面は出さないので、存在しないタグのリンクは出ない。`licenses.json` は同梱する。バイナリはタグのコミットのソースから、構成とゲストのメモリの値だけを変えて作るもので、ソースはそのタグのリリースにある。配る先は TestFlight の内部テスターだけ

```sh
scripts/build-image.sh && scripts/build-licenses.sh
```

### リリースとソースの添付

タグ `v<版>-<ビルド番号>` の push で、`.github/workflows/release.yml` がリリースを作る。配るイメージと `licenses.json` と、ソースの一覧を同じ 1 回のビルドから作り、同じリリースに添付する。製品のビルドは、このリリースをダウンロードして使う（2.5）。手順は [リリースの手順](release.md)。

```mermaid
flowchart LR
  T["タグ v版-ビルド番号"] --> P["preflight<br/>main に含まれる・リリースがまだ無い"]
  P --> V["build: タグの形・project.yml の版"]
  V --> B["キャッシュなしでビルド<br/>build-image.sh・build-licenses.sh"]
  B --> S["scripts/build-sources.sh<br/>core/cmd/sources で一覧と検査"]
  S --> R["publish: リリースがまだ無い<br/>→ draft に添付 → 添付の SHA-256 を照合 → 公開"]
```

| 添付 | 中身 |
|---|---|
| `base.img`・`apk-installed`・`licenses.json` | 製品のアプリに入るイメージと一覧。`apk-installed` はパッケージ名 → origin → aports のコミットの対応表で、`alpine-sources.tar` の完全さを外から確かめるのに使う |
| `app-source.tar.gz` | タグのコミットの `git archive`（中は `pocket-kernel-<タグ名>/`） |
| `go-linux-sources.tar` | `licenses/manifest.yaml` の `go_linux.sources` の一覧（中は `go-linux-sources/<名前>/`）。URL から取るファイルは SHA-256 で、aports のディレクトリは git の tree の id で確かめる。Linux の tarball は、中に持つコミット（`git get-tar-commit-id`）が unkernel の使う stable のコミットと一致することも確かめる |
| `alpine-sources.tar` | `apk-installed` の各 origin（`o:`）について、aports のコミット（`c:`）の `main/` か `community/` のディレクトリと配布物（中は `alpine-sources/<origin>/` の `aports/`・`distfiles/`・`REPO`・`COMMIT`）。配布物は `alpine:3.22` のコンテナ（arm64）で `abuild fetch verify` が取り、APKBUILD の `sha512sums` と照合する。`abuild` は `distfiles.alpinelinux.org/distfiles/v3.22` を先に試し、無ければ上流から取る |
| `release-info.json` | タグ・コミットの SHA・版・ビルド番号。製品のビルドが、手元のコミットとリリースの組み合わせを照合する |
| `SHA256SUMS` | 上のすべての SHA-256。添付の欠けとダウンロードの破損を確かめる。後からの差し替えは、`SHA256SUMS` ごと差し替えられるので、これだけでは防げない（タグのルールセットはタグを守るだけで、添付の差し替えは防げない）。差し替えは、ルールセットと、公開した後に有効にするかを決める immutable releases で扱う |

- **`go-linux` の一覧は `licenses/manifest.yaml` の `go_linux.sources` が正。** go-linux の `THIRD-PARTY.md` だけでは版や配布物が決まらないものがあるため、そこから辿れる版（unkernel の `kernel/build.sh`・`guest/base/pins.sh`、linux-wasm の `go.mod`）で決めた。go-linux の版を上げると、`core/cmd/licenses` と `core/cmd/sources` が版の違いで止まるので、一覧を人が見直す
- **`core/cmd/sources` は、集めたアーカイブが一覧と 1 対 1 で合うかを検査する。** 一覧のものの欠け・ハッシュの違い・一覧に無いもの、`apk-installed` の origin の欠け・余り、配布物の欠け・`sha512sums` との違いのどれでも失敗し、リリースを作らない。上流から取れないものがあっても同じ
- **版とタグ:** タグは `^v[0-9]+\.[0-9]+\.[0-9]+-[0-9]+$` の形で、`app/project.yml` の版と一致し、タグのコミットが `main` に含まれること。どれかが外れればリリースを作らない（`scripts/release-tag.sh` が形と版を確かめる）。版の正は `project.yml` で、ビルド番号を上げるたびに版を変えるコミットを `main` に入れてからタグを付ける
- **リリースは draft で作り、すべての添付が済んでから公開する。** タグに対するリリースが既にあれば（draft も含む）、ビルドの前（preflight）と draft を作る直前（publish）に失敗する。再実行で作り直した `base.img` が混ざらないようにし、publish だけを再実行しても 2 つ目の draft を作らないため。公開の前に、draft の添付の名前と SHA-256（API の `digest`）が、ビルドしたものとすべて一致することを確かめる
- **dry-run:** `workflow_dispatch`（入力のタグ名）と、リリースの手順を変えた PR で、本物と同じ手順を通して成果物 `release-assets` に出す。動かしたコミットをタグのコミットとみなし、「`main` に含まれること」と「既にリリースがあること」の検査だけを外す。`release-info.json` の `tag` は `dry-run:<タグ名>`
- `v*` のタグには、更新と削除を禁じるルールセットを置く。配ったバイナリが指すタグが、後から別のコミットを指さないようにするため

---

## 11. チケットの配信（v2。公開鍵を入れるまで動かない）

アプリを開いたときに、署名付きの一覧を静的なファイルとして取りに行き、手元に無いチケットだけをダウンロードして、アプリの更新なしで増やす。

この章は v2 の設計で、アプリの取り込みまで実装してあるが、**製品の公開鍵（`core/delivery/keys.go`）を埋め込んでいないので、今のアプリは通信せず、同梱のチケットだけを読む。** 鍵が無ければどの一覧も受け取れないので、アプリは取りに行く前にコアの `AcceptsUpdates` を見てやめる。検証・保存・版の選択は `core/delivery/`、通信と取り込みの時点は `app/Kit/TicketDelivery.swift` と `AppModel`、配るファイルを作るのは `core/cmd/ticketpack` にある。PRD の「オフライン」（3 章）と「チケットをサーバーから配信しない」（4 章）、[App Store の申告](app-store.md)、`site/` のプライバシーの説明は、今のアプリについては正しいので、公開鍵を埋め込む変更と一緒に改める（11.9）。

```mermaid
sequenceDiagram
  participant P as 配る側の CI
  participant H as 配信サーバー
  participant S as Swift
  participant C as コア
  P->>H: 署名した一覧と、チケットのファイル
  Note over S,C: 手元のチケットで一覧を出してから始める
  S->>H: GET /v1/index.json
  H-->>S: 署名付きの一覧
  S->>C: 一覧を渡す
  C->>C: 署名・発行番号を確かめる
  C-->>S: 足りないファイルの一覧
  loop 足りないチケットごと
    S->>H: GET /v1/tickets/<sha256>.json
    H-->>S: チケットのファイル
    S->>C: ファイルを渡す
    C->>C: 大きさ・SHA-256・形を確かめて保存
  end
  S->>C: 反映
  C-->>S: 新しい一覧
```

図から読み取ること: 通信は Swift、信用してよいかの判断はすべてコアが行う。Swift は中身を解釈せずに渡すだけで、チケットの正解に触れないこと（1 章）は変わらない。

| 決定 | 理由 |
|---|---|
| 着手のたびではなく、アプリを開いたときにまとめて取り込む | 着手時に取りに行くと、圏外で始められないため。チケットは小さく（製品の 15 件で、gzip 後に 1 件 7KB 以下、合計 69KB）、分けて取る利点が無い |
| 同梱のチケットは残す | 初回の起動や圏外でも遊べるようにするため |
| 署名するのは一覧だけにし、チケットは一覧に書いた SHA-256 で確かめる | 確かめる署名が 1 つで済み、一覧とチケットの組み合わせも固定されるため |
| 検証・保存・版の選択は Go のコアに置く | 配るファイルを作る側と同じコードを使え、アプリ無しでテストできるため。Ed25519 と SHA-256 は Go の標準ライブラリにあり、依存が増えない |
| チケット 1 件は、書庫ではなく JSON 1 つにする | 展開が要らず、パスの細工（`../` やシンボリックリンク）で別の場所に書かれる余地が無いため |

### 11.1 配信するファイル

配信するのは、`https://pocket-kernel.sumire.pink/v1/` の下の、一覧 1 つとチケット 1 件ごとのファイルだけである。

| パス | 中身 | キャッシュ |
|---|---|---|
| `index.json` | 署名付きの一覧 | 短く（5 分） |
| `tickets/<sha256>.json` | チケット 1 件。中身が変われば名前も変わる | 長く（1 年、`immutable`） |

`index.json` は、一覧の本文と署名を 1 つのファイルに入れた封筒にする。2 つのファイルに分けると、キャッシュの更新の間に、合わない組を取ることがあるため。

```json
{ "key": 1, "payload": "<一覧の本文を base64 にしたもの>", "signature": "<Ed25519 の署名を base64 にしたもの>" }
```

署名の対象は、`pocket-kernel-tickets-v1` と改行 1 つに、本文のバイト列（base64 を戻したもの）を続けたもの。頭に文字列を付けるのは、同じ鍵の別の用途の署名を使い回されないようにするため。JSON を書き直した結果ではなくバイト列に署名するので、整形の違いで検証が外れない。

本文は次の形にする。

```json
{
  "format": 1,
  "serial": 1799539200,
  "tickets": [
    { "id": "INC-3016", "revision": 1, "sha256": "…", "size": 18342, "min_build": 20, "published": "2027-01-10" },
    { "id": "INC-3017", "revision": 1, "sha256": "…", "size": 15120, "min_build": 20, "max_build": 24, "published": "2027-01-11" },
    { "id": "INC-3017", "revision": 2, "sha256": "…", "size": 15204, "min_build": 25, "published": "2027-01-11" }
  ],
  "withdrawn": [ { "id": "INC-3009", "revision": 1 } ]
}
```

| 項目 | 意味 |
|---|---|
| `format` | 一覧の形式の版。知らない版なら取り込まない。互換の無い変更は `/v2/` に置き、`/v1/` も残す |
| `serial` | 発行番号。署名した時刻の UNIX 秒で、同じ鍵の中では必ず増える |
| `tickets` | 今配っているチケットのすべて。差分ではない |
| `revision` | チケットの版。`ticket.yaml` にも同じ値を書く（無ければ 1）。中身を 1 文字でも変えたら上げる |
| `size` | ファイルのバイト数（圧縮前） |
| `min_build` | このチケットを使えるアプリのビルド番号の下限（11.4） |
| `max_build` | 使えるビルド番号の上限。無ければ上限なし（11.4） |
| `published` | 公開した日。新着を見せるのに使う |
| `withdrawn` | 取り下げたチケット。その `revision` 以下を、同梱のものも含めて隠す |

知らない項目は読み飛ばす。古いアプリを壊さずに項目を足せるようにするため。

チケットのファイルには、`ticket.yaml`・`setup.sh`・`verify.sh` を入れる。`fix.sh` は品質テストだけが使うので入れない。`files` にこの 3 つ以外の名前があれば断る。

```json
{ "id": "INC-3016", "revision": 1, "files": { "ticket.yaml": "…", "setup.sh": "…", "verify.sh": "…" } }
```

- **受け取る大きさに上限を置く。** 一覧は 1MB、チケットは 256KB。壊れたサーバーに端末の空きやメモリを使い切られないようにするため。400 件の一覧は約 92KB（gzip 後 23KB）、製品のチケットは最大 21KB なので、余裕がある
- **置く順は、チケット → 一覧にする。** 逆だと、一覧にあるのに取れないファイルができるため

### 11.2 取り込みの手順

取り込みは、画面を待たせずに裏で行い、確かめ終わったものだけを一覧に足す。

- **時点:** 起動したときと、アプリが前面に戻ったとき。前に成功してから 1 時間たっていなければ行わない。成功は、足りないファイルがすべて揃ったことを指す。アプリのビルド番号が変わったとき（新しいビルド向けの版をすぐ取るため）と、端末の時計が前の成功より前に戻ったときは、1 時間を待たない。成功の時刻とビルド番号は `Delivered/last-update.json` に書く
- **失敗したとき:** 圏外・時間切れ・検証の失敗のどれでも、手元のチケットのまま続ける。利用者には知らせず、次の時点にやり直す
- **省データモードでは取りに行かない。** 利用者が通信を抑えたい意思を示しているため
- Cookie と識別子は送らない。`URLSession` は保存の無い構成（`ephemeral`）にする

| 順 | 確かめること | 外れたとき |
|---|---|---|
| 1 | 一覧の大きさ、封筒の形 | 一覧を捨てる |
| 2 | `key` の公開鍵を持っていて、今までに受け取った最大の `key` より小さくない | 一覧を捨てる |
| 3 | 署名が合う | 一覧を捨てる |
| 4 | `format` を知っていて、`key` が前と同じなら `serial` が前より大きい。`key` が上がったときは `serial` を問わない | 一覧を捨てる。`key` も `serial` も同じなら、足りないファイルの取得だけ続ける |
| 5 | チケットの `size` と SHA-256 が一覧と合う | そのチケットだけ飛ばす |
| 6 | `id` と `revision` が一覧と合い、`ticket.Load` と同じ検査を通る（`fix.sh` だけは無くてよい） | そのチケットだけ飛ばす |

- **`serial` が戻った一覧を受け取らない。** 署名の正しい古い一覧を送り直されて、取り下げたチケットが戻るのを防ぐため。手違いで前の状態に戻すときも、新しい `serial` で署名し直す。チケットの中身を前に戻すときは、`revision` を上げて配る（下げると、同じ番号の版を後で別の中身に使い回せてしまう）
- **`key` が上がったときに `serial` を問わないのは、漏れた鍵で大きな `serial` を署名されると、以後の正しい一覧をすべて断ってしまうため。**
- **古い一覧を送り続けられることは防がない。** 新しいチケットが届かないだけで、手元のチケットは使えるため
- **1 件の失敗で、残りを止めない。** 同梱のチケットは 1 件でも読めなければ起動を失敗させるが（ビルドの誤りなので）、配信のものは飛ばす。1 件の誤りで、アプリ全体を使えなくしないため

### 11.3 端末での保存と、版の選び方

取り込んだものは Application Support の `Delivered/` に置き、同梱のものと合わせて、番号ごとに 1 つの版を選んで一覧に出す。

```text
Delivered/
  state.json               コアの記録
  last-update.json         最後に成功した時刻とビルド番号（Swift が書く）
  tickets/
    INC-3016.r1.json       チケットのファイルのまま。名前は番号と revision
```

`state.json` には、受け取った最大の `key` とその `serial`、今の一覧の `tickets` と `withdrawn`、一覧から外れても残している版（番号・`revision`・`sha256`）を書く。

- **受け取った一覧をそのまま保存して署名を確かめ直すことはしない。** 鍵を外したアプリに更新したときに、保存した一覧が読めなくなり、配信のチケットも取り下げの記録も消えるため。署名は受け取ったときに確かめ、端末の中のファイルは信用する
- 起動のたびに、チケットの SHA-256 を `state.json` と照らす。壊れたファイルは使わず、次の取り込みで取り直す
- 書き込みは一時ファイルに書いてから置き換え、チケット → `state.json` の順にする。途中でアプリが終了しても、壊れた状態を残さないため
- 取り直せるので、バックアップの対象から外す（`isExcludedFromBackup`）
- `state.json` を読めないときは、同梱のチケットだけで起動し、次の取り込みで作り直す。このときは `key` と `serial` の下限も失うが、偽の一覧には秘密鍵が要ることは変わらない

番号ごとの選び方は次のとおり。

1. 同梱のものと、`state.json` の `tickets` にあってファイルが揃い、自分のビルド番号が `min_build` 以上 `max_build` 以下のものを候補にする（同梱のものは常に候補）
2. `withdrawn` に当たる版を除く
3. `revision` が最大のものを選ぶ。同じなら同梱のものを使う

替わりの版のファイルをまだ取れていないときは、それまでの版を `state.json` の `tickets` に残して使い続ける（取り下げたものと、このビルドで使えないものは除く）。取得の失敗で、遊べるチケットを減らさないため。

`revision` で比べるので、アプリの更新で同梱のほうが新しくなったときも、保存した古い一覧に負けない。

**対応中と中断のチケットは、始めたときの版のまま続ける。** 対応中のものは、コアが読み込んだ内容を持ち続けるので、取り込みの影響を受けない。中断は次の形で扱う。

- 7 章の `active` と `interrupted` に `revision` を足す。無い記録も読み、そのときは今の版で始め直す
- 反映の間に選んだ・始めたチケットは、反映の終わりを待ってから開く。待たないと、消した版を指すことがあるため
- 対応中・中断・起動前の画面・起動の途中（起動前の画面を開く途中を含む）の 4 つが指す版は、一覧から外れても残す。起動前の画面を含めるのは、読んでいた内容と違う版で始まらないようにするため。ほかの使わなくなったファイルは、反映のときだけ消す（起動時には消さない）
- 取り下げたチケットの中断は、一覧には出さず、中断の行だけに出す。件名などは一覧からではなく、`revision` を指定した `PreviewJSON` から取る
- 始めたときの版が使えないときは、今の版で始め直す。アプリの更新で同梱の版が入れ替わったときと、更新後のビルド番号が `max_build` を超えたときに起きる。イメージも一緒に変わっているので、同じ版を残しても同じ環境にはならない
- 今の版も無いときは、取り込みが 1 度成功するまで中断の記録を残し、それでも無ければ消す。`Delivered/` を失った直後に、取り直せる記録まで消さないため

解決済みの記録は番号で持つので、版が変わっても残る。取り下げたチケットは、解決数にも全体の件数にも数えない。

### 11.4 アプリの版との対応

チケットは `min_build` から `max_build` までのアプリにだけ見せ、新しいアプリでも動くことは品質テストで守る。

`base.img` はリリースごとに作り直すので（8 章）、同じチケットでも、アプリの版によって動く環境が違う。

| 場合 | すること |
|---|---|
| 普通のチケット | `min_build` を、配信に対応した最初のビルドにする |
| 新しいパッケージや、`ticket.yaml` の新しい項目が要る | `min_build` を、それを含むビルドにする。古いアプリには出ない |
| 新しいイメージで動かなくなった | 直した版を `revision` を上げて足し、`min_build` を新しいビルドにする。前の版の行は `max_build` をその手前にして残し、古いアプリは前の版を使い続ける。上限が無いと、更新したアプリが新しい版を取るまでの間、動かない版が選ばれる |

- **品質テスト（9 章）は、`min_build` のリリースと最新のリリースの、2 つの `base.img` で回す。** 間のリリースでは回さない。チケットが増えるほど時間がかかるためで、間の版だけで壊れる可能性は残る
- **アプリをリリースするときは、配っているチケットのすべてを新しい `base.img` で回す。**
- **ビルド番号は、版（`MARKETING_VERSION`）を上げても戻さない。** `min_build` の大小の比較が成り立たなくなるため。計測用の `<ビルド番号>.<MB>` は、整数の部分で比べる

### 11.5 署名と鍵

署名は Ed25519 で行い、アプリには今の鍵と予備の鍵の 2 つの公開鍵を埋め込む。

| 鍵 | 秘密鍵の置き場所 | 使うとき |
|---|---|---|
| 今の鍵 | 非公開リポジトリの CI の secrets。`main` のワークフローだけから使う。控えを、CI の外の安全な場所に 1 つ置く | 毎回の署名 |
| 予備の鍵 | CI にもサーバーにも置かず、CI の外の安全な場所だけに置く | 今の鍵が漏れたか、失われたとき |

- **秘密鍵を配信サーバーに置かない。** サーバーに侵入されても、改ざんしたチケットをアプリに受け取らせないため
- **署名のジョブは、配信サーバーと同じ基盤にある self-hosted の runner で動かさない。** そこで署名すると鍵がその基盤を通り、上の約束が崩れるため。GitHub が用意する runner で署名し、配る側には署名済みのファイルだけを渡す
- **鍵の番号 `key` は増やすだけにし、アプリは一度受け取った番号より小さい鍵を断る（11.2 の 2）。** 予備の鍵で署名した一覧が 1 度届けば、`state.json` がある限り、漏れた鍵の署名は使えなくなる

今の鍵が漏れたときは、次の順に替える。

1. 予備の鍵を CI の secrets に入れ、今の一覧を署名し直して配る
2. 新しい予備の鍵を作り、漏れた鍵を外して新しい公開鍵を足したアプリを出す

予備の鍵の一覧がまだ届いていないアプリは、漏れた鍵の署名を受け取りうる。ただし、それには配信のサーバーかドメインも乗っ取る必要がある。

漏れたときに起きうるのは、偽のチケットが一覧に出てそのスクリプトがゲストの VM の中で動くことと、`withdrawn` で同梱を含むチケットが隠されることである。ゲストにネットワークは無く（1 章）、端末のファイルにも触れない。隠されたチケットは、予備の鍵の一覧が届けば戻る。

### 11.6 配るファイルを作る

一覧とチケットのファイルは、このリポジトリの `core/cmd/ticketpack` が作り、署名し、検査する。

作る側と読む側で同じ型を使い、形式を 2 か所に書かないため。非公開リポジトリは、品質テストと同じく、固定したリリースのコミットからこのコマンドを使う（2.5 の依存の向きは変わらない）。ファイル作りと署名はコマンドを分け、秘密鍵を渡すのは署名だけにする。

どのチケットをどのビルドに配るかと、取り下げは、人が書く JSON（`-manifest`）で渡す。使い方は `core/cmd/ticketpack/main.go` の冒頭にある。

品質テストに通ったかは `ticketpack` では分からないので、配る側の CI が、品質テストの成功の後にだけ署名する。次のどれかに当たれば、`ticketpack` が失敗させる。

- 今配っている一覧を渡していない（初めて配るときだけ、そのことを明示して省ける）。同梱のチケットの一覧と、配信サーバーの時刻も同じ
- 秘密鍵が、アプリに埋め込んだ公開鍵と合わない
- 前に配った一覧と比べて、中身が変わったのに `revision` が同じものがある
- 配信に対応した各リリースに同梱したチケットと、`revision` が同じで中身が違う（端末は同梱を選ぶので、修正が届かない）
- 前に配った一覧と比べて、あるビルド番号のアプリで使えていた番号が、`withdrawn` に無いまま使えなくなる
- 前に配った一覧より、番号の一番新しい `revision` が下がる
- 前に配った一覧の `withdrawn` の行が消えている
- 配ったことも同梱したことも無い番号を取り下げている（書き間違いで、取り下げが効かないのを防ぐ）
- ファイルに UTF-8 でないバイトがある（JSON にすると別の文字に置き換わり、品質テストに通ったものと変わるため）
- `serial` が、今配っている一覧より大きくないか、配信サーバーの返す時刻と 10 分より大きくずれている（CI の時計が進んでいると、正しい時刻に戻った後の一覧が断られる）
- 出力に、`index.json` と `tickets/<sha256>.json` 以外のファイルがある

### 11.7 コアの API

3 章の API に、取り込みのための呼び出しを足す。

| 呼び出し | すること |
|---|---|
| `NewCore(imagePath, ticketsDir, deliveredDir, build)` | 今の引数に、保存先とビルド番号を足す。保存先が壊れていても、同梱のチケットで起動する |
| `AcceptsUpdates()` | 保存先と公開鍵があるかを返す。無ければ、Swift は通信しない |
| `PlanUpdate(index)` | 11.2 の 1〜4 を確かめ、番号ごとに、自分のビルドで使える一番新しい版のうち、同梱より新しく手元に無いファイルの SHA-256 と大きさを返す |
| `AddTicket(sha256, data)` | 11.2 の 5〜6 を確かめて保存する |
| `ApplyUpdate(keepJSON)` | `state.json` を書き、版を選び直す。`keepJSON` は、11.3 の 4 つが指す番号と `revision` |
| `HasTicket(id, revision)` | その版で始められるかを返す。始めたときの版が無いことを、ほかの失敗と区別するため |

- `Start` と `PreviewJSON` は `revision` も受け取る。Swift は一覧か起動前の画面で得た値を必ず渡し、0（今の版）は `revision` の無い古い記録だけに使う
- `ListTicketsJSON` に `revision` と `published` を足す
- **選んだ版の集まりは変更しない値として作り、`ApplyUpdate` が排他のもとで丸ごと差し替える。** 今の `Core` は作った後にチケットが変わらない前提で、排他を持たないため
- 取り込みの呼び出しは、起動や採点と別の直列のキューから行う。同じキューに載せると、起動の間は取り込みが、検証の間は利用者の操作が待つため

### 11.8 確かめること

| 確かめること | 方法 |
|---|---|
| アプリを更新せずに足したチケットが一覧に出て、解決まで通せる | 実機で、配信に 1 件足して通す |
| 改ざん・途中で切れたファイル・知らない鍵・知らない `format`・戻った `serial`・小さい `key` を断る | コアのテスト。テスト用の鍵を渡す |
| 大きな `serial` の一覧を受け取った後でも、鍵を替えた一覧が入る | コアのテスト |
| 1 件が壊れていても、残りが入る | コアのテスト |
| 版の選び方（同梱と配信、`min_build`・`max_build`、取り下げ、アプリの更新の直後） | コアのテスト |
| 中断したチケットを、差し替えや取り下げの後も同じ版で始め直せる。差し替えの後の強制終了と、起動前の画面を開いたままの反映を含む | コアと `app/Kit` のテスト |
| 対応中のチケットを取り下げても、最後まで続けられる | コアと `app/Kit` のテスト |
| 取り込みの間に、一覧・起動前の画面・開始を呼んでも壊れない | コアのテストを `-race` で回す |
| 圏外・サーバーの停止でも、一覧が出て遊べる | `app/Kit` のテスト（偽の通信）と、実機の機内モード |
| `revision` の無い、今の保存ファイルを読める | `app/Kit` のテスト |
| 400 件の読み込みの時間 | iPhone SE（第 3 世代）で計る。Mac では、製品のチケットを繰り返し読んで 405 件で約 0.25 秒だった（SHA-256 の確認を含まない） |

### 11.9 プライバシーと審査の説明

配信を入れる版では、「通信しない」を理由にしている説明を、理由から書き直す。

- **利用者の IP アドレスは、配信サーバーのアクセスログに残さない。** 接続は Cloudflare を通るので、Cloudflare が接続を処理することも `site/privacy.html` に書く
- `URLSession` が標準で送るもの（アプリの名前と版、OS の版など）のほかに、利用者や端末を見分ける値は送らない
- [App Store の申告](app-store.md)の「App のプライバシー」と「暗号（輸出）」は、通信しないことを理由にしている。HTTPS での取得と署名の確認を使う前提で判断し直す
- 審査には、チケットをダウンロードすることをそのまま書く。審査ガイドライン 2.5.2 に当たると判断され、却下される可能性は残る。そのときは、同じチケットを同梱して出す

---

## 設計で扱わないこと

- **利用者が採点をごまかすことは防がない。** 利用者は VM の root なので、`verify.sh` が見るものを細工できる。自分のための練習で、ごまかしても得るものが無いため
- **シェルや bash の設定を壊された場合の履歴の欠け**は補わない（6 章）
- **性能の目標値とメモリ上限の値**は設計で決めず、PRD Q-08 に従う
