package delivery

import "testing"

// 今の鍵と予備の鍵を別のものにする。同じだと、今の鍵が漏れたときに替えられない（docs/design.md 11.5）。
func TestPublicKeysHaveDistinctCurrentAndSpare(t *testing.T) {
	current, spare := PublicKeys[1], PublicKeys[2]
	if current == nil || spare == nil {
		t.Fatal("今の鍵（1）か予備の鍵（2）が無い")
	}
	if current.Equal(spare) {
		t.Fatal("今の鍵と予備の鍵が同じ")
	}
}
