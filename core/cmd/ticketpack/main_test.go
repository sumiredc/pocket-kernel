package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/sumiredc/pocket-kernel/core/delivery"
)

const samples = "../../../tickets-sample"

var now = time.Date(2027, 1, 10, 0, 0, 0, 0, time.UTC)

type env struct {
	t   *testing.T
	dir string
	pub string
}

func (e *env) path(p string) string { return filepath.Join(e.dir, p) }

func (e *env) run(at time.Time, args ...string) (string, error) {
	var out bytes.Buffer
	err := run(args, &out, at)
	return out.String(), err
}

func (e *env) ok(at time.Time, args ...string) string {
	e.t.Helper()
	out, err := e.run(at, args...)
	if err != nil {
		e.t.Fatalf("%v: %v", args, err)
	}
	return out
}

// fails は、エラーに want が出ることも確かめる。別の理由で失敗して通るのを防ぐ。
func (e *env) fails(want string, at time.Time, args ...string) {
	e.t.Helper()
	_, err := e.run(at, args...)
	if err == nil || !strings.Contains(err.Error(), want) {
		e.t.Fatalf("%v: エラー = %v、期待 = %q", args, err, want)
	}
}

func (e *env) write(p, body string) string {
	e.t.Helper()
	if err := os.WriteFile(e.path(p), []byte(body), 0o644); err != nil {
		e.t.Fatal(err)
	}
	return e.path(p)
}

// edit は、見本の写しの ticket.yaml を書き換える。
func (e *env) edit(dir string, rev, comment string) {
	e.t.Helper()
	p := filepath.Join("tickets", dir, "ticket.yaml")
	b, err := os.ReadFile(e.path(p))
	if err != nil {
		e.t.Fatal(err)
	}
	s := strings.TrimPrefix(string(b), "revision: 2\n")
	if rev != "" {
		s = "revision: " + rev + "\n" + s
	}
	e.write(p, s+comment)
}

func setup(t *testing.T) *env {
	// 製品の公開鍵と番号がぶつからないよう、その場で作った鍵だけを信用する
	embedded := delivery.PublicKeys
	delivery.PublicKeys = nil
	t.Cleanup(func() { delivery.PublicKeys = embedded })
	e := &env{t: t, dir: t.TempDir()}
	if err := os.CopyFS(e.path("tickets"), os.DirFS(samples)); err != nil {
		t.Fatal(err)
	}
	out := e.ok(now, "keygen", "-out", e.path("key"))
	e.pub = "1:" + strings.TrimSpace(out[strings.Index(out, "\n"):])
	key, err := os.ReadFile(e.path("key"))
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(out, strings.TrimSpace(string(key))) {
		t.Fatal("keygen が秘密鍵を出力した")
	}
	t.Setenv(keyEnv, string(key))
	return e
}

const one = `{"id": "INC-2041", "min_build": 20, "published": "2027-01-10"}`

func (e *env) build(manifest, out string, extra ...string) (string, error) {
	if !slices.Contains(extra, "-bundled") {
		extra = append(slices.Clone(extra), "-no-bundled")
	}
	return e.run(now, append([]string{"build", "-pub", e.pub, "-tickets", e.path("tickets"), "-manifest", e.write(out+".json", manifest),
		"-out", e.path(out), "-index", e.path(out + ".index")}, extra...)...)
}

func (e *env) release(at time.Time, manifest, out string, extra ...string) {
	e.t.Helper()
	if _, err := e.build(manifest, out, extra...); err != nil {
		e.t.Fatal(err)
	}
	e.ok(at, append([]string{"sign", "-pub", e.pub, "-in", e.path(out + ".index"), "-dir", e.path(out), "-key", "1", "-no-server-time"}, extra...)...)
}

