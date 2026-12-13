package main

import (
	"archive/tar"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"path"
	"slices"
	"sort"
	"strings"
)

// entry はアーカイブの中の 1 つのファイル。
type entry struct {
	mode           string // git の mode（100644・100755・120000）
	sha256, sha512 string
	blob           [sha1.Size]byte // git の blob の id
	body           []byte          // keepBody のファイルだけ持つ
}

// keepBody は、中身を読む小さいファイルの名前。
var keepBody = map[string]bool{"REPO": true, "COMMIT": true, "APKBUILD": true}

// readTar は tar の中のファイルを、top/ を除いたパスで返す。ディレクトリは返さない。
// top の外のもの、.. を含むパス、ファイルとシンボリックリンク以外の種類は誤りにする。
func readTar(r io.Reader, top string) (map[string]entry, error) {
	files := map[string]entry{}
	tr := tar.NewReader(r)
	for {
		h, err := tr.Next()
		if errors.Is(err, io.EOF) {
			return files, nil
		}
		if err != nil {
			return nil, err
		}
		name := strings.TrimPrefix(h.Name, "./")
		if h.Typeflag == tar.TypeDir {
			continue
		}
		rel, ok := strings.CutPrefix(name, top+"/")
		if !ok || rel == "" || path.Clean(rel) != rel || strings.HasPrefix(rel, "../") {
			return nil, fmt.Errorf("%s の外か、正しくないパス: %s", top, h.Name)
		}
		var e entry
		var content io.Reader
		switch h.Typeflag {
		case tar.TypeReg:
			e.mode = "100644"
			// git と同じく、所有者の実行ビットだけを見る
			if h.Mode&0o100 != 0 {
				e.mode = "100755"
			}
			content = tr
		case tar.TypeSymlink:
			e.mode = "120000"
			content = strings.NewReader(h.Linkname)
			h.Size = int64(len(h.Linkname))
		default:
			return nil, fmt.Errorf("%s: ファイルでもシンボリックリンクでもない（種類 %c）", h.Name, h.Typeflag)
		}
		s256, s512, s1 := sha256.New(), sha512.New(), sha1.New()
		fmt.Fprintf(s1, "blob %d\x00", h.Size)
		w := io.MultiWriter(s256, s512, s1)
		var body strings.Builder
		if keepBody[path.Base(rel)] {
			w = io.MultiWriter(w, &body)
		}
		if _, err := io.Copy(w, content); err != nil {
			return nil, fmt.Errorf("%s: %w", h.Name, err)
		}
		e.sha256 = hex.EncodeToString(s256.Sum(nil))
		e.sha512 = hex.EncodeToString(s512.Sum(nil))
		copy(e.blob[:], s1.Sum(nil))
		e.body = []byte(body.String())
		files[rel] = e
	}
}

// checkGoLinux は go-linux-sources.tar に、一覧のすべてのファイルがあってハッシュが合い、
// aports のディレクトリの git の tree の id が合い、一覧に無いものが無いことを確かめる。
func checkGoLinux(src goLinuxSources, r io.Reader) error {
	files, err := readTar(r, "go-linux-sources")
	if err != nil {
		return fmt.Errorf("go-linux-sources.tar: %w", err)
	}
	var problems []string
	known := map[string]bool{}
	for _, s := range src.Sources {
		for _, f := range s.Files {
			p := s.Name + "/" + f.Name
			known[p] = true
			e, ok := files[p]
			switch {
			case !ok:
				problems = append(problems, fmt.Sprintf("%s が無い", p))
			case e.sha256 != f.SHA256:
				problems = append(problems, fmt.Sprintf("%s の SHA-256 が %s で、一覧の %s と違う", p, e.sha256, f.SHA256))
			}
		}
		if a := s.Aports; a != nil {
			prefix := s.Name + "/aports/"
			sub := map[string]entry{}
			for p, e := range files {
				if rel, ok := strings.CutPrefix(p, prefix); ok {
					sub[rel] = e
					known[p] = true
				}
			}
			if len(sub) == 0 {
				problems = append(problems, fmt.Sprintf("%s（aports %s の %s）が無い", prefix, a.Commit[:8], a.Dir))
			} else if t := treeID(sub); t != a.Tree {
				problems = append(problems, fmt.Sprintf("%s の git の tree が %s で、一覧の %s（aports %s の %s）と違う", prefix, t, a.Tree, a.Commit[:8], a.Dir))
			}
		}
	}
	for _, p := range sortedKeys(files) {
		if !known[p] {
			problems = append(problems, fmt.Sprintf("%s は一覧に無い", p))
		}
	}
	if len(problems) > 0 {
		return fmt.Errorf("go-linux-sources.tar が一覧と合わない:\n  %s", strings.Join(problems, "\n  "))
	}
	return nil
}

// checkAlpine は alpine-sources.tar に、apk-installed のすべての origin について
// alpine-sources/<origin>/ の REPO（main か community）・COMMIT（c: と同じ）・aports/APKBUILD があり、
// APKBUILD の sha512sums のすべてのファイルが aports/ か distfiles/ にあってハッシュが合うことを確かめる。
// apk-installed に無い origin と、sha512sums に無い distfiles/ のファイルも誤りにする。
func checkAlpine(origins []origin, r io.Reader) error {
	files, err := readTar(r, "alpine-sources")
	if err != nil {
		return fmt.Errorf("alpine-sources.tar: %w", err)
	}
	byOrigin := map[string]map[string]entry{}
	for p, e := range files {
		o, rel, _ := strings.Cut(p, "/")
		if byOrigin[o] == nil {
			byOrigin[o] = map[string]entry{}
		}
		byOrigin[o][rel] = e
	}
	var problems []string
	want := map[string]bool{}
	for _, o := range origins {
		want[o.Name] = true
		of, ok := byOrigin[o.Name]
		if !ok {
			problems = append(problems, fmt.Sprintf("origin %s が無い", o.Name))
			continue
		}
		problems = append(problems, checkOrigin(o, of)...)
	}
	for _, o := range sortedKeys(byOrigin) {
		if !want[o] {
			problems = append(problems, fmt.Sprintf("origin %s は apk-installed に無い", o))
		}
	}
	if len(problems) > 0 {
		return fmt.Errorf("alpine-sources.tar が apk-installed と合わない:\n  %s", strings.Join(problems, "\n  "))
	}
	return nil
}

