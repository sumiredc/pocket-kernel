package main

import (
	"bufio"
	"bytes"
	"fmt"
	"os"
	"regexp"
	"slices"
	"strings"

	"github.com/goccy/go-yaml"
)

const goLinux = "github.com/goccy/go-linux"

// goLinuxSources は licenses/manifest.yaml の go_linux のうち、ソースを集めるのに使うところ。
type goLinuxSources struct {
	GoLinuxVersion string   `yaml:"go_linux_version"`
	Sources        []source `yaml:"sources"`
	// 以下は core/cmd/licenses が読む。未知のフィールドで止めるために名前だけ受ける
	LinuxWasm2GoVersion string `yaml:"linuxwasm2go_version"`
	Items               any    `yaml:"items"`
}

// source は go-linux の一覧の 1 件。アーカイブの go-linux-sources/<Name>/ に入る。
type source struct {
	Name    string `yaml:"name"`
	Version string `yaml:"version"`
	Files   []file `yaml:"files"`
	// Aports は、Alpine の aports の 1 つのディレクトリ。go-linux-sources/<Name>/aports/ に入る
	Aports *aports `yaml:"aports"`
}

// file は URL から取る 1 つのファイル。
type file struct {
	Name   string `yaml:"name"`
	URL    string `yaml:"url"`
	SHA256 string `yaml:"sha256"`
	// GitCommit は、git archive で作られた tarball が持つコミット（git get-tar-commit-id）。
	// 書いてあれば scripts/build-sources.sh が取ったときに確かめる
	GitCommit string `yaml:"git_commit"`
}

// aports は aports のコミットの 1 つのディレクトリ。Tree はそのディレクトリの git の tree の id で、
// アーカイブの中身から計算し直して確かめる。
type aports struct {
	Commit string `yaml:"commit"`
	Dir    string `yaml:"dir"`
	Tree   string `yaml:"tree"`
}

