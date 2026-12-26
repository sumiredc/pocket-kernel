// Package session は、対応 1 件の Linux 環境（VM）を動かす。
// この層はチケットの形式を知らず、スクリプトの本文と変数を受け取って実行する（docs/design.md 2〜6 章）。
package session

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"regexp"
	"strings"
	"sync"
	"time"

	linux "github.com/goccy/go-linux"
)

var (
	// ErrStopped は、VM が止まっていて使えないことを表す（docs/design.md 4 章の「停止」）。
	ErrStopped = errors.New("session: VM が止まっている")
	// ErrScriptTimeout は、スクリプトが context の期限までに終わらなかったことを表す。
	ErrScriptTimeout = errors.New("session: スクリプトが時間内に終わらなかった")
)

// Config は VM の起動の条件。
type Config struct {
	Image *Image
	// MemoryBytes はゲストの RAM。0 なら go-linux の既定値。製品の値は core/mobile が渡す（PRD Q-08）。
	MemoryBytes uint64
	// Hostname は VM のホスト名。チケットの対象ホスト（ticket.yaml の host）を渡す。
	Hostname string
}

// historyDir は対話シェルの履歴と設定を置くディレクトリ（docs/design.md 6 章）。
const historyDir = "/run/pk"

var hostnamePattern = regexp.MustCompile(`^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$`)

// prepareScript は起動直後に一度だけ実行する。ホスト名を設定し、名前を引いたときに待たないよう
// /etc/hosts にも書き、履歴の置き場所と対話シェルの設定を作る。
// go-linux は起動時にベースシステムの名前を /etc/hostname と /etc/hosts に書くので、それを置き換える。
const prepareScript = `set -e
hostname "$1"
echo "$1" > /etc/hostname
sed -i '/^127\.0\.0\.1 [^ ]*$/d' /etc/hosts
echo "127.0.0.1 $1" >> /etc/hosts
mkdir -p ` + historyDir + `
: > ` + historyDir + `/history
cat > ` + historyDir + `/bashrc <<'RC'
[ -f /etc/profile ] && . /etc/profile
HISTFILE=` + historyDir + `/history
HISTFILESIZE=-1
HISTSIZE=-1
trap 'history -a' DEBUG
RC
`

// VM は動いている Linux 環境 1 台。
type VM struct {
	cfg     Config
	machine *linux.Machine

	// snapshot はスナップショットを 1 回取る。テストが試した回数を数えるために差し替える。
	snapshot func(ctx context.Context) (*linux.Snapshot, error)

	mu     sync.Mutex
	closed bool
	shell  *shell
}

func machineConfig(cfg Config) linux.Config {
	// Network を空にすると、ゲストにはループバックしか無い（docs/design.md 1 章）。
	return linux.Config{
		Image:   cfg.Image.image,
		Process: linux.ProcessConfig{User: "root"},
		Limits:  linux.Limits{MemoryBytes: cfg.MemoryBytes},
	}
}

func newVM(cfg Config, m *linux.Machine) *VM {
	v := &VM{cfg: cfg, machine: m}
	v.snapshot = m.Snapshot
	return v
}

// Boot は VM を起動し、ホスト名と履歴の置き場所を用意する。失敗したら VM を閉じる。
func Boot(ctx context.Context, cfg Config) (*VM, error) {
	if cfg.Image == nil {
		return nil, errors.New("session: Config.Image が無い")
	}
	if !hostnamePattern.MatchString(cfg.Hostname) {
		return nil, fmt.Errorf("session: ホスト名 %q は使えない", cfg.Hostname)
	}
	m, err := linux.New(machineConfig(cfg))
	if err != nil {
		return nil, fmt.Errorf("session: 起動できない: %w", err)
	}
	v := newVM(cfg, m)
	res, err := m.Exec(ctx, "sh", "-c", prepareScript, "sh", cfg.Hostname)
	if err == nil && res.ExitCode != 0 {
		err = fmt.Errorf("終了コード %d: %s", res.ExitCode, res.Stderr)
	}
	if err != nil {
		v.Close()
		return nil, fmt.Errorf("session: 起動後の準備に失敗した: %w", err)
	}
	return v, nil
}

