package ticket_test

// 品質テスト（docs/design.md 9 章、PRD 8 章）。チケットごとに、seed 1〜5（足りなければ足す）で、
// 開始直後は採点に通らず、模範的な修復の後は通ること、リセット・再現性・答えが漏れないことを確かめる。
// 読むディレクトリは PK_TICKETS_DIR、無ければ tickets-sample/。イメージは PK_IMAGE、無ければ build/base.img。

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/sumiredc/pocket-kernel/core/mobile"
	"github.com/sumiredc/pocket-kernel/core/session"
	"github.com/sumiredc/pocket-kernel/core/ticket"
)

// testMemory はテストで使うメモリ上限。製品のアプリと同じ値にする（PRD Q-08）。
const testMemory = 256 << 20

// maxSeed は、すべての variant が選ばれるまで seed を足すときの上限。
const maxSeed = 200

// maxVMs は、テストで同時に動かす VM の数。VM 1 台は最大 testMemory を使うので、
// 4 台（1GB）なら CI のランナー（ubuntu-24.04-arm、16GB）にも手元の Mac にも収まる。
const maxVMs = 4

var vmSlots = make(chan struct{}, maxVMs)

// acquireVM は VM を動かす枠を 1 つ取り、テストの終わりに返す。
func acquireVM(t *testing.T) {
	vmSlots <- struct{}{}
	t.Cleanup(func() { <-vmSlots })
}

func ticketsDir() string {
	if d := os.Getenv("PK_TICKETS_DIR"); d != "" {
		return d
	}
	return filepath.Join("..", "..", "tickets-sample")
}

func imagePath() string {
	if p := os.Getenv("PK_IMAGE"); p != "" {
		return p
	}
	return filepath.Join("..", "..", "build", "base.img")
}

var (
	imageOnce sync.Once
	image     *session.Image
	imageErr  error
)

func openImage(t *testing.T) *session.Image {
	t.Helper()
	imageOnce.Do(func() { image, imageErr = session.OpenImage(imagePath()) })
	if imageErr != nil {
		t.Fatalf("同梱イメージを開けない（scripts/build-image.sh で作るか、PK_IMAGE に渡す）: %v", imageErr)
	}
	return image
}

func loadTickets(t *testing.T) []*ticket.Ticket {
	t.Helper()
	ts, err := ticket.LoadAll(ticketsDir())
	if err != nil {
		t.Fatal(err)
	}
	if len(ts) == 0 {
		t.Fatalf("%s にチケットが無い", ticketsDir())
	}
	return ts
}

// seedsFor は seed 1〜5 と、すべての variant が 1 回以上選ばれるまでに足した seed を返す。
func seedsFor(t *testing.T, tk *ticket.Ticket) []int64 {
	t.Helper()
	covered := map[string]bool{}
	var seeds []int64
	for seed := int64(1); seed <= maxSeed; seed++ {
		inst, err := tk.Instantiate(seed)
		if err != nil {
			t.Fatal(err)
		}
		if seed <= 5 || !covered[inst.Variant.ID] {
			seeds = append(seeds, seed)
			covered[inst.Variant.ID] = true
		}
		if seed >= 5 && len(covered) == len(tk.Variants) {
			return seeds
		}
	}
	t.Fatalf("seed 1〜%d で、選ばれない variant がある: %v", maxSeed, covered)
	return nil
}

func run(t *testing.T, vm *session.VM, inst *ticket.Instance, name, body string) int {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	start := time.Now()
	res, err := vm.RunScript(ctx, session.Vars(inst), body)
	if err != nil {
		t.Fatalf("%s: %v", name, err)
	}
	// 採点のタイムアウト（docs/design.md 5 章）を見積もる材料。docs/measurements.md に書く
	t.Logf("時間 %s %s seed=%d 終了コード=%d: %s", inst.Ticket.ID, name, inst.Seed, res.ExitCode, time.Since(start).Round(time.Millisecond))
	if name == "fix.sh" && res.ExitCode != 0 {
		t.Fatalf("fix.sh が終了コード %d で終わった: %s", res.ExitCode, res.Output)
	}
	return res.ExitCode
}

func probe(t *testing.T, vm *session.VM, script string) string {
	t.Helper()
	res, err := vm.RunScript(context.Background(), nil, script)
	if err != nil || res.ExitCode != 0 {
		t.Fatalf("%q: %v %d %s", script, err, res.ExitCode, res.Output)
	}
	return res.Output
}

// daemons は、setsid で起動して動き続けているプロセス（セッションの先頭）の引数を、並べて返す。
// 一瞬だけ動くプロセスを数えないよう、セッションの先頭だけを見る。
func daemons(t *testing.T, vm *session.VM) []string {
	var out []string
	for _, line := range strings.Split(probe(t, vm, "ps -eo pid=,sid=,args="), "\n") {
		f := strings.Fields(line)
		if len(f) < 3 || f[0] != f[1] || f[0] == "1" {
			continue
		}
		out = append(out, strings.Join(f[2:], " "))
	}
	slices.Sort(out)
	return out
}

