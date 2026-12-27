package delivery

import (
	"cmp"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"

	"github.com/sumiredc/pocket-kernel/core/ticket"
)

// state は state.json の中身（docs/design.md 11.3）。
type state struct {
	Version   int     `json:"version"`
	Key       int     `json:"key"`
	Serial    int64   `json:"serial"`
	Tickets   []Entry `json:"tickets"`
	Withdrawn []Ref   `json:"withdrawn"`
	Kept      []Entry `json:"kept"` // 一覧から外れても、対応中や中断のために残している版
}

// Item は一覧に出す 1 件。
type Item struct {
	*ticket.Ticket
	Published string // 公開した日。配信の一覧に無ければ空
}

// view は、ある時点で選んだ版の集まり。作った後は変えず、反映のときに丸ごと差し替える。
type view struct {
	items []Item
	byID  map[string]*ticket.Ticket
	byRef map[Ref]*ticket.Ticket // 始められるすべての版
}

// Store は、同梱のチケットと配信で取り込んだチケットを合わせて持つ。
// Items・Get は、取り込みの途中でも、ほかの goroutine から呼べる。
type Store struct {
	dir     string
	build   int
	keys    map[int]ed25519.PublicKey
	bundled map[string]*ticket.Ticket
	cur     atomic.Pointer[view]

	mu      sync.Mutex // 以下と、dir の中のファイルを守る
	st      state
	loaded  map[Ref]loaded
	pending *pending
}

type loaded struct {
	sha string
	t   *ticket.Ticket
}

type pending struct {
	key    int
	index  *Index
	needed map[string]Entry // SHA-256 ごとの、まだ手元に無い行
}

// NewStore は、保存したものを読んで Store を作る。dir が空なら同梱のものだけを使い、取り込みを受け付けない。
// 保存したものが壊れていても失敗せず、読めたものだけを使う。次の取り込みで取り直せるため。
func NewStore(dir string, build int, keys map[int]ed25519.PublicKey, bundled []*ticket.Ticket) *Store {
	s := &Store{dir: dir, build: build, keys: keys, bundled: map[string]*ticket.Ticket{}, loaded: map[Ref]loaded{}}
	for _, t := range bundled {
		s.bundled[t.ID] = t
	}
	if dir != "" {
		s.st = readState(filepath.Join(dir, "state.json"))
		for _, e := range slices.Concat(s.st.Tickets, s.st.Kept) {
			if !e.Usable(build) {
				continue
			}
			data, err := os.ReadFile(s.path(e.Ref))
			if err != nil {
				continue
			}
			if t, err := DecodeTicket(e, data); err == nil {
				s.loaded[e.Ref] = loaded{e.SHA256, t}
			}
		}
	}
	s.cur.Store(s.choose())
	return s
}

func readState(path string) state {
	b, err := os.ReadFile(path)
	if err != nil {
		return state{}
	}
	var st state
	if json.Unmarshal(b, &st) != nil || st.Version != 1 {
		return state{}
	}
	valid := func(es []Entry) []Entry {
		return slices.DeleteFunc(es, func(e Entry) bool { return e.Check() != nil })
	}
	st.Tickets, st.Kept = valid(st.Tickets), valid(st.Kept)
	return st
}

func (s *Store) path(r Ref) string {
	return filepath.Join(s.dir, "tickets", fmt.Sprintf("%s.r%d.json", r.ID, r.Revision))
}

// AcceptsUpdates は、取り込みに要る保存先と公開鍵があるかを返す。
func (s *Store) AcceptsUpdates() bool { return s.dir != "" && len(s.keys) > 0 }

// Items は一覧に出すチケットを、番号の順に返す。返したスライスは書き換えない。
func (s *Store) Items() []Item { return s.cur.Load().items }

// Get は番号と版でチケットを返す。revision が 0 なら、一覧に出している版。
// 一覧から外れた版も、残していれば返す（中断したチケットを同じ版で始め直すため）。
func (s *Store) Get(id string, revision int) (*ticket.Ticket, bool) {
	v := s.cur.Load()
	if revision == 0 {
		t, ok := v.byID[id]
		return t, ok
	}
	t, ok := v.byRef[Ref{id, revision}]
	return t, ok
}