// Restore はスナップショットから VM を起動する。前の VM は呼び出し元が先に閉じておく（VM は同時に 1 台）。
func Restore(snap *linux.Snapshot, cfg Config) (*VM, error) {
	m, err := restoreInMemory(snap, machineConfig(cfg))
	if err != nil {
		return nil, fmt.Errorf("session: 復元できない: %w", err)
	}
	return newVM(cfg, m), nil
}

// tmpdirMu は、restoreInMemory が TMPDIR を差し替えている間、ほかの復元を待たせる。
var tmpdirMu sync.Mutex

// restoreInMemory は、メモリの中身を一時ファイルに書き出させずに復元する。
// go-linux は最初の復元で、何台もの VM が共有できるようにメモリの中身を一時ファイルに書く。VM が 1 台だけの
// ここでは得が無く、最初のリセットだけが遅くなる（docs/measurements.md）。止める設定が go-linux に無いので、
// 復元の間だけ一時ファイルを作れない場所を TMPDIR に入れ、go-linux がメモリへ直接コピーするほうを選ばせる。
func restoreInMemory(snap *linux.Snapshot, cfg linux.Config) (*linux.Machine, error) {
	tmpdirMu.Lock()
	defer tmpdirMu.Unlock()
	old, had := os.LookupEnv("TMPDIR")
	if err := os.Setenv("TMPDIR", os.DevNull); err != nil {
		return nil, err
	}
	defer func() {
		if had {
			os.Setenv("TMPDIR", old)
		} else {
			os.Unsetenv("TMPDIR")
		}
	}()
	return linux.Restore(snap, cfg)
}

// Snapshot は今の VM を保存する。対話シェルを起動する前に取る（docs/design.md 4 章）。
// ErrSnapshotBlocked のときは 1 回だけ取り直す。
func (v *VM) Snapshot(ctx context.Context) (*linux.Snapshot, error) {
	s, err := v.snapshot(ctx)
	if errors.Is(err, linux.ErrSnapshotBlocked) {
		s, err = v.snapshot(ctx)
	}
	if err != nil {
		return nil, v.stoppedOr(ctx, fmt.Errorf("session: スナップショットを取れない: %w", err))
	}
	return s, nil
}

// Close は VM を閉じる。対話シェルは出来事を知らせずに終わる。何度呼んでもよい。
func (v *VM) Close() error {
	v.mu.Lock()
	if v.closed {
		v.mu.Unlock()
		return nil
	}
	sh := v.shell
	// 先にシェルを止める。閉じる途中のシェルが「止まった」と知らせないようにするため
	if sh != nil {
		sh.stop()
	}
	v.closed = true
	v.mu.Unlock()
	err := v.machine.Close()
	if sh != nil {
		<-sh.done
	}
	return err
}

func (v *VM) isClosed() bool {
	v.mu.Lock()
	defer v.mu.Unlock()
	return v.closed
}

// stoppedCheckTimeout は、止まったかを確かめる 1 回の Exec に許す時間。
const stoppedCheckTimeout = 5 * time.Second

// Stopped は VM が止まっているかを確かめる。
// カーネルが止まった（ErrStopped）ときのほか、イメージの最初のプロセス（init）が終わったときも止まったとみなす。
// イメージの中で poweroff すると、go-linux ではカーネルは動き続け、イメージの init だけが終わるため。
// そのとき go-linux は、イメージでプログラムを動かせないことを終了コード 126 で返す。
func (v *VM) Stopped(ctx context.Context) bool {
	if v.isClosed() {
		return true
	}
	ctx, cancel := context.WithTimeout(ctx, stoppedCheckTimeout)
	defer cancel()
	res, err := v.machine.Exec(ctx, "true")
	if errors.Is(err, linux.ErrStopped) {
		return true
	}
	return err == nil && res.ExitCode == 126
}

