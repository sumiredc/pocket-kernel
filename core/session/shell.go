package session

import (
	"context"
	"errors"
	"io"
	"sync"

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

	mu         sync.Mutex
	rows, cols int
	cmd        *linux.Cmd
	stdin      *io.PipeWriter
}

// ErrNoShell は、対話シェルを起動していないことを表す。
var ErrNoShell = errors.New("session: 対話シェルが動いていない")

// StartShell は対話シェルを Terminal 付きで起動する。スナップショットを取った後に呼ぶ（docs/design.md 4 章）。
func (v *VM) StartShell(rows, cols int, out Output) error {
	v.mu.Lock()
	defer v.mu.Unlock()
	if v.closed {
		return ErrStopped
	}
	if v.shell != nil {
		return errors.New("session: 対話シェルはもう起動している")
	}
	ctx, cancel := context.WithCancel(context.Background())
	sh := &shell{vm: v, out: out, ctx: ctx, cancel: cancel, done: make(chan struct{}), rows: rows, cols: cols}
	v.shell = sh
	go sh.loop()
	return nil
}

// WriteInput はターミナルへの入力を対話シェルに渡す。
func (v *VM) WriteInput(data []byte) error {
	sh := v.currentShell()
	if sh == nil {
		return ErrNoShell
	}
	sh.mu.Lock()
	w := sh.stdin
	sh.mu.Unlock()
	if w == nil {
		return ErrNoShell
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

func (sh *shell) loop() {
	defer close(sh.done)
	for first := true; ; first = false {
		if !first {
			if sh.ctx.Err() != nil {
				return
			}
			if sh.vm.Stopped(sh.ctx) {
				if sh.ctx.Err() == nil {
					sh.out.OnMachineStopped()
				}
				return
			}
			sh.out.OnShellRestart()
		}
		sh.runOnce()
	}
}

// runOnce は対話シェルを 1 つ起動し、終わるまで待つ。
func (sh *shell) runOnce() {
	r, w := io.Pipe()
	sh.mu.Lock()
	cmd := sh.vm.machine.Command("bash", "--rcfile", historyDir+"/bashrc", "-i")
	cmd.Terminal = &linux.Terminal{Rows: sh.rows, Cols: sh.cols}
	cmd.Stdin = r
	cmd.Stdout = outputWriter{sh.out}
	sh.cmd, sh.stdin = cmd, w
	sh.mu.Unlock()

	_ = cmd.Run(sh.ctx)

	sh.mu.Lock()
	sh.cmd, sh.stdin = nil, nil
	sh.mu.Unlock()
	w.Close()
	r.Close()
}
