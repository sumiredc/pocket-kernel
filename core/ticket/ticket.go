// Package ticket はチケットのデータ（ticket.yaml と 3 つのスクリプト）を読み、形を確かめ、
// seed から 1 回分の内容に具体化する（docs/design.md 2 章）。
package ticket

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"text/template"

	"github.com/goccy/go-yaml"
	"github.com/goccy/go-yaml/ast"
	"github.com/goccy/go-yaml/parser"
)

// Ticket は読み込んだチケット 1 件。正解・解説・模範手順・スクリプトを含むので、
// このままコアの外（Swift）に渡さない。
type Ticket struct {
	ID              string `yaml:"id"`
	Title           string `yaml:"title"`
	Source          string `yaml:"source"`
	Reporter        string `yaml:"reporter"`
	Host            string `yaml:"host"`
	ReceivedMinutes int    `yaml:"received_minutes"`
	Difficulty      string `yaml:"difficulty"`
	Genre           string `yaml:"genre"`
	TargetMinutes   [2]int `yaml:"-"`
	Revision        int    `yaml:"-"` // 版。中身を変えたら上げる（docs/design.md 11.1）。書かなければ 1
	// TargetRaw は読み込みのためだけの値。長さを確かめて TargetMinutes に移すので、こちらは使わない。
	// YAML のライブラリは非公開のフィールドを埋められないため公開にしている。
	TargetRaw    []int      `yaml:"target_minutes"`
	RevisionRaw  *int       `yaml:"revision"`
	Params       Params     `yaml:"params"`
	Symptom      string     `yaml:"symptom"`
	Causes       []Cause    `yaml:"causes"`
	Variants     []Variant  `yaml:"variants"`
	Reproducible []string   `yaml:"reproducible_paths"`
	Scripts      Scripts    `yaml:"-"`
	Dir          string     `yaml:"-"`
	templates    *templates `yaml:"-"`
}

// Cause は根本原因の選択肢。
type Cause struct {
	ID   string `yaml:"id"`
	Text string `yaml:"text"`
}

// Variant は同じテーマの中での故障の種類。
type Variant struct {
	ID          string   `yaml:"id"`
	Correct     []string `yaml:"correct"`
	Hints       []string `yaml:"hints"`
	Explanation string   `yaml:"explanation"`
	Steps       string   `yaml:"steps"`
}

// Scripts はチケットの 3 つのスクリプトの本文。
type Scripts struct {
	Setup, Verify, Fix string
}

// Param は seed で決める値 1 つ。Choice か Int のどちらかを持つ。
type Param struct {
	Name   string
	Choice []string
	Int    *[2]int
}

// Params は定義順を保った Param の並び。乱数はこの順に引く（docs/design.md 2.2）。
type Params []Param

// UnmarshalYAML は params の対応表を、定義順を保って読む。中の知らない項目も断る。
func (p *Params) UnmarshalYAML(n ast.Node) error {
	var entries []*ast.MappingValueNode
	switch m := n.(type) {
	case *ast.NullNode:
		return nil
	case *ast.MappingNode:
		entries = m.Values
	case *ast.MappingValueNode:
		entries = []*ast.MappingValueNode{m}
	default:
		return fmt.Errorf("params は対応表で書く（%d 行目）", n.GetToken().Position.Line)
	}
	for _, e := range entries {
		key, ok := e.Key.(*ast.StringNode)
		if !ok {
			return fmt.Errorf("params の名前は文字列で書く（%d 行目）", e.Key.GetToken().Position.Line)
		}
		name := key.Value
		var raw struct {
			Choice []string `yaml:"choice"`
			Int    []int    `yaml:"int"`
		}
		if err := yaml.NodeToValue(e.Value, &raw, yaml.DisallowUnknownField()); err != nil {
			return fmt.Errorf("params.%s（%d 行目）: %w", name, e.Key.GetToken().Position.Line, err)
		}
		param := Param{Name: name, Choice: raw.Choice}
		if raw.Int != nil {
			if len(raw.Int) != 2 {
				return fmt.Errorf("params.%s（%d 行目）: int は [最小, 最大] で書く", name, e.Key.GetToken().Position.Line)
			}
			param.Int = &[2]int{raw.Int[0], raw.Int[1]}
		}
		*p = append(*p, param)
	}
	return nil
}

