package mobile

import (
	"crypto/ed25519"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/sumiredc/pocket-kernel/core/delivery"
)

// TestDeliveredTicketCanBeResolved は、アプリを更新せずに足したチケットを始め、
// 対応中に取り下げられても、解決まで通せることを確かめる（docs/design.md 11.8）。
func TestDeliveredTicketCanBeResolved(t *testing.T) {
	priv := ed25519.NewKeyFromSeed([]byte(strings.Repeat("k", ed25519.SeedSize)))
	old := delivery.PublicKeys
	delivery.PublicKeys = map[int]ed25519.PublicKey{1: priv.Public().(ed25519.PublicKey)}
	t.Cleanup(func() { delivery.PublicKeys = old })

	files := map[string]string{}
	for _, n := range []string{"ticket.yaml", "setup.sh", "verify.sh"} {
		b, err := os.ReadFile(filepath.Join(ticketsDir, "TST-1", n))
		if err != nil {
			t.Fatal(err)
		}
		files[n] = strings.Replace(string(b), "id: TST-1", "id: NEW-1", 1)
	}
	ref := delivery.Ref{ID: "NEW-1", Revision: 1}
	data, err := delivery.EncodeTicket(ref, files)
	if err != nil {
		t.Fatal(err)
	}
	sum := delivery.Sum(data)
	sign := func(ix delivery.Index) []byte {
		ix.Format = delivery.Format
		b, err := delivery.Sign(ix, 1, priv)
		if err != nil {
			t.Fatal(err)
		}
		return b
	}

	c, err := NewCore(imagePath(), ticketsDir, t.TempDir(), 20)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Discard() })
	plan, err := c.PlanUpdate(sign(delivery.Index{Serial: 1, Tickets: []delivery.Entry{{Ref: ref, SHA256: sum, Size: len(data), MinBuild: 20, Published: "2027-01-10"}}}))
	var needs []delivery.Need
	if err != nil || json.Unmarshal([]byte(plan), &needs) != nil || len(needs) != 1 || needs[0].SHA256 != sum {
		t.Fatalf("PlanUpdate = %s, %v", plan, err)
	}
	if err := c.AddTicket(sum, data); err != nil {
		t.Fatal(err)
	}
	if c.HasTicket("NEW-1", 0) {
		t.Fatal("反映する前に一覧に出た")
	}
	if err := c.ApplyUpdate("[]"); err != nil {
		t.Fatal(err)
	}
	if s, err := c.ListTicketsJSON(); err != nil || !strings.Contains(s, `"id":"NEW-1"`) || !strings.Contains(s, `"published":"2027-01-10"`) {
		t.Fatalf("一覧 = %s, %v", s, err)
	}

	rec := &recorder{}
	if _, err := c.Start("NEW-1", 1, 1, 24, 80, rec); err != nil {
		t.Fatal(err)
	}
	if _, err := c.PlanUpdate(sign(delivery.Index{Serial: 2, Withdrawn: []delivery.Ref{ref}})); err != nil {
		t.Fatal(err)
	}
	if err := c.ApplyUpdate("null{"); err == nil {
		t.Fatal("JSON でない keep を受け付けた")
	}
	if err := c.ApplyUpdate(`[{"id": "NEW-1", "revision": 1}]`); err != nil {
		t.Fatal(err)
	}
	if c.HasTicket("NEW-1", 0) || !c.HasTicket("NEW-1", 1) {
		t.Fatal("取り下げたチケットが一覧に残ったか、対応中の版が消えた")
	}
	rec.wait(t, "プロンプト", func(out string, _, _ int) bool { return strings.Contains(out, "test-01") })
	if err := c.WriteInput([]byte("echo 0 > /tmp/pk-verify; echo done-$((3*3))\r")); err != nil {
		t.Fatal(err)
	}
	rec.wait(t, "出力", func(out string, _, _ int) bool { return strings.Contains(out, "done-9") })
	// 正解は seed で変わるので、2 通りを試す
	r, err := c.Report(`["a"]`)
	if err == nil && strings.Contains(r, `"outcome":"rejected"`) {
		r, err = c.Report(`["a","b"]`)
	}
	if err != nil || !strings.Contains(r, `"outcome":"resolved"`) {
		t.Fatalf("Report = %s, %v", r, err)
	}
}
