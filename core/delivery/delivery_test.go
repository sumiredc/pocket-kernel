package delivery

import (
	"crypto/ed25519"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/sumiredc/pocket-kernel/core/ticket"
)

const sample = "../session/testdata/tickets/TST-1"

func testKey(n int) ed25519.PrivateKey {
	return ed25519.NewKeyFromSeed([]byte(strings.Repeat(string(rune('a'+n)), ed25519.SeedSize)))
}

func testKeys(ns ...int) map[int]ed25519.PublicKey {
	m := map[int]ed25519.PublicKey{}
	for _, n := range ns {
		m[n] = testKey(n).Public().(ed25519.PublicKey)
	}
	return m
}

// files は、見本を番号と版だけ変えたもの。件名に版を入れ、どの版が選ばれたかを見分ける。
func files(t *testing.T, id string, rev int) map[string]string {
	t.Helper()
	m := map[string]string{}
	for _, n := range fileNames {
		b, err := os.ReadFile(filepath.Join(sample, n))
		if err != nil {
			t.Fatal(err)
		}
		m[n] = string(b)
	}
	m["ticket.yaml"] = fmt.Sprintf("revision: %d\n", rev) + strings.Replace(m["ticket.yaml"], "id: TST-1", "id: "+id, 1)
	return m
}

func bundledTicket(t *testing.T, id string, rev int) *ticket.Ticket {
	t.Helper()
	x, err := ticket.FromFiles(id, files(t, id, rev))
	if err != nil {
		t.Fatal(err)
	}
	return x
}

// server は、配る側の代わり。
type server struct {
	t     *testing.T
	files map[string][]byte
	ix    Index
}

func newServer(t *testing.T, serial int64) *server {
	return &server{t, map[string][]byte{}, Index{Format: Format, Serial: serial}}
}

func (s *server) add(id string, rev, minBuild, maxBuild int) *server {
	s.t.Helper()
	b, err := EncodeTicket(Ref{id, rev}, files(s.t, id, rev))
	if err != nil {
		s.t.Fatal(err)
	}
	s.files[Sum(b)] = b
	s.ix.Tickets = append(s.ix.Tickets, Entry{Ref{id, rev}, Sum(b), len(b), minBuild, maxBuild, "2027-01-10"})
	return s
}

func (s *server) withdraw(id string, rev int) *server {
	s.ix.Withdrawn = append(s.ix.Withdrawn, Ref{id, rev})
	return s
}

func (s *server) index(key int) []byte {
	s.t.Helper()
	b, err := Sign(s.ix, key, testKey(key))
	if err != nil {
		s.t.Fatal(err)
	}
	return b
}

// update は取り込みを最後まで行う。skip の番号のファイルは取れなかったことにする。
func update(t *testing.T, st *Store, sv *server, key int, keep []Ref, skip ...string) {
	t.Helper()
	needs, err := st.Plan(sv.index(key))
	if err != nil {
		t.Fatal(err)
	}
	for _, n := range needs {
		if i := slices.IndexFunc(sv.ix.Tickets, func(e Entry) bool { return e.SHA256 == n.SHA256 }); slices.Contains(skip, sv.ix.Tickets[i].ID) {
			continue
		}
		if err := st.Add(n.SHA256, sv.files[n.SHA256]); err != nil {
			t.Fatal(err)
		}
	}
	if err := st.Apply(keep); err != nil {
		t.Fatal(err)
	}
}

func shown(st *Store) string {
	var out []string
	for _, i := range st.Items() {
		out = append(out, fmt.Sprintf("%s.r%d", i.ID, i.Revision))
	}
	return strings.Join(out, " ")
}

func want(t *testing.T, st *Store, s string) {
	t.Helper()
	if got := shown(st); got != s {
		t.Fatalf("一覧 = %q、期待 = %q", got, s)
	}
}

func TestUpdateAddsTicketsAndSurvivesRestart(t *testing.T) {
	dir := t.TempDir()
	b := []*ticket.Ticket{bundledTicket(t, "TST-1", 1)}
	st := NewStore(dir, 20, testKeys(1), b)
	update(t, st, newServer(t, 100).add("TST-2", 1, 20, 0).add("TST-3", 1, 20, 0), 1, nil)
	want(t, st, "TST-1.r1 TST-2.r1 TST-3.r1")
	if p := st.Items()[1].Published; p != "2027-01-10" {
		t.Fatalf("公開した日 = %q", p)
	}
	want(t, NewStore(dir, 20, testKeys(1), b), "TST-1.r1 TST-2.r1 TST-3.r1")
	// 前の鍵を外したアプリに更新しても、取り込んだものは残る
	want(t, NewStore(dir, 21, testKeys(2), b), "TST-1.r1 TST-2.r1 TST-3.r1")
}

