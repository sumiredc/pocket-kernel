package session

import (
	"slices"

	"github.com/sumiredc/pocket-kernel/core/ticket"
)

// View は対応中の Swift に渡す情報（docs/design.md 3 章の SessionView）。
// 正解・解説・模範手順の欄を持たせないことで、型で答えを守る。
type View struct {
	State           State       `json:"state"`
	ID              string      `json:"id"`
	Title           string      `json:"title"`
	Source          string      `json:"source"`
	Reporter        string      `json:"reporter"`
	Host            string      `json:"host"`
	ReceivedMinutes int         `json:"received_minutes"`
	Difficulty      string      `json:"difficulty"`
	Genre           string      `json:"genre"`
	TargetMinutes   [2]int      `json:"target_minutes"`
	Seed            int64       `json:"seed"`
	Symptom         string      `json:"symptom"`
	Causes          []CauseView `json:"causes"`
	HintTotal       int         `json:"hint_total"`
	Hints           []string    `json:"hints"` // 開いたヒントの文
	Reports         int         `json:"reports"`
}

// CauseView は選択肢 1 つ。
type CauseView struct {
	ID   string `json:"id"`
	Text string `json:"text"`
}

// Outcome は報告や対応の結果。
const (
	OutcomeResolved   = "resolved"
	OutcomeRejected   = "rejected"
	OutcomeUnverified = "unverified"
	OutcomeGaveUp     = "gave_up"
)

// ReportResult は Report の結果。差し戻しのときだけ、どちらを満たしていないかを返す。
type ReportResult struct {
	Outcome string `json:"outcome"`
	Reports int    `json:"reports"`
	EnvOK   *bool  `json:"env_ok,omitempty"`
	CauseOK *bool  `json:"cause_ok,omitempty"`
}

// Review は終了した対応の結果。正解を含む。
type Review struct {
	Outcome     string      `json:"outcome"`
	ID          string      `json:"id"`
	Seed        int64       `json:"seed"`
	HintsOpened int         `json:"hints_opened"`
	Reports     int         `json:"reports"`
	Correct     []CauseView `json:"correct"`
	Explanation string      `json:"explanation"`
	Steps       string      `json:"steps"`
	History     []string    `json:"history"`
}

func causeViews(cs []ticket.Cause) []CauseView {
	out := make([]CauseView, 0, len(cs))
	for _, c := range cs {
		out = append(out, CauseView{ID: c.ID, Text: c.Text})
	}
	return out
}

// view は e.mu を持って呼ぶ。
func (e *Engine) view() View {
	return newView(e.inst, e.state, e.hints, e.reports)
}

// PreviewView は、環境を起動する前に見せる内容（PRD UC-2）。状態は空き、ヒントの段階数と報告の回数は 0。
// VM を使わないので、Engine がどの状態でも作れる。
func PreviewView(inst *ticket.Instance) View {
	return newView(inst, StateIdle, 0, 0)
}

func newView(inst *ticket.Instance, state State, hints, reports int) View {
	t := inst.Ticket
	return View{
		State: state, ID: t.ID, Title: t.Title, Source: t.Source, Reporter: t.Reporter, Host: t.Host,
		ReceivedMinutes: t.ReceivedMinutes, Difficulty: t.Difficulty, Genre: t.Genre, TargetMinutes: t.TargetMinutes,
		Seed: inst.Seed, Symptom: inst.Symptom, Causes: causeViews(inst.Causes),
		HintTotal: len(inst.Hints), Hints: slices.Clone(inst.Hints[:hints]), Reports: reports,
	}
}

// review は e.mu を持って呼ぶ。
func (e *Engine) review() Review {
	return Review{
		Outcome: e.outcome, ID: e.inst.Ticket.ID, Seed: e.inst.Seed, HintsOpened: e.hints, Reports: e.reports,
		Correct: causeViews(e.inst.CorrectCauses()), Explanation: e.inst.Explanation, Steps: e.inst.Steps,
		// 1 つも打っていなくても null ではなく [] にする。Swift は配列として読むため
		History: append([]string{}, e.history...),
	}
}