// withdrawn は、取り下げの行に当たるかを返す。
func withdrawn(ws []Ref, r Ref) bool {
	return slices.ContainsFunc(ws, func(w Ref) bool { return w.ID == r.ID && r.Revision <= w.Revision })
}

// choose は、番号ごとに 1 つの版を選ぶ（docs/design.md 11.3）。
func (s *Store) choose() *view {
	v := &view{byID: map[string]*ticket.Ticket{}, byRef: map[Ref]*ticket.Ticket{}}
	for r, l := range s.loaded {
		v.byRef[r] = l.t
	}
	// 同じ版なら同梱のものを使う
	for id, t := range s.bundled {
		r := Ref{id, t.Revision}
		v.byRef[r] = t
		if !withdrawn(s.st.Withdrawn, r) {
			v.byID[id] = t
		}
	}
	published := map[string]string{}
	for _, e := range s.st.Tickets {
		if !e.Usable(s.build) || withdrawn(s.st.Withdrawn, e.Ref) {
			continue
		}
		// 直した版を出し直しても新着に戻らないよう、早いほうの日にする
		if p, ok := published[e.ID]; !ok || e.Published < p {
			published[e.ID] = e.Published
		}
		l, ok := s.loaded[e.Ref]
		if !ok || l.sha != e.SHA256 {
			continue
		}
		if t := v.byID[e.ID]; t == nil || t.Revision < e.Revision {
			v.byID[e.ID] = l.t
		}
	}
	for id, t := range v.byID {
		v.items = append(v.items, Item{t, published[id]})
	}
	slices.SortFunc(v.items, func(a, b Item) int { return strings.Compare(a.ID, b.ID) })
	return v
}

// best は、番号ごとに、このビルドで使える一番新しい行を返す。
func (s *Store) best(ix *Index) map[string]Entry {
	m := map[string]Entry{}
	for _, e := range ix.Tickets {
		if !e.Usable(s.build) || withdrawn(ix.Withdrawn, e.Ref) {
			continue
		}
		if b, ok := m[e.ID]; !ok || b.Revision < e.Revision {
			m[e.ID] = e
		}
	}
	return m
}

// Need は、取りに行くファイル。
type Need struct {
	SHA256 string `json:"sha256"`
	Size   int    `json:"size"`
}

// Plan は受け取った一覧を確かめ、このビルドに要るのに手元に無いファイルを、番号の新しい順に返す。
// 前より古い一覧は断る。前と同じ一覧なら、足りないファイルだけを返す。
func (s *Store) Plan(data []byte) ([]Need, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.pending = nil
	if s.dir == "" {
		return nil, errors.New("delivery: 保存先が無いので、取り込めない")
	}
	key, ix, err := Open(data, s.keys)
	if err != nil {
		return nil, err
	}
	if key < s.st.Key {
		return nil, fmt.Errorf("delivery: 鍵 %d は、前に受け取った %d より古い", key, s.st.Key)
	}
	// 鍵が替わったら serial を問わない。漏れた鍵で大きな serial を署名されても、替えた後の一覧を受け取れるようにするため
	if key == s.st.Key && ix.Serial < s.st.Serial {
		return nil, fmt.Errorf("delivery: 一覧の発行番号 %d は、前に受け取った %d より古い", ix.Serial, s.st.Serial)
	}
	// 1 行の誤りで、残りを止めない
	ix.Tickets = slices.DeleteFunc(ix.Tickets, func(e Entry) bool { return e.Check() != nil })
	p := &pending{key: key, index: ix, needed: map[string]Entry{}}
	for id, e := range s.best(ix) {
		if b := s.bundled[id]; b != nil && b.Revision >= e.Revision {
			continue
		}
		if s.loaded[e.Ref].sha == e.SHA256 {
			continue
		}
		// 前の取り込みが Apply の前に終わっていれば、保存したファイルをそのまま使う
		if data, err := os.ReadFile(s.path(e.Ref)); err == nil {
			if t, err := DecodeTicket(e, data); err == nil {
				s.loaded[e.Ref] = loaded{e.SHA256, t}
				continue
			}
		}
		p.needed[e.SHA256] = e
	}
	s.pending = p
	es := slices.SortedFunc(maps.Values(p.needed), func(a, b Entry) int { return cmp.Compare(b.ID, a.ID) })
	needs := make([]Need, len(es))
	for i, e := range es {
		needs[i] = Need{e.SHA256, e.Size}
	}
	return needs, nil
}

