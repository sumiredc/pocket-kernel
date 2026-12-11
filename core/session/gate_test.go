package session

import (
	"testing"
	"time"
)

// TestGateCloseWaitsForPass は、close が渡し中の出来事の終わりを待ち、閉じた後は何も渡さないことを確かめる。
func TestGateCloseWaitsForPass(t *testing.T) {
	g := &gate{}
	entered, hold, passed := make(chan struct{}), make(chan struct{}), make(chan struct{})
	go g.pass(func() {
		close(entered)
		<-hold
		close(passed)
	})
	<-entered
	closed := make(chan struct{})
	go func() { g.close(); close(closed) }()
	select {
	case <-closed:
		t.Fatal("close が、渡し中の出来事を待たずに戻った")
	case <-time.After(200 * time.Millisecond):
	}
	close(hold)
	<-closed
	select {
	case <-passed:
	default:
		t.Fatal("close から戻った時点で、渡し中の出来事が終わっていない")
	}
	g.pass(func() { t.Fatal("閉じた後に渡した") })
}
