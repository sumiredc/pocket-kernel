// Package probe は PRD Q-01 の検証で、go-linux の起動・Exec・スナップショット・
// PTY・メモリを実測する。macOS のコマンドと iOS アプリの両方から呼ぶ。
// アプリは VM を同時に 1 台しか動かさない（PRD 3 章）ので、計測でも 2 台目を作る前に必ず前の VM を閉じる。
package probe

import (
	"context"
	"fmt"
	"io"
	"os"
	"runtime"
	"sort"
	"strings"
	"syscall"
	"time"

	linux "github.com/goccy/go-linux"
	"github.com/goccy/go-linux/oci"
)

// Options は計測の条件。
type Options struct {
	ImagePath   string // oci.Image.WriteTo で書いたイメージファイル
	Repeat      int    // 起動・復元を繰り返す回数
	GuestMemory uint64 // ゲストの RAM（バイト）
}

type failure struct{ err error }

type run struct {
	w   io.Writer
	ctx context.Context
}

func (r *run) printf(format string, args ...any) { fmt.Fprintf(r.w, format, args...) }

func (r *run) must(err error, what string) {
	if err != nil {
		panic(failure{fmt.Errorf("%s: %w", what, err)})
	}
}

func (r *run) exec(vm *linux.Machine, script string) linux.Result {
	res, err := vm.Exec(r.ctx, "sh", "-c", script)
	r.must(err, "exec "+script)
	return res
}

func (r *run) stats(name string, ds []time.Duration) {
	sort.Slice(ds, func(i, j int) bool { return ds[i] < ds[j] })
	var sum time.Duration
	for _, d := range ds {
		sum += d
	}
	q := func(d time.Duration) time.Duration { return d.Round(10 * time.Microsecond) }
	r.printf("%-26s n=%d min=%v med=%v max=%v\n", name, len(ds), q(ds[0]), q(ds[len(ds)/2]), q(ds[len(ds)-1]))
}

func (r *run) mem(label string) {
	var ru syscall.Rusage
	syscall.Getrusage(syscall.RUSAGE_SELF, &ru)
	var m runtime.MemStats
	runtime.ReadMemStats(&m)
	// darwin と ios の Maxrss はバイト単位
	r.printf("mem %-22s maxRSS=%4.0fMB heap=%4.0fMB goSys=%4.0fMB\n", label,
		float64(ru.Maxrss)/(1<<20), float64(m.HeapInuse)/(1<<20), float64(m.Sys)/(1<<20))
}

// 「Nginx が応答しない」相当の故障（PRD のモックと同じ内容）
const setupScript = `
set -e
mkdir -p /run/nginx /var/www/app /var/log/nginx
echo '<h1>app is running</h1>' > /var/www/app/index.html
cat > /etc/nginx/http.d/default.conf <<'CONF'
server {
    listen 8080
    server_name _;
    root /var/www/app;
}
CONF
i=0; while [ $i -lt 3000 ]; do echo "2026/12/10 09:$((i%60)):00 [notice] 1#1: ok line $i"; i=$((i+1)); done > /var/log/nginx/error.log
echo '2026/12/10 09:30:08 [emerg] 2304#2304: invalid parameter "server_name" in /etc/nginx/http.d/default.conf:3' >> /var/log/nginx/error.log
(sleep 3600 &) ; (sleep 3600 &)
`

const verifyScript = `curl -s -o /dev/null -w '%{http_code}' localhost:8080; true`

const fixScript = `sed -i 's/listen 8080$/listen 8080;/' /etc/nginx/http.d/default.conf && nginx && sleep 0.3`

