// Package mobile は Swift に見せるコアの API（docs/design.md 3 章）。gomobile bind で .xcframework にする。
// 引数と戻り値は、gomobile が扱える基本型・[]byte・JSON 文字列・インターフェースに限る。
// 正解を含む情報は、解決するかギブアップするまで返さない。
package mobile

import (
	"encoding/json"
	"errors"
	"fmt"
	"strconv"

	"github.com/sumiredc/pocket-kernel/core/delivery"
	"github.com/sumiredc/pocket-kernel/core/session"
	"github.com/sumiredc/pocket-kernel/core/ticket"
)

// TerminalOutput は、ゲストのターミナルの出力と出来事を Swift に渡す。Go の goroutine から呼ばれる。
//
// Start に渡した TerminalOutput は、Start がエラーを返した後、Discard・GiveUp から戻った後、
// 解決した Report から戻った後は呼ばれない。Reset から戻った後は、リセットの前のシェルの出来事は届かない。
// VM が止まったことは、採点の途中で分かったとき（Report が ErrStopped を返すとき）も含めて、
// OnMachineStopped で 1 回だけ知らせる。
// これらのメソッドは、渡し中の出来事があれば、それが終わるまで戻らない。そのため、TerminalOutput の
// メソッドの中から Start・Discard・Reset・Report・GiveUp を呼んではならない（自分の終わりを待って固まる）。
// WriteInput・Resize・SessionJSON は呼んでよい。ただし受け取る処理は長く止めない（大きな入力は別のスレッドに渡す）。
type TerminalOutput interface {
	OnOutput(data []byte)
	OnShellRestart()   // シェルが終了し、新しいシェルを起動した
	OnMachineStopped() // VM が止まった（docs/design.md 4 章の「停止」）
}

// guestMemoryMB はゲストの RAM（MiB）。scripts/build-xcframework.sh が -ldflags -X で埋め込む。
// -X は文字列にしか効かないので、文字列で持つ。値の根拠は PRD Q-08。
var guestMemoryMB = "256"

// guestMemory は guestMemoryMB をバイト数に直す。正の整数でなければエラーを返す。
func guestMemory() (uint64, error) {
	mb, err := strconv.ParseUint(guestMemoryMB, 10, 32)
	if err != nil || mb == 0 {
		return 0, fmt.Errorf("ゲストのメモリ %q は正の整数（MiB）ではない", guestMemoryMB)
	}
	return mb << 20, nil
}

// Core はアプリに 1 つだけ作る。VM は同時に 1 台しか動かさない。
type Core struct {
	image   *session.Image
	tickets *delivery.Store
	engine  *session.Engine
}

// NewCore は同梱イメージとチケットのディレクトリを読む。
// deliveredDir は配信で取り込んだチケットの置き場所、build はアプリのビルド番号（docs/design.md 11 章）。
// deliveredDir が空なら、同梱のチケットだけを使い、取り込みを受け付けない。壊れていても、同梱のチケットで起動する。
// イメージを読めなければ、oci.Read のエラーを包んで返す（違う版の go-linux で作ったイメージなど。docs/design.md 8 章）。
func NewCore(imagePath, ticketsDir, deliveredDir string, build int) (*Core, error) {
	memory, err := guestMemory()
	if err != nil {
		return nil, err
	}
	ts, err := ticket.LoadAll(ticketsDir)
	if err != nil {
		return nil, err
	}
	image, err := session.OpenImage(imagePath)
	if err != nil {
		return nil, err
	}
	return &Core{image: image, tickets: delivery.NewStore(deliveredDir, build, delivery.PublicKeys, ts),
		engine: session.NewEngine(image, memory, session.DefaultTimeouts)}, nil
}

// listItem は一覧に出す項目（docs/design.md 2.1 の id〜target_minutes と、11 章の版・公開した日）。
type listItem struct {
	ID              string `json:"id"`
	Title           string `json:"title"`
	Source          string `json:"source"`
	Reporter        string `json:"reporter"`
	Host            string `json:"host"`
	ReceivedMinutes int    `json:"received_minutes"`
	Difficulty      string `json:"difficulty"`
	Genre           string `json:"genre"`
	TargetMinutes   [2]int `json:"target_minutes"`
	Revision        int    `json:"revision"`
	Published       string `json:"published"` // 配信の一覧に無ければ空
}

func toJSON(v any) (string, error) {
	b, err := json.Marshal(v)
	return string(b), err
}

// ListTicketsJSON は一覧に出す項目だけを、番号の順に返す。
func (c *Core) ListTicketsJSON() (string, error) {
	ts := c.tickets.Items()
	items := make([]listItem, 0, len(ts))
	for _, t := range ts {
		items = append(items, listItem{t.ID, t.Title, t.Source, t.Reporter, t.Host, t.ReceivedMinutes, t.Difficulty, t.Genre, t.TargetMinutes, t.Revision, t.Published})
	}
	return toJSON(items)
}

func (c *Core) ticket(id string, revision int) (*ticket.Ticket, error) {
	t, ok := c.tickets.Get(id, revision)
	if !ok {
		return nil, fmt.Errorf("mobile: チケット %q（版 %d）が無い", id, revision)
	}
	return t, nil
}

