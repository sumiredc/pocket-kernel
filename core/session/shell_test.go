package session

import (
	"context"
	"errors"
	"slices"
	"strings"
	"testing"
)

func TestShellEchoAndResize(t *testing.T) {
	t.Parallel()
	v := boot(t)
	rec := startShell(t, v)

	from := rec.len()
	input(t, v, "echo pk-$((40+2))\r")
	rec.waitOutput(t, from, "pk-42")

	if err := v.Resize(30, 100); err != nil {
		t.Fatal(err)
	}
	from = rec.len()
	input(t, v, "stty size\r")
	rec.waitOutput(t, from, "30 100")
}

func TestShellRestartsAfterExit(t *testing.T) {
	t.Parallel()
	v := boot(t)
	rec := startShell(t, v)
	input(t, v, "exit\r")
	rec.waitFor(t, "シェルの再起動", func(_ string, restarts, _ int) bool { return restarts == 1 })

	from := rec.len()
	rec.waitOutput(t, from, "web-01") // 新しいシェルのプロンプト
	from = rec.len()
	input(t, v, "echo again-$((1+1))\r")
	rec.waitOutput(t, from, "again-2")
}

// イメージの中で poweroff -f・reboot -f・halt -f をすると、go-linux ではイメージの init が終わり、
// プログラムを動かせなくなる。VM の層はこれを「止まった」として知らせる。
func TestForcedPoweroffStopsMachine(t *testing.T) {
	for _, cmd := range []string{"poweroff -f", "reboot -f", "halt -f"} {
		t.Run(cmd, func(t *testing.T) {
			t.Parallel()
			v := boot(t)
			rec := startShell(t, v)
			input(t, v, cmd+"\r")
			rec.waitFor(t, "VM の停止", func(_ string, _, stopped int) bool { return stopped == 1 })
			if !v.Stopped(context.Background()) {
				t.Fatal("Stopped が false")
			}
			if _, err := v.RunScript(context.Background(), nil, "true"); !errors.Is(err, ErrStopped) {
				t.Fatalf("止まった VM でのスクリプトが ErrStopped にならない: %v", err)
			}
		})
	}
}

// -f の無い poweroff は init に合図を送るだけで、go-linux の init はそれを受け取らないので何も起きない。
// VM は動き続け、シェルもそのまま使える。
func TestPlainPoweroffKeepsRunning(t *testing.T) {
	t.Parallel()
	v := boot(t)
	rec := startShell(t, v)
	from := rec.len()
	input(t, v, "poweroff; echo still-$((1+2))\r")
	rec.waitOutput(t, from, "still-3")
	if v.Stopped(context.Background()) {
		t.Fatal("-f の無い poweroff で止まった")
	}
}

func TestHistory(t *testing.T) {
	t.Parallel()
	v := boot(t)
	rec := startShell(t, v)
	for _, c := range []string{"echo first", "ls /etc/nginx | wc -l"} {
		from := rec.len()
		input(t, v, c+"\r")
		rec.waitOutput(t, from, "web-01") // 次のプロンプト
	}
	// 動き続けているコマンドも、実行の直前に書き出される
	input(t, v, "sleep 30\r")
	got, err := v.CollectHistory(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 50 && !slices.Contains(got, "sleep 30"); i++ {
		more, err := v.CollectHistory(context.Background())
		if err != nil {
			t.Fatal(err)
		}
		got = append(got, more...)
	}
	want := []string{"echo first", "ls /etc/nginx | wc -l", "sleep 30"}
	if !slices.Equal(got, want) {
		t.Fatalf("履歴 = %q、want %q", got, want)
	}
	again, err := v.CollectHistory(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(again) != 0 {
		t.Fatalf("2 回目の回収で同じ行が返った: %q", again)
	}
	if strings.Contains(strings.Join(got, "\n"), "history -a") {
		t.Fatal("履歴に trap のコマンドが混ざった")
	}
}

// シェルを起動できなくなったら、再起動を繰り返さずに「止まった」と知らせる。
func TestShellGivesUpWhenItCannotStart(t *testing.T) {
	t.Parallel()
	v := boot(t)
	rec := startShell(t, v)
	input(t, v, "rm /bin/bash; exit\r")
	rec.waitFor(t, "VM の停止", func(_ string, _, stopped int) bool { return stopped == 1 })
	rec.mu.Lock()
	restarts := rec.restarts
	rec.mu.Unlock()
	if restarts > maxQuickExits {
		t.Fatalf("再起動が %d 回。%d 回までのはず", restarts, maxQuickExits)
	}
	if err := v.WriteInput([]byte("x")); !errors.Is(err, ErrStopped) {
		t.Fatalf("止まった後の WriteInput が ErrStopped でない: %v", err)
	}
}
