package main

import (
	"archive/tar"
	"bytes"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/hex"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// tarFile はテストで作るアーカイブの 1 つのファイル。link があればシンボリックリンク。
type tarFile struct {
	body string
	exec bool
	link string
}

func makeTar(t *testing.T, files map[string]tarFile) *bytes.Reader {
	t.Helper()
	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	for _, name := range sortedKeys(files) {
		f := files[name]
		h := &tar.Header{Name: name, Mode: 0o644, Size: int64(len(f.body)), Typeflag: tar.TypeReg}
		if f.exec {
			h.Mode = 0o755
		}
		if f.link != "" {
			h.Typeflag, h.Linkname, h.Size = tar.TypeSymlink, f.link, 0
		}
		if err := tw.WriteHeader(h); err != nil {
			t.Fatal(err)
		}
		if f.link == "" {
			if _, err := tw.Write([]byte(f.body)); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	return bytes.NewReader(buf.Bytes())
}

func sha256Hex(s string) string { b := sha256.Sum256([]byte(s)); return hex.EncodeToString(b[:]) }
func sha512Hex(s string) string { b := sha512.Sum512([]byte(s)); return hex.EncodeToString(b[:]) }

// aportsFiles は aports の 1 つのディレクトリの見本。git に入れたときの tree は aportsTree
// （git init・git add -A・git write-tree で求めた値。TestTreeIDMatchesGit で git と突き合わせる）。
var aportsFiles = map[string]tarFile{
	"APKBUILD":       {body: "pkgname=busybox\n"},
	"0001-fix.patch": {body: "patch\n"},
	"sub/run.sh":     {body: "#!/bin/sh\n", exec: true},
	"link":           {link: "APKBUILD"},
}

const aportsTree = "a9b971050fb7fc337bac64dd98e8608430425a24"

// goLinuxFixture は一覧と、それに合う go-linux-sources.tar の中身を返す。
func goLinuxFixture() (goLinuxSources, map[string]tarFile) {
	src := goLinuxSources{GoLinuxVersion: "v0.1.1", Sources: []source{
		{Name: "linux", Version: "7.3.8", Files: []file{
			{Name: "linux-7.3.8.tar.xz", URL: "https://example.org/linux-7.3.8.tar.xz", SHA256: sha256Hex("カーネル")},
		}},
		{Name: "busybox", Version: "1.37.0-r31", Files: []file{
			{Name: "busybox-1.37.0.tar.bz2", URL: "https://example.org/busybox-1.37.0.tar.bz2", SHA256: sha256Hex("BusyBox")},
		}, Aports: &aports{Commit: strings.Repeat("3", 40), Dir: "main/busybox", Tree: aportsTree}},
	}}
	files := map[string]tarFile{
		"go-linux-sources/linux/linux-7.3.8.tar.xz":       {body: "カーネル"},
		"go-linux-sources/busybox/busybox-1.37.0.tar.bz2": {body: "BusyBox"},
	}
	for p, f := range aportsFiles {
		files["go-linux-sources/busybox/aports/"+p] = f
	}
	return src, files
}

func TestCheckGoLinux(t *testing.T) {
	src, files := goLinuxFixture()
	if err := checkGoLinux(src, makeTar(t, files)); err != nil {
		t.Fatal(err)
	}
}

func TestCheckGoLinuxFails(t *testing.T) {
	cases := map[string]struct {
		change func(map[string]tarFile)
		want   string
	}{
		"一覧のファイルが無い": {func(f map[string]tarFile) {
			delete(f, "go-linux-sources/linux/linux-7.3.8.tar.xz")
		}, "linux/linux-7.3.8.tar.xz が無い"},
		"ファイルのハッシュが違う": {func(f map[string]tarFile) {
			f["go-linux-sources/linux/linux-7.3.8.tar.xz"] = tarFile{body: "別のカーネル"}
		}, "linux/linux-7.3.8.tar.xz の SHA-256"},
		"aports のディレクトリが無い": {func(f map[string]tarFile) {
			for p := range f {
				if strings.HasPrefix(p, "go-linux-sources/busybox/aports/") {
					delete(f, p)
				}
			}
		}, "busybox/aports/（aports 33333333 の main/busybox）が無い"},
		"aports のファイルの中身が違う": {func(f map[string]tarFile) {
			f["go-linux-sources/busybox/aports/0001-fix.patch"] = tarFile{body: "別のパッチ\n"}
		}, "busybox/aports/ の git の tree"},
		"aports のファイルの実行権が違う": {func(f map[string]tarFile) {
			f["go-linux-sources/busybox/aports/sub/run.sh"] = tarFile{body: "#!/bin/sh\n"}
		}, "busybox/aports/ の git の tree"},
		"一覧に無いファイルがある": {func(f map[string]tarFile) {
			f["go-linux-sources/linux/extra.txt"] = tarFile{body: "x"}
		}, "linux/extra.txt は一覧に無い"},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			src, files := goLinuxFixture()
			c.change(files)
			err := checkGoLinux(src, makeTar(t, files))
			if err == nil || !strings.Contains(err.Error(), c.want) {
				t.Fatalf("err = %v、want %q を含む", err, c.want)
			}
		})
	}
}

// alpineFixture は testdata/apk-installed の origin と、それに合う alpine-sources.tar の中身を返す。
func alpineFixture(t *testing.T) ([]origin, map[string]tarFile) {
	t.Helper()
	b, err := os.ReadFile("testdata/apk-installed")
	if err != nil {
		t.Fatal(err)
	}
	origins, err := parseOrigins(b)
	if err != nil {
		t.Fatal(err)
	}
	files := map[string]tarFile{
		"alpine-sources/busybox/REPO":   {body: "main\n"},
		"alpine-sources/busybox/COMMIT": {body: strings.Repeat("1", 40) + "\n"},
		"alpine-sources/busybox/aports/APKBUILD": {body: "pkgname=busybox\nsource=\"https://busybox.net/busybox-1.37.0.tar.bz2\n\tfix.patch\n\t\"\nsha512sums=\"\n" +
			sha512Hex("BusyBox") + "  busybox-1.37.0.tar.bz2\n" + sha512Hex("パッチ") + "  fix.patch\n\"\n"},
		"alpine-sources/busybox/aports/fix.patch":                 {body: "パッチ"},
		"alpine-sources/busybox/distfiles/busybox-1.37.0.tar.bz2": {body: "BusyBox"},
		"alpine-sources/musl/REPO":                                {body: "main\n"},
		"alpine-sources/musl/COMMIT":                              {body: strings.Repeat("2", 40) + "\n"},
		"alpine-sources/musl/aports/APKBUILD": {body: "pkgname=musl\nsha512sums='" +
			sha512Hex("musl") + "  musl-1.2.5.tar.gz\n'\n"},
		"alpine-sources/musl/distfiles/musl-1.2.5.tar.gz": {body: "musl"},
	}
	return origins, files
}

func TestCheckAlpine(t *testing.T) {
	origins, files := alpineFixture(t)
	if len(origins) != 2 {
		t.Fatalf("origin = %v、want busybox と musl の 2 つ（同じ origin のパッケージは 1 つにまとめる）", origins)
	}
	if err := checkAlpine(origins, makeTar(t, files)); err != nil {
		t.Fatal(err)
	}
}

// source を持たない APKBUILD（alpine-base など）は、配布物が無くても通る
func TestCheckAlpineWithoutSources(t *testing.T) {
	origins, files := alpineFixture(t)
	f := "alpine-sources/musl/"
	delete(files, f+"distfiles/musl-1.2.5.tar.gz")
	files[f+"aports/APKBUILD"] = tarFile{body: "pkgname=musl\ndepends=\"busybox\"\n"}
	if err := checkAlpine(origins, makeTar(t, files)); err != nil {
		t.Fatal(err)
	}
}

func TestCheckAlpineFails(t *testing.T) {
	cases := map[string]struct {
		change func(map[string]tarFile)
		want   string
	}{
		"origin が無い": {func(f map[string]tarFile) {
			for p := range f {
				if strings.HasPrefix(p, "alpine-sources/musl/") {
					delete(f, p)
				}
			}
		}, "origin musl が無い"},
		"配布物のハッシュが違う": {func(f map[string]tarFile) {
			f["alpine-sources/busybox/distfiles/busybox-1.37.0.tar.bz2"] = tarFile{body: "別の BusyBox"}
		}, "busybox: busybox-1.37.0.tar.bz2 の SHA-512"},
		"aports の中のファイルのハッシュが違う": {func(f map[string]tarFile) {
			f["alpine-sources/busybox/aports/fix.patch"] = tarFile{body: "別のパッチ"}
		}, "busybox: fix.patch の SHA-512"},
		"配布物が無い": {func(f map[string]tarFile) {
			delete(f, "alpine-sources/musl/distfiles/musl-1.2.5.tar.gz")
		}, "musl: musl-1.2.5.tar.gz が無い"},
		"APKBUILD が無い": {func(f map[string]tarFile) {
			delete(f, "alpine-sources/musl/aports/APKBUILD")
		}, "musl: aports/APKBUILD が無い"},
		"コミットが apk-installed と違う": {func(f map[string]tarFile) {
			f["alpine-sources/musl/COMMIT"] = tarFile{body: strings.Repeat("9", 40)}
		}, "musl: COMMIT"},
		"REPO が main でも community でもない": {func(f map[string]tarFile) {
			f["alpine-sources/musl/REPO"] = tarFile{body: "testing"}
		}, "musl: REPO"},
		"source があるのに sha512sums が無い": {func(f map[string]tarFile) {
			f["alpine-sources/musl/aports/APKBUILD"] = tarFile{body: "pkgname=musl\nsource=\"musl-1.2.5.tar.gz\"\n"}
		}, "musl: APKBUILD に source があるのに sha512sums が無い"},
		"apk-installed に無い origin がある": {func(f map[string]tarFile) {
			f["alpine-sources/zlib/REPO"] = tarFile{body: "main"}
		}, "origin zlib は apk-installed に無い"},
		"sha512sums に無い配布物がある": {func(f map[string]tarFile) {
			f["alpine-sources/musl/distfiles/musl-1.2.4.tar.gz"] = tarFile{body: "古い musl"}
		}, "musl: distfiles/musl-1.2.4.tar.gz は APKBUILD の sha512sums に無い"},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			origins, files := alpineFixture(t)
			c.change(files)
			err := checkAlpine(origins, makeTar(t, files))
			if err == nil || !strings.Contains(err.Error(), c.want) {
				t.Fatalf("err = %v、want %q を含む", err, c.want)
			}
		})
	}
}

