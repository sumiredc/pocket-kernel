// Package delivery は、チケットの配信の形式と、端末での検証・保存・版の選択（docs/design.md 11 章）。
// 配るファイルを作る cmd/ticketpack と、受け取るアプリ（mobile）が同じ型を使う。
package delivery

import (
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"unicode/utf8"

	"github.com/sumiredc/pocket-kernel/core/ticket"
)

const (
	// Format は一覧の形式の版。
	Format = 1
	// MaxIndexSize と MaxTicketSize は、受け取る大きさの上限（バイト）。
	MaxIndexSize  = 1 << 20
	MaxTicketSize = 256 << 10

	// 同じ鍵の別の用途の署名を使い回されないよう、署名の対象の頭に付ける
	signPrefix = "pocket-kernel-tickets-v1\n"
)

// fileNames はチケットのファイルに入れるもの。fix.sh は配らない。
var fileNames = []string{"ticket.yaml", "setup.sh", "verify.sh"}

var (
	// 番号は保存するファイルの名前にも使うので、受け取った値をここで絞る
	idPattern  = regexp.MustCompile(`^[A-Z]{2,8}-[0-9]{1,8}$`)
	shaPattern = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

// Envelope は index.json の形。Payload は Index の JSON のバイト列で、署名はこのバイト列に対して付ける。
type Envelope struct {
	Key       int    `json:"key"`
	Payload   []byte `json:"payload"`
	Signature []byte `json:"signature"`
}

// Index は一覧の本文。
type Index struct {
	Format    int     `json:"format"`
	Serial    int64   `json:"serial"`
	Tickets   []Entry `json:"tickets"`
	Withdrawn []Ref   `json:"withdrawn"`
}

// Ref はチケットの 1 つの版。
type Ref struct {
	ID       string `json:"id"`
	Revision int    `json:"revision"`
}

// Check は番号と版の形を確かめる。
func (r Ref) Check() error {
	switch {
	case !idPattern.MatchString(r.ID):
		return fmt.Errorf("delivery: id %q の形が違う", r.ID)
	case r.Revision < 1:
		return fmt.Errorf("delivery: %s の revision %d は 1 以上にする", r.ID, r.Revision)
	}
	return nil
}

// Entry は一覧の 1 行。
type Entry struct {
	Ref
	SHA256    string `json:"sha256"`
	Size      int    `json:"size"`
	MinBuild  int    `json:"min_build"`
	MaxBuild  int    `json:"max_build,omitempty"` // 0 は上限なし
	Published string `json:"published"`
}

// Usable は、ビルド番号 build のアプリで使えるかを返す。
func (e Entry) Usable(build int) bool {
	return e.MinBuild <= build && (e.MaxBuild == 0 || build <= e.MaxBuild)
}

// Check は行の値の形を確かめる。
func (e Entry) Check() error {
	if err := e.Ref.Check(); err != nil {
		return err
	}
	switch {
	case !shaPattern.MatchString(e.SHA256):
		return fmt.Errorf("delivery: %s の sha256 の形が違う", e.ID)
	case e.Size < 1 || e.Size > MaxTicketSize:
		return fmt.Errorf("delivery: %s の大きさ %d が範囲の外", e.ID, e.Size)
	case e.MinBuild < 1 || (e.MaxBuild != 0 && e.MaxBuild < e.MinBuild):
		return fmt.Errorf("delivery: %s のビルド番号の範囲 %d〜%d が正しくない", e.ID, e.MinBuild, e.MaxBuild)
	}
	return nil
}

func signed(payload []byte) []byte { return append([]byte(signPrefix), payload...) }

// Sign は一覧に署名し、index.json の中身を返す。
func Sign(ix Index, key int, priv ed25519.PrivateKey) ([]byte, error) {
	payload, err := encode(ix)
	if err != nil {
		return nil, err
	}
	b, err := encode(Envelope{Key: key, Payload: payload, Signature: ed25519.Sign(priv, signed(payload))})
	if err != nil {
		return nil, err
	}
	if len(b) > MaxIndexSize {
		return nil, fmt.Errorf("delivery: 一覧が %d バイトで、上限の %d を超える", len(b), MaxIndexSize)
	}
	return b, nil
}

// Open は index.json の署名を keys で確かめ、鍵の番号と本文を返す。
func Open(data []byte, keys map[int]ed25519.PublicKey) (int, *Index, error) {
	if len(data) > MaxIndexSize {
		return 0, nil, fmt.Errorf("delivery: 一覧が大きすぎる（%d バイト）", len(data))
	}
	var e Envelope
	if err := json.Unmarshal(data, &e); err != nil {
		return 0, nil, fmt.Errorf("delivery: 一覧の封筒を読めない: %w", err)
	}
	pub, ok := keys[e.Key]
	if !ok {
		return 0, nil, fmt.Errorf("delivery: 鍵 %d を知らない", e.Key)
	}
	if !ed25519.Verify(pub, signed(e.Payload), e.Signature) {
		return 0, nil, errors.New("delivery: 一覧の署名が合わない")
	}
	var ix Index
	if err := json.Unmarshal(e.Payload, &ix); err != nil {
		return 0, nil, fmt.Errorf("delivery: 一覧の本文を読めない: %w", err)
	}
	if ix.Format != Format {
		return 0, nil, fmt.Errorf("delivery: 一覧の形式 %d を知らない", ix.Format)
	}
	return e.Key, &ix, nil
}

// ticketFile は tickets/<sha256>.json の形。
type ticketFile struct {
	Ref
	Files map[string]string `json:"files"`
}

// EncodeTicket は、配るチケットのファイルを作る。同じ中身なら同じバイト列になる。
func EncodeTicket(ref Ref, files map[string]string) ([]byte, error) {
	f := ticketFile{Ref: ref, Files: map[string]string{}}
	for _, n := range fileNames {
		// JSON にすると正しくないバイトが別の文字に置き換わり、品質テストに通ったものと違う中身を配ってしまう
		if !utf8.ValidString(files[n]) {
			return nil, fmt.Errorf("delivery: %s の %s に UTF-8 でないバイトがある", ref.ID, n)
		}
		f.Files[n] = files[n]
	}
	b, err := encode(f)
	if err != nil {
		return nil, err
	}
	if len(b) > MaxTicketSize {
		return nil, fmt.Errorf("delivery: %s が %d バイトで、上限の %d を超える", ref.ID, len(b), MaxTicketSize)
	}
	return b, nil
}

// DecodeTicket は、受け取ったチケットのファイルが一覧の行のものかを確かめて読む。
func DecodeTicket(e Entry, data []byte) (t *ticket.Ticket, err error) {
	// YAML のライブラリが想定外の入力で panic しても、1 件の誤りでアプリ全体を落とさない
	defer func() {
		if r := recover(); r != nil {
			t, err = nil, fmt.Errorf("delivery: %s を読めない: %v", e.ID, r)
		}
	}()
	if len(data) != e.Size {
		return nil, fmt.Errorf("delivery: %s の大きさが %d で、一覧の %d と違う", e.ID, len(data), e.Size)
	}
	if Sum(data) != e.SHA256 {
		return nil, fmt.Errorf("delivery: %s の SHA-256 が一覧と違う", e.ID)
	}
	var f ticketFile
	if err := json.Unmarshal(data, &f); err != nil {
		return nil, fmt.Errorf("delivery: %s を読めない: %w", e.ID, err)
	}
	if f.Ref != e.Ref {
		return nil, fmt.Errorf("delivery: 中身が %v で、一覧の %v と違う", f.Ref, e.Ref)
	}
	if len(f.Files) != len(fileNames) {
		return nil, fmt.Errorf("delivery: %s に入っているファイルが %v ではない", e.ID, fileNames)
	}
	t, err = ticket.FromFiles(e.ID, f.Files)
	if err != nil {
		return nil, fmt.Errorf("delivery: %w", err)
	}
	if t.Revision != e.Revision {
		return nil, fmt.Errorf("delivery: %s の ticket.yaml の revision が %d で、一覧の %d と違う", e.ID, t.Revision, e.Revision)
	}
	return t, nil
}

// Sum は SHA-256 を 16 進の文字列で返す。
func Sum(b []byte) string {
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}

func encode(v any) ([]byte, error) {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return nil, err
	}
	return bytes.TrimRight(b.Bytes(), "\n"), nil
}
