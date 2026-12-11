package session

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// testImage は環境変数 PK_IMAGE の base.img を開く。無ければ build/base.img を開く。
// どちらも無ければ、飛ばさずに失敗させる（docs/design.md 9 章）。
var (
	imageOnce sync.Once
	image     *Image
	imageErr  error
)

func testImage(t *testing.T) *Image {
	t.Helper()
	imageOnce.Do(func() {
		path := os.Getenv("PK_IMAGE")
		if path == "" {
			// scripts/build-image.sh の既定の出力先。テストはパッケージのディレクトリで動く
			path = filepath.Join("..", "..", "build", "base.img")
		}
		image, imageErr = OpenImage(path)
		if imageErr != nil {
			imageErr = fmt.Errorf("%w（scripts/build-image.sh で作るか、環境変数 PK_IMAGE に base.img のパスを渡す）", imageErr)
		}
	})
	if imageErr != nil {
		t.Fatalf("同梱イメージを開けない: %v", imageErr)
	}
	return image
}

// testMemory はテストで使う仮のメモリ上限。値は Phase 5 の TestFlight での実機計測の後に決める（PRD Q-08）。
const testMemory = 256 << 20

func testConfig(t *testing.T) Config {
	return Config{Image: testImage(t), MemoryBytes: testMemory, Hostname: "web-01"}
}

func boot(t *testing.T) *VM {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	v, err := Boot(ctx, testConfig(t))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { v.Close() })
	return v
}

// sh はゲストで sh -c を実行し、標準出力を返す。終了コードが 0 でなければ失敗させる。
func sh(t *testing.T, v *VM, script string) string {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	res, err := v.RunScript(ctx, nil, script)
	if err != nil {
		t.Fatalf("%q: %v", script, err)
	}
	if res.ExitCode != 0 {
		t.Fatalf("%q: 終了コード %d: %s", script, res.ExitCode, res.Output)
	}
	return res.Output
}

// recorder は対話シェルの出力と出来事を記録する。
type recorder struct {
	mu       sync.Mutex
	out      strings.Builder
	restarts int
	stopped  int
	changed  chan struct{}
}

func newRecorder() *recorder { return &recorder{changed: make(chan struct{}, 1)} }

func (r *recorder) notify() {
	select {
	case r.changed <- struct{}{}:
	default:
	}
}

func (r *recorder) OnOutput(p []byte) {
	r.mu.Lock()
	r.out.Write(p)
	r.mu.Unlock()
	r.notify()
}

func (r *recorder) OnShellRestart() {
	r.mu.Lock()
	r.restarts++
	r.mu.Unlock()
	r.notify()
}

func (r *recorder) OnMachineStopped() {
	r.mu.Lock()
	r.stopped++
	r.mu.Unlock()
	r.notify()
}

// waitFor は cond が満たされるまで、出来事を待つ。
func (r *recorder) waitFor(t *testing.T, what string, cond func(out string, restarts, stopped int) bool) {
	t.Helper()
	deadline := time.After(30 * time.Second)
	for {
		r.mu.Lock()
		ok := cond(r.out.String(), r.restarts, r.stopped)
		out := r.out.String()
		r.mu.Unlock()
		if ok {
			return
		}
		select {
		case <-r.changed:
		case <-deadline:
			t.Fatalf("%s を待ったが来なかった。出力:\n%s", what, out)
		}
	}
}

// waitOutput は、出力の位置 from より後に s が出るまで待つ。
func (r *recorder) waitOutput(t *testing.T, from int, s string) {
	t.Helper()
	r.waitFor(t, "出力 "+s, func(out string, _, _ int) bool { return strings.Contains(out[from:], s) })
}

func (r *recorder) len() int {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.out.Len()
}

func startShell(t *testing.T, v *VM) *recorder {
	t.Helper()
	rec := newRecorder()
	if err := v.StartShell(24, 80, rec); err != nil {
		t.Fatal(err)
	}
	// プロンプトにホスト名が出るまで待つ
	rec.waitOutput(t, 0, "web-01")
	return rec
}

func input(t *testing.T, v *VM, s string) {
	t.Helper()
	if err := v.WriteInput([]byte(s)); err != nil {
		t.Fatal(err)
	}
}
