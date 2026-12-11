package session

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"time"

	linux "github.com/goccy/go-linux"

	"github.com/sumiredc/pocket-kernel/core/ticket"
)

// State は対応 1 件の状態（docs/design.md 4 章）。
type State string

const (
	StateIdle      State = "idle"      // 空き
	StateStarting  State = "starting"  // 起動中
	StateActive    State = "active"    // 対応中
	StateGrading   State = "grading"   // 採点中
	StateRestoring State = "restoring" // 復元中
	StateBroken    State = "broken"    // 壊れた
	StateStopped   State = "stopped"   // 停止
	StateFinished  State = "finished"  // 終了
)

// ErrState は、今の状態では受け付けない操作であることを表す。
var ErrState = errors.New("session: 今の状態では受け付けない")

// ErrNoMoreHints は、ヒントをすべて開いていることを表す。
var ErrNoMoreHints = errors.New("session: これ以上のヒントは無い")

// ResetMark はコマンドの履歴に入れるリセットの印（PRD UC-4・UC-6）。
const ResetMark = "# ---- リセット ----"

// Timeouts は、ゲストで動かすスクリプトに許す時間。値は Phase 5 の TestFlight での実機計測の後に決める（PRD Q-08）。
type Timeouts struct {
	Setup, Verify, History time.Duration
}

// DefaultTimeouts は仮の値。
var DefaultTimeouts = Timeouts{Setup: time.Minute, Verify: 30 * time.Second, History: 10 * time.Second}

// Engine は対応 1 件の状態と VM を持つ。VM は vm フィールド 1 つでしか持たず、
// 空きのときにしか Start を受け付けないことで、VM を同時に 1 台に保つ（docs/design.md 4 章）。
// どのメソッドも、複数の goroutine から呼んでよい。
type Engine struct {
	image    *Image
	memory   uint64
	timeouts Timeouts

	mu    sync.Mutex
	state State
	// gen は Discard のたびに増える。長い処理は、終わったときに gen が変わっていたら結果を捨てる
	gen    uint64
	cancel context.CancelFunc // 長い処理（起動・採点・復元）を取り消す

	inst     *ticket.Instance
	out      Output
	rows     int
	cols     int
	vm       *VM
	gate     *gate // 今のシェルの出来事を渡す口。シェルを捨てるときに閉じる
	snap     *linux.Snapshot
	hints    int // 開いたヒントの段階数
	reports  int // 数えた報告回数
	history  []string
	outcome  string // 終了したときの "resolved" か "gave_up"
	restored func(*linux.Snapshot, Config) (*VM, error)
	// collect は履歴を回収する。テストが回収の途中で止めるために差し替える
	collect func(context.Context, *VM) ([]string, error)
}

// NewEngine は空きの Engine を作る。memory はゲストの RAM（0 なら go-linux の既定値）。
func NewEngine(image *Image, memory uint64, timeouts Timeouts) *Engine {
	return &Engine{image: image, memory: memory, timeouts: timeouts, state: StateIdle, restored: Restore,
		collect: func(ctx context.Context, vm *VM) ([]string, error) { return vm.CollectHistory(ctx) }}
}

// State は今の状態を返す。
func (e *Engine) State() State {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.state
}

func (e *Engine) config() Config {
	return Config{Image: e.image, MemoryBytes: e.memory, Hostname: e.inst.Ticket.Host}
}

// begin は長い処理を始める。from のどれかの状態なら to に移し、取り消し用の context を返す。
// setup は、状態を移すのと同じロックの中で、移す前に呼ぶ。途中の状態を View などに見せないため。
func (e *Engine) begin(to State, setup func(), from ...State) (context.Context, uint64, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if !e.in(from...) {
		return nil, 0, fmt.Errorf("%w（今: %s）", ErrState, e.state)
	}
	// setup は移す前の状態を読めるよう、状態を移す前に呼ぶ
	if setup != nil {
		setup()
	}
	ctx, cancel := context.WithCancel(context.Background())
	e.state, e.cancel = to, cancel
	return ctx, e.gen, nil
}

// discarded は、gen の処理の途中で Discard されたかを返す。e.mu を持って呼ぶ。
func (e *Engine) discarded(gen uint64) bool { return e.gen != gen }

// in は今の状態が states のどれかかを返す。e.mu を持って呼ぶ。
func (e *Engine) in(states ...State) bool {
	for _, s := range states {
		if e.state == s {
			return true
		}
	}
	return false
}