func TestPlanRejects(t *testing.T) {
	good := newServer(t, 100).add("TST-2", 1, 20, 0)
	tamper := func(f func(*Envelope)) []byte {
		var e Envelope
		if err := json.Unmarshal(good.index(2), &e); err != nil {
			t.Fatal(err)
		}
		f(&e)
		b, _ := json.Marshal(e)
		return b
	}
	badFormat := newServer(t, 200)
	badFormat.ix.Format = 2
	unprefixed := tamper(func(e *Envelope) { e.Signature = ed25519.Sign(testKey(2), e.Payload) })
	for name, data := range map[string][]byte{
		"空":        nil,
		"途中で切れた":   good.index(2)[:200],
		"本文の改ざん":   tamper(func(e *Envelope) { e.Payload = []byte(strings.Replace(string(e.Payload), "TST-2", "TST-9", 1)) }),
		"署名が無い":    tamper(func(e *Envelope) { e.Signature = nil }),
		"別の用途の署名":  unprefixed,
		"鍵の番号の付替え": tamper(func(e *Envelope) { e.Key = 3 }),
		"知らない鍵":    newServer(t, 200).index(9),
		"知らない形式":   badFormat.index(2),
		"古い発行番号":   newServer(t, 99).index(2),
		"前の鍵":      newServer(t, 999).index(1),
		"大きすぎる":    append(good.index(2), make([]byte, MaxIndexSize)...),
	} {
		t.Run(name, func(t *testing.T) {
			st := NewStore(t.TempDir(), 20, testKeys(1, 2, 3), nil)
			update(t, st, good, 2, nil)
			if _, err := st.Plan(data); err == nil {
				t.Fatal("受け取った")
			}
			if err := st.Apply(nil); err == nil {
				t.Fatal("断った一覧に切り替えた")
			}
			want(t, st, "TST-2.r1")
		})
	}
}

func TestNewKeyRecoversFromHugeSerial(t *testing.T) {
	st := NewStore(t.TempDir(), 20, testKeys(1, 2), []*ticket.Ticket{bundledTicket(t, "TST-1", 1)})
	update(t, st, newServer(t, 1<<62).add("TST-2", 1, 20, 0).withdraw("TST-1", 99), 1, nil)
	want(t, st, "TST-2.r1")
	update(t, st, newServer(t, 100).add("TST-3", 1, 20, 0), 2, nil)
	want(t, st, "TST-1.r1 TST-3.r1")
}

func TestAddRejectsBadFiles(t *testing.T) {
	st := NewStore(t.TempDir(), 20, testKeys(1), nil)
	sv := newServer(t, 100).add("TST-2", 1, 20, 0).add("TST-4", 1, 20, 0)
	// 署名した一覧と SHA-256 は合うが、中身がだめなもの
	raw := func(id string, body []byte) {
		sv.files[Sum(body)] = body
		sv.ix.Tickets = append(sv.ix.Tickets, Entry{Ref{id, 1}, Sum(body), len(body), 20, 0, ""})
	}
	enc := func(ref Ref, f map[string]string) []byte { b, _ := json.Marshal(ticketFile{ref, f}); return b }
	raw("TST-5", []byte("{"))
	raw("TST-6", enc(Ref{"TST-7", 1}, files(t, "TST-7", 1)))
	raw("TST-8", enc(Ref{"TST-8", 1}, files(t, "TST-8", 2))) // ticket.yaml の版が違う
	extra := files(t, "TST-9", 1)
	extra["fix.sh"] = "true"
	raw("TST-9", enc(Ref{"TST-9", 1}, extra))
	broken := files(t, "TST-10", 1)
	broken["ticket.yaml"] = "id: TST-10\n"
	raw("TST-10", enc(Ref{"TST-10", 1}, broken))
	// 形の違う行は、行だけを飛ばす。番号はファイルの名前になるので、外へ書ける番号も断る
	for _, id := range []string{"../../TST-1", "tst-1", ""} {
		sv.ix.Tickets = append(sv.ix.Tickets, Entry{Ref{id, 1}, strings.Repeat("a", 64), 1, 20, 0, ""})
	}
	needs, err := st.Plan(sv.index(1))
	if err != nil {
		t.Fatal(err)
	}
	if len(needs) != 7 {
		t.Fatalf("取りに行くファイル = %d 件", len(needs))
	}
	var ok int
	for _, n := range needs {
		if st.Add(n.SHA256, sv.files[n.SHA256][:n.Size-1]) == nil {
			t.Fatal("途中で切れたファイルを受け取った")
		}
		flipped := slices.Clone(sv.files[n.SHA256])
		flipped[len(flipped)/2] ^= 1
		if st.Add(n.SHA256, flipped) == nil {
			t.Fatal("中身の違うファイルを受け取った")
		}
		if st.Add(n.SHA256, sv.files[n.SHA256]) == nil {
			ok++
		}
	}
	if st.Add(strings.Repeat("0", 64), []byte("x")) == nil {
		t.Fatal("一覧に無いファイルを受け取った")
	}
	if ok != 2 {
		t.Fatalf("受け取ったのは %d 件", ok)
	}
	if err := st.Apply(nil); err != nil {
		t.Fatal(err)
	}
	want(t, st, "TST-2.r1 TST-4.r1")
}

