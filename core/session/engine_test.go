package session

import (
	"context"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	linux "github.com/goccy/go-linux"

	"github.com/sumiredc/pocket-kernel/core/ticket"
	"sync"
	"sync/atomic"
)

// testInstance は testdata のチケットを、指定した variant が選ばれる seed で具体化する。
func testInstance(t *testing.T, id, variant string) *ticket.Instance {
	t.Helper()
	tk, err := ticket.Load("testdata/tickets/" + id)
	if err != nil {
		t.Fatal(err)
	}
	for seed := int64(1); seed < 100; seed++ {
		inst, err := tk.Instantiate(seed)
		if err != nil {
			t.Fatal(err)
		}
		if inst.Variant.ID == variant {
			return inst
		}
	}
	t.Fatalf("variant %s が選ばれる seed が無い", variant)
	return nil
}

var testTimeouts = Timeouts{Setup: 30 * time.Second, Verify: 2 * time.Second, History: 5 * time.Second}

func newEngine(t *testing.T) *Engine {
	e := NewEngine(testImage(t), testMemory, testTimeouts)
	t.Cleanup(e.Discard)
	return e
}

// startEngine は TST-1 の variant one で対応を始める。
func startEngine(t *testing.T) (*Engine, *recorder) {
	t.Helper()
	e := newEngine(t)
	rec := newRecorder()
	if err := e.Start(testInstance(t, "TST-1", "one"), 24, 80, rec); err != nil {
		t.Fatal(err)
	}
	rec.waitOutput(t, 0, "test-01")
	return e, rec
}

// setVerify は、次の verify.sh の終了コード（または "sleep"）を決める。
func setVerify(t *testing.T, e *Engine, code string) {
	t.Helper()
	e.mu.Lock()
	vm := e.vm
	e.mu.Unlock()
	sh(t, vm, "echo "+code+" > /tmp/pk-verify")
}

func wantState(t *testing.T, e *Engine, want State) {
	t.Helper()
	if got := e.State(); got != want {
		t.Fatalf("状態 = %s、%s のはず", got, want)
	}
}

// TestReportOutcomes は、設計 5 章の表の 4 行を確かめる。
func TestReportOutcomes(t *testing.T) {
	t.Parallel()
	e, _ := startEngine(t)

	// 終了コード 1: 未復旧の差し戻し。原因が合っていても差し戻す
	setVerify(t, e, "1")
	r, err := e.Report([]string{"a"})
	if err != nil {
		t.Fatal(err)
	}
	if r.Outcome != OutcomeRejected || r.Reports != 1 || r.EnvOK == nil || *r.EnvOK || !*r.CauseOK {
		t.Fatalf("未復旧: %+v", r)
	}

	// 終了コード 0 で原因違い: 差し戻し
	setVerify(t, e, "0")
	r, _ = e.Report([]string{"a", "b"})
	if r.Outcome != OutcomeRejected || r.Reports != 2 || !*r.EnvOK || *r.CauseOK {
		t.Fatalf("原因違い: %+v", r)
	}

	// 1 でも 0 でもない終了コードと、時間切れ: 確かめられない。回数に数えず、正否も返さない
	for _, code := range []string{"7", "sleep"} {
		setVerify(t, e, code)
		r, err = e.Report([]string{"a"})
		if err != nil {
			t.Fatal(err)
		}
		if r.Outcome != OutcomeUnverified || r.Reports != 2 || r.EnvOK != nil || r.CauseOK != nil {
			t.Fatalf("verify %s: %+v", code, r)
		}
		// VM は残り、対応中に戻る
		wantState(t, e, StateActive)
		sh(t, e.vm, "true")
	}

	// 終了コード 0 で原因が合う: 解決して終了。VM は閉じる
	setVerify(t, e, "0")
	e.mu.Lock()
	vm := e.vm
	e.mu.Unlock()
	r, _ = e.Report([]string{"a"})
	if r.Outcome != OutcomeResolved || r.Reports != 3 || r.EnvOK != nil {
		t.Fatalf("解決: %+v", r)
	}
	wantState(t, e, StateFinished)
	if !vm.isClosed() {
		t.Fatal("解決した後も VM が閉じていない")
	}
	review, err := e.Review()
	if err != nil {
		t.Fatal(err)
	}
	if review.Outcome != OutcomeResolved || review.Reports != 3 || review.Explanation != "解説 one" || review.Steps != "手順 one" ||
		len(review.Correct) != 1 || review.Correct[0].ID != "a" {
		t.Fatalf("Review: %+v", review)
	}
}

