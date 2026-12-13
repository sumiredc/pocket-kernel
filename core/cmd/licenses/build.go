package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"

	"github.com/goccy/go-yaml"
)

// manifest は licenses/manifest.yaml。機械で読めない判断をここに書く（docs/design.md 10 章）。
type manifest struct {
	App struct {
		Name    string `yaml:"name"`
		License string `yaml:"license"`
		Text    string `yaml:"text"` // リポジトリの中のパス
	} `yaml:"app"`
	// Compatible は、アプリにリンクしてよいライセンス（GPLv2 と両立するもの。設計 1 章）。
	Compatible []string            `yaml:"compatible"`
	GoModules  map[string]goModule `yaml:"go_modules"`
	Gomobile   goModuleRef         `yaml:"gomobile"`
	GoRuntime  struct {
		License string `yaml:"license"`
		URL     string `yaml:"url"`
	} `yaml:"go_runtime"`
	GoLinux struct {
		GoLinuxVersion      string        `yaml:"go_linux_version"`
		LinuxWasm2GoVersion string        `yaml:"linuxwasm2go_version"`
		Items               []bundledItem `yaml:"items"`
		// Sources は core/cmd/sources が読む（リリースに添付するソースの一覧）。ここでは読まない
		Sources any `yaml:"sources"`
	} `yaml:"go_linux"`
	Swift          map[string]swiftPackage      `yaml:"swift"`
	Aliases        map[string]string            `yaml:"alpine_aliases"`
	PackageAliases map[string]map[string]string `yaml:"alpine_package_aliases"`
	LicenseRefs    map[string]struct {
		Text   string `yaml:"text"`
		Origin string `yaml:"origin"`
	} `yaml:"license_refs"`
}

type goModule struct {
	License string `yaml:"license"`
	URL     string `yaml:"url"`
}

type goModuleRef struct {
	Module  string `yaml:"module"`
	License string `yaml:"license"`
	URL     string `yaml:"url"`
}

type bundledItem struct {
	Name    string `yaml:"name"`
	Version string `yaml:"version"`
	License string `yaml:"license"`
	Text    string `yaml:"text"` // go-linux のモジュールの中のパス
}

type swiftPackage struct {
	Linked  bool   `yaml:"linked"`
	Version string `yaml:"version"`
	License string `yaml:"license"`
	Text    string `yaml:"text"` // リポジトリの中のパス
	Reason  string `yaml:"reason"`
}

// module は go list で見つけたモジュール。
type module struct {
	Path, Version, Dir string
	Main               bool
}

// input は一覧を作るための入力。テストでは手で組み立てる。
type input struct {
	Root          string // リポジトリの根
	Manifest      manifest
	APK           []byte            // build/apk-installed
	Resolved      []byte            // app/Package.resolved
	Linked        []module          // アプリにリンクされるモジュール（主モジュールを含む）
	Versions      map[string]string // go.mod で決まるモジュールの版
	Dirs          map[string]string // モジュールの置き場所（go-linux と x/mobile）
	GoVersion     string
	GoLicenseFile string // $(go env GOROOT)/LICENSE
}

// Item は licenses.json の 1 件。
type Item struct {
	Name     string   `json:"name"`
	Version  string   `json:"version"`
	Category string   `json:"category"`
	License  string   `json:"license"`
	Texts    []string `json:"texts"`
	// Source は "release"（このリポジトリの、その版のリリース）か "url"
	Source    string `json:"source"`
	SourceURL string `json:"source_url,omitempty"`
}

// Output は licenses.json。ライセンス文は識別子ごとに 1 つだけ持つ。
type Output struct {
	Items []Item            `json:"items"`
	Texts map[string]string `json:"texts"`
}

const (
	linuxWasm2Go = "github.com/goccy/linuxwasm2go"
	goLinux      = "github.com/goccy/go-linux"
)