// HasTicket は、その版で始められるかを返す。始めたときの版が無くなったことを、ほかの失敗と区別するために使う。
// revision が 0 なら、一覧に出している版があるかを返す。
func (c *Core) HasTicket(ticketID string, revision int) bool {
	_, ok := c.tickets.Get(ticketID, revision)
	return ok
}

// AcceptsUpdates は、配信の一覧を受け取れるかを返す。公開鍵を埋め込んでいないアプリはどの一覧も受け取れないので、
// Swift はこれが false なら通信しない。
func (c *Core) AcceptsUpdates() bool { return c.tickets.AcceptsUpdates() }

// PlanUpdate は、配信の一覧（index.json の中身）の署名と新しさを確かめ、取りに行くファイルを
// [{"sha256": "…", "size": 123}] の JSON で返す。PlanUpdate・AddTicket・ApplyUpdate は対応中でも呼べる。
// 起動や採点を待たせないよう、それらとは別の直列のキューから、この順に呼ぶ（docs/design.md 11.7）。
func (c *Core) PlanUpdate(index []byte) (string, error) {
	needs, err := c.tickets.Plan(index)
	if err != nil {
		return "", err
	}
	return toJSON(needs)
}

// AddTicket は、PlanUpdate が返したファイルの中身を確かめて保存する。失敗しても、ほかのファイルは続けられる。
func (c *Core) AddTicket(sha256 string, data []byte) error { return c.tickets.Add(sha256, data) }

// ApplyUpdate は、PlanUpdate で渡した一覧に切り替える。keepJSON は、対応中・中断・起動前の画面・起動の途中が指す版で、
// 一覧から外れても残す（例: [{"id": "INC-2041", "revision": 1}]）。
func (c *Core) ApplyUpdate(keepJSON string) error {
	var keep []delivery.Ref
	if err := json.Unmarshal([]byte(keepJSON), &keep); err != nil {
		return fmt.Errorf("mobile: 残す版は JSON の配列で渡す: %w", err)
	}
	return c.tickets.Apply(keep)
}

// Start は対応を始め、SessionView を返す。空きのときだけ受け付ける。
// revision はチケットの版で、0 なら一覧に出している版。
func (c *Core) Start(ticketID string, seed int64, revision, rows, cols int, out TerminalOutput) (string, error) {
	t, err := c.ticket(ticketID, revision)
	if err != nil {
		return "", err
	}
	if out == nil {
		return "", errors.New("mobile: TerminalOutput が無い")
	}
	inst, err := t.Instantiate(seed)
	if err != nil {
		return "", err
	}
	if err := c.engine.Start(inst, rows, cols, out); err != nil {
		return "", err
	}
	return c.SessionJSON()
}

// PreviewJSON は、環境を起動せずに、seed で具体化した内容を SessionView の形で返す（状態は空き）。
// 起動前の画面で内容を見せ、同じ seed で Start するために使う。VM を使わないので、どの状態でも呼べる。
func (c *Core) PreviewJSON(ticketID string, seed int64, revision int) (string, error) {
	t, err := c.ticket(ticketID, revision)
	if err != nil {
		return "", err
	}
	inst, err := t.Instantiate(seed)
	if err != nil {
		return "", err
	}
	return toJSON(session.PreviewView(inst))
}

// SessionJSON は今の SessionView を返す。報告とリセットの後に、表示を取り直すときに使う。
func (c *Core) SessionJSON() (string, error) {
	v, err := c.engine.View()
	if err != nil {
		return "", err
	}
	return toJSON(v)
}

// OpenHint は次の段階のヒントを開き、SessionView を返す。
func (c *Core) OpenHint() (string, error) {
	v, err := c.engine.OpenHint()
	if err != nil {
		return "", err
	}
	return toJSON(v)
}

// WriteInput はターミナルへの入力を渡す。
func (c *Core) WriteInput(data []byte) error { return c.engine.WriteInput(data) }

// Resize はターミナルの大きさを変える。
func (c *Core) Resize(rows, cols int) error { return c.engine.Resize(rows, cols) }

// Reset は開始直後の環境に戻し、ヒントの段階数・報告の回数・コマンドの履歴も空にする。
func (c *Core) Reset() error { return c.engine.Reset() }

// Report は、選んだ根本原因の id の JSON 配列（例: ["semicolon"]）で解決を報告し、ReportResult を返す。
func (c *Core) Report(causeIDsJSON string) (string, error) {
	var ids []string
	if err := json.Unmarshal([]byte(causeIDsJSON), &ids); err != nil {
		return "", fmt.Errorf("mobile: 選んだ原因は id の JSON 配列で渡す: %w", err)
	}
	r, err := c.engine.Report(ids)
	if err != nil {
		return "", err
	}
	return toJSON(r)
}

// GiveUp は対応を終え、Review を返す。
func (c *Core) GiveUp() (string, error) {
	r, err := c.engine.GiveUp()
	if err != nil {
		return "", err
	}
	return toJSON(r)
}

// Review は終了した対応の Review を返す。終了の状態でなければエラー。
func (c *Core) Review() (string, error) {
	r, err := c.engine.Review()
	if err != nil {
		return "", err
	}
	return toJSON(r)
}

// Discard は今の対応を破棄して空きに戻る。戻った後は、その対応の TerminalOutput を呼ばない。
func (c *Core) Discard() error {
	c.engine.Discard()
	return nil
}