// TestReportMultipleCauses は、正解が 2 つの variant で、すべてを選んだときだけ原因が合うことを確かめる。
func TestReportMultipleCauses(t *testing.T) {
	t.Parallel()
	e := newEngine(t)
	if err := e.Start(testInstance(t, "TST-1", "two"), 24, 80, newRecorder()); err != nil {
		t.Fatal(err)
	}
	setVerify(t, e, "0")
	for _, ids := range [][]string{{"a"}, {"b"}, {"a", "b", "c"}} {
		r, _ := e.Report(ids)
		if r.Outcome != OutcomeRejected || *r.CauseOK {
			t.Fatalf("%v: %+v", ids, r)
		}
	}
	if r, _ := e.Report([]string{"b", "a"}); r.Outcome != OutcomeResolved {
		t.Fatalf("[b a]: %+v", r)
	}
}

func TestStartFailsWhenSetupFails(t *testing.T) {
	t.Parallel()
	e := newEngine(t)
	err := e.Start(testInstance(t, "TST-2", "one"), 24, 80, newRecorder())
	if err == nil || !strings.Contains(err.Error(), "setup.sh") {
		t.Fatalf("setup.sh の失敗が Start のエラーにならない: %v", err)
	}
	wantState(t, e, StateIdle)
	if e.vm != nil {
		t.Fatal("VM が残っている")
	}
	// 空きに戻ったので、次の Start を受け付ける
	if err := e.Start(testInstance(t, "TST-1", "one"), 24, 80, newRecorder()); err != nil {
		t.Fatal(err)
	}
}

func TestDiscardWhileStarting(t *testing.T) {
	t.Parallel()
	e := newEngine(t)
	inst := testInstance(t, "TST-1", "one")
	slow := *inst.Ticket
	slow.Scripts.Setup = "sleep 30"
	inst.Ticket = &slow
	done := make(chan error)
	go func() { done <- e.Start(inst, 24, 80, newRecorder()) }()
	waitState(t, e, StateStarting)
	e.Discard()
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("取り消された Start のエラー = %v", err)
		}
	case <-time.After(20 * time.Second):
		t.Fatal("Discard しても Start が戻らない")
	}
	wantState(t, e, StateIdle)
}

func waitState(t *testing.T, e *Engine, want State) {
	t.Helper()
	for i := 0; i < 400; i++ {
		if e.State() == want {
			return
		}
		time.Sleep(25 * time.Millisecond)
	}
	t.Fatalf("状態が %s にならない（今: %s）", want, e.State())
}

// stopEngine は対話シェルで poweroff -f をして、停止にする。
func stopEngine(t *testing.T, e *Engine, rec *recorder) {
	t.Helper()
	if err := e.WriteInput([]byte("poweroff -f\r")); err != nil {
		t.Fatal(err)
	}
	rec.waitFor(t, "VM の停止", func(_ string, _, stopped int) bool { return stopped == 1 })
	wantState(t, e, StateStopped)
}

func TestStoppedThenReset(t *testing.T) {
	t.Parallel()
	e, rec := startEngine(t)
	stopEngine(t, e, rec)
	if err := e.Reset(); err != nil {
		t.Fatal(err)
	}
	wantState(t, e, StateActive)
	from := rec.len()
	if err := e.WriteInput([]byte("echo back-$((2+3))\r")); err != nil {
		t.Fatal(err)
	}
	rec.waitOutput(t, from, "back-5")
}

func TestStoppedThenGiveUp(t *testing.T) {
	t.Parallel()
	e, rec := startEngine(t)
	stopEngine(t, e, rec)
	r, err := e.GiveUp()
	if err != nil {
		t.Fatal(err)
	}
	if r.Outcome != OutcomeGaveUp {
		t.Fatalf("GiveUp: %+v", r)
	}
	wantState(t, e, StateFinished)
}

func TestRestoreFailureBreaks(t *testing.T) {
	t.Parallel()
	e, _ := startEngine(t)
	e.restored = func(*linux.Snapshot, Config) (*VM, error) { return nil, errors.New("復元の失敗") }
	if err := e.Reset(); err == nil {
		t.Fatal("復元に失敗しても Reset がエラーを返さない")
	}
	wantState(t, e, StateBroken)
}

// TestRestoreFailureWithOtherImage は、スナップショットと違うメモリ上限で復元すると go-linux が断り、
// それが「壊れた」になることを、差し替えなしで確かめる。
func TestRestoreFailureWithOtherMemory(t *testing.T) {
	t.Parallel()
	e, _ := startEngine(t)
	e.mu.Lock()
	e.memory = testMemory * 2
	e.mu.Unlock()
	if err := e.Reset(); err == nil {
		t.Fatal("メモリ上限の違う復元で Reset がエラーを返さない")
	}
	wantState(t, e, StateBroken)
}