// Run は計測を行い、結果を w に書く。
func Run(w io.Writer, opt Options) (err error) {
	r := &run{w: w, ctx: context.Background()}
	defer func() {
		if p := recover(); p != nil {
			f, ok := p.(failure)
			if !ok {
				panic(p)
			}
			r.printf("FAIL %v\n", f.err)
			err = f.err
		}
	}()
	if opt.Repeat <= 0 {
		opt.Repeat = 5
	}
	if opt.GuestMemory == 0 {
		opt.GuestMemory = 128 << 20
	}
	r.printf("host=%s/%s go=%s guestMem=%dMB\n", runtime.GOOS, runtime.GOARCH, runtime.Version(), opt.GuestMemory>>20)
	r.mem("start")

	// ベースシステム（イメージ無し）
	var ds []time.Duration
	for i := 0; i < opt.Repeat; i++ {
		t := time.Now()
		vm, err := linux.New(linux.Config{Limits: linux.Limits{MemoryBytes: opt.GuestMemory}})
		r.must(err, "New base")
		_, err = vm.Exec(r.ctx, "true")
		r.must(err, "Exec base")
		ds = append(ds, time.Since(t))
		vm.Close()
	}
	r.stats("base New→Exec", ds)

	// イメージ。ファイルを ReaderAt として渡し、//go:embed と同じくヒープに読み込まない
	f, err := os.Open(opt.ImagePath)
	r.must(err, "open image")
	defer f.Close()
	t := time.Now()
	image, err := oci.Read(f)
	r.must(err, "oci.Read")
	r.printf("oci.Read %v size=%.1fMB\n", time.Since(t).Round(time.Microsecond), float64(image.Size())/(1<<20))
	cfg := linux.Config{Image: image, Limits: linux.Limits{MemoryBytes: opt.GuestMemory}}

	ds = nil
	for i := 0; i < opt.Repeat; i++ {
		t := time.Now()
		vm, err := linux.New(cfg)
		r.must(err, "New image")
		_, err = vm.Exec(r.ctx, "true")
		r.must(err, "Exec image")
		ds = append(ds, time.Since(t))
		vm.Close()
	}
	r.stats("image New→Exec", ds)
	runtime.GC()
	r.mem("after boots")

	// 1 件分の流れ
	vm, err := linux.New(cfg)
	r.must(err, "New")
	defer func() { vm.Close() }()
	tools := "ps pstree lsof strace ss ip curl dig nc ping nginx python3 bash grep awk sed gzip zgrep top kill df vi"
	res := r.exec(vm, "for t in "+tools+"; do command -v $t >/dev/null || echo MISSING:$t; done; cat /etc/alpine-release")
	r.printf("tools: %q\n", strings.TrimSpace(res.Stdout))

	ds = nil
	for i := 0; i < 20; i++ {
		t := time.Now()
		r.exec(vm, "true")
		ds = append(ds, time.Since(t))
	}
	r.stats("Exec sh -c true", ds)
	for _, c := range []string{"ps aux", "ss -ltnp", "nginx -t", "python3 -c 'print(1)'"} {
		t := time.Now()
		res := r.exec(vm, c)
		r.printf("  %-24q %8v exit=%d\n", c, time.Since(t).Round(time.Millisecond), res.ExitCode)
	}

	t = time.Now()
	res = r.exec(vm, setupScript)
	r.printf("setup(fault) %v exit=%d\n", time.Since(t).Round(time.Millisecond), res.ExitCode)
	res = r.exec(vm, verifyScript)
	r.printf("verify before fix: http=%s (want 000)\n", strings.TrimSpace(res.Stdout))
	r.mem("session set up")

	t = time.Now()
	snap, err := vm.Snapshot(r.ctx)
	r.must(err, "Snapshot")
	r.printf("Snapshot %v\n", time.Since(t).Round(10*time.Microsecond))
	r.mem("snapshot held")

	r.exec(vm, fixScript)
	res = r.exec(vm, verifyScript)
	r.printf("verify after fix: http=%s (want 200)\n", strings.TrimSpace(res.Stdout))
	r.exec(vm, "python3 -c 'x=bytearray(60*1024*1024)'")
	r.mem("after heavy command")

	// リセット: 今の VM を閉じてから、スナップショットから新しい VM を作る
	ds = nil
	for i := 0; i < opt.Repeat; i++ {
		t := time.Now()
		vm.Close()
		vm, err = linux.Restore(snap, cfg)
		r.must(err, "Restore")
		res := r.exec(vm, verifyScript)
		ds = append(ds, time.Since(t))
		if i == 0 {
			r.printf("restored verify: http=%s (want 000)\n", strings.TrimSpace(res.Stdout))
		}
	}
	r.stats("Restore→Exec", ds)
	runtime.GC()
	r.mem("after resets")

	r.pty(vm)

	r.mem("end")
	r.printf("OK\n")
	return nil
}

func (r *run) pty(vm *linux.Machine) {
	cmd := vm.Command("bash", "-i")
	cmd.Terminal = &linux.Terminal{Rows: 40, Cols: 60}
	stdin, err := cmd.StdinPipe()
	r.must(err, "StdinPipe")
	pr, pw := io.Pipe()
	cmd.Stdout = pw
	out := make(chan string, 1024)
	go func() {
		buf := make([]byte, 4096)
		for {
			k, err := pr.Read(buf)
			if k > 0 {
				out <- string(buf[:k])
			}
			if err != nil {
				return
			}
		}
	}()
	r.must(cmd.Start(r.ctx), "PTY start")
	wait := func(s string) (time.Duration, bool) {
		t := time.Now()
		var acc strings.Builder
		deadline := time.After(5 * time.Second)
		for {
			select {
			case c := <-out:
				acc.WriteString(c)
				if strings.Contains(acc.String(), s) {
					return time.Since(t), true
				}
			case <-deadline:
				return 0, false
			}
		}
	}
	d, ok := wait("#")
	r.printf("PTY prompt %v ok=%v\n", d.Round(10*time.Microsecond), ok)
	var ds []time.Duration
	for i := 0; i < 10; i++ {
		ch := string(rune('a' + i))
		t := time.Now()
		stdin.Write([]byte(ch))
		if _, ok := wait(ch); !ok {
			break
		}
		ds = append(ds, time.Since(t))
	}
	if len(ds) > 0 {
		r.stats("PTY keystroke echo", ds)
	}
	stdin.Write([]byte("\x15echo MARK-$((40+2))\n"))
	d, ok = wait("MARK-42")
	r.printf("PTY round trip %v ok=%v\n", d.Round(10*time.Microsecond), ok)
	r.must(cmd.Resize(30, 100), "Resize")
	stdin.Write([]byte("stty size\n"))
	_, ok = wait("30 100")
	r.printf("PTY resize ok=%v\n", ok)
	stdin.Write([]byte("exit\n"))
}
