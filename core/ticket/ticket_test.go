package ticket

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/goccy/go-yaml"
)

const sample = "../session/testdata/tickets/TST-1"

func load(t *testing.T) *Ticket {
	t.Helper()
	tk, err := Load(sample)
	if err != nil {
		t.Fatal(err)
	}
	return tk
}

func TestInstantiateIsDeterministic(t *testing.T) {
	tk := load(t)
	a, err := tk.Instantiate(42)
	if err != nil {
		t.Fatal(err)
	}
	b, _ := tk.Instantiate(42)
	if !reflect.DeepEqual(a, b) {
		t.Fatal("同じ seed で内容が違う")
	}
	// seed で params・variant・選択肢の並び順が変わる
	seen := map[string]bool{}
	for seed := int64(1); seed <= 50; seed++ {
		in, _ := tk.Instantiate(seed)
		seen[in.Params["word"]+in.Variant.ID+in.Causes[0].ID] = true
	}
	if len(seen) < 4 {
		t.Fatalf("seed を変えても内容がほとんど変わらない: %v", seen)
	}
}

func TestInstantiateRendersTemplates(t *testing.T) {
	in, _ := load(t).Instantiate(1)
	w := in.Params["word"]
	if in.Symptom != w+" を確かめる" {
		t.Fatalf("symptom = %q", in.Symptom)
	}
	for _, c := range in.Causes {
		if c.ID == "a" && c.Text != "原因 A（"+w+"）" {
			t.Fatalf("cause a = %q", c.Text)
		}
	}
}

func TestSeedRange(t *testing.T) {
	tk := load(t)
	for _, seed := range []int64{0, -1, MaxSeed + 1} {
		if _, err := tk.Instantiate(seed); err == nil {
			t.Fatalf("seed %d を受け付けた", seed)
		}
	}
	for _, seed := range []int64{MinSeed, MaxSeed} {
		if _, err := tk.Instantiate(seed); err != nil {
			t.Fatalf("seed %d: %v", seed, err)
		}
	}
}

func TestVars(t *testing.T) {
	in, _ := load(t).Instantiate(3)
	got := in.Vars()
	want := []Var{{"PK_SEED", "3"}, {"PK_VARIANT", in.Variant.ID}, {"PK_PARAM_WORD", in.Params["word"]}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("Vars = %v", got)
	}
}

func TestCauseOK(t *testing.T) {
	in := &Instance{Variant: &Variant{Correct: []string{"a", "b"}}}
	for _, c := range []struct {
		sel  []string
		want bool
	}{{[]string{"a", "b"}, true}, {[]string{"b", "a"}, true}, {[]string{"a"}, false}, {[]string{"a", "b", "c"}, false}, {nil, false}} {
		if got := in.CauseOK(c.sel); got != c.want {
			t.Errorf("CauseOK(%v) = %v", c.sel, got)
		}
	}
}