func TestOpenHintInOrder(t *testing.T) {
	t.Parallel()
	e, _ := startEngine(t)
	for i := 1; i <= 3; i++ {
		v, err := e.OpenHint()
		if err != nil {
			t.Fatal(err)
		}
		want := []string{"ヒント 1", "ヒント 2", "ヒント 3"}[:i]
		if !slices.Equal(v.Hints, want) || v.HintTotal != 3 {
			t.Fatalf("%d 回目: %+v", i, v)
		}
	}
	v, err := e.OpenHint()
	if !errors.Is(err, ErrNoMoreHints) || len(v.Hints) != 3 {
		t.Fatalf("最後の段階の後: %v %+v", err, v)
	}
}

func TestReviewHistoryWithResetMark(t *testing.T) {
	t.Parallel()
	e, rec := startEngine(t)
	typeLine := func(s string) {
		from := rec.len()
		if err := e.WriteInput([]byte(s + "\r")); err != nil {
			t.Fatal(err)
		}
		rec.waitOutput(t, from, "test-01")
	}
	typeLine("echo before-reset")
	if err := e.Reset(); err != nil {
		t.Fatal(err)
	}
	rec.waitOutput(t, rec.len(), "test-01")
	typeLine("echo after-reset")
	if _, err := e.OpenHint(); err != nil {
		t.Fatal(err)
	}
	r, err := e.GiveUp()
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"echo before-reset", ResetMark, "echo after-reset"}
	if !slices.Equal(r.History, want) {
		t.Fatalf("履歴 = %q、want %q", r.History, want)
	}
	if r.HintsOpened != 1 || r.Explanation == "" || len(r.Correct) == 0 {
		t.Fatalf("Review: %+v", r)
	}
	if again, err := e.Review(); err != nil || !slices.Equal(again.History, want) {
		t.Fatalf("終了後の Review: %v %+v", err, again)
	}
}

// TestDiscardWhileRestoring は、復元中の Discard が復元を取り消して空きに戻り、
// 古い Reset が空きの Engine に何も書き込まないことを確かめる。
func TestDiscardWhileRestoring(t *testing.T) {
	t.Parallel()
	for i := 0; i < 5; i++ {
		e, _ := startEngine(t)
		release := make(chan struct{})
		e.restored = func(s *linux.Snapshot, c Config) (*VM, error) {
			<-release
			return Restore(s, c)
		}
		done := make(chan error)
		go func() { done <- e.Reset() }()
		waitState(t, e, StateRestoring)
		e.Discard()
		close(release)
		if err := <-done; !errors.Is(err, context.Canceled) {
			t.Fatalf("取り消された Reset のエラー = %v", err)
		}
		wantState(t, e, StateIdle)
		e.mu.Lock()
		leftover := e.vm != nil || e.inst != nil || len(e.history) != 0
		e.mu.Unlock()
		if leftover {
			t.Fatal("空きの Engine に古い対応の情報が残った")
		}
	}
}

// TestDiscardWhileCollectingHistoryForReset は、リセットの前の履歴の回収の間に Discard されても、
// Reset が古い対応の情報を使わずに戻ることを確かめる。
func TestDiscardWhileCollectingHistoryForReset(t *testing.T) {
	t.Parallel()
	e, _ := startEngine(t)
	collecting, release := make(chan struct{}), make(chan struct{})
	e.collect = func(ctx context.Context, vm *VM) ([]string, error) {
		close(collecting)
		<-release
		return []string{"echo stale"}, nil
	}
	done := make(chan error)
	go func() { done <- e.Reset() }()
	<-collecting
	e.Discard()
	close(release)
	if err := <-done; !errors.Is(err, context.Canceled) {
		t.Fatalf("取り消された Reset のエラー = %v", err)
	}
	wantState(t, e, StateIdle)
	e.mu.Lock()
	leftover := e.vm != nil || e.inst != nil || len(e.history) != 0
	e.mu.Unlock()
	if leftover {
		t.Fatal("空きの Engine に古い対応の情報が残った")
	}
}

// blockingOutput は、hold が閉じられるまで最初の出力の受け取りで止まる Output。
// 受け取りの途中かどうかと、終わった後に呼ばれたかを記録する。
type blockingOutput struct {
	entered chan struct{} // 止まったら閉じる
	hold    chan struct{}
	once    sync.Once
	inside  atomic.Int32
	after   atomic.Bool // ended が立った後に呼ばれた
	ended   atomic.Bool
}

func newBlockingOutput() *blockingOutput {
	return &blockingOutput{entered: make(chan struct{}), hold: make(chan struct{})}
}

func (b *blockingOutput) call() {
	if b.ended.Load() {
		b.after.Store(true)
	}
	b.inside.Add(1)
	defer b.inside.Add(-1)
	b.once.Do(func() {
		close(b.entered)
		<-b.hold
	})
}

func (b *blockingOutput) OnOutput([]byte)   { b.call() }
func (b *blockingOutput) OnShellRestart()   { b.call() }
func (b *blockingOutput) OnMachineStopped() { b.call() }