// leaks は、どのプロセスの環境変数と引数にも、PK_ と variant の id が無いことを確かめる。
func leaks(t *testing.T, vm *session.VM, inst *ticket.Instance) {
	t.Helper()
	out := probe(t, vm, fmt.Sprintf(`for f in /proc/[0-9]*/environ /proc/[0-9]*/cmdline; do
  tr '\0' '\n' < "$f" 2>/dev/null | grep -q -e PK_ -e %s && echo "$f: $(tr '\0' ' ' < "$f")"
done; true`, shellQuote(inst.Variant.ID)))
	if strings.TrimSpace(out) != "" {
		t.Errorf("seed %d: 答えが漏れている:\n%s", inst.Seed, out)
	}
}

func shellQuote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }

func TestQuality(t *testing.T) {
	im := openImage(t)
	for _, tk := range loadTickets(t) {
		t.Run(tk.ID, func(t *testing.T) {
			t.Parallel()
			seeds := seedsFor(t, tk)
			chosen := map[string][]int64{}
			for _, seed := range seeds {
				inst, err := tk.Instantiate(seed)
				if err != nil {
					t.Fatal(err)
				}
				chosen[inst.Variant.ID] = append(chosen[inst.Variant.ID], seed)
				t.Run(fmt.Sprintf("seed-%d-%s", seed, inst.Variant.ID), func(t *testing.T) {
					checkSeed(t, im, inst)
				})
			}
			t.Logf("seed ごとの variant: %v", chosen)
		})
	}
}

// checkSeed は 1 つの seed で、PRD 8 章の 1・2、リセット、答えの漏れを確かめる。
func checkSeed(t *testing.T, im *session.Image, inst *ticket.Instance) {
	acquireVM(t)
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	vm, snap, err := session.Prepare(ctx, im, testMemory, inst)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { vm.Close() }()
	leaks(t, vm, inst)
	before := daemons(t, vm)

	// PRD 8 章の 1: 開始直後は採点に通らない
	if code := run(t, vm, inst, "verify.sh", inst.Ticket.Scripts.Verify); code != 1 {
		t.Fatalf("開始直後の verify.sh の終了コード = %d、1 のはず", code)
	}
	// PRD 8 章の 2: 模範的な修復の後は通る
	run(t, vm, inst, "fix.sh", inst.Ticket.Scripts.Fix)
	if code := run(t, vm, inst, "verify.sh", inst.Ticket.Scripts.Verify); code != 0 {
		t.Fatalf("fix.sh の後の verify.sh の終了コード = %d、0 のはず", code)
	}

	// リセット: 閉じて復元すると開始直後に戻り、同じことが成り立つ
	vm.Close()
	vm, err = session.Restore(snap, session.Config{Image: im, MemoryBytes: testMemory, Hostname: inst.Ticket.Host})
	if err != nil {
		t.Fatal(err)
	}
	if after := daemons(t, vm); !slices.Equal(before, after) {
		t.Fatalf("動き続けるプロセスが復元の前後で違う:\n前: %q\n後: %q", before, after)
	}
	if code := run(t, vm, inst, "verify.sh", inst.Ticket.Scripts.Verify); code != 1 {
		t.Fatalf("復元直後の verify.sh の終了コード = %d、1 のはず", code)
	}
	run(t, vm, inst, "fix.sh", inst.Ticket.Scripts.Fix)
	if code := run(t, vm, inst, "verify.sh", inst.Ticket.Scripts.Verify); code != 0 {
		t.Fatalf("復元して fix.sh の後の verify.sh の終了コード = %d、0 のはず", code)
	}
}

// fingerprint は reproducible_paths の下のファイルの中身を、パスごとのハッシュにする。
// どれかのパスが無ければ失敗させる。
func fingerprint(t *testing.T, vm *session.VM, paths []string) string {
	var quoted []string
	for _, p := range paths {
		quoted = append(quoted, shellQuote(p))
	}
	list := strings.Join(quoted, " ")
	return probe(t, vm, "for p in "+list+`; do [ -e "$p" ] || { echo "reproducible_paths の $p が無い" >&2; exit 1; }; done
find `+list+" -type f -exec sha256sum {} + | sort")
}

// seedPerVariant は、variant ごとに、それが選ばれる最初の seed を返す。
func seedPerVariant(t *testing.T, tk *ticket.Ticket) map[string]int64 {
	t.Helper()
	m := map[string]int64{}
	for seed := int64(1); seed <= maxSeed && len(m) < len(tk.Variants); seed++ {
		inst, _ := tk.Instantiate(seed)
		if _, ok := m[inst.Variant.ID]; !ok {
			m[inst.Variant.ID] = seed
		}
	}
	if len(m) < len(tk.Variants) {
		t.Fatalf("選ばれない variant がある: %v", m)
	}
	return m
}