// 1 つの検査だけに当たる入力で、どの検査も欠けていないことを確かめる
func TestDecodeTicketRejects(t *testing.T) {
	ref := Ref{"TST-2", 1}
	good, err := EncodeTicket(ref, files(t, "TST-2", 1))
	if err != nil {
		t.Fatal(err)
	}
	e := Entry{ref, Sum(good), len(good), 20, 0, ""}
	if _, err := DecodeTicket(e, good); err != nil {
		t.Fatal(err)
	}
	// 大きさも形も正しいが、中身が違う
	changed := []byte(strings.Replace(string(good), "alpha", "alphb", 1))
	if _, err := DecodeTicket(e, changed); err == nil || !strings.Contains(err.Error(), "SHA-256") {
		t.Fatalf("中身の違うファイル: %v", err)
	}
	// ticket.yaml は合うが、外側の番号が違う
	other, _ := json.Marshal(ticketFile{Ref{"TST-7", 1}, files(t, "TST-2", 1)})
	if _, err := DecodeTicket(Entry{ref, Sum(other), len(other), 20, 0, ""}, other); err == nil || !strings.Contains(err.Error(), "一覧の") {
		t.Fatalf("番号の違うファイル: %v", err)
	}
}

// 同梱のほうが新しいか同じなら、取りに行かない
func TestPlanSkipsBundledRevisions(t *testing.T) {
	st := NewStore(t.TempDir(), 20, testKeys(1), []*ticket.Ticket{bundledTicket(t, "TST-1", 2), bundledTicket(t, "TST-2", 1)})
	needs, err := st.Plan(newServer(t, 100).add("TST-1", 1, 20, 0).add("TST-2", 1, 20, 0).index(1))
	if err != nil || len(needs) != 0 {
		t.Fatalf("取りに行くファイル = %v, %v", needs, err)
	}
}

func TestChoosesRevision(t *testing.T) {
	sv := func() *server { return newServer(t, 100) }
	for _, c := range []struct {
		name    string
		build   int
		bundled int // TST-1 の同梱の版。0 は無し
		sv      *server
		want    string
	}{
		{"配信のほうが新しい", 20, 1, sv().add("TST-1", 2, 20, 0), "TST-1.r2"},
		{"同梱のほうが新しい", 20, 3, sv().add("TST-1", 2, 20, 0), "TST-1.r3"},
		{"古いアプリには前の版", 24, 0, sv().add("TST-1", 1, 20, 24).add("TST-1", 2, 25, 0), "TST-1.r1"},
		{"新しいアプリには直した版", 25, 0, sv().add("TST-1", 1, 20, 24).add("TST-1", 2, 25, 0), "TST-1.r2"},
		{"まだ使えない", 19, 0, sv().add("TST-1", 1, 20, 0), ""},
		{"同梱の取り下げ", 20, 1, sv().withdraw("TST-1", 1), ""},
		{"取り下げた後に直した同梱", 20, 2, sv().withdraw("TST-1", 1), "TST-1.r2"},
		{"取り下げと直した配信", 20, 1, sv().withdraw("TST-1", 1).add("TST-1", 2, 20, 0), "TST-1.r2"},
	} {
		t.Run(c.name, func(t *testing.T) {
			var b []*ticket.Ticket
			if c.bundled > 0 {
				b = append(b, bundledTicket(t, "TST-1", c.bundled))
			}
			dir := t.TempDir()
			st := NewStore(dir, c.build, testKeys(1), b)
			update(t, st, c.sv, 1, nil)
			want(t, st, c.want)
			want(t, NewStore(dir, c.build, testKeys(1), b), c.want)
		})
	}
}