// TestValidate は、ticket.yaml の形の誤りを読み込みの時点で断ることを確かめる。
func TestValidate(t *testing.T) {
	base, err := os.ReadFile(filepath.Join(sample, "ticket.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	cases := map[string][2]string{
		"未定義の params を参照":              {`symptom: "{{.word}} を確かめる"`, `symptom: "{{.nothing}}"`},
		"correct が causes に無い":         {"correct: [a]", "correct: [z]"},
		"correct が空":                   {"correct: [a]", "correct: []"},
		"difficulty が範囲外":              {"difficulty: easy", "difficulty: extreme"},
		"知らない項目":                       {"genre: log", "genre: log\nunknown: 1"},
		"ヒントが 4 段階":                    {"hints: [ヒント 1, ヒント 2, ヒント 3]\n    explanation: 解説 one", "hints: [1, 2, 3, 4]\n    explanation: 解説 one"},
		"id がディレクトリ名と違う":               {"id: TST-1", "id: TST-9"},
		"params の choice と int":        {`word: { choice: ["alpha", "beta"] }`, `word: { choice: ["a"], int: [1, 2] }`},
		"params の中の知らない項目":             {`word: { choice: ["alpha", "beta"] }`, `word: { choice: ["alpha"], extra: 1 }`},
		"target_minutes の要素が 3 つ":      {"target_minutes: [1, 2]", "target_minutes: [1, 2, 3]"},
		"target_minutes の要素が 1 つ":      {"target_minutes: [1, 2]", "target_minutes: [5]"},
		"引用符の無い 0 始まりの数":               {`word: { choice: ["alpha", "beta"] }`, `word: { choice: [0644, "beta"] }`},
		"引用符の無い小数":                     {`word: { choice: ["alpha", "beta"] }`, `word: { choice: [1.10, "beta"] }`},
		"引用符の無い 16 進数":                 {"id: TST-1", "id: 0x1F"},
		"並びの中の空の値":                     {`word: { choice: ["alpha", "beta"] }`, `word: { choice: ["alpha", ~] }`},
		"アンカーとエイリアス":                   {`word: { choice: ["alpha", "beta"] }`, "word: &w { choice: [\"alpha\", \"beta\"] }\n  other: *w"},
		"params の名前が明示キー":              {`word: { choice: ["alpha", "beta"] }`, "? word\n  : { choice: [\"alpha\", \"beta\"] }"},
		"2 つ目の variant のテンプレートの参照先が無い": {"explanation: 解説 two", "explanation: \"{{.nothing}}\""},
		"ヒントの段階数が variant で違う":         {"hints: [ヒント 1, ヒント 2, ヒント 3]\n    explanation: 解説 two", "hints: [ヒント 1, ヒント 2]\n    explanation: 解説 two"},
	}
	// 別の理由で断られていないことを、エラーの文で確かめるもの
	wantErr := map[string]string{
		"知らない項目":                  "unknown",
		"params の中の知らない項目":        "extra",
		"target_minutes の要素が 3 つ": "target_minutes",
		"引用符の無い 0 始まりの数":          "0644 は引用符で囲む",
		"引用符の無い小数":                "1.10 は引用符で囲む",
		"引用符の無い 16 進数":            "0x1F は引用符で囲む",
		"並びの中の空の値":                "空の値",
		"アンカーとエイリアス":              "アンカー",
		"params の名前が明示キー":         "params の名前は文字列で書く",
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			if !strings.Contains(string(base), c[0]) {
				t.Fatalf("元の ticket.yaml に %q が無い", c[0])
			}
			dir := filepath.Join(t.TempDir(), "TST-1")
			os.MkdirAll(dir, 0o755)
			for _, f := range []string{"setup.sh", "verify.sh", "fix.sh"} {
				b, _ := os.ReadFile(filepath.Join(sample, f))
				os.WriteFile(filepath.Join(dir, f), b, 0o644)
			}
			os.WriteFile(filepath.Join(dir, "ticket.yaml"), []byte(strings.Replace(string(base), c[0], c[1], 1)), 0o644)
			_, err := Load(dir)
			if err == nil {
				t.Fatal("誤りのある ticket.yaml を読めてしまった")
			}
			// TempDir のパスにはテスト名が入るので、パスを除いた文で確かめる
			if want, ok := wantErr[name]; ok && !strings.Contains(strings.ReplaceAll(err.Error(), dir, ""), want) {
				t.Fatalf("エラーに %q が無い: %v", want, err)
			}
		})
	}
	// 3 つのスクリプトのどれかが無いと断る
	dir := filepath.Join(t.TempDir(), "TST-1")
	os.MkdirAll(dir, 0o755)
	os.WriteFile(filepath.Join(dir, "ticket.yaml"), base, 0o644)
	if _, err := Load(dir); err == nil {
		t.Fatal("スクリプトの無いチケットを読めてしまった")
	}
}

// decodeParams は params の部分だけを、Load と同じ設定で読む。
func decodeParams(t *testing.T, src string) (Params, error) {
	t.Helper()
	var v struct {
		Params Params `yaml:"params"`
	}
	err := yaml.UnmarshalWithOptions([]byte(src), &v, yaml.DisallowUnknownField())
	return v.Params, err
}

// 乱数は params の定義順に引くので（docs/design.md 2.2）、名前の順に並べ替えてはならない
func TestParamsKeepDefinitionOrder(t *testing.T) {
	p, err := decodeParams(t, "params:\n  z: { int: [1, 3] }\n  a: { choice: [x, y] }\n  m: { choice: [k] }\n")
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, x := range p {
		names = append(names, x.Name)
	}
	if want := []string{"z", "a", "m"}; !reflect.DeepEqual(names, want) {
		t.Fatalf("params の順 = %v、want %v", names, want)
	}
}

func TestParamsErrorHasLine(t *testing.T) {
	_, err := decodeParams(t, "# 1 行目\nparams:\n  a: { choice: [x] }\n  b: { int: [1] }\n")
	if err == nil || !strings.Contains(err.Error(), "4 行目") {
		t.Fatalf("エラーに 4 行目が出ない: %v", err)
	}
	_, err = decodeParams(t, "params:\n  - a\n")
	if err == nil || !strings.Contains(err.Error(), "行目") {
		t.Fatalf("対応表でない params のエラーに行番号が出ない: %v", err)
	}
}
