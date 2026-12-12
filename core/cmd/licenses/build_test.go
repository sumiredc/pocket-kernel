package main

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// fixture は、生成に要るファイルを一時ディレクトリに置き、通る入力を返す。
func fixture(t *testing.T) input {
	t.Helper()
	root := t.TempDir()
	write := func(path, body string) {
		t.Helper()
		p := filepath.Join(root, path)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("LICENSE", "GPLv2 の全文")
	for _, id := range []string{"MIT", "GPL-3.0-or-later", "GPL-2.0-or-later", "BSD-3-Clause", "ISC"} {
		write("licenses/spdx/"+id+".txt", id+" の文")
	}
	write("licenses/texts/pd.txt", "パブリックドメイン")
	write("licenses/texts/lsof.txt", "lsof の文")
	write("licenses/texts/lgpl.txt", "LGPL の文")
	write("licenses/swift/term.LICENSE", "SwiftTerm の文")
	write("mod/golinux/licenses/unkernel/LICENSE", "カーネルの文")
	write("mod/golinux/LICENSE", "go-linux の文")
	write("mod/yaml/LICENSE", "go-yaml の文")
	write("mod/mobile/LICENSE", "x/mobile の文")
	write("goroot/LICENSE", "Go の文")
	apk, err := os.ReadFile("testdata/apk-installed")
	if err != nil {
		t.Fatal(err)
	}

	var m manifest
	m.App.Name, m.App.License, m.App.Text = "pocket-kernel", "GPL-2.0-only", "LICENSE"
	m.Compatible = []string{"MIT", "BSD-3-Clause"}
	m.GoModules = map[string]goModule{
		goLinux:                    {License: "MIT", URL: "https://github.com/goccy/go-linux"},
		"github.com/goccy/go-yaml": {License: "MIT", URL: "https://github.com/goccy/go-yaml"},
	}
	m.Gomobile = goModuleRef{Module: "golang.org/x/mobile", License: "BSD-3-Clause", URL: "https://github.com/golang/mobile"}
	m.GoRuntime.License, m.GoRuntime.URL = "BSD-3-Clause", "https://go.dev/"
	m.GoLinux.GoLinuxVersion, m.GoLinux.LinuxWasm2GoVersion = "v0.1.1", "v0.1.0"
	m.GoLinux.Items = []bundledItem{
		{Name: "Linux", Version: "7.3.8", License: "GPL-2.0-only", Text: "licenses/unkernel/LICENSE"},
		{Name: "BusyBox", Version: "1.37.0", License: "GPL-2.0-only", Text: "licenses/unkernel/LICENSE"},
	}
	m.Swift = map[string]swiftPackage{
		"swiftterm": {Linked: true, Version: "1.99.6", License: "MIT", Text: "licenses/swift/term.LICENSE"},
		"swift-png": {Linked: false, Reason: "iOS では使わない"},
	}
	m.Aliases = map[string]string{"Public Domain": "LicenseRef-PD"}
	m.PackageAliases = map[string]map[string]string{"lsof": {"custom": "LicenseRef-lsof"}, "blkid": {"LGPL-1.0-only": "LicenseRef-LGPL"}}
	m.LicenseRefs = map[string]struct {
		Text   string `yaml:"text"`
		Origin string `yaml:"origin"`
	}{
		"LicenseRef-PD":   {Text: "licenses/texts/pd.txt"},
		"LicenseRef-lsof": {Text: "licenses/texts/lsof.txt"},
		"LicenseRef-LGPL": {Text: "licenses/texts/lgpl.txt"},
	}

	return input{
		Root:     root,
		Manifest: m,
		APK:      apk,
		Resolved: []byte(`{"pins":[
			{"identity":"swiftterm","location":"https://github.com/migueldeicaza/SwiftTerm","state":{"version":"1.99.6"}},
			{"identity":"swift-png","location":"https://github.com/tayloraswift/swift-png","state":{"version":"4.5.2"}}]}`),
		Linked: []module{
			{Path: "github.com/sumiredc/pocket-kernel/core", Main: true},
			{Path: goLinux, Version: "v0.1.1", Dir: filepath.Join(root, "mod/golinux")},
			{Path: "github.com/goccy/go-yaml", Version: "v1.19.2", Dir: filepath.Join(root, "mod/yaml")},
			{Path: linuxWasm2Go, Version: "v0.1.0", Dir: filepath.Join(root, "mod/lw2g")},
		},
		Versions:      map[string]string{goLinux: "v0.1.1", linuxWasm2Go: "v0.1.0", "golang.org/x/mobile": "v0.0.0-x"},
		Dirs:          map[string]string{goLinux: filepath.Join(root, "mod/golinux"), "golang.org/x/mobile": filepath.Join(root, "mod/mobile")},
		GoVersion:     "go1.26.0",
		GoLicenseFile: filepath.Join(root, "goroot/LICENSE"),
	}
}

func TestBuild(t *testing.T) {
	out, err := build(fixture(t))
	if err != nil {
		t.Fatal(err)
	}
	counts := map[string]int{}
	for _, it := range out.Items {
		counts[it.Category]++
		if it.Name == linuxWasm2Go {
			t.Errorf("linuxwasm2go は go-linux の同梱物で表し、Go のモジュールとしては載せない")
		}
		release := it.Category == "app" || it.Category == "go-linux" || it.Category == "alpine"
		switch {
		case release && (it.Source != "release" || it.SourceURL != ""):
			t.Errorf("%s（%s）のソースはリリース: %+v", it.Name, it.Category, it)
		case !release && (it.Source != "url" || it.SourceURL == ""):
			t.Errorf("%s（%s）のソースは URL: %+v", it.Name, it.Category, it)
		}
		for _, id := range it.Texts {
			if out.Texts[id] == "" {
				t.Errorf("%s の文 %s が無い", it.Name, id)
			}
		}
	}
	if n := len(out.Texts); n != 15 {
		// app・go-linux（2 項目で 1 つ）・go 2・gomobile・go-runtime・swift・SPDX 5・LicenseRef 3
		t.Errorf("文の種類 = %d、want 15（同じ文を二重に持っていないか）", n)
	}
	want := map[string]int{"app": 1, "go-linux": 2, "go": 2, "gomobile": 1, "go-runtime": 1, "swift": 1, "alpine": 5}
	for c, n := range want {
		if counts[c] != n {
			t.Errorf("%s の件数 = %d、want %d", c, counts[c], n)
		}
	}
}

func TestAlpineExpressions(t *testing.T) {
	out, err := build(fixture(t))
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]string{}
	for _, it := range out.Items {
		if it.Category == "alpine" {
			got[it.Name] = it.License + " " + strings.Join(it.Texts, ",")
		}
	}
	want := map[string]string{
		"musl":            "MIT MIT",
		"util-linux-misc": "GPL-3.0-or-later AND (GPL-2.0-or-later OR MIT) GPL-3.0-or-later,GPL-2.0-or-later,MIT",
		"libmd":           "BSD-3-Clause AND ISC AND LicenseRef-PD BSD-3-Clause,ISC,LicenseRef-PD",
		"lsof":            "LicenseRef-lsof LicenseRef-lsof",
		"blkid":           "LicenseRef-LGPL LicenseRef-LGPL",
	}
	for name, w := range want {
		if got[name] != w {
			t.Errorf("%s = %q、want %q", name, got[name], w)
		}
	}
}

