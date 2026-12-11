package session

import (
	"errors"
	"slices"
	"testing"
	"time"

	linux "github.com/goccy/go-linux"
)

// engineIn は、Engine を指定した状態にして返す。
func engineIn(t *testing.T, s State) *Engine {
	t.Helper()
	switch s {
	case StateIdle:
		return newEngine(t)
	case StateStarting:
		e := newEngine(t)
		inst := testInstance(t, "TST-1", "one")
		slow := *inst.Ticket
		slow.Scripts.Setup = "sleep 60"
		inst.Ticket = &slow
		go e.Start(inst, 24, 80, newRecorder())
		waitState(t, e, StateStarting)
		return e
	case StateRestoring:
		e, _ := startEngine(t)
		release := make(chan struct{})
		t.Cleanup(func() { close(release) })
		e.restored = func(*linux.Snapshot, Config) (*VM, error) {
			<-release
			return nil, errors.New("取り消された復元")
		}
		go e.Reset()
		waitState(t, e, StateRestoring)
		return e
	case StateActive:
		e, _ := startEngine(t)
		return e
	case StateGrading:
		e := NewEngine(testImage(t), testMemory, Timeouts{Setup: 30 * time.Second, Verify: 20 * time.Second, History: 5 * time.Second})
		t.Cleanup(e.Discard)
		if err := e.Start(testInstance(t, "TST-1", "one"), 24, 80, newRecorder()); err != nil {
			t.Fatal(err)
		}
		setVerify(t, e, "sleep")
		go e.Report([]string{"a"})
		waitState(t, e, StateGrading)
		return e
	case StateStopped:
		e, rec := startEngine(t)
		stopEngine(t, e, rec)
		return e
	case StateBroken:
		e, _ := startEngine(t)
		e.restored = func(*linux.Snapshot, Config) (*VM, error) { return nil, errors.New("復元の失敗") }
		e.Reset()
		wantState(t, e, StateBroken)
		return e
	case StateFinished:
		e, _ := startEngine(t)
		if _, err := e.GiveUp(); err != nil {
			t.Fatal(err)
		}
		return e
	}
	t.Fatalf("状態 %s は作れない", s)
	return nil
}

// TestOperationsRejectedByState は、設計 4 章の「操作と受け付ける状態」の表で、
// 受け付けない状態での呼び出しが「それ以外の状態で呼ばれたら」の列どおりになることを確かめる。
// 受け付けない呼び出しは、状態を変えない。
func TestOperationsRejectedByState(t *testing.T) {
	type op struct {
		name     string
		accepted []State
		// noop は、受け付けない状態でエラーを返さず何もしない操作
		noop bool
		call func(t *testing.T, e *Engine) error
	}
	ops := []op{
		{"Start", []State{StateIdle}, false, func(t *testing.T, e *Engine) error {
			return e.Start(testInstance(t, "TST-1", "one"), 24, 80, newRecorder())
		}},
		{"Report", []State{StateActive}, false, func(t *testing.T, e *Engine) error { _, err := e.Report([]string{"a"}); return err }},
		{"Reset", []State{StateActive, StateStopped}, false, func(t *testing.T, e *Engine) error { return e.Reset() }},
		{"GiveUp", []State{StateActive, StateStopped}, false, func(t *testing.T, e *Engine) error { _, err := e.GiveUp(); return err }},
		{"OpenHint", []State{StateActive, StateGrading, StateStopped}, false, func(t *testing.T, e *Engine) error { _, err := e.OpenHint(); return err }},
		{"WriteInput", []State{StateActive, StateGrading}, true, func(t *testing.T, e *Engine) error { return e.WriteInput([]byte("x")) }},
		{"Resize", []State{StateActive, StateGrading}, true, func(t *testing.T, e *Engine) error { return e.Resize(30, 100) }},
		{"View", []State{StateStarting, StateActive, StateGrading, StateRestoring, StateStopped, StateBroken, StateFinished}, false, func(t *testing.T, e *Engine) error { _, err := e.View(); return err }},
		{"Review", []State{StateFinished}, false, func(t *testing.T, e *Engine) error { _, err := e.Review(); return err }},
	}
	states := []State{StateIdle, StateStarting, StateActive, StateGrading, StateRestoring, StateStopped, StateBroken, StateFinished}
	for _, s := range states {
		t.Run(string(s), func(t *testing.T) {
			t.Parallel()
			e := engineIn(t, s)
			for _, o := range ops {
				if slices.Contains(o.accepted, s) {
					continue
				}
				err := o.call(t, e)
				switch {
				case o.noop && err != nil:
					t.Errorf("%s: 何もしないはずがエラー: %v", o.name, err)
				case !o.noop && !errors.Is(err, ErrState):
					t.Errorf("%s: ErrState のはずが %v", o.name, err)
				}
				if got := e.State(); got != s {
					t.Fatalf("%s の後に状態が %s に変わった", o.name, got)
				}
			}
			// Discard はどの状態でも受け付け、空きに戻る
			e.Discard()
			wantState(t, e, StateIdle)
		})
	}
}

// TestDiscardWhileGrading は、採点中の Discard が採点を取り消して空きに戻ることを確かめる。
func TestDiscardWhileGrading(t *testing.T) {
	t.Parallel()
	e := engineIn(t, StateGrading)
	done := make(chan struct{})
	go func() {
		defer close(done)
		e.Discard()
	}()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		t.Fatal("採点中の Discard が戻らない")
	}
	wantState(t, e, StateIdle)
}