func TestReadTarRejectsPathsOutside(t *testing.T) {
	for _, name := range []string{"other/x", "alpine-sources/../x", "alpine-sources/a/../../x"} {
		_, err := readTar(makeTar(t, map[string]tarFile{name: {body: "x"}}), "alpine-sources")
		if err == nil {
			t.Errorf("%s を受け入れた", name)
		}
	}
}

// TestTreeIDMatchesGit は、aportsFiles を本物の git に入れた tree の id と、treeID の値を突き合わせる。
func TestTreeIDMatchesGit(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("git が無い")
	}
	dir := t.TempDir()
	for p, f := range aportsFiles {
		full := filepath.Join(dir, p)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if f.link != "" {
			if err := os.Symlink(f.link, full); err != nil {
				t.Fatal(err)
			}
			continue
		}
		mode := os.FileMode(0o644)
		if f.exec {
			mode = 0o755
		}
		if err := os.WriteFile(full, []byte(f.body), mode); err != nil {
			t.Fatal(err)
		}
	}
	git := func(args ...string) string {
		cmd := exec.Command("git", args...)
		cmd.Dir = dir
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("git %v: %v: %s", args, err, out)
		}
		return strings.TrimSpace(string(out))
	}
	git("init", "-q", ".")
	git("add", "-A")
	if got := git("write-tree"); got != aportsTree {
		t.Fatalf("git の tree = %s、テストの aportsTree = %s", got, aportsTree)
	}
	entries := map[string]entry{}
	files, err := readTar(makeTar(t, prefixed("d", aportsFiles)), "d")
	if err != nil {
		t.Fatal(err)
	}
	for p, e := range files {
		entries[p] = e
	}
	if got := treeID(entries); got != aportsTree {
		t.Fatalf("treeID = %s、want %s", got, aportsTree)
	}
}