// decimalInt は、引用符の無いまま文字列にも数にも同じ値で読める整数の書き方。
var decimalInt = regexp.MustCompile(`^(0|-?[1-9][0-9]*)$`)

// checkScalars は、書いたとおりの文字列として読めない書き方を断る。
// YAML のライブラリは、引用符の無い 0644 や 1.10 を数として読んでから文字列に直すため、
// choice やテキストに書いた値が黙って 420 や 1.1 に変わる。アンカーとエイリアスも、
// params の中を読み直すときに引き継がれないので使わない。
func checkScalars(data []byte) error {
	f, err := parser.ParseBytes(data, 0)
	if err != nil {
		return err
	}
	var bad error
	for _, doc := range f.Docs {
		ast.Walk(visitor(func(n ast.Node) bool {
			if bad != nil {
				return false
			}
			line := n.GetToken().Position.Line
			switch n := n.(type) {
			case *ast.IntegerNode:
				if !decimalInt.MatchString(n.GetToken().Value) {
					bad = fmt.Errorf("%d 行目: %s は引用符で囲む（書いたとおりの文字列として読めない）", line, n.GetToken().Value)
				}
			case *ast.FloatNode, *ast.InfinityNode, *ast.NanNode:
				bad = fmt.Errorf("%d 行目: %s は引用符で囲む（小数は使わない）", line, n.GetToken().Value)
			case *ast.BoolNode:
				if v := n.GetToken().Value; v != "true" && v != "false" {
					bad = fmt.Errorf("%d 行目: %s は引用符で囲む", line, v)
				}
			case *ast.AnchorNode, *ast.AliasNode, *ast.MergeKeyNode, *ast.TagNode:
				bad = fmt.Errorf("%d 行目: アンカー・エイリアス・タグは使わない", line)
			case *ast.SequenceNode:
				for _, v := range n.Values {
					if _, ok := v.(*ast.NullNode); ok {
						bad = fmt.Errorf("%d 行目: 並びに空の値（~ や null）を書かない", v.GetToken().Position.Line)
					}
				}
			}
			return bad == nil
		}), doc)
	}
	return bad
}

type visitor func(ast.Node) bool

func (v visitor) Visit(n ast.Node) ast.Visitor {
	if v(n) {
		return v
	}
	return nil
}