func TestBuildFails(t *testing.T) {
	cases := map[string]struct {
		change func(*input)
		want   string
	}{
		"go-linux の版が go.mod と違う":     {func(in *input) { in.Versions[goLinux] = "v0.2.0" }, "THIRD-PARTY.md"},
		"linuxwasm2go の版が go.mod と違う": {func(in *input) { in.Versions[linuxWasm2Go] = "v0.2.0" }, "THIRD-PARTY.md"},
		"リンクされる Go のモジュールが対応表に無い": {func(in *input) {
			in.Linked = append(in.Linked, module{Path: "example.com/new", Version: "v1.0.0", Dir: in.Root})
		}, "example.com/new が manifest の go_modules に無い"},
		"対応表にあるのにリンクされていない Go のモジュール": {func(in *input) {
			in.Manifest.GoModules["example.com/old"] = goModule{License: "MIT"}
		}, "example.com/old は、もうアプリにリンクされていない"},
		"Package.resolved に分類していないパッケージ": {func(in *input) {
			in.Resolved = []byte(strings.Replace(string(in.Resolved), `"pins":[`, `"pins":[{"identity":"newpkg","location":"x","state":{"version":"1"}},`, 1))
		}, "newpkg が manifest の swift に無い"},
		"対応表にあるのに Package.resolved に無い Swift のパッケージ": {func(in *input) {
			in.Manifest.Swift["gone"] = swiftPackage{Linked: false, Reason: "x"}
		}, "gone は、もう Package.resolved に無い"},
		"リンクする Swift のパッケージの版が違う": {func(in *input) {
			s := in.Manifest.Swift["swiftterm"]
			s.Version = "1.0.0"
			in.Manifest.Swift["swiftterm"] = s
		}, "swiftterm は 1.0.0 のときに書いた"},
		"リンクしない理由が無い": {func(in *input) {
			in.Manifest.Swift["swift-png"] = swiftPackage{Linked: false}
		}, "reason"},
		"Go のモジュールのライセンスが両立する一覧に無い": {func(in *input) {
			in.Manifest.GoModules["github.com/goccy/go-yaml"] = goModule{License: "Apache-2.0", URL: "x"}
		}, "Apache-2.0 は、GPLv2 と両立するもの"},
		"Swift のパッケージのライセンスが両立する一覧に無い": {func(in *input) {
			s := in.Manifest.Swift["swiftterm"]
			s.License = "Apache-2.0"
			in.Manifest.Swift["swiftterm"] = s
		}, "Apache-2.0 は、GPLv2 と両立するもの"},
		"gomobile のライセンスが両立する一覧に無い": {func(in *input) {
			in.Manifest.Gomobile.License = "Apache-2.0"
		}, "Apache-2.0 は、GPLv2 と両立するもの"},
		"Go のランタイムのライセンスが両立する一覧に無い": {func(in *input) {
			in.Manifest.GoRuntime.License = "Apache-2.0"
		}, "Apache-2.0 は、GPLv2 と両立するもの"},
		"別名がほかのパッケージにかからない": {func(in *input) {
			in.APK = append(in.APK, []byte("\nP:other\nV:1\nL:LGPL-1.0-only\n")...)
		}, "LGPL-1.0-only の文"},
		"SPDX の識別子の文が無い": {func(in *input) {
			os.Remove(filepath.Join(in.Root, "licenses/spdx/ISC.txt"))
		}, "ISC の文"},
		"LicenseRef の対応が無い": {func(in *input) {
			delete(in.Manifest.LicenseRefs, "LicenseRef-lsof")
		}, "LicenseRef-lsof の文が manifest の license_refs に無い"},
		"別名に無い SPDX ではない値": {func(in *input) {
			delete(in.Manifest.PackageAliases, "lsof")
		}, "custom の文"},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			in := fixture(t)
			c.change(&in)
			_, err := build(in)
			if err == nil {
				t.Fatal("生成が止まらなかった")
			}
			// TempDir のパスにはテスト名が入るので、パスを除いた文で確かめる
			if msg := strings.ReplaceAll(err.Error(), in.Root, ""); !strings.Contains(msg, c.want) {
				t.Fatalf("エラーに %q が無い: %v", c.want, err)
			}
		})
	}
}