// stoppedOr は、VM が止まっていれば ErrStopped を、そうでなければ err を返す。
func (v *VM) stoppedOr(ctx context.Context, err error) error {
	if errors.Is(err, linux.ErrStopped) || v.Stopped(context.WithoutCancel(ctx)) {
		return fmt.Errorf("%w: %w", ErrStopped, err)
	}
	return err
}

// Var はスクリプトの先頭に書き足す変数。export しないので、スクリプトが起動したプロセスには渡らない。
// 名前は PK_ で始める。PATH や IFS のように、シェルの動きを変える変数を上書きしないため。
type Var struct {
	Name, Value string
}

var varName = regexp.MustCompile(`^PK_[A-Z0-9_]+$`)

// ScriptResult はスクリプトの終わり方。
type ScriptResult struct {
	ExitCode int
	// Output は標準出力と標準エラーをまとめたもの。
	Output string
}

// RunScript は、変数を先頭に書き足したスクリプトの本文を標準入力から sh -s に渡し、root で実行する。
// 本文はゲストのファイルにも環境変数にも残らない（docs/design.md 2.3）。
// ctx の期限までに終わらなければ ErrScriptTimeout を、VM が止まっていれば ErrStopped を返す。
func (v *VM) RunScript(ctx context.Context, vars []Var, body string) (ScriptResult, error) {
	var header strings.Builder
	for _, x := range vars {
		if !varName.MatchString(x.Name) {
			return ScriptResult{}, fmt.Errorf("session: 変数名 %q は使えない", x.Name)
		}
		header.WriteString(x.Name + "=" + shellQuote(x.Value) + "\n")
	}
	var out bytes.Buffer
	cmd := v.machine.Command("sh", "-s")
	cmd.Stdin = strings.NewReader(header.String() + body)
	cmd.Stdout, cmd.Stderr = &out, &out
	err := cmd.Run(ctx)
	var exit *linux.ExitError
	switch {
	case err == nil:
		return ScriptResult{Output: out.String()}, nil
	case errors.As(err, &exit):
		res := ScriptResult{ExitCode: exit.ExitCode(), Output: out.String()}
		if res.ExitCode == 126 && v.Stopped(context.WithoutCancel(ctx)) {
			return res, ErrStopped
		}
		return res, nil
	case ctx.Err() != nil:
		return ScriptResult{Output: out.String()}, fmt.Errorf("%w: %w", ErrScriptTimeout, ctx.Err())
	}
	return ScriptResult{}, v.stoppedOr(ctx, err)
}

// shellQuote は値を sh のシングルクォートで囲む。
func shellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

// collectHistory は、履歴のファイルを別の名前に移してから読んで消す。
// 読んでから空にすると、その間に bash が書き足した行を失うため。
const collectHistory = `cd ` + historyDir + ` && [ -f history ] || exit 0
mv history history.collect && cat history.collect && rm -f history.collect`

// CollectHistory は、対話シェルが書き出した履歴を読み、読んだ行を返す。
// 読んだ行はゲストから消えるので、続けて呼んでも同じ行は返らない（docs/design.md 6 章）。
func (v *VM) CollectHistory(ctx context.Context) ([]string, error) {
	res, err := v.machine.Exec(ctx, "sh", "-c", collectHistory)
	if err != nil {
		return nil, v.stoppedOr(ctx, fmt.Errorf("session: 履歴を回収できない: %w", err))
	}
	if res.ExitCode != 0 {
		if res.ExitCode == 126 && v.Stopped(context.WithoutCancel(ctx)) {
			return nil, ErrStopped
		}
		return nil, fmt.Errorf("session: 履歴を回収できない: 終了コード %d: %s", res.ExitCode, res.Stderr)
	}
	var lines []string
	for _, l := range strings.Split(res.Stdout, "\n") {
		if l != "" {
			lines = append(lines, l)
		}
	}
	return lines, nil
}