// gate は、1 つのシェルの出来事を呼び出し元に渡す口。
// 渡している間は mu を持ち続けるので、close は渡し中の出来事が終わるのを待ってから戻り、
// その後は何も渡さない。Discard・Reset などが戻った後に、捨てたシェルの出来事が届かないようにするため。
// mu は e.mu とは別の鍵にする。呼び出し元が出来事を受けた処理の中から WriteInput などを呼んでも固まらないため。
// 鍵の順は gate.mu → e.mu。e.mu を持ったまま close を呼ばない。
type gate struct {
	mu     sync.Mutex
	closed bool
}

// pass は、口が開いていれば f を呼ぶ。f が終わるまで close を待たせる。
func (g *gate) pass(f func()) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if !g.closed {
		f()
	}
}

// close は口を閉じる。nil でもよい。
func (g *gate) close() {
	if g == nil {
		return
	}
	g.mu.Lock()
	g.closed = true
	g.mu.Unlock()
}

// engineOutput は対話シェルの出来事を受け、止まったことを状態に移してから呼び出し元に渡す。
// 出力先と口はシェルごとに固定する。
type engineOutput struct {
	e    *Engine
	vm   *VM
	out  Output
	gate *gate
}

func (o engineOutput) OnOutput(p []byte) { o.gate.pass(func() { o.out.OnOutput(p) }) }

func (o engineOutput) OnShellRestart() { o.gate.pass(o.out.OnShellRestart) }

func (o engineOutput) OnMachineStopped() {
	o.gate.pass(func() {
		e := o.e
		e.mu.Lock()
		current := e.vm == o.vm && e.in(StateActive, StateGrading)
		if current {
			e.state = StateStopped
		}
		e.mu.Unlock()
		if current {
			o.out.OnMachineStopped()
		}
	})
}

// Start は、具体化したチケットで VM を起動し、故障を注入し、スナップショットを取ってから対話シェルを起動する。
// 空きのときだけ受け付ける。失敗したら VM を閉じて空きに戻る（docs/design.md 4 章「起動の手順」）。
func (e *Engine) Start(inst *ticket.Instance, rows, cols int, out Output) error {
	var cfg Config
	g := &gate{}
	ctx, gen, err := e.begin(StateStarting, func() {
		e.inst, e.out, e.rows, e.cols, e.gate = inst, out, rows, cols, g
		e.hints, e.reports, e.history, e.outcome = 0, 0, nil, ""
		cfg = e.config()
	}, StateIdle)
	if err != nil {
		return err
	}

	vm, snap, err := prepare(ctx, cfg, inst, e.timeouts.Setup)
	if err == nil {
		err = vm.StartShell(rows, cols, engineOutput{e, vm, out, g})
	}

	e.mu.Lock()
	if e.discarded(gen) { // 起動中に Discard された。口は Discard が閉じた
		e.mu.Unlock()
		if vm != nil {
			vm.Close()
		}
		return fmt.Errorf("session: 起動中に破棄された: %w", context.Canceled)
	}
	e.cancel()
	if err != nil {
		e.reset()
		e.mu.Unlock()
		g.close()
		if vm != nil {
			vm.Close()
		}
		return err
	}
	e.vm, e.snap, e.state = vm, snap, StateActive
	e.mu.Unlock()
	return nil
}

// prepare は VM を起動し、setup.sh を実行してスナップショットを取る。失敗したら VM を閉じる。
func prepare(ctx context.Context, cfg Config, inst *ticket.Instance, timeout time.Duration) (*VM, *linux.Snapshot, error) {
	vm, err := Boot(ctx, cfg)
	if err != nil {
		return nil, nil, err
	}
	sctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	res, err := vm.RunScript(sctx, Vars(inst), inst.Ticket.Scripts.Setup)
	if err == nil && res.ExitCode != 0 {
		err = fmt.Errorf("session: setup.sh が終了コード %d で終わった: %s", res.ExitCode, res.Output)
	}
	if err != nil {
		vm.Close()
		return nil, nil, err
	}
	snap, err := vm.Snapshot(ctx)
	if err != nil {
		vm.Close()
		return nil, nil, err
	}
	return vm, snap, nil
}

// Prepare は、Start と同じ手順で VM を起動して故障を注入し、スナップショットを取る。対話シェルは起動しない。
// 品質テストが、アプリの起動と同じ環境で verify.sh と fix.sh を動かすために使う。
func Prepare(ctx context.Context, image *Image, memory uint64, inst *ticket.Instance) (*VM, *linux.Snapshot, error) {
	cfg := Config{Image: image, MemoryBytes: memory, Hostname: inst.Ticket.Host}
	return prepare(ctx, cfg, inst, DefaultTimeouts.Setup)
}