var (
	safeName = regexp.MustCompile(`^[a-z0-9][a-z0-9.+_-]*$`)
	fileName = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9.+_-]*$`)
	hex40    = regexp.MustCompile(`^[0-9a-f]{40}$`)
	hex64    = regexp.MustCompile(`^[0-9a-f]{64}$`)
	aportDir = regexp.MustCompile(`^(main|community)/[a-z0-9][a-z0-9.+_-]*$`)
)

func loadManifest(path string) (goLinuxSources, error) {
	var g goLinuxSources
	b, err := os.ReadFile(path)
	if err != nil {
		return g, err
	}
	// manifest のほかの節は core/cmd/licenses が厳密に読む。ここでは go_linux の節を、未知のフィールドで止めて読む
	var m struct {
		GoLinux yaml.RawMessage `yaml:"go_linux"`
	}
	if err := yaml.Unmarshal(b, &m); err != nil {
		return g, fmt.Errorf("%s: %w", path, err)
	}
	if len(m.GoLinux) == 0 {
		return g, fmt.Errorf("%s: go_linux が無い", path)
	}
	if err := yaml.UnmarshalWithOptions(m.GoLinux, &g, yaml.DisallowUnknownField()); err != nil {
		return g, fmt.Errorf("%s の go_linux: %w", path, err)
	}
	if err := g.validate(); err != nil {
		return g, fmt.Errorf("%s: %w", path, err)
	}
	return g, nil
}

// validate は、一覧の書き方の誤りを、取り始める前に見つける。名前はアーカイブのパスになるので、
// / や .. を含めない。
func (g goLinuxSources) validate() error {
	if len(g.Sources) == 0 {
		return fmt.Errorf("go_linux.sources が空")
	}
	var names []string
	for _, s := range g.Sources {
		if !safeName.MatchString(s.Name) {
			return fmt.Errorf("go_linux.sources の名前 %q は小文字・数字・.+_- だけで書く", s.Name)
		}
		if slices.Contains(names, s.Name) {
			return fmt.Errorf("go_linux.sources の名前 %s が重なっている", s.Name)
		}
		names = append(names, s.Name)
		if s.Version == "" {
			return fmt.Errorf("%s: version が無い", s.Name)
		}
		if len(s.Files) == 0 && s.Aports == nil {
			return fmt.Errorf("%s: files も aports も無い", s.Name)
		}
		var files []string
		for _, f := range s.Files {
			switch {
			case !fileName.MatchString(f.Name) || f.Name == "aports":
				return fmt.Errorf("%s: ファイル名 %q はパスにできない", s.Name, f.Name)
			case slices.Contains(files, f.Name):
				return fmt.Errorf("%s: ファイル名 %s が重なっている", s.Name, f.Name)
			case !strings.HasPrefix(f.URL, "https://"):
				return fmt.Errorf("%s/%s: url は https で書く", s.Name, f.Name)
			case !hex64.MatchString(f.SHA256):
				return fmt.Errorf("%s/%s: sha256 は 64 桁の 16 進", s.Name, f.Name)
			case f.GitCommit != "" && !hex40.MatchString(f.GitCommit):
				return fmt.Errorf("%s/%s: git_commit は 40 桁の 16 進", s.Name, f.Name)
			}
			files = append(files, f.Name)
		}
		if a := s.Aports; a != nil {
			switch {
			case !hex40.MatchString(a.Commit):
				return fmt.Errorf("%s: aports の commit は 40 桁の 16 進", s.Name)
			case !aportDir.MatchString(a.Dir):
				return fmt.Errorf("%s: aports の dir は main/<名前> か community/<名前>", s.Name)
			case !hex40.MatchString(a.Tree):
				return fmt.Errorf("%s: aports の tree は 40 桁の 16 進", s.Name)
			}
		}
	}
	return nil
}

// origin は apk-installed の origin（o:）と、そのパッケージを作った aports のコミット（c:）。
type origin struct {
	Name, Commit string
}

// parseOrigins は /lib/apk/db/installed から origin の一覧を名前の順で返す。
// 同じ origin のパッケージが別のコミットを指していれば、どのディレクトリを添付するか決まらないので止める。
func parseOrigins(data []byte) ([]origin, error) {
	commits := map[string]string{}
	var cur struct{ pkg, origin, commit string }
	flush := func() error {
		if cur.pkg == "" && cur.origin == "" && cur.commit == "" {
			return nil
		}
		switch {
		case cur.origin == "" || cur.commit == "":
			return fmt.Errorf("apk-installed: %s に origin（o:）かコミット（c:）が無い", cur.pkg)
		case !safeName.MatchString(cur.origin):
			return fmt.Errorf("apk-installed: %s の origin %q はパスにできない", cur.pkg, cur.origin)
		case !hex40.MatchString(cur.commit):
			return fmt.Errorf("apk-installed: %s のコミット %q は 40 桁の 16 進でない", cur.pkg, cur.commit)
		}
		if c, ok := commits[cur.origin]; ok && c != cur.commit {
			return fmt.Errorf("apk-installed: origin %s のパッケージが別のコミット（%s と %s）を指している", cur.origin, c, cur.commit)
		}
		commits[cur.origin] = cur.commit
		cur.pkg, cur.origin, cur.commit = "", "", ""
		return nil
	}
	sc := bufio.NewScanner(bytes.NewReader(data))
	sc.Buffer(make([]byte, 1<<20), 1<<20)
	for sc.Scan() {
		line := sc.Text()
		if line == "" {
			if err := flush(); err != nil {
				return nil, err
			}
			continue
		}
		if len(line) < 2 || line[1] != ':' {
			continue
		}
		switch line[0] {
		case 'P':
			cur.pkg = line[2:]
		case 'o':
			cur.origin = line[2:]
		case 'c':
			cur.commit = line[2:]
		}
	}
	if err := sc.Err(); err != nil {
		return nil, err
	}
	if err := flush(); err != nil {
		return nil, err
	}
	if len(commits) == 0 {
		return nil, fmt.Errorf("apk-installed にパッケージが無い")
	}
	out := make([]origin, 0, len(commits))
	for name, c := range commits {
		out = append(out, origin{name, c})
	}
	slices.SortFunc(out, func(a, b origin) int { return strings.Compare(a.Name, b.Name) })
	return out, nil
}