// TestSameSeedSameContent は、variant ごとに、同じ seed で 2 回起動すると、具体化した内容と
// reproducible_paths の下のファイルが一致することを確かめる（PRD 3 章の再現性）。
func TestSameSeedSameContent(t *testing.T) {
	im := openImage(t)
	for _, tk := range loadTickets(t) {
		for variant, seed := range seedPerVariant(t, tk) {
			t.Run(fmt.Sprintf("%s/seed-%d-%s", tk.ID, seed, variant), func(t *testing.T) {
				t.Parallel()
				sameContent(t, im, tk, seed)
			})
		}
	}
}

func sameContent(t *testing.T, im *session.Image, tk *ticket.Ticket, seed int64) {
	{
		{
			a, err := tk.Instantiate(seed)
			if err != nil {
				t.Fatal(err)
			}
			b, _ := tk.Instantiate(seed)
			if !reflect.DeepEqual(a, b) {
				t.Fatal("同じ seed で具体化した内容が違う")
			}
			acquireVM(t)
			var prints [2]string
			for i, inst := range []*ticket.Instance{a, b} {
				vm, _, err := session.Prepare(context.Background(), im, testMemory, inst)
				if err != nil {
					t.Fatal(err)
				}
				prints[i] = fingerprint(t, vm, tk.Reproducible)
				vm.Close()
			}
			if prints[0] == "" {
				t.Fatal("reproducible_paths の下にファイルが無い")
			}
			if prints[0] != prints[1] {
				t.Fatalf("同じ seed でファイルが違う:\n%s\n---\n%s", prints[0], prints[1])
			}
		}
	}
}

// discard は TerminalOutput を受けて捨てる。
type discard struct{}

func (discard) OnOutput([]byte)   {}
func (discard) OnShellRestart()   {}
func (discard) OnMachineStopped() {}

// sessionViewKeys は、SessionView の JSON にあってよい項目。
var sessionViewKeys = []string{"causes", "difficulty", "genre", "hint_total", "hints", "host", "id", "received_minutes", "reporter", "reports", "seed", "source", "state", "symptom", "target_minutes", "title"}

// TestSessionViewHasNoAnswer は、variant ごとに、Swift が受け取る SessionView の JSON に、
// 正解・解説・模範手順・variant の id が無いことを確かめる（PRD 3 章の採点の公正さ）。
func TestSessionViewHasNoAnswer(t *testing.T) {
	openImage(t)
	for _, tk := range loadTickets(t) {
		// ヒントの段階数が variant で違うと、開く前から種類が分かる
		hintTotals := map[int]bool{}
		for variant, seed := range seedPerVariant(t, tk) {
			inst, err := tk.Instantiate(seed)
			if err != nil {
				t.Fatal(err)
			}
			hintTotals[len(inst.Hints)] = true
			t.Run(fmt.Sprintf("%s/seed-%d-%s", tk.ID, seed, variant), func(t *testing.T) {
				t.Parallel()
				sessionViewHasNoAnswer(t, inst)
			})
		}
		if len(hintTotals) != 1 {
			t.Errorf("%s: ヒントの段階数が variant で違う: %v", tk.ID, hintTotals)
		}
	}
}

func sessionViewHasNoAnswer(t *testing.T, inst *ticket.Instance) {
	acquireVM(t)
	// Core は VM を 1 台しか動かさないので、並列に動かすテストごとに作る
	core, err := mobile.NewCore(imagePath(), ticketsDir(), "", 0)
	if err != nil {
		t.Fatal(err)
	}
	defer core.Discard()
	view, err := core.Start(inst.Ticket.ID, inst.Seed, 0, 24, 80, discard{})
	if err != nil {
		t.Fatal(err)
	}
	// ヒントをすべて開いても、答えは出ない
	for range inst.Hints {
		if view, err = core.OpenHint(); err != nil {
			t.Fatal(err)
		}
	}

	var m map[string]any
	if err := json.Unmarshal([]byte(view), &m); err != nil {
		t.Fatal(err)
	}
	if got := m["hint_total"]; got != float64(len(inst.Hints)) {
		t.Errorf("hint_total = %v、%d のはず", got, len(inst.Hints))
	}
	var keys []string
	for k := range m {
		keys = append(keys, k)
	}
	slices.Sort(keys)
	if !slices.Equal(keys, sessionViewKeys) {
		t.Errorf("SessionView の項目 = %v", keys)
	}
	for _, secret := range []string{inst.Explanation, inst.Steps, `"` + inst.Variant.ID + `"`, "correct"} {
		if strings.Contains(view, jsonText(secret)) {
			t.Errorf("SessionView に答えがある: %q", secret)
		}
	}
}

func jsonText(s string) string {
	b, _ := json.Marshal(s)
	return strings.Trim(string(b), `"`)
}