// Vars は、チケットの変数を VM の層の変数にする。
func Vars(inst *ticket.Instance) []Var {
	var vars []Var
	for _, v := range inst.Vars() {
		vars = append(vars, Var{Name: v.Name, Value: v.Value})
	}
	return vars
}

// reset は空きに戻す。e.mu を持って呼ぶ。
func (e *Engine) reset() {
	e.state, e.vm, e.snap, e.inst, e.out, e.gate = StateIdle, nil, nil, nil, nil, nil
	e.hints, e.reports, e.history, e.outcome = 0, 0, nil, ""
	e.cancel = nil
}

// Discard は、今の対応を破棄して空きに戻る。どの状態でも受け付ける。
// 起動中・採点中・復元中なら、その処理を取り消してから VM を閉じる。
// 戻った後は、破棄した対応の Output を呼ばない（渡し中の出来事があれば、それが終わるのを待つ）。
func (e *Engine) Discard() {
	e.mu.Lock()
	vm, g := e.vm, e.gate
	if e.cancel != nil {
		e.cancel()
	}
	e.gen++
	e.reset()
	e.mu.Unlock()
	g.close()
	if vm != nil {
		vm.Close()
	}
}

// View は今の対応を、正解を含まない形で返す。空きならエラー。
func (e *Engine) View() (View, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.state == StateIdle {
		return View{}, fmt.Errorf("%w（今: %s）", ErrState, e.state)
	}
	return e.view(), nil
}

// OpenHint は次の段階のヒントを開く。対応中・採点中・停止のときだけ受け付ける。
func (e *Engine) OpenHint() (View, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if !e.in(StateActive, StateGrading, StateStopped) {
		return View{}, fmt.Errorf("%w（今: %s）", ErrState, e.state)
	}
	if e.hints >= len(e.inst.Hints) {
		return e.view(), ErrNoMoreHints
	}
	e.hints++
	return e.view(), nil
}

// WriteInput はターミナルへの入力を渡す。対応中・採点中のほかは何もしない。
func (e *Engine) WriteInput(data []byte) error {
	vm := e.liveVM()
	if vm == nil {
		return nil
	}
	return vm.WriteInput(data)
}

// Resize はターミナルの大きさを変える。対応中・採点中のほかは何もしない。
func (e *Engine) Resize(rows, cols int) error {
	e.mu.Lock()
	if e.state != StateIdle {
		e.rows, e.cols = rows, cols
	}
	e.mu.Unlock()
	vm := e.liveVM()
	if vm == nil {
		return nil
	}
	return vm.Resize(rows, cols)
}

func (e *Engine) liveVM() *VM {
	e.mu.Lock()
	defer e.mu.Unlock()
	if !e.in(StateActive, StateGrading) {
		return nil
	}
	return e.vm
}

// collectHistory は履歴を回収して、メモリの末尾に足す。止まった VM からは回収できないので、黙って飛ばす。
// 回収の間に Discard されていたら、次の対応の履歴に混ぜないよう捨てる。
func (e *Engine) collectHistory(ctx context.Context, vm *VM, gen uint64) {
	hctx, cancel := context.WithTimeout(ctx, e.timeouts.History)
	defer cancel()
	lines, err := e.collect(hctx, vm)
	if err != nil {
		return
	}
	e.mu.Lock()
	if !e.discarded(gen) {
		e.history = append(e.history, lines...)
	}
	e.mu.Unlock()
}

// Reset は VM を閉じ、スナップショットから開始直後の環境に戻す。対応中・停止のときだけ受け付ける。
// 復元に失敗したら「壊れた」になる。ヒント・報告回数・履歴は残る（PRD UC-4）。
func (e *Engine) Reset() error {
	var prev State
	var vm *VM
	ctx, gen, err := e.begin(StateRestoring, func() { prev, vm = e.state, e.vm }, StateActive, StateStopped)
	if err != nil {
		return err
	}
	if prev == StateActive {
		e.collectHistory(ctx, vm, gen)
	}
	e.mu.Lock()
	if e.discarded(gen) { // 回収の間に Discard された。VM は Discard が閉じた
		e.mu.Unlock()
		return fmt.Errorf("session: 復元中に破棄された: %w", context.Canceled)
	}
	e.history = append(e.history, ResetMark)
	snap, cfg, rows, cols, out := e.snap, e.config(), e.rows, e.cols, e.out
	old, g := e.gate, &gate{}
	e.vm, e.gate = nil, g
	e.mu.Unlock()
	old.close() // 戻った後に、古いシェルの出来事を届けない
	vm.Close()

	nvm, err := e.restored(snap, cfg)
	if err == nil && ctx.Err() == nil {
		err = nvm.StartShell(rows, cols, engineOutput{e, nvm, out, g})
	}

	e.mu.Lock()
	if e.discarded(gen) { // 口は Discard が閉じた
		e.mu.Unlock()
		if nvm != nil {
			nvm.Close()
		}
		return fmt.Errorf("session: 復元中に破棄された: %w", context.Canceled)
	}
	e.cancel()
	if err != nil {
		e.state, e.gate = StateBroken, nil
		e.mu.Unlock()
		g.close()
		if nvm != nil {
			nvm.Close()
		}
		return err
	}
	e.vm, e.state = nvm, StateActive
	e.mu.Unlock()
	return nil
}

