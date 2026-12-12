package mobile

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/sumiredc/pocket-kernel/core/session"
)

func imagePath() string {
	if p := os.Getenv("PK_IMAGE"); p != "" {
		return p
	}
	return filepath.Join("..", "..", "build", "base.img")
}

const ticketsDir = "../session/testdata/tickets"

func newCore(t *testing.T) *Core {
	t.Helper()
	c, err := NewCore(imagePath(), ticketsDir)
	if err != nil {
		t.Fatalf("NewCore（scripts/build-image.sh で build/base.img を作るか、PK_IMAGE に渡す）: %v", err)
	}
	t.Cleanup(func() { c.Discard() })
	return c
}

func TestNewCoreReturnsImageError(t *testing.T) {
	// 違う版の go-linux で作ったイメージと同じく、oci.Read が断るファイルを渡す
	bad := filepath.Join(t.TempDir(), "base.img")
	if err := os.WriteFile(bad, []byte("not an image"), 0o644); err != nil {
		t.Fatal(err)
	}
	_, err := NewCore(bad, ticketsDir)
	if err == nil || !strings.Contains(err.Error(), "oci:") {
		t.Fatalf("oci.Read のエラーが返らない: %v", err)
	}
}

func TestNewCoreRejectsBadGuestMemory(t *testing.T) {
	for _, v := range []string{"", "0", "-1", "abc", "128MB"} {
		t.Run(v, func(t *testing.T) {
			old := guestMemoryMB
			guestMemoryMB = v
			t.Cleanup(func() { guestMemoryMB = old })
			if _, err := NewCore(imagePath(), ticketsDir); err == nil || !strings.Contains(err.Error(), "ゲストのメモリ") {
				t.Fatalf("数に直せないゲストのメモリ %q を受け付けた: %v", v, err)
			}
		})
	}
}

func TestListTicketsJSON(t *testing.T) {
	c := newCore(t)
	s, err := c.ListTicketsJSON()
	if err != nil {
		t.Fatal(err)
	}
	var items []map[string]any
	if err := json.Unmarshal([]byte(s), &items); err != nil {
		t.Fatal(err)
	}
	if len(items) != 2 || items[0]["id"] != "TST-1" {
		t.Fatalf("一覧 = %s", s)
	}
	want := []string{"difficulty", "genre", "host", "id", "received_minutes", "reporter", "source", "target_minutes", "title"}
	for _, it := range items {
		var keys []string
		for k := range it {
			keys = append(keys, k)
		}
		slices.Sort(keys)
		if !slices.Equal(keys, want) {
			t.Fatalf("一覧の項目 = %v、want %v", keys, want)
		}
	}
	for _, secret := range []string{"symptom", "causes", "variants", "解説", "ヒント"} {
		if strings.Contains(s, secret) {
			t.Fatalf("一覧に %q が含まれる: %s", secret, s)
		}
	}
}

func TestStartRejectsSeedOutOfRange(t *testing.T) {
	c := newCore(t)
	for _, seed := range []int64{0, -1, 1 << 31} {
		if _, err := c.Start("TST-1", seed, 24, 80, &recorder{}); err == nil {
			t.Fatalf("seed %d を受け付けた", seed)
		}
	}
	if _, err := c.Start("TST-1", 1<<31-1, 24, 80, &recorder{}); err != nil {
		t.Fatalf("seed 2^31-1 を受け付けない: %v", err)
	}
}

type recorder struct {
	mu       sync.Mutex
	out      strings.Builder
	restarts int
	stopped  int
}

func (r *recorder) OnOutput(p []byte) { r.mu.Lock(); r.out.Write(p); r.mu.Unlock() }
func (r *recorder) OnShellRestart()   { r.mu.Lock(); r.restarts++; r.mu.Unlock() }
func (r *recorder) OnMachineStopped() { r.mu.Lock(); r.stopped++; r.mu.Unlock() }

func (r *recorder) wait(t *testing.T, what string, cond func(out string, restarts, stopped int) bool) {
	t.Helper()
	for i := 0; i < 600; i++ {
		r.mu.Lock()
		ok := cond(r.out.String(), r.restarts, r.stopped)
		r.mu.Unlock()
		if ok {
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatalf("%s が届かない", what)
}

// TestTerminalOutput は、Core に渡した TerminalOutput に、出力・シェルの再起動・停止が届くことを確かめる。
func TestTerminalOutput(t *testing.T) {
	c := newCore(t)
	rec := &recorder{}
	if _, err := c.Start("TST-1", 1, 24, 80, rec); err != nil {
		t.Fatal(err)
	}
	rec.wait(t, "プロンプト", func(out string, _, _ int) bool { return strings.Contains(out, "test-01") })
	if err := c.WriteInput([]byte("echo out-$((3*3))\r")); err != nil {
		t.Fatal(err)
	}
	rec.wait(t, "出力", func(out string, _, _ int) bool { return strings.Contains(out, "out-9") })
	if err := c.WriteInput([]byte("exit\r")); err != nil {
		t.Fatal(err)
	}
	rec.wait(t, "OnShellRestart", func(_ string, restarts, _ int) bool { return restarts == 1 })
	time.Sleep(200 * time.Millisecond)
	if err := c.WriteInput([]byte("poweroff -f\r")); err != nil {
		t.Fatal(err)
	}
	rec.wait(t, "OnMachineStopped", func(_ string, _, stopped int) bool { return stopped == 1 })
	view, err := c.SessionJSON()
	if err != nil || !strings.Contains(view, `"state":"stopped"`) {
		t.Fatalf("停止の後の SessionView: %v %s", err, view)
	}
}

// TestReportJSON は、Report が id の JSON 配列を受け取り、Review が終了の後だけ返ることを確かめる。
func TestReportJSON(t *testing.T) {
	c := newCore(t)
	if _, err := c.Start("TST-1", 1, 24, 80, &recorder{}); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Report("not json"); err == nil {
		t.Fatal("JSON でない報告を受け付けた")
	}
	if _, err := c.Review(); err == nil {
		t.Fatal("対応中に Review が返った")
	}
	r, err := c.Report(`["c"]`)
	if err != nil || !strings.Contains(r, `"outcome":"rejected"`) {
		t.Fatalf("Report: %v %s", err, r)
	}
	g, err := c.GiveUp()
	if err != nil || !strings.Contains(g, `"outcome":"gave_up"`) || !strings.Contains(g, `"correct"`) {
		t.Fatalf("GiveUp: %v %s", err, g)
	}
	if _, err := c.Review(); err != nil {
		t.Fatal(err)
	}
}

// 1 つもコマンドを打たずに終えても、履歴は null ではなく空の配列で返る。Swift は配列として読む。
func TestReviewHistoryIsArrayWithoutCommands(t *testing.T) {
	c := newCore(t)
	if _, err := c.Start("TST-1", 1, 24, 80, &recorder{}); err != nil {
		t.Fatal(err)
	}
	g, err := c.GiveUp()
	if err != nil {
		t.Fatal(err)
	}
	var r struct {
		History *[]string `json:"history"`
	}
	if err := json.Unmarshal([]byte(g), &r); err != nil || r.History == nil {
		t.Fatalf("history が配列でない: %v %s", err, g)
	}
}

// Swift が結果の画面で区切りに置き換える印は、コアが履歴に入れる印と同じでなければならない。
func TestResetMarkMatchesSession(t *testing.T) {
	if ResetMark != session.ResetMark {
		t.Fatalf("ResetMark = %q、session.ResetMark = %q", ResetMark, session.ResetMark)
	}
}