func TestReleaseHasOnlyListedFiles(t *testing.T) {
	e := setup(t)
	e.release(now, `{"tickets": [`+one+`]}`, "v1", "-first")
	e.ok(now, "verify", "-pub", e.pub, "-dir", e.path("v1"))
	err := filepath.WalkDir(e.path("v1"), func(p string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		b, err := os.ReadFile(p)
		if bytes.Contains(b, []byte("fix.sh")) || bytes.Contains(b, []byte("INC-2087")) {
			t.Errorf("%s に fix.sh か、配らないチケットがある", p)
		}
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	e.write("v1/tickets/extra.json", "{}")
	e.fails("一覧に無いファイル", now, "verify", "-pub", e.pub, "-dir", e.path("v1"))
}

func TestBuildRejects(t *testing.T) {
	e := setup(t)
	e.release(now, `{"tickets": [`+one+`, {"id": "INC-2087", "min_build": 20, "max_build": 30, "published": "2027-01-10"}]}`, "v0", "-first")
	// INC-1 は同梱だけにあった
	shipped := e.write("shipped.json", `[{"id": "INC-1", "revision": 1, "sha256": ""}]`)
	if _, err := e.build(`{"tickets": [`+one+`, {"id": "INC-2087", "min_build": 20, "max_build": 30, "published": "2027-01-10"}], "withdrawn": [{"id": "INC-1", "revision": 1}]}`, "v1", "-prev", e.path("v0/index.json"), "-bundled", shipped); err != nil {
		t.Fatal(err)
	}
	e.ok(now.Add(time.Hour), "sign", "-pub", e.pub, "-in", e.path("v1.index"), "-dir", e.path("v1"), "-key", "1", "-prev", e.path("v0/index.json"), "-no-server-time")
	prev := e.path("v1/index.json")
	keep := `, {"id": "INC-2087", "min_build": 20, "published": "2027-01-10"}`
	w := `, "withdrawn": [{"id": "INC-1", "revision": 1}]}`
	for i, c := range []struct{ name, manifest, want string }{
		{"番号の消失", `{"tickets": [` + one + `]` + w, "INC-2087 が、取り下げの行が無いまま、ビルド 20"},
		{"一部のビルドで消失", `{"tickets": [` + one + `, {"id": "INC-2087", "min_build": 25, "published": "2027-01-10"}]` + w, "INC-2087 が、取り下げの行が無いまま、ビルド 20"},
		{"取り下げの消失", `{"tickets": [` + one + keep + `]}`, "取り下げが消えている"},
		{"同じ版が 2 行", `{"tickets": [` + one + `, ` + one + keep + `]` + w, "2 行ある"},
		{"配りながら取り下げ", `{"tickets": [` + one + keep + `], "withdrawn": [{"id": "INC-1", "revision": 1}, {"id": "INC-2087", "revision": 1}]}`, "取り下げの行にも当たる"},
		{"取り下げの番号の書き間違い", `{"tickets": [` + one + keep + `], "withdrawn": [{"id": "INC-1", "revision": 1}, {"id": "inc-2087", "revision": 1}]}`, "形が違う"},
		{"知らない番号の取り下げ", `{"tickets": [` + one + keep + `], "withdrawn": [{"id": "INC-1", "revision": 1}, {"id": "INC-9", "revision": 1}]}`, "INC-9 は、配ったことも"},
		{"min_build が無い", `{"tickets": [{"id": "INC-2041", "published": "2027-01-10"}` + keep + `]` + w, "範囲"},
		{"公開した日が無い", `{"tickets": [{"id": "INC-2041", "min_build": 20}` + keep + `]` + w, "published"},
		{"外のディレクトリ", `{"tickets": [{"id": "INC-2041", "dir": "../x", "min_build": 20, "published": "2027-01-10"}]` + w, "相対パス"},
		{"知らない項目", `{"tickets": [], "x": 1}`, "unknown field"},
	} {
		t.Run(c.name, func(t *testing.T) {
			_, err := e.build(c.manifest, "bad"+string(rune('a'+i)), "-prev", prev)
			if err == nil || !strings.Contains(err.Error(), c.want) {
				t.Fatalf("エラー = %v、期待 = %q", err, c.want)
			}
		})
	}
	if _, err := e.build(`{"tickets": [`+one+`], "withdrawn": [{"id": "INC-1", "revision": 1}, {"id": "INC-2087", "revision": 1}]}`, "ok", "-prev", prev); err != nil {
		t.Fatalf("取り下げの行を足しても断られた: %v", err)
	}
	if _, err := e.build(`{"tickets": [`+one+`]}`, "none"); err == nil {
		t.Fatal("-prev も -first も無いのに作れた")
	}
}

func TestChangedContentNeedsNewRevision(t *testing.T) {
	e := setup(t)
	e.release(now, `{"tickets": [`+one+`]}`, "v1", "-first")
	shipped := e.write("shipped.json", e.ok(now, "list", "-tickets", e.path("tickets")))
	e.edit("INC-2041", "", "# 直した\n")
	m := `{"tickets": [` + one + `]}`
	if _, err := e.build(m, "a", "-prev", e.path("v1/index.json")); err == nil || !strings.Contains(err.Error(), "配っているものと違う") {
		t.Fatalf("エラー = %v", err)
	}
	if _, err := e.build(m, "b", "-first", "-bundled", shipped); err == nil || !strings.Contains(err.Error(), "同梱したものと中身が違う") {
		t.Fatalf("エラー = %v", err)
	}
	e.edit("INC-2041", "2", "")
	e.release(now.Add(time.Hour), m, "v2", "-prev", e.path("v1/index.json"))
	// 前の中身に戻すときも、版は上げる
	e.edit("INC-2041", "", "")
	if _, err := e.build(m, "c", "-prev", e.path("v2/index.json")); err == nil || !strings.Contains(err.Error(), "版が 2 から 1 に戻る") {
		t.Fatalf("エラー = %v", err)
	}
	if _, err := e.run(now, "build", "-pub", e.pub, "-tickets", e.path("tickets"), "-manifest", e.path("v2.json"), "-out", e.path("d"), "-index", e.path("d.index"), "-first"); err == nil || !strings.Contains(err.Error(), "-no-bundled") {
		t.Fatalf("-bundled の渡し忘れ: エラー = %v", err)
	}
	var env delivery.Envelope
	b, _ := os.ReadFile(e.path("v2/index.json"))
	if err := json.Unmarshal(b, &env); err != nil || !bytes.Contains(env.Payload, []byte(`"revision":2`)) {
		t.Fatalf("版が上がっていない: %v %s", err, env.Payload)
	}
}

func TestSignRejects(t *testing.T) {
	e := setup(t)
	e.release(now, `{"tickets": [`+one+`]}`, "v1", "-first")
	if _, err := e.build(`{"tickets": [`+one+`]}`, "v2", "-prev", e.path("v1/index.json")); err != nil {
		t.Fatal(err)
	}
	args := []string{"sign", "-pub", e.pub, "-in", e.path("v2.index"), "-dir", e.path("v2"), "-prev", e.path("v1/index.json"), "-key", "1"}
	e.fails("-no-server-time", now, append(args, "-server-time", "")...)
	noCheck := append(slices.Clone(args), "-no-server-time")
	e.fails("大きくない", now, noCheck...)
	later := now.Add(time.Hour)
	e.fails("ずれている", later, append(args, "-server-time", now.Format("Mon, 02 Jan 2006 15:04:05 GMT"))...)
	e.fails("合わない", later, append(noCheck, "-key", "2")...)
	key := os.Getenv(keyEnv)
	t.Setenv(keyEnv, "")
	e.fails(keyEnv, later, noCheck...)
	t.Setenv(keyEnv, key)
	if _, err := os.Stat(e.path("v2/index.json")); err == nil {
		t.Fatal("断ったのに index.json がある")
	}
	e.ok(later, append(args, "-server-time", later.Format("Mon, 02 Jan 2006 15:04:05 GMT"))...)
}

// 配る中身が、品質テストに通った元のファイルと変わらないこと
func TestBuildRejectsInvalidUTF8(t *testing.T) {
	e := setup(t)
	e.write("tickets/INC-2041/setup.sh", "printf '\x83\x65'\n")
	if _, err := e.build(`{"tickets": [`+one+`]}`, "v1", "-first"); err == nil || !strings.Contains(err.Error(), "UTF-8") {
		t.Fatalf("エラー = %v", err)
	}
}