func build(in input) (*Output, error) {
	m := in.Manifest
	out := &Output{Texts: map[string]string{}}
	readText := func(id, path string) error {
		if _, ok := out.Texts[id]; ok {
			return nil
		}
		b, err := os.ReadFile(path)
		if err != nil {
			return fmt.Errorf("%s の文: %w", id, err)
		}
		out.Texts[id] = string(b)
		return nil
	}
	compatible := func(what, license string) error {
		if !slices.Contains(m.Compatible, license) {
			return fmt.Errorf("%s のライセンス %s は、GPLv2 と両立するものの一覧（manifest の compatible）に無い", what, license)
		}
		return nil
	}

	// このアプリ
	if err := readText("app", filepath.Join(in.Root, m.App.Text)); err != nil {
		return nil, err
	}
	out.Items = append(out.Items, Item{Name: m.App.Name, Category: "app", License: m.App.License, Texts: []string{"app"}, Source: "release"})

	// go-linux の同梱物。書いたときの版と go.mod の版が違えば、見直しを求めて止める
	for mod, want := range map[string]string{goLinux: m.GoLinux.GoLinuxVersion, linuxWasm2Go: m.GoLinux.LinuxWasm2GoVersion} {
		if got := in.Versions[mod]; got != want {
			return nil, fmt.Errorf("manifest の go_linux は %s %s のときに書いたが、go.mod は %s。go-linux の THIRD-PARTY.md を読み直して直す", mod, want, got)
		}
	}
	for _, it := range m.GoLinux.Items {
		// 同じ文（unkernel の LICENSE など）を複数の項目が指すので、文はパスごとに 1 つ持つ
		id := "go-linux:" + it.Text
		if err := readText(id, filepath.Join(in.Dirs[goLinux], it.Text)); err != nil {
			return nil, err
		}
		out.Items = append(out.Items, Item{Name: it.Name, Version: it.Version, Category: "go-linux", License: it.License, Texts: []string{id}, Source: "release"})
	}

	// アプリにリンクされる Go のモジュール。主モジュールは「このアプリ」、linuxwasm2go は go-linux の同梱物で表す
	seen := map[string]bool{}
	for _, mod := range in.Linked {
		if mod.Main || mod.Path == linuxWasm2Go {
			continue
		}
		seen[mod.Path] = true
		g, ok := m.GoModules[mod.Path]
		if !ok {
			return nil, fmt.Errorf("アプリにリンクされる %s が manifest の go_modules に無い。ライセンスを確かめて書き足す", mod.Path)
		}
		if err := compatible(mod.Path, g.License); err != nil {
			return nil, err
		}
		id := "go:" + mod.Path
		if err := readText(id, filepath.Join(mod.Dir, "LICENSE")); err != nil {
			return nil, err
		}
		out.Items = append(out.Items, Item{Name: mod.Path, Version: mod.Version, Category: "go", License: g.License, Texts: []string{id}, Source: "url", SourceURL: g.URL})
	}
	for path := range m.GoModules {
		if !seen[path] {
			return nil, fmt.Errorf("manifest の go_modules の %s は、もうアプリにリンクされていない。消す", path)
		}
	}

	// gomobile bind が入れる x/mobile の bind
	if err := compatible(m.Gomobile.Module, m.Gomobile.License); err != nil {
		return nil, err
	}
	if err := readText("gomobile", filepath.Join(in.Dirs[m.Gomobile.Module], "LICENSE")); err != nil {
		return nil, err
	}
	out.Items = append(out.Items, Item{Name: m.Gomobile.Module + "/bind", Version: in.Versions[m.Gomobile.Module], Category: "gomobile", License: m.Gomobile.License, Texts: []string{"gomobile"}, Source: "url", SourceURL: m.Gomobile.URL})

	// Go のランタイムと標準ライブラリ
	if err := compatible("Go", m.GoRuntime.License); err != nil {
		return nil, err
	}
	if err := readText("go-runtime", in.GoLicenseFile); err != nil {
		return nil, err
	}
	out.Items = append(out.Items, Item{Name: "Go", Version: in.GoVersion, Category: "go-runtime", License: m.GoRuntime.License, Texts: []string{"go-runtime"}, Source: "url", SourceURL: m.GoRuntime.URL})

	// Swift のパッケージ
	var resolved struct {
		Pins []struct {
			Identity string `json:"identity"`
			Location string `json:"location"`
			State    struct {
				Version string `json:"version"`
			} `json:"state"`
		} `json:"pins"`
	}
	if err := json.Unmarshal(in.Resolved, &resolved); err != nil {
		return nil, fmt.Errorf("Package.resolved: %w", err)
	}
	pinned := map[string]bool{}
	for _, p := range resolved.Pins {
		pinned[p.Identity] = true
		s, ok := m.Swift[p.Identity]
		if !ok {
			return nil, fmt.Errorf("Package.resolved の %s が manifest の swift に無い。アプリにリンクされるかを確かめて書き足す", p.Identity)
		}
		if !s.Linked {
			if s.Reason == "" {
				return nil, fmt.Errorf("manifest の swift の %s: リンクしない理由（reason）を書く", p.Identity)
			}
			continue
		}
		if s.Version != p.State.Version {
			return nil, fmt.Errorf("manifest の swift の %s は %s のときに書いたが、Package.resolved は %s。ライセンスを読み直して直す", p.Identity, s.Version, p.State.Version)
		}
		if err := compatible(p.Identity, s.License); err != nil {
			return nil, err
		}
		id := "swift:" + p.Identity
		if err := readText(id, filepath.Join(in.Root, s.Text)); err != nil {
			return nil, err
		}
		out.Items = append(out.Items, Item{Name: p.Identity, Version: p.State.Version, Category: "swift", License: s.License, Texts: []string{id}, Source: "url", SourceURL: strings.TrimSuffix(p.Location, ".git")})
	}
	for id := range m.Swift {
		if !pinned[id] {
			return nil, fmt.Errorf("manifest の swift の %s は、もう Package.resolved に無い。消す", id)
		}
	}

	// イメージの Alpine のパッケージ。ライセンス文は識別子ごとに 1 つ
	pkgs, err := parseAPK(in.APK)
	if err != nil {
		return nil, err
	}
	for _, p := range pkgs {
		aliases := map[string]string{}
		for k, v := range m.Aliases {
			aliases[k] = v
		}
		for k, v := range m.PackageAliases[p.Name] {
			aliases[k] = v
		}
		expr, ids, err := normalizeExpr(p.License, aliases)
		if err != nil {
			return nil, fmt.Errorf("Alpine の %s: %w", p.Name, err)
		}
		for _, id := range ids {
			path := filepath.Join(in.Root, "licenses", "spdx", id+".txt")
			if strings.HasPrefix(id, "LicenseRef-") {
				ref, ok := m.LicenseRefs[id]
				if !ok {
					return nil, fmt.Errorf("Alpine の %s: %s の文が manifest の license_refs に無い", p.Name, id)
				}
				path = filepath.Join(in.Root, ref.Text)
			}
			if err := readText(id, path); err != nil {
				return nil, fmt.Errorf("Alpine の %s: %w（SPDX の識別子なら scripts/update-spdx-texts.sh で取る。そうでなければ別名に書く）", p.Name, err)
			}
		}
		out.Items = append(out.Items, Item{Name: p.Name, Version: p.Version, Category: "alpine", License: expr, Texts: ids, Source: "release"})
	}

	sort.SliceStable(out.Items, func(i, j int) bool {
		return categoryOrder[out.Items[i].Category] < categoryOrder[out.Items[j].Category]
	})
	return out, nil
}

var categoryOrder = map[string]int{"app": 0, "go-linux": 1, "go": 2, "gomobile": 3, "go-runtime": 4, "swift": 5, "alpine": 6}

func loadManifest(path string) (manifest, error) {
	var m manifest
	b, err := os.ReadFile(path)
	if err != nil {
		return m, err
	}
	if err := yaml.UnmarshalWithOptions(b, &m, yaml.DisallowUnknownField()); err != nil {
		return m, fmt.Errorf("%s: %w", path, err)
	}
	return m, nil
}
