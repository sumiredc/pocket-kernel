package ticket

import (
	"fmt"
	"maps"
	"math/rand/v2"
	"slices"
	"strconv"
	"strings"
	"text/template"
)

// MinSeed と MaxSeed は seed に使える範囲（docs/design.md 2.2）。画面に出して書き写せる長さに収める。
const (
	MinSeed = 1
	MaxSeed = 1<<31 - 1
)

// Instance は seed で具体化した 1 回分のチケット。
type Instance struct {
	Ticket  *Ticket
	Seed    int64
	Params  map[string]string
	Variant *Variant

	Symptom string
	// Causes は、seed で決めた並び順の選択肢。text は具体化してある。
	Causes      []Cause
	Hints       []string
	Explanation string
	Steps       string
}

// Var はスクリプトの先頭に書き足す変数。
type Var struct {
	Name, Value string
}

// pcgStream は PCG の 2 つ目の種。seed だけで決まるよう、定数にする。
const pcgStream = 0x706f636b6574 // "pocket"

// Instantiate は seed から params の値・故障の種類・選択肢の並び順を決め、テキストを具体化する。
// 乱数は params の定義順 → variant → 選択肢の並び順の順に引く。順序を変えると、同じ seed で別の内容になる。
func (t *Ticket) Instantiate(seed int64) (*Instance, error) {
	if seed < MinSeed || seed > MaxSeed {
		return nil, fmt.Errorf("ticket: seed %d は %d〜%d の範囲で選ぶ", seed, MinSeed, MaxSeed)
	}
	rng := rand.New(rand.NewPCG(uint64(seed), pcgStream))
	params := map[string]string{}
	for _, p := range t.Params {
		if p.Choice != nil {
			params[p.Name] = p.Choice[rng.IntN(len(p.Choice))]
		} else {
			params[p.Name] = strconv.Itoa(p.Int[0] + rng.IntN(p.Int[1]-p.Int[0]+1))
		}
	}
	variant := &t.Variants[rng.IntN(len(t.Variants))]
	order := rng.Perm(len(t.Causes))

	inst, err := t.render(params, variant)
	if err != nil {
		return nil, err
	}
	inst.Seed = seed
	causes := make([]Cause, len(order))
	for i, j := range order {
		causes[i] = inst.Causes[j]
	}
	inst.Causes = causes
	return inst, nil
}

// render は、params と variant で各テキストを具体化する。選択肢は定義の順のまま返す。
func (t *Ticket) render(params map[string]string, v *Variant) (*Instance, error) {
	data := maps.Clone(params)
	exec := func(tpl *template.Template) (string, error) {
		var b strings.Builder
		if err := tpl.Execute(&b, data); err != nil {
			return "", fmt.Errorf("ticket: %s: %w", t.ID, err)
		}
		return b.String(), nil
	}
	inst := &Instance{Ticket: t, Params: params, Variant: v}
	var err error
	if inst.Symptom, err = exec(t.templates.symptom); err != nil {
		return nil, err
	}
	for i, c := range t.Causes {
		text, err := exec(t.templates.causes[i])
		if err != nil {
			return nil, err
		}
		inst.Causes = append(inst.Causes, Cause{ID: c.ID, Text: text})
	}
	for _, h := range t.templates.hints[v.ID] {
		text, err := exec(h)
		if err != nil {
			return nil, err
		}
		inst.Hints = append(inst.Hints, text)
	}
	if inst.Explanation, err = exec(t.templates.explanation[v.ID]); err != nil {
		return nil, err
	}
	if inst.Steps, err = exec(t.templates.steps[v.ID]); err != nil {
		return nil, err
	}
	return inst, nil
}

// Vars はスクリプトの先頭に書き足す変数（PK_SEED・PK_VARIANT・PK_PARAM_<名前>）。
func (in *Instance) Vars() []Var {
	vars := []Var{{"PK_SEED", strconv.FormatInt(in.Seed, 10)}, {"PK_VARIANT", in.Variant.ID}}
	for _, p := range in.Ticket.Params {
		vars = append(vars, Var{"PK_PARAM_" + strings.ToUpper(p.Name), in.Params[p.Name]})
	}
	return vars
}

// CauseOK は、選ばれた選択肢の id の集合が、この故障の種類の正解の集合と一致するかを返す（PRD UC-5）。
func (in *Instance) CauseOK(selected []string) bool {
	got := slices.Clone(selected)
	slices.Sort(got)
	got = slices.Compact(got)
	want := slices.Clone(in.Variant.Correct)
	slices.Sort(want)
	return slices.Equal(got, want)
}

// CorrectCauses は正解の選択肢を、具体化した文で返す。
func (in *Instance) CorrectCauses() []Cause {
	var cs []Cause
	for _, c := range in.Causes {
		if slices.Contains(in.Variant.Correct, c.ID) {
			cs = append(cs, c)
		}
	}
	return cs
}