func prefixed(top string, files map[string]tarFile) map[string]tarFile {
	out := map[string]tarFile{}
	for p, f := range files {
		out[top+"/"+p] = f
	}
	return out
}

func TestParseOriginsRejectsConflictingCommits(t *testing.T) {
	data := "P:a\no:x\nc:" + strings.Repeat("1", 40) + "\n\nP:b\no:x\nc:" + strings.Repeat("2", 40) + "\n"
	_, err := parseOrigins([]byte(data))
	if err == nil || !strings.Contains(err.Error(), "origin x のパッケージが別のコミット") {
		t.Fatalf("err = %v", err)
	}
}

func TestValidate(t *testing.T) {
	cases := map[string]func(*goLinuxSources){
		"名前にパスの区切りがある":    func(g *goLinuxSources) { g.Sources[0].Name = "../x" },
		"名前が重なる":          func(g *goLinuxSources) { g.Sources[1].Name = g.Sources[0].Name },
		"SHA-256 の桁が違う":   func(g *goLinuxSources) { g.Sources[0].Files[0].SHA256 = "abc" },
		"URL が https でない": func(g *goLinuxSources) { g.Sources[0].Files[0].URL = "http://example.org/x" },
		"aports の dir が main・community の外": func(g *goLinuxSources) {
			g.Sources[1].Aports.Dir = "testing/busybox"
		},
	}
	for name, change := range cases {
		t.Run(name, func(t *testing.T) {
			src, _ := goLinuxFixture()
			change(&src)
			if err := src.validate(); err == nil {
				t.Fatal("通った")
			}
		})
	}
	src, _ := goLinuxFixture()
	if err := src.validate(); err != nil {
		t.Fatal(err)
	}
}

// リポジトリの manifest がそのまま読める（go_linux のほかの項目も受け入れる）
func TestLoadRepositoryManifest(t *testing.T) {
	g, err := loadManifest("../../../licenses/manifest.yaml")
	if err != nil {
		t.Fatal(err)
	}
	if len(g.Sources) == 0 {
		t.Fatal("go_linux.sources が空")
	}
}

// go_linux の節の書き間違い（未知のフィールド）で止まる
func TestLoadManifestRejectsUnknownField(t *testing.T) {
	p := filepath.Join(t.TempDir(), "manifest.yaml")
	body := `app:
  name: x
go_linux:
  go_linux_version: v0.1.1
  sources:
    - name: linux
      version: 7.3.8
      files:
        - name: linux.tar.xz
          url: https://example.org/linux.tar.xz
          sha265: ` + strings.Repeat("0", 64) + "\n"
	if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	_, err := loadManifest(p)
	if err == nil || !strings.Contains(err.Error(), "sha265") {
		t.Fatalf("err = %v、want sha265 を含む", err)
	}
}
