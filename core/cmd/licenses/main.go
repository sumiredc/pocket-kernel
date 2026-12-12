// licenses は、アプリに入るソフトウェアのライセンスの一覧 licenses.json を作る（docs/design.md 10 章）。
// 入力は licenses/manifest.yaml・build/apk-installed・app/Package.resolved と、
// iOS 向けに go list したときにアプリにリンクされる Go のモジュール。
// 使い方: go run ./cmd/licenses -root .. -out ../build/licenses.json
package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

func main() {
	root := flag.String("root", "..", "リポジトリの根")
	apk := flag.String("apk", "", "apk-installed（既定は <root>/build/apk-installed）")
	out := flag.String("out", "", "書き出す licenses.json（既定は <root>/build/licenses.json）")
	flag.Parse()
	if *apk == "" {
		*apk = filepath.Join(*root, "build", "apk-installed")
	}
	if *out == "" {
		*out = filepath.Join(*root, "build", "licenses.json")
	}
	if err := run(*root, *apk, *out); err != nil {
		fmt.Fprintln(os.Stderr, "licenses:", err)
		os.Exit(1)
	}
}

func run(root, apkPath, outPath string) error {
	m, err := loadManifest(filepath.Join(root, "licenses", "manifest.yaml"))
	if err != nil {
		return err
	}
	in := input{Root: root, Manifest: m, Versions: map[string]string{}, Dirs: map[string]string{}}
	if in.APK, err = os.ReadFile(apkPath); err != nil {
		return err
	}
	if in.Resolved, err = os.ReadFile(filepath.Join(root, "app", "Package.resolved")); err != nil {
		return err
	}
	core := filepath.Join(root, "core")
	// iOS のビルドと同じ条件で、アプリにリンクされるモジュールを数える
	lines, err := goCmd(core, []string{"GOOS=ios", "GOARCH=arm64", "CGO_ENABLED=1"},
		"list", "-deps", "-f", "{{with .Module}}{{.Path}}\t{{.Version}}\t{{.Dir}}\t{{.Main}}{{end}}", "./mobile")
	if err != nil {
		return err
	}
	seen := map[string]bool{}
	for _, l := range lines {
		f := strings.Split(l, "\t")
		if len(f) != 4 || seen[f[0]] {
			continue
		}
		seen[f[0]] = true
		in.Linked = append(in.Linked, module{Path: f[0], Version: f[1], Dir: f[2], Main: f[3] == "true"})
	}
	// go-linux の licenses/ と x/mobile の LICENSE を読むので、モジュールを手元に置く
	if _, err := goCmd(core, nil, "mod", "download", goLinux, linuxWasm2Go, m.Gomobile.Module); err != nil {
		return err
	}
	mods, err := goCmd(core, nil, "list", "-m", "-f", "{{.Path}}\t{{.Version}}\t{{.Dir}}", goLinux, linuxWasm2Go, m.Gomobile.Module)
	if err != nil {
		return err
	}
	for _, l := range mods {
		f := strings.Split(l, "\t")
		if len(f) == 3 {
			in.Versions[f[0]], in.Dirs[f[0]] = f[1], f[2]
		}
	}
	v, err := goCmd(core, nil, "env", "GOVERSION", "GOROOT")
	if err != nil {
		return err
	}
	if len(v) != 2 {
		return fmt.Errorf("go env GOVERSION GOROOT の出力が 2 行でない: %q", v)
	}
	in.GoVersion, in.GoLicenseFile = v[0], filepath.Join(v[1], "LICENSE")

	o, err := build(in)
	if err != nil {
		return err
	}
	b, err := json.MarshalIndent(o, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(outPath), 0o755); err != nil {
		return err
	}
	if err := os.WriteFile(outPath, append(b, '\n'), 0o644); err != nil {
		return err
	}
	counts := map[string]int{}
	for _, it := range o.Items {
		counts[it.Category]++
	}
	fmt.Printf("%s: %d 件 %v、文 %d 種類\n", outPath, len(o.Items), counts, len(o.Texts))
	return nil
}

func goCmd(dir string, env []string, args ...string) ([]string, error) {
	cmd := exec.Command("go", args...)
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), env...)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	b, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("go %s: %w: %s", strings.Join(args, " "), err, stderr.String())
	}
	var lines []string
	sc := bufio.NewScanner(bytes.NewReader(b))
	for sc.Scan() {
		if l := sc.Text(); l != "" {
			lines = append(lines, l)
		}
	}
	return lines, nil
}
