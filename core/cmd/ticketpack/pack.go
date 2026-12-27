package main

import (
	"crypto/ed25519"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"

	"github.com/sumiredc/pocket-kernel/core/delivery"
	"github.com/sumiredc/pocket-kernel/core/ticket"
)

// row は list の 1 行。
type row struct {
	delivery.Ref
	SHA256 string `json:"sha256"`
}

// manifest は、配るチケットと取り下げを人が書くファイル。sha256 や大きさは build が埋める。
type manifest struct {
	Tickets []struct {
		ID string `json:"id"`
		// Dir は -tickets からの相対パス。書かなければ ID。古いアプリのために前の版も配るとき、その置き場所を書く
		Dir       string `json:"dir"`
		MinBuild  int    `json:"min_build"`
		MaxBuild  int    `json:"max_build"`
		Published string `json:"published"`
	} `json:"tickets"`
	Withdrawn []delivery.Ref `json:"withdrawn"`
}

var datePattern = regexp.MustCompile(`^20[0-9]{2}-[01][0-9]-[0-3][0-9]$`)

// pack はチケット 1 件のディレクトリから、配るファイルを作る。
func pack(dir string) (delivery.Ref, []byte, error) {
	t, err := ticket.Load(dir)
	if err != nil {
		return delivery.Ref{}, nil, err
	}
	yaml, err := os.ReadFile(filepath.Join(dir, "ticket.yaml"))
	if err != nil {
		return delivery.Ref{}, nil, err
	}
	ref := delivery.Ref{ID: t.ID, Revision: t.Revision}
	b, err := delivery.EncodeTicket(ref, map[string]string{"ticket.yaml": string(yaml), "setup.sh": t.Scripts.Setup, "verify.sh": t.Scripts.Verify})
	return ref, b, err
}

func list(root string) ([]row, error) {
	ts, err := ticket.LoadAll(root)
	if err != nil {
		return nil, err
	}
	if len(ts) == 0 {
		return nil, fmt.Errorf("%s にチケットが無い", root)
	}
	rows := make([]row, len(ts))
	for i, t := range ts {
		ref, b, err := pack(t.Dir)
		if err != nil {
			return nil, err
		}
		rows[i] = row{ref, delivery.Sum(b)}
	}
	return rows, nil
}

// build は out にチケットのファイルを書き、署名前の一覧を返す。
func build(root, manifestPath, out string, old *delivery.Index, bundled []row) (*delivery.Index, error) {
	var m manifest
	if err := readJSON(manifestPath, &m); err != nil {
		return nil, err
	}
	if es, err := os.ReadDir(out); err == nil && len(es) > 0 {
		return nil, fmt.Errorf("出力先 %s が空ではない", out)
	}
	ix := &delivery.Index{Format: delivery.Format, Tickets: []delivery.Entry{}, Withdrawn: append([]delivery.Ref{}, m.Withdrawn...)}
	if err := os.MkdirAll(filepath.Join(out, "tickets"), 0o755); err != nil {
		return nil, err
	}
	var errs []error
	for _, mt := range m.Tickets {
		dir := mt.Dir
		if dir == "" {
			dir = mt.ID
		}
		if !filepath.IsLocal(dir) {
			return nil, fmt.Errorf("%s の dir %q は、-tickets の中の相対パスにする", mt.ID, dir)
		}
		ref, b, err := pack(filepath.Join(root, dir))
		if err != nil {
			errs = append(errs, err)
			continue
		}
		e := delivery.Entry{Ref: ref, SHA256: delivery.Sum(b), Size: len(b), MinBuild: mt.MinBuild, MaxBuild: mt.MaxBuild, Published: mt.Published}
		if ref.ID != mt.ID {
			errs = append(errs, fmt.Errorf("%s の dir %q にあるのは %s", mt.ID, dir, ref.ID))
		}
		if !datePattern.MatchString(mt.Published) {
			errs = append(errs, fmt.Errorf("%s の published %q は 2027-01-10 の形にする", mt.ID, mt.Published))
		}
		// 受け取る側と同じ検査を、配る前に通す
		if _, err := delivery.DecodeTicket(e, b); err != nil {
			errs = append(errs, err)
		}
		for _, r := range bundled {
			if r.Ref == e.Ref && r.SHA256 != e.SHA256 {
				errs = append(errs, fmt.Errorf("%s の版 %d は、アプリに同梱したものと中身が違う。revision を上げる", e.ID, e.Revision))
			}
		}
		ix.Tickets = append(ix.Tickets, e)
		if err := os.WriteFile(filepath.Join(out, "tickets", e.SHA256+".json"), b, 0o644); err != nil {
			return nil, err
		}
	}
	errs = append(errs, check(ix))
	// 番号の書き間違いで、取り下げたつもりで効かないのを防ぐ
	for _, w := range ix.Withdrawn {
		known := slices.ContainsFunc(bundled, func(r row) bool { return r.ID == w.ID })
		if old != nil {
			known = known || slices.ContainsFunc(old.Tickets, func(e delivery.Entry) bool { return e.ID == w.ID }) || withdrawn(old, delivery.Ref{ID: w.ID, Revision: 1})
		}
		if !known {
			errs = append(errs, fmt.Errorf("取り下げの %s は、配ったことも同梱したことも無い", w.ID))
		}
	}
	if old != nil {
		errs = append(errs, compare(old, ix))
	}
	return ix, errors.Join(errs...)
}