// TestNoOutputAfterDiscardOrReset は、出力を渡している最中に Discard・Reset しても、
// 渡し中の出力が終わるまで戻らず、Discard から戻った後は Output が呼ばれないことを確かめる。
func TestNoOutputAfterDiscardOrReset(t *testing.T) {
	t.Parallel()
	for name, op := range map[string]func(*Engine) error{
		"Discard": func(e *Engine) error { e.Discard(); return nil },
		"Reset":   func(e *Engine) error { return e.Reset() },
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			e := newEngine(t)
			b := newBlockingOutput()
			if err := e.Start(testInstance(t, "TST-1", "one"), 24, 80, b); err != nil {
				t.Fatal(err)
			}
			<-b.entered // 最初の出力（プロンプト）の受け取りで止まっている
			done := make(chan error)
			go func() { done <- op(e) }()
			select {
			case <-done:
				t.Fatalf("%s が、渡し中の出力を待たずに戻った", name)
			case <-time.After(300 * time.Millisecond):
			}
			close(b.hold)
			if err := <-done; err != nil {
				t.Fatal(err)
			}
			if n := b.inside.Load(); n != 0 && name == "Discard" {
				t.Fatalf("Discard から戻った後も、出力を受け取っている（%d 件）", n)
			}
			if name == "Discard" {
				b.ended.Store(true)
				time.Sleep(500 * time.Millisecond)
				if b.after.Load() {
					t.Fatal("Discard から戻った後に Output が呼ばれた")
				}
			}
			e.Discard()
		})
	}
}

func gateOf(e *Engine) *gate {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.gate
}

func isClosed(g *gate) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	return g.closed
}

// TestGateClosedWhenShellDropped は、シェルを捨てるどの操作でも、そのシェルの口が閉じていることを確かめる。
// 口が閉じていれば、その後は出来事が渡らない（TestGateCloseWaitsForPass）。
func TestGateClosedWhenShellDropped(t *testing.T) {
	t.Parallel()
	cases := map[string]struct {
		state State
		op    func(t *testing.T, e *Engine)
	}{
		"起動中に Discard": {StateStarting, func(t *testing.T, e *Engine) { e.Discard() }},
		"復元中に Discard": {StateRestoring, func(t *testing.T, e *Engine) { e.Discard() }},
		"対応中に Discard": {StateActive, func(t *testing.T, e *Engine) { e.Discard() }},
		"GiveUp": {StateActive, func(t *testing.T, e *Engine) {
			if _, err := e.GiveUp(); err != nil {
				t.Fatal(err)
			}
		}},
		"解決した Report": {StateActive, func(t *testing.T, e *Engine) {
			setVerify(t, e, "0")
			if r, err := e.Report([]string{"a"}); err != nil || r.Outcome != OutcomeResolved {
				t.Fatalf("Report = %+v, %v", r, err)
			}
		}},
		"Reset（前のシェルの口）": {StateActive, func(t *testing.T, e *Engine) {
			if err := e.Reset(); err != nil {
				t.Fatal(err)
			}
		}},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			e := engineIn(t, c.state)
			g := gateOf(e)
			if g == nil {
				t.Fatal("口が無い")
			}
			c.op(t, e)
			if !isClosed(g) {
				t.Fatal("捨てたシェルの口が開いたまま")
			}
			if ng := gateOf(e); ng != nil && isClosed(ng) {
				t.Fatal("今のシェルの口が閉じている")
			}
			e.Discard()
		})
	}
}

// TestStopFoundByReportNotifiesOnce は、採点の途中で VM が止まったとき、
// Report が ErrStopped を返し、OnMachineStopped がちょうど 1 回届くことを確かめる。
func TestStopFoundByReportNotifiesOnce(t *testing.T) {
	t.Parallel()
	for i := 0; i < 3; i++ {
		e, rec := startEngine(t)
		setVerify(t, e, "sleep")
		e.mu.Lock()
		vm := e.vm
		e.mu.Unlock()
		done := make(chan error)
		go func() { _, err := e.Report([]string{"a"}); done <- err }()
		waitState(t, e, StateGrading)
		go vm.RunScript(context.Background(), nil, "poweroff -f")
		if err := <-done; !errors.Is(err, ErrStopped) {
			t.Fatalf("Report のエラー = %v", err)
		}
		rec.waitFor(t, "OnMachineStopped", func(_ string, _, stopped int) bool { return stopped >= 1 })
		time.Sleep(time.Second) // シェルの側の知らせが遅れて来ないか待つ
		rec.mu.Lock()
		n := rec.stopped
		rec.mu.Unlock()
		if n != 1 {
			t.Fatalf("OnMachineStopped が %d 回届いた", n)
		}
		e.Discard()
	}
}
