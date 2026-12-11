package session

import (
	"context"
	"errors"
	"io"
	"sync"
	"time"

	linux "github.com/goccy/go-linux"
)

// Output は対話シェルの出力と出来事を受け取る。go-linux の goroutine から呼ばれる。
// mobile の TerminalOutput（docs/design.md 3 章）と同じ形にしてある。
type Output interface {
	OnOutput(data []byte)
	OnShellRestart()   // シェルが終了し、新しいシェルを起動した
	OnMachineStopped() // VM が止まった
}

// shell は対話シェルを動かし続ける。シェルが終わったら、VM が動いている限り新しいシェルを起動する。
type shell struct {
	vm     *VM
	out    Output
	ctx    context.Context
	cancel context.CancelFunc
	done   chan struct{}
	ready  chan struct{} // 最初のシェルが起動した（または起動に失敗した）
	once   sync.Once

	mu         sync.Mutex
	rows, cols int
	cmd        *linux.Cmd
	stdin      *io.PipeWriter
	stopped    bool // 止まったと知らせ、再起動をやめた
}

// ErrNoShell は、対話シェルを起動していない、または起動し直している間であることを表す。
var ErrNoShell = errors.New("session: 対話シェルが動いていない")

// StartShell は対話シェルを Terminal 付きで起動する。スナップショットを取った後に呼ぶ（docs/design.md 4 章）。
// 最初のシェルが入力を受け付けられるようになってから戻る。
func (v *VM) StartShell(rows, cols int, out Output) error {
	v.mu.Lock()
	if v.closed {
		v.mu.Unlock()
		return ErrStopped
	}
	if v.shell != nil {
		v.mu.Unlock()
		return errors.New("session: 対話シェルはもう起動している")
	}
	ctx, cancel := context.WithCancel(context.Background())
	sh := &shell{vm: v, out: out, ctx: ctx, cancel: cancel, done: make(chan struct{}), ready: make(chan struct{}), rows: rows, cols: cols}
	v.shell = sh
	v.mu.Unlock()
	go sh.loop()
	select {
	case <-sh.ready:
	case <-sh.done:
	}
	return nil
}

// WriteInput はターミナルへの入力を対話シェルに渡す。
func (v *VM) WriteInput(data []byte) error {
	sh := v.currentShell()
	if sh == nil {
		return ErrNoShell
	}
	sh.mu.Lock()
	w, stopped := sh.stdin, sh.stopped
	sh.mu.Unlock()
	if stopped || v.isClosed() {
		return ErrStopped
	}
	if w == nil {
		return ErrNoShell // シェルを起動し直している間
	}
	_, err := w.Write(data)
	return err
}

// Resize はターミナルの大きさを変える。次に起動するシェルも、この大きさで起動する。
func (v *VM) Resize(rows, cols int) error {
	sh := v.currentShell()
	if sh == nil {
		return ErrNoShell
	}
	sh.mu.Lock()
	defer sh.mu.Unlock()
	sh.rows, sh.cols = rows, cols
	if sh.cmd == nil {
		return nil
	}
	return sh.cmd.Resize(rows, cols)
}

func (v *VM) currentShell() *shell {
	v.mu.Lock()
	defer v.mu.Unlock()
	return v.shell
}

func (sh *shell) stop() { sh.cancel() }

type outputWriter struct{ out Output }

func (w outputWriter) Write(p []byte) (int, error) {
	w.out.OnOutput(append([]byte(nil), p...))
	return len(p), nil
}

// シェルを起動できない状態（利用者が bash を消した、など）で再起動を繰り返さないための決まり。
// 起動してすぐ終わることが続いたら、ターミナルを使えない状態として「止まった」と知らせ、リセットを促す。
const (
	quickExit      = time.Second            // これより早く終わったシェルは、すぐ終わったとみなす
	maxQuickExits  = 3                      // すぐ終わることがこの回数続いたら、再起動をやめる
	restartBackoff = 200 * time.Millisecond // すぐ終わったときに、次の起動まで待つ時間
)

func (sh *shell) loop() {
	defer close(sh.done)
	quick := 0
	for first := true; ; first = false {
		if !first {
			if sh.ctx.Err() != nil {
				return
			}
			if quick >= maxQuickExits || sh.vm.Stopped(sh.ctx) {
				sh.markStopped()
				return
			}
			if quick > 0 {
				select {
				case <-time.After(restartBackoff):
				case <-sh.ctx.Done():
					return
				}
			}
			sh.out.OnShellRestart()
		}
		start := time.Now()
		sh.runOnce()
		if time.Since(start) < quickExit {
			quick++
		} else {
			quick = 0
		}
	}
}

// markStopped は、VM を閉じる途中でなければ、止まったことを知らせる。
func (sh *shell) markStopped() {
	sh.mu.Lock()
	sh.stopped = true
	sh.mu.Unlock()
	if sh.ctx.Err() == nil {
		sh.out.OnMachineStopped()
	}
}

// runOnce は対話シェルを 1 つ起動し、終わるまで待つ。
// 起動してから cmd を公開するので、Resize が起動前の Cmd に触れることは無い。
func (sh *shell) runOnce() {
	r, w := io.Pipe()
	defer r.Close()
	defer w.Close()
	sh.mu.Lock()
	cmd := sh.vm.machine.Command("bash", "--rcfile", historyDir+"/bashrc", "-i")
	cmd.Terminal = &linux.Terminal{Rows: sh.rows, Cols: sh.cols}
	sh.mu.Unlock()
	cmd.Stdin = r
	cmd.Stdout = outputWriter{sh.out}
	defer sh.once.Do(func() { close(sh.ready) })
	if err := cmd.Start(sh.ctx); err != nil {
		return
	}
	sh.mu.Lock()
	sh.cmd, sh.stdin = cmd, w
	// 起動するまでの間に変わった大きさを伝える
	if sh.rows != cmd.Terminal.Rows || sh.cols != cmd.Terminal.Cols {
		_ = cmd.Resize(sh.rows, sh.cols)
	}
	sh.mu.Unlock()
	sh.once.Do(func() { close(sh.ready) })

	_ = cmd.Wait()

	sh.mu.Lock()
	sh.cmd, sh.stdin = nil, nil
	sh.mu.Unlock()
}