func checkOrigin(o origin, files map[string]entry) []string {
	var problems []string
	add := func(format string, args ...any) {
		problems = append(problems, o.Name+": "+fmt.Sprintf(format, args...))
	}
	if repo := strings.TrimSpace(string(files["REPO"].body)); repo != "main" && repo != "community" {
		add("REPO が main でも community でもない（%q）", repo)
	}
	if c := strings.TrimSpace(string(files["COMMIT"].body)); c != o.Commit {
		add("COMMIT が %q で、apk-installed の %s と違う", c, o.Commit)
	}
	apkbuild, ok := files["aports/APKBUILD"]
	if !ok {
		add("aports/APKBUILD が無い")
		return problems
	}
	sums, err := parseSHA512Sums(apkbuild.body)
	if err != nil {
		add("%v", err)
		return problems
	}
	listed := map[string]bool{}
	for _, s := range sums {
		listed[s.name] = true
		e, ok := files["distfiles/"+s.name]
		if !ok {
			e, ok = files["aports/"+s.name]
		}
		switch {
		case !ok:
			add("%s が無い", s.name)
		case e.sha512 != s.hash:
			add("%s の SHA-512 が APKBUILD の sha512sums と違う", s.name)
		}
	}
	for _, p := range sortedKeys(files) {
		switch {
		case p == "REPO" || p == "COMMIT" || strings.HasPrefix(p, "aports/"):
		case strings.HasPrefix(p, "distfiles/") && listed[strings.TrimPrefix(p, "distfiles/")]:
		default:
			add("%s は APKBUILD の sha512sums に無い", p)
		}
	}
	return problems
}

type sum struct{ hash, name string }

// parseSHA512Sums は APKBUILD の sha512sums="…" の中の「ハッシュ  ファイル名」の行を読む。
// source も sha512sums も無ければ、空を返す。
func parseSHA512Sums(apkbuild []byte) ([]sum, error) {
	s := string(apkbuild)
	i := strings.Index(s, "\nsha512sums=")
	if i < 0 {
		// alpine-base のように、source を持たない APKBUILD には sha512sums も無い
		if strings.Contains(s, "\nsource=") {
			return nil, fmt.Errorf("APKBUILD に source があるのに sha512sums が無い")
		}
		return nil, nil
	}
	s = s[i+len("\nsha512sums="):]
	if s == "" || (s[0] != '"' && s[0] != '\'') {
		return nil, fmt.Errorf("APKBUILD の sha512sums が引用符で始まらない")
	}
	q := s[0]
	end := strings.IndexByte(s[1:], q)
	if end < 0 {
		return nil, fmt.Errorf("APKBUILD の sha512sums が閉じていない")
	}
	var sums []sum
	for _, line := range strings.Split(s[1:1+end], "\n") {
		f := strings.Fields(line)
		if len(f) == 0 {
			continue
		}
		if len(f) != 2 || len(f[0]) != 128 {
			return nil, fmt.Errorf("APKBUILD の sha512sums の行 %q を読めない", line)
		}
		sums = append(sums, sum{f[0], f[1]})
	}
	if len(sums) == 0 {
		return nil, fmt.Errorf("APKBUILD の sha512sums が空")
	}
	return sums, nil
}

// treeID は、files（ディレクトリからの相対パス → ファイル）を git に入れたときの tree の id を返す。
func treeID(files map[string]entry) string {
	type node struct {
		files map[string]entry
		dirs  map[string]*node
	}
	newNode := func() *node { return &node{files: map[string]entry{}, dirs: map[string]*node{}} }
	root := newNode()
	for p, e := range files {
		n := root
		parts := strings.Split(p, "/")
		for _, d := range parts[:len(parts)-1] {
			if n.dirs[d] == nil {
				n.dirs[d] = newNode()
			}
			n = n.dirs[d]
		}
		n.files[parts[len(parts)-1]] = e
	}
	var hash func(*node) [sha1.Size]byte
	hash = func(n *node) [sha1.Size]byte {
		type item struct {
			key, mode, name string
			id              [sha1.Size]byte
		}
		var items []item
		for name, e := range n.files {
			items = append(items, item{name, e.mode, name, e.blob})
		}
		for name, d := range n.dirs {
			// git はディレクトリを、名前の後ろに / を付けたものとして並べる
			items = append(items, item{name + "/", "40000", name, hash(d)})
		}
		sort.Slice(items, func(i, j int) bool { return items[i].key < items[j].key })
		var body []byte
		for _, it := range items {
			body = append(body, it.mode+" "+it.name+"\x00"...)
			body = append(body, it.id[:]...)
		}
		h := sha1.New()
		fmt.Fprintf(h, "tree %d\x00", len(body))
		h.Write(body)
		var id [sha1.Size]byte
		copy(id[:], h.Sum(nil))
		return id
	}
	id := hash(root)
	return hex.EncodeToString(id[:])
}

func sortedKeys[V any](m map[string]V) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	slices.Sort(keys)
	return keys
}