// Report は verify.sh で環境の復旧を確かめ、確かめられたときだけ原因も確かめる（docs/design.md 5 章）。
// 対応中のときだけ受け付ける。
func (e *Engine) Report(causeIDs []string) (ReportResult, error) {
	var vm *VM
	var inst *ticket.Instance
	ctx, gen, err := e.begin(StateGrading, func() { vm, inst = e.vm, e.inst }, StateActive)
	if err != nil {
		return ReportResult{}, err
	}

	e.collectHistory(ctx, vm, gen)
	vctx, cancel := context.WithTimeout(ctx, e.timeouts.Verify)
	res, verr := vm.RunScript(vctx, Vars(inst), inst.Ticket.Scripts.Verify)
	cancel()

	e.mu.Lock()
	if e.gen != gen {
		e.mu.Unlock()
		return ReportResult{}, fmt.Errorf("session: 採点中に破棄された: %w", context.Canceled)
	}
	e.cancel()
	if errors.Is(verr, ErrStopped) || e.state == StateStopped {
		// 採点で止まったと分かったときも、シェルからの知らせと同じく OnMachineStopped を 1 回だけ渡す。
		// シェルが先に知らせていれば（状態が停止なら）渡さない。後から来るシェルの知らせは、状態が停止なので渡らない
		notify, g, out := e.state == StateGrading, e.gate, e.out
		e.state = StateStopped
		e.mu.Unlock()
		if notify {
			g.pass(out.OnMachineStopped)
		}
		return ReportResult{}, ErrStopped
	}
	var result ReportResult
	var g *gate
	switch {
	case verr != nil || (res.ExitCode != 0 && res.ExitCode != 1):
		// 確かめられなかった。原因も確かめず、回数にも数えない
		e.state = StateActive
		result = ReportResult{Outcome: OutcomeUnverified, Reports: e.reports}
	default:
		e.reports++
		envOK, causeOK := res.ExitCode == 0, inst.CauseOK(causeIDs)
		if envOK && causeOK {
			e.state, e.outcome, e.vm = StateFinished, OutcomeResolved, nil
			g, e.gate = e.gate, nil
			result = ReportResult{Outcome: OutcomeResolved, Reports: e.reports}
		} else {
			e.state = StateActive
			result = ReportResult{Outcome: OutcomeRejected, Reports: e.reports, EnvOK: &envOK, CauseOK: &causeOK}
		}
	}
	finished := e.state == StateFinished
	e.mu.Unlock()
	if finished {
		g.close()
		vm.Close()
	}
	return result, nil
}

// GiveUp は対応を終え、結果を返す。対応中・停止のときだけ受け付ける。
func (e *Engine) GiveUp() (Review, error) {
	e.mu.Lock()
	if !e.in(StateActive, StateStopped) {
		defer e.mu.Unlock()
		return Review{}, fmt.Errorf("%w（今: %s）", ErrState, e.state)
	}
	vm, active, gen := e.vm, e.state == StateActive, e.gen
	e.mu.Unlock()
	if active {
		e.collectHistory(context.Background(), vm, gen)
	}
	e.mu.Lock()
	if e.discarded(gen) || !e.in(StateActive, StateStopped) || e.vm != vm {
		defer e.mu.Unlock()
		return Review{}, fmt.Errorf("%w（今: %s）", ErrState, e.state)
	}
	e.state, e.outcome, e.vm = StateFinished, OutcomeGaveUp, nil
	g := e.gate
	e.gate = nil
	review := e.review()
	e.mu.Unlock()
	g.close()
	vm.Close()
	return review, nil
}

// Review は終了した対応の結果（正解を含む）を返す。終了のときだけ受け付ける。
func (e *Engine) Review() (Review, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.state != StateFinished {
		return Review{}, fmt.Errorf("%w（今: %s）", ErrState, e.state)
	}
	return e.review(), nil
}