// check は、一覧だけで分かる誤りを確かめる。
func check(ix *delivery.Index) error {
	var errs []error
	if len(ix.Tickets) == 0 {
		errs = append(errs, errors.New("配るチケットが無い"))
	}
	seen := map[delivery.Ref]bool{}
	for _, e := range ix.Tickets {
		errs = append(errs, e.Check())
		if seen[e.Ref] {
			errs = append(errs, fmt.Errorf("%s の版 %d が 2 行ある", e.ID, e.Revision))
		}
		seen[e.Ref] = true
		if withdrawn(ix, e.Ref) {
			errs = append(errs, fmt.Errorf("%s の版 %d は、取り下げの行にも当たる", e.ID, e.Revision))
		}
	}
	for _, w := range ix.Withdrawn {
		if err := w.Check(); err != nil {
			errs = append(errs, fmt.Errorf("取り下げの行: %w", err))
		}
	}
	return errors.Join(errs...)
}

func withdrawn(ix *delivery.Index, r delivery.Ref) bool {
	return slices.ContainsFunc(ix.Withdrawn, func(w delivery.Ref) bool { return w.ID == r.ID && r.Revision <= w.Revision })
}

// compare は、今配っている一覧から変えてはいけないところが変わっていないかを確かめる。
func compare(old, ix *delivery.Index) error {
	var errs []error
	for _, o := range old.Tickets {
		for _, e := range ix.Tickets {
			if e.Ref == o.Ref && e.SHA256 != o.SHA256 {
				errs = append(errs, fmt.Errorf("%s の版 %d の中身が、配っているものと違う。revision を上げる", e.ID, e.Revision))
			}
		}
	}
	// 版を戻すと、後で同じ番号の版を別の中身で使い回せてしまう。前の中身に戻すときも、版は上げる
	oldMax, newMax := latest(old), latest(ix)
	for id, n := range oldMax {
		if m, ok := newMax[id]; ok && m < n {
			errs = append(errs, fmt.Errorf("%s の版が %d から %d に戻る。中身を戻すときも revision を上げる", id, n, m))
		}
	}
	for _, w := range old.Withdrawn {
		if !withdrawn(ix, w) {
			errs = append(errs, fmt.Errorf("%s の版 %d の取り下げが消えている", w.ID, w.Revision))
		}
	}
	// 使えるチケットは、範囲の端のビルドでだけ変わる。端ごとに、使えていた番号が残っているかを見る
	edges := map[int]bool{}
	for _, e := range slices.Concat(old.Tickets, ix.Tickets) {
		edges[e.MinBuild] = true
		if e.MaxBuild != 0 {
			edges[e.MaxBuild+1] = true
		}
	}
	lost := map[string]int{}
	for b := range edges {
		for _, o := range old.Tickets {
			if !o.Usable(b) || withdrawn(ix, o.Ref) {
				continue
			}
			ok := slices.ContainsFunc(ix.Tickets, func(e delivery.Entry) bool { return e.ID == o.ID && e.Usable(b) })
			if n, seen := lost[o.ID]; !ok && (!seen || b < n) {
				lost[o.ID] = b
			}
		}
	}
	for id, b := range lost {
		errs = append(errs, fmt.Errorf("%s が、取り下げの行が無いまま、ビルド %d のアプリで使えなくなる", id, b))
	}
	return errors.Join(errs...)
}

// latest は、番号ごとの一番新しい版を返す。
func latest(ix *delivery.Index) map[string]int {
	m := map[string]int{}
	for _, e := range ix.Tickets {
		m[e.ID] = max(m[e.ID], e.Revision)
	}
	return m
}

func sign(ix delivery.Index, dir string, key int, priv ed25519.PrivateKey) error {
	if err := check(&ix); err != nil {
		return err
	}
	b, err := delivery.Sign(ix, key, priv)
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(dir, "index.json"), b, 0o644)
}

// verify は、配るディレクトリが一覧とちょうど合うかを確かめる。余分なファイルがあれば失敗させる
// （fix.sh や公開前のチケットを配らないため）。
func verify(dir string, keys map[int]ed25519.PublicKey) error {
	b, err := os.ReadFile(filepath.Join(dir, "index.json"))
	if err != nil {
		return err
	}
	_, ix, err := delivery.Open(b, keys)
	if err != nil {
		return err
	}
	if err := check(ix); err != nil {
		return err
	}
	want := map[string]bool{"index.json": true}
	for _, e := range ix.Tickets {
		name := filepath.Join("tickets", e.SHA256+".json")
		want[name] = true
		data, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil {
			return err
		}
		if _, err := delivery.DecodeTicket(e, data); err != nil {
			return err
		}
	}
	return filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		name, err := filepath.Rel(dir, p)
		if err != nil {
			return err
		}
		if !want[name] {
			return fmt.Errorf("一覧に無いファイル %s がある", name)
		}
		return nil
	})
}