var (
	idPattern        = regexp.MustCompile(`^[A-Z]+-[0-9]+$`)
	localIDPattern   = regexp.MustCompile(`^[a-z0-9][a-z0-9-]*$`)
	paramName        = regexp.MustCompile(`^[a-z][a-z0-9_]*$`)
	hostnamePattern  = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$`)
	sources          = []string{"alert", "inquiry", "request"}
	difficulties     = []string{"easy", "medium", "hard"}
	genres           = []string{"log", "process", "service", "storage", "network"}
	errNoTicketFiles = errors.New("ticket.yaml が無い")
)

// Load は 1 件分のディレクトリを読み、形を確かめる。
func Load(dir string) (*Ticket, error) {
	files := map[string]string{}
	for _, name := range []string{"ticket.yaml", "setup.sh", "verify.sh", "fix.sh"} {
		b, err := os.ReadFile(filepath.Join(dir, name))
		if name == "ticket.yaml" && errors.Is(err, os.ErrNotExist) {
			return nil, fmt.Errorf("%s: %w", dir, errNoTicketFiles)
		}
		if err != nil {
			return nil, fmt.Errorf("%s: %w", dir, err)
		}
		files[name] = string(b)
	}
	t, err := parseFiles(dir, filepath.Base(dir), files)
	if err != nil {
		return nil, err
	}
	t.Dir = dir
	return t, nil
}

// FromFiles は、配信で受け取った 1 件分のファイル（名前と中身）を、Load と同じ検査で読む。
// アプリが使わない fix.sh だけは、無くてもよい（docs/design.md 11.2）。
func FromFiles(id string, files map[string]string) (*Ticket, error) {
	for _, name := range []string{"ticket.yaml", "setup.sh", "verify.sh"} {
		if _, ok := files[name]; !ok {
			return nil, fmt.Errorf("%s: %s が無い", id, name)
		}
	}
	return parseFiles(id, id, files)
}

// parseFiles は、ファイルの中身から Ticket を作って確かめる。label はエラーに出す場所。
func parseFiles(label, id string, files map[string]string) (*Ticket, error) {
	data := []byte(files["ticket.yaml"])
	var t Ticket
	if err := checkScalars(data); err != nil {
		return nil, fmt.Errorf("%s/ticket.yaml: %w", label, err)
	}
	if err := yaml.UnmarshalWithOptions(data, &t, yaml.DisallowUnknownField()); err != nil {
		return nil, fmt.Errorf("%s/ticket.yaml: %w", label, err)
	}
	if len(t.TargetRaw) != 2 {
		return nil, fmt.Errorf("%s/ticket.yaml: target_minutes は [最小, 最大] で書く", label)
	}
	t.TargetMinutes = [2]int{t.TargetRaw[0], t.TargetRaw[1]}
	t.Revision = 1
	if t.RevisionRaw != nil {
		t.Revision = *t.RevisionRaw
	}
	t.Scripts = Scripts{Setup: files["setup.sh"], Verify: files["verify.sh"], Fix: files["fix.sh"]}
	if err := t.validate(id); err != nil {
		return nil, fmt.Errorf("%s: %w", label, err)
	}
	return &t, nil
}

// LoadAll は root の下の、ticket.yaml を持つディレクトリをすべて読み、番号の順に返す。
func LoadAll(root string) ([]*Ticket, error) {
	entries, err := os.ReadDir(root)
	if err != nil {
		return nil, err
	}
	var ts []*Ticket
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		dir := filepath.Join(root, e.Name())
		if _, err := os.Stat(filepath.Join(dir, "ticket.yaml")); errors.Is(err, os.ErrNotExist) {
			continue
		}
		t, err := Load(dir)
		if err != nil {
			return nil, err
		}
		ts = append(ts, t)
	}
	sort.Slice(ts, func(i, j int) bool { return ts[i].ID < ts[j].ID })
	return ts, nil
}

// validate は ticket.yaml の必須項目・値の範囲・テンプレートの参照先・正解の指す先を確かめる。
func (t *Ticket) validate(dirName string) error {
	var errs []error
	fail := func(format string, args ...any) { errs = append(errs, fmt.Errorf(format, args...)) }
	switch {
	case !idPattern.MatchString(t.ID):
		fail("id %q は INC-2041 のような形にする", t.ID)
	case t.ID != dirName:
		fail("id %q がディレクトリ名 %q と違う", t.ID, dirName)
	}
	if t.Revision < 1 {
		fail("revision %d は 1 以上にする", t.Revision)
	}
	if t.Title == "" {
		fail("title が無い")
	}
	if !slices.Contains(sources, t.Source) {
		fail("source %q は %v のどれか", t.Source, sources)
	}
	if t.Reporter == "" {
		fail("reporter が無い")
	}
	if !hostnamePattern.MatchString(t.Host) {
		fail("host %q はホスト名に使えない", t.Host)
	}
	if t.ReceivedMinutes < 0 {
		fail("received_minutes が負")
	}
	if !slices.Contains(difficulties, t.Difficulty) {
		fail("difficulty %q は %v のどれか", t.Difficulty, difficulties)
	}
	if !slices.Contains(genres, t.Genre) {
		fail("genre %q は %v のどれか", t.Genre, genres)
	}
	if t.TargetMinutes[0] <= 0 || t.TargetMinutes[0] > t.TargetMinutes[1] {
		fail("target_minutes %v は [最小, 最大] で、0 より大きい", t.TargetMinutes)
	}
	seen := map[string]bool{}
	for _, p := range t.Params {
		switch {
		case !paramName.MatchString(p.Name):
			fail("params.%s: 名前は英小文字・数字・_ にする", p.Name)
		case seen[p.Name]:
			fail("params.%s が重複している", p.Name)
		case (p.Choice == nil) == (p.Int == nil):
			fail("params.%s: choice と int のどちらか 1 つを書く", p.Name)
		case p.Choice != nil && len(p.Choice) == 0:
			fail("params.%s: choice が空", p.Name)
		case p.Int != nil && p.Int[0] > p.Int[1]:
			fail("params.%s: int の最小が最大より大きい", p.Name)
		}
		seen[p.Name] = true
	}
	if t.Symptom == "" {
		fail("symptom が無い")
	}
	causeIDs := map[string]bool{}
	for _, c := range t.Causes {
		if !localIDPattern.MatchString(c.ID) || causeIDs[c.ID] {
			fail("causes の id %q が空・重複・使えない文字", c.ID)
		}
		if c.Text == "" {
			fail("causes.%s の text が無い", c.ID)
		}
		causeIDs[c.ID] = true
	}
	if len(t.Causes) < 2 {
		fail("causes は 2 つ以上")
	}
	if len(t.Variants) == 0 {
		fail("variants が無い")
	}
	variantIDs := map[string]bool{}
	for _, v := range t.Variants {
		if !localIDPattern.MatchString(v.ID) || variantIDs[v.ID] {
			fail("variants の id %q が空・重複・使えない文字", v.ID)
		}
		variantIDs[v.ID] = true
		if len(v.Correct) == 0 {
			fail("variants.%s: correct が空", v.ID)
		}
		for _, c := range v.Correct {
			if !causeIDs[c] {
				fail("variants.%s: correct の %q が causes に無い", v.ID, c)
			}
		}
		if len(v.Hints) < 1 || len(v.Hints) > 3 {
			fail("variants.%s: hints は 1〜3 段階", v.ID)
		}
		// ヒントの段階数は開く前から見えるので、variant ごとに変えると種類が分かってしまう（docs/design.md 2.1）
		if len(v.Hints) != len(t.Variants[0].Hints) {
			fail("variants.%s: hints の段階数を、すべての variant で揃える", v.ID)
		}
		if v.Explanation == "" || v.Steps == "" {
			fail("variants.%s: explanation と steps が要る", v.ID)
		}
	}
	for _, p := range t.Reproducible {
		if !filepath.IsAbs(p) {
			fail("reproducible_paths の %q は絶対パスにする", p)
		}
	}
	if len(errs) == 0 {
		tpl, err := t.parseTemplates()
		if err != nil {
			fail("%v", err)
		} else {
			t.templates = tpl
			// 参照先が無いテンプレートを、読み込みの時点で見つける
			for i := range t.Variants {
				if _, err := t.render(t.sampleParams(), &t.Variants[i]); err != nil {
					fail("%v", err)
				}
			}
		}
	}
	return errors.Join(errs...)
}

// sampleParams は各 param の最初の値。テンプレートの参照先を確かめるのに使う。
func (t *Ticket) sampleParams() map[string]string {
	m := map[string]string{}
	for _, p := range t.Params {
		if p.Choice != nil {
			m[p.Name] = p.Choice[0]
		} else {
			m[p.Name] = strconv.Itoa(p.Int[0])
		}
	}
	return m
}

// templates は、テキストの項目を text/template として読んだもの。
type templates struct {
	symptom *template.Template
	causes  []*template.Template
	// variant の id ごとの、hints・explanation・steps
	hints       map[string][]*template.Template
	explanation map[string]*template.Template
	steps       map[string]*template.Template
}

func parse(name, text string) (*template.Template, error) {
	tpl, err := template.New(name).Option("missingkey=error").Parse(text)
	if err != nil {
		return nil, fmt.Errorf("%s のテンプレート: %w", name, err)
	}
	return tpl, nil
}

func (t *Ticket) parseTemplates() (*templates, error) {
	tp := &templates{hints: map[string][]*template.Template{}, explanation: map[string]*template.Template{}, steps: map[string]*template.Template{}}
	var err error
	if tp.symptom, err = parse("symptom", t.Symptom); err != nil {
		return nil, err
	}
	for _, c := range t.Causes {
		x, err := parse("causes."+c.ID, c.Text)
		if err != nil {
			return nil, err
		}
		tp.causes = append(tp.causes, x)
	}
	for _, v := range t.Variants {
		for i, h := range v.Hints {
			x, err := parse(fmt.Sprintf("variants.%s.hints[%d]", v.ID, i), h)
			if err != nil {
				return nil, err
			}
			tp.hints[v.ID] = append(tp.hints[v.ID], x)
		}
		if tp.explanation[v.ID], err = parse("variants."+v.ID+".explanation", v.Explanation); err != nil {
			return nil, err
		}
		if tp.steps[v.ID], err = parse("variants."+v.ID+".steps", v.Steps); err != nil {
			return nil, err
		}
	}
	return tp, nil
}