// アプリを更新した直後、直した版をまだ取れていなくても、動かないと分かっている版を選ばない
func TestAppUpdateDoesNotUseExpiredRevision(t *testing.T) {
	dir := t.TempDir()
	sv := newServer(t, 100).add("TST-1", 1, 20, 24).add("TST-1", 2, 25, 0)
	update(t, NewStore(dir, 20, testKeys(1), nil), sv, 1, nil)
	st := NewStore(dir, 25, testKeys(1), nil)
	want(t, st, "")
	if _, ok := st.Get("TST-1", 1); ok {
		t.Fatal("このビルドで使えない版で始められる")
	}
	update(t, st, sv, 1, nil) // 同じ一覧でも、足りないファイルを取る
	want(t, st, "TST-1.r2")
}

func TestKeepsRevisionInUse(t *testing.T) {
	dir := t.TempDir()
	st := NewStore(dir, 20, testKeys(1), nil)
	update(t, st, newServer(t, 100).add("TST-1", 1, 20, 0).add("TST-2", 1, 20, 0), 1, nil)
	keep := []Ref{{"TST-1", 1}, {"TST-2", 1}}
	update(t, st, newServer(t, 101).add("TST-1", 2, 20, 0).withdraw("TST-2", 1), 1, keep)
	check := func(st *Store) {
		t.Helper()
		want(t, st, "TST-1.r2")
		for _, r := range keep {
			if x, ok := st.Get(r.ID, r.Revision); !ok || x.Revision != r.Revision {
				t.Fatalf("使っている版 %v が無い", r)
			}
		}
	}
	check(st)
	st = NewStore(dir, 20, testKeys(1), nil)
	check(st)
	// 続けて残せる。使わなくなったら消える
	update(t, st, newServer(t, 102).add("TST-1", 2, 20, 0).withdraw("TST-2", 1), 1, keep[:1])
	if _, ok := st.Get("TST-1", 1); !ok {
		t.Fatal("2 回目の反映で、使っている版が消えた")
	}
	if _, ok := st.Get("TST-2", 1); ok {
		t.Fatal("使わなくなった版が残っている")
	}
	fs, err := os.ReadDir(filepath.Join(dir, "tickets"))
	if err != nil || len(fs) != 2 {
		t.Fatalf("残ったファイル = %v, %v", fs, err)
	}
}

func TestFailedDownloadKeepsOldRevision(t *testing.T) {
	dir := t.TempDir()
	st := NewStore(dir, 20, testKeys(1), nil)
	update(t, st, newServer(t, 100).add("TST-1", 1, 20, 0), 1, nil)
	next := newServer(t, 101).add("TST-1", 2, 20, 0).add("TST-2", 1, 20, 0)
	update(t, st, next, 1, nil, "TST-1")
	want(t, st, "TST-1.r1 TST-2.r1")
	st = NewStore(dir, 20, testKeys(1), nil)
	want(t, st, "TST-1.r1 TST-2.r1")
	update(t, st, next, 1, nil)
	want(t, st, "TST-1.r2 TST-2.r1")
}

func TestRollbackKeepsTicketUntilFetched(t *testing.T) {
	st := NewStore(t.TempDir(), 20, testKeys(1), nil)
	update(t, st, newServer(t, 100).add("TST-1", 2, 20, 0), 1, nil)
	back := newServer(t, 101).add("TST-1", 1, 20, 0)
	update(t, st, back, 1, nil, "TST-1")
	want(t, st, "TST-1.r2")
	update(t, st, back, 1, nil)
	want(t, st, "TST-1.r1")
}

// 同梱が追いついたら、配信の前の版を残さない
func TestDropsOldRevisionWhenBundledCatchesUp(t *testing.T) {
	dir := t.TempDir()
	update(t, NewStore(dir, 20, testKeys(1), nil), newServer(t, 100).add("TST-1", 1, 20, 0), 1, nil)
	st := NewStore(dir, 21, testKeys(1), []*ticket.Ticket{bundledTicket(t, "TST-1", 2)})
	update(t, st, newServer(t, 101).add("TST-1", 2, 20, 0), 1, nil)
	want(t, st, "TST-1.r2")
	if fs, _ := os.ReadDir(filepath.Join(dir, "tickets")); len(fs) != 0 {
		t.Fatalf("使わないファイルが残っている: %v", fs)
	}
}