func TestNormalizeExpr(t *testing.T) {
	aliases := map[string]string{"Public Domain": "LicenseRef-PD", "Public-Domain": "LicenseRef-PD", "LicenseRef-PD": "Z"}
	ok := map[string]string{
		"MIT":                         "MIT",
		"MIT AND Public Domain":       "MIT AND LicenseRef-PD",
		"A AND ( B OR C )":            "A AND (B OR C)",
		"(A OR B) AND Public-Domain":  "(A OR B) AND LicenseRef-PD",
		"GPL-2.0-only WITH Linux-exc": "GPL-2.0-only WITH Linux-exc",
	}
	for in, want := range ok {
		got, _, err := normalizeExpr(in, aliases)
		if err != nil || got != want {
			t.Errorf("%q → %q, %v、want %q", in, got, err, want)
		}
	}
	for _, in := range []string{"", "MIT AND", "AND MIT", "( MIT", "MIT )", "Public Licence", "MIT ( GPL )"} {
		if _, _, err := normalizeExpr(in, aliases); err == nil {
			t.Errorf("%q を式として読めてしまった", in)
		}
	}
}

func TestParseAPK(t *testing.T) {
	b, err := os.ReadFile("testdata/apk-installed")
	if err != nil {
		t.Fatal(err)
	}
	pkgs, err := parseAPK(b)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, p := range pkgs {
		names = append(names, p.Name)
	}
	if want := []string{"musl", "util-linux-misc", "libmd", "lsof", "blkid"}; !slices.Equal(names, want) {
		t.Fatalf("%v、want %v", names, want)
	}
	if pkgs[1].Commit != "bbbb" || pkgs[1].Origin != "util-linux" {
		t.Fatalf("aports のコミットか origin が読めていない: %+v", pkgs[1])
	}
	if _, err := parseAPK([]byte("P:x\nV:1\n\n")); err == nil {
		t.Fatal("ライセンスの無い項目を読めてしまった")
	}
}
