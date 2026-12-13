// sources は、リリースに添付するソース（go-linux の同梱物と、イメージの Alpine のパッケージ）の
// 取るものの一覧を出し、集めたアーカイブがその一覧と合うかを検査する（docs/design.md 10 章）。
// 取る作業そのものは scripts/build-sources.sh が行う。
//
//	go run ./cmd/sources plan -root .. -apk ../build/apk-installed
//	go run ./cmd/sources check -root .. -apk ../build/apk-installed -go-linux go-linux-sources.tar -alpine alpine-sources.tar
package main

import (
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	cmd, args := os.Args[1], os.Args[2:]
	fs := flag.NewFlagSet(cmd, flag.ExitOnError)
	root := fs.String("root", "..", "リポジトリの根")
	apk := fs.String("apk", "", "apk-installed（既定は <root>/build/apk-installed）")
	goLinuxTar := fs.String("go-linux", "", "check: go-linux-sources.tar")
	alpineTar := fs.String("alpine", "", "check: alpine-sources.tar")
	if err := fs.Parse(args); err != nil {
		usage()
	}
	if *apk == "" {
		*apk = filepath.Join(*root, "build", "apk-installed")
	}
	var err error
	switch cmd {
	case "plan":
		err = runPlan(*root, *apk)
	case "check":
		if *goLinuxTar == "" || *alpineTar == "" {
			usage()
		}
		err = runCheck(*root, *apk, *goLinuxTar, *alpineTar)
	default:
		usage()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "sources:", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "使い方: sources plan -root <根> [-apk <apk-installed>]")
	fmt.Fprintln(os.Stderr, "        sources check -root <根> [-apk <apk-installed>] -go-linux <tar> -alpine <tar>")
	os.Exit(2)
}

// load は manifest の go-linux の一覧と apk-installed を読み、manifest を書いたときの go-linux の版が
// go.mod の版と同じかを確かめる。版を上げたら、一覧を人が見直すまで止める。
func load(root, apkPath string) (goLinuxSources, []origin, error) {
	var src goLinuxSources
	src, err := loadManifest(filepath.Join(root, "licenses", "manifest.yaml"))
	if err != nil {
		return src, nil, err
	}
	cmd := exec.Command("go", "list", "-m", "-f", "{{.Version}}", goLinux)
	cmd.Dir = filepath.Join(root, "core")
	out, err := cmd.Output()
	if err != nil {
		return src, nil, fmt.Errorf("go list -m %s: %w", goLinux, err)
	}
	if v := strings.TrimSpace(string(out)); v != src.GoLinuxVersion {
		return src, nil, fmt.Errorf("go.mod の go-linux は %s で、manifest の go_linux は %s のときに書いた。go-linux の THIRD-PARTY.md を読み直して sources を直す", v, src.GoLinuxVersion)
	}
	b, err := os.ReadFile(apkPath)
	if err != nil {
		return src, nil, err
	}
	origins, err := parseOrigins(b)
	if err != nil {
		return src, nil, err
	}
	return src, origins, nil
}

// runPlan は、取るものを 1 行 1 件、タブ区切りで出す。
//
//	file	<一覧の名前>	<ファイル名>	<URL>	<SHA-256>	<tarball の git のコミット、無ければ ->
//	aports	<一覧の名前>	<aports のコミット>	<ディレクトリ>
//	alpine	<origin>	<aports のコミット>
func runPlan(root, apkPath string) error {
	src, origins, err := load(root, apkPath)
	if err != nil {
		return err
	}
	for _, s := range src.Sources {
		for _, f := range s.Files {
			commit := f.GitCommit
			if commit == "" {
				commit = "-"
			}
			fmt.Printf("file\t%s\t%s\t%s\t%s\t%s\n", s.Name, f.Name, f.URL, f.SHA256, commit)
		}
		if a := s.Aports; a != nil {
			fmt.Printf("aports\t%s\t%s\t%s\n", s.Name, a.Commit, a.Dir)
		}
	}
	for _, o := range origins {
		fmt.Printf("alpine\t%s\t%s\n", o.Name, o.Commit)
	}
	return nil
}

func runCheck(root, apkPath, goLinuxTar, alpineTar string) error {
	src, origins, err := load(root, apkPath)
	if err != nil {
		return err
	}
	var problems []string
	gl, err := os.Open(goLinuxTar)
	if err != nil {
		return err
	}
	defer gl.Close()
	if err := checkGoLinux(src, gl); err != nil {
		problems = append(problems, err.Error())
	}
	al, err := os.Open(alpineTar)
	if err != nil {
		return err
	}
	defer al.Close()
	if err := checkAlpine(origins, al); err != nil {
		problems = append(problems, err.Error())
	}
	if len(problems) > 0 {
		return fmt.Errorf("%s", strings.Join(problems, "\n"))
	}
	fmt.Printf("go-linux: %d 件、alpine: %d 件の origin が一覧と合う\n", len(src.Sources), len(origins))
	return nil
}