// Apply の前に終了しても、保存したファイルは取り直さない
func TestResumesInterruptedUpdate(t *testing.T) {
	dir := t.TempDir()
	sv := newServer(t, 100).add("TST-1", 1, 20, 0).add("TST-2", 1, 20, 0)
	st := NewStore(dir, 20, testKeys(1), nil)
	needs, err := st.Plan(sv.index(1))
	if err != nil {
		t.Fatal(err)
	}
	if err := st.Add(needs[0].SHA256, sv.files[needs[0].SHA256]); err != nil {
		t.Fatal(err)
	}
	st = NewStore(dir, 20, testKeys(1), nil)
	want(t, st, "")
	again, err := st.Plan(sv.index(1))
	if err != nil || len(again) != 1 || again[0] != needs[1] {
		t.Fatalf("取りに行くファイル = %v, %v", again, err)
	}
	update(t, st, sv, 1, nil)
	want(t, st, "TST-1.r1 TST-2.r1")
}

func TestBrokenStorageFallsBackToBundled(t *testing.T) {
	b := []*ticket.Ticket{bundledTicket(t, "TST-1", 1)}
	for name, f := range map[string]struct{ file, body, want string }{
		"記録が壊れた":    {"state.json", "{", "TST-1.r1"},
		"チケットが壊れた":  {"tickets/TST-2.r1.json", "{", "TST-1.r1 TST-3.r1"},
		"チケットが消えて空": {"tickets/TST-2.r1.json", "", "TST-1.r1 TST-3.r1"},
	} {
		t.Run(name, func(t *testing.T) {
			dir := t.TempDir()
			sv := newServer(t, 100).add("TST-2", 1, 20, 0).add("TST-3", 1, 20, 0)
			update(t, NewStore(dir, 20, testKeys(1), b), sv, 1, nil)
			if err := os.WriteFile(filepath.Join(dir, f.file), []byte(f.body), 0o644); err != nil {
				t.Fatal(err)
			}
			st := NewStore(dir, 20, testKeys(1), b)
			want(t, st, f.want)
			update(t, st, sv, 1, nil)
			want(t, st, "TST-1.r1 TST-2.r1 TST-3.r1")
		})
	}
}

func TestDisabledWithoutDir(t *testing.T) {
	st := NewStore("", 0, testKeys(1), []*ticket.Ticket{bundledTicket(t, "TST-1", 1)})
	want(t, st, "TST-1.r1")
	if _, err := st.Plan(newServer(t, 1).index(1)); err == nil {
		t.Fatal("保存先が無いのに受け取った")
	}
}

// 保存先と公開鍵の両方が無ければ、アプリに通信させない
func TestAcceptsUpdates(t *testing.T) {
	for _, c := range []struct {
		dir  string
		keys []int
		want bool
	}{{t.TempDir(), []int{1}, true}, {"", []int{1}, false}, {t.TempDir(), nil, false}} {
		if got := NewStore(c.dir, 20, testKeys(c.keys...), nil).AcceptsUpdates(); got != c.want {
			t.Errorf("保存先 %q・鍵 %v: %v", c.dir, c.keys, got)
		}
	}
}

// 取り込みの間に読んでも壊れない（-race で回す）
func TestReadDuringUpdate(t *testing.T) {
	st := NewStore(t.TempDir(), 20, testKeys(1), []*ticket.Ticket{bundledTicket(t, "TST-1", 1)})
	stop := make(chan struct{})
	var wg sync.WaitGroup
	for range 4 {
		wg.Go(func() {
			for {
				select {
				case <-stop:
					return
				default:
				}
				for _, i := range st.Items() {
					if _, ok := st.Get(i.ID, 0); !ok && i.ID == "TST-1" {
						t.Error("同梱のチケットが無い")
						return
					}
				}
			}
		})
	}
	for n := range 20 {
		update(t, st, newServer(t, int64(n+1)).add("TST-2", n+1, 20, 0), 1, nil)
	}
	close(stop)
	wg.Wait()
	want(t, st, "TST-1.r1 TST-2.r20")
}