// Add は、Plan が返したファイルを確かめて保存する。一覧に出るのは Apply の後。
func (s *Store) Add(sha string, data []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.pending == nil {
		return errors.New("delivery: 先に Plan を呼ぶ")
	}
	e, ok := s.pending.needed[sha]
	if !ok {
		return fmt.Errorf("delivery: %q は取りに行くファイルではない", sha)
	}
	t, err := DecodeTicket(e, data)
	if err != nil {
		return err
	}
	if err := writeFile(s.path(e.Ref), data); err != nil {
		return err
	}
	s.loaded[e.Ref] = loaded{sha, t}
	delete(s.pending.needed, sha)
	return nil
}

// Apply は、Plan で受け取った一覧に切り替える。keep は、対応中・中断・起動前の画面・起動の途中が指す版で、
// 一覧から外れても残す。取れなかったファイルがあっても、揃った分だけで切り替える。
func (s *Store) Apply(keep []Ref) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	p := s.pending
	if p == nil {
		return errors.New("delivery: 先に Plan を呼ぶ")
	}
	st := state{Version: 1, Key: p.key, Serial: p.index.Serial, Tickets: slices.Clone(p.index.Tickets), Withdrawn: p.index.Withdrawn}
	// 替わりの版のファイルをまだ取れていないときは、それまでの版を一覧に残す。失敗で遊べるチケットを減らさないため
	best := s.best(p.index)
	for _, old := range s.st.Tickets {
		e, ok := best[old.ID]
		_, have := s.loaded[old.Ref]
		if b := s.bundled[old.ID]; b != nil && b.Revision >= e.Revision {
			continue
		}
		if ok && have && old.Revision != e.Revision && s.loaded[e.Ref].sha != e.SHA256 &&
			old.Usable(s.build) && !withdrawn(st.Withdrawn, old.Ref) && !hasRef(st.Tickets, old.Ref) {
			st.Tickets = append(st.Tickets, old)
		}
	}
	for _, e := range slices.Concat(s.st.Tickets, s.st.Kept) {
		if slices.Contains(keep, e.Ref) && !hasRef(st.Tickets, e.Ref) && !hasRef(st.Kept, e.Ref) {
			st.Kept = append(st.Kept, e)
		}
	}
	b, err := encode(st)
	if err != nil {
		return err
	}
	if err := writeFile(filepath.Join(s.dir, "state.json"), b); err != nil {
		return err
	}
	next := map[Ref]loaded{}
	for _, e := range slices.Concat(st.Tickets, st.Kept) {
		if l, ok := s.loaded[e.Ref]; ok && l.sha == e.SHA256 {
			next[e.Ref] = l
		}
	}
	s.st, s.loaded, s.pending = st, next, nil
	s.cur.Store(s.choose())
	s.sweep()
	return nil
}

func hasRef(es []Entry, r Ref) bool {
	return slices.ContainsFunc(es, func(e Entry) bool { return e.Ref == r })
}

// sweep は、使わなくなったファイルを消す。消せなくても、次の反映でやり直す。
func (s *Store) sweep() {
	used := map[string]bool{}
	for r := range s.loaded {
		used[filepath.Base(s.path(r))] = true
	}
	dir := filepath.Join(s.dir, "tickets")
	files, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, f := range files {
		if !used[f.Name()] {
			os.Remove(filepath.Join(dir, f.Name()))
		}
	}
}

// writeFile は、一時ファイルに書いてから置き換える。途中で終了しても、壊れたファイルを残さない。
func writeFile(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".tmp-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(data)
	if err = errors.Join(err, f.Close()); err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}
