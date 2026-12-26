package session

import (
	"context"
	"errors"
	"fmt"
	"os"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	linux "github.com/goccy/go-linux"
)

func TestOpenImageRejectsOtherFiles(t *testing.T) {
	// 違う版の go-linux で作ったイメージと同じく、oci.Read が断るファイルはエラーになる
	if _, err := OpenImage("image.go"); err == nil {
		t.Fatal("イメージでないファイルを開けてしまった")
	}
}

func TestNetworkIsLoopbackOnly(t *testing.T) {
	t.Parallel()
	v := boot(t)
	links := strings.TrimSpace(sh(t, v, "ip -o link | cut -d: -f2"))
	if links != "lo" {
		t.Fatalf("ネットワークのインターフェースが lo だけでない: %q", links)
	}
	res, err := v.RunScript(context.Background(), nil, "curl -s -m 3 -o /dev/null http://1.1.1.1/")
	if err != nil {
		t.Fatal(err)
	}
	if res.ExitCode == 0 {
		t.Fatal("外のアドレスに届いてしまった")
	}
}

func TestHostname(t *testing.T) {
	t.Parallel()
	v := boot(t)
	check := func(t *testing.T, v *VM) {
		t.Helper()
		if got := strings.TrimSpace(sh(t, v, "hostname")); got != "web-01" {
			t.Fatalf("hostname = %q", got)
		}
		start := time.Now()
		if got := sh(t, v, "getent hosts web-01"); !strings.Contains(got, "127.0.0.1") {
			t.Fatalf("getent hosts web-01 = %q", got)
		}
		if d := time.Since(start); d > 2*time.Second {
			t.Fatalf("名前を引くのに %v かかった", d)
		}
	}
	check(t, v)

	snap, err := v.Snapshot(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	v.Close()
	r, err := Restore(snap, testConfig(t))
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	check(t, r)
	startShell(t, r) // プロンプトにホスト名が出るまで待つ
}

func TestBootRejectsBadHostname(t *testing.T) {
	if _, err := Boot(context.Background(), Config{Image: testImage(t), Hostname: "web 01; reboot"}); err == nil {
		t.Fatal("使えないホスト名で起動できてしまった")
	}
}

func TestRunScriptExitCodes(t *testing.T) {
	t.Parallel()
	v := boot(t)
	for _, code := range []int{0, 1, 3} {
		res, err := v.RunScript(context.Background(), nil, fmt.Sprintf("echo out; exit %d", code))
		if err != nil {
			t.Fatal(err)
		}
		if res.ExitCode != code || !strings.Contains(res.Output, "out") {
			t.Fatalf("exit %d: %+v", code, res)
		}
	}

	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	_, err := v.RunScript(ctx, nil, "sleep 10")
	if !errors.Is(err, ErrScriptTimeout) {
		t.Fatalf("時間切れのエラーが ErrScriptTimeout でない: %v", err)
	}
}

func TestRunScriptVars(t *testing.T) {
	t.Parallel()
	v := boot(t)
	vars := []Var{{"PK_SEED", "18342"}, {"PK_VARIANT", "secret-variant-xyz"}, {"PK_PARAM_MSG", "it's ok"}}
	// 変数はスクリプトの中では読める
	res, err := v.RunScript(context.Background(), vars, `echo "$PK_SEED $PK_PARAM_MSG"
setsid sleep 3600 </dev/null >/dev/null 2>&1 &
setsid sh -c 'while :; do sleep 1; done' </dev/null >/dev/null 2>&1 &
`)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(res.Output, "18342 it's ok") {
		t.Fatalf("スクリプトの中で変数を読めない: %q", res.Output)
	}
	// スクリプトが起動したプロセスの環境変数・引数には残らない
	leak := sh(t, v, `for f in /proc/[0-9]*/environ /proc/[0-9]*/cmdline; do
  tr '\0' '\n' < "$f" 2>/dev/null | grep -l -e PK_ -e secret-variant-xyz >/dev/null && echo "$f"
done; true`)
	if strings.TrimSpace(leak) != "" {
		t.Fatalf("答えが漏れている: %s", leak)
	}
	if n := strings.Count(sh(t, v, "ps -o comm"), "sleep"); n < 1 {
		t.Fatalf("setsid で起動したプロセスが動いていない")
	}
	if _, err := v.RunScript(context.Background(), []Var{{"bad-name", "x"}}, "true"); err == nil {
		t.Fatal("使えない変数名を受け付けた")
	}
	if _, err := v.RunScript(context.Background(), []Var{{"PATH", "/nowhere"}}, "true"); err == nil {
		t.Fatal("PK_ で始まらない変数名を受け付けた")
	}
}

// processes は、ゲストのプロセスのコマンド名を並べて返す。sh と ps 自身は除く。
func processes(t *testing.T, v *VM) []string {
	var names []string
	for _, n := range strings.Fields(sh(t, v, "ps -o comm=")) {
		if n != "sh" && n != "ps" {
			names = append(names, n)
		}
	}
	slices.Sort(names)
	return names
}

func TestSnapshotRestoreKeepsState(t *testing.T) {
	t.Parallel()
	v := boot(t)
	sh(t, v, `mkdir -p /srv && echo hello > /srv/data.txt
setsid sleep 3600 </dev/null >/dev/null 2>&1 &
setsid sh -c 'exec tail -f /dev/null' </dev/null >/dev/null 2>&1 &`)
	before := processes(t, v)
	if !slices.Contains(before, "sleep") || !slices.Contains(before, "tail") {
		t.Fatalf("プロセスが起動していない: %v", before)
	}
	snap, err := v.Snapshot(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	// 変えてから閉じ、復元すると元に戻る
	sh(t, v, "echo changed > /srv/data.txt; pkill sleep; true")
	if err := v.Close(); err != nil {
		t.Fatal(err)
	}
	r, err := Restore(snap, testConfig(t))
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	if got := sh(t, r, "cat /srv/data.txt"); got != "hello\n" {
		t.Fatalf("復元したファイルの内容 = %q", got)
	}
	if after := processes(t, r); !slices.Equal(before, after) {
		t.Fatalf("プロセスの一覧が復元の前後で違う: %v → %v", before, after)
	}
}

func TestSnapshotRetriesOnceWhenBlocked(t *testing.T) {
	t.Parallel()
	v := boot(t)
	// 止めたプロセスがあると、go-linux はスナップショットを断る（docs/design.md 2.4）
	sh(t, v, `setsid sleep 3600 </dev/null >/dev/null 2>&1 & pid=$!; sleep 0.2; kill -STOP $pid`)
	attempts := 0
	take := v.snapshot
	v.snapshot = func(ctx context.Context) (*linux.Snapshot, error) {
		attempts++
		return take(ctx)
	}
	_, err := v.Snapshot(context.Background())
	if !errors.Is(err, linux.ErrSnapshotBlocked) {
		t.Fatalf("ErrSnapshotBlocked で失敗していない: %v", err)
	}
	if attempts != 2 {
		t.Fatalf("試した回数 = %d、2 回のはず", attempts)
	}
}

// TestRestoreMakesNoImageFile は、復元がメモリの中身を一時ファイルに書き出さないことを確かめる。
// go-linux は作った一時ファイルの名前をすぐ消して開いたままにするので、名前の無い大きなファイルを探す。
func TestRestoreMakesNoImageFile(t *testing.T) {
	v := boot(t)
	snap, err := v.Snapshot(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	v.Close()
	before, had := os.LookupEnv("TMPDIR")
	r, err := Restore(snap, testConfig(t))
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	if after, has := os.LookupEnv("TMPDIR"); after != before || has != had {
		t.Fatalf("TMPDIR が復元の前後で違う: %q（%v）→ %q（%v）", before, had, after, has)
	}
	for fd := range 1024 {
		var st syscall.Stat_t
		if syscall.Fstat(fd, &st) != nil { // 開いていない番号
			continue
		}
		if st.Mode&syscall.S_IFMT == syscall.S_IFREG && st.Nlink == 0 && st.Size >= testMemory {
			t.Fatalf("復元が %d バイトの一時ファイルを作った", st.Size)
		}
	}
}
