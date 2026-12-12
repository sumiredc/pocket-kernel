package main

import (
	"bufio"
	"bytes"
	"fmt"
	"slices"
	"strings"
)

// apkPackage はイメージの /lib/apk/db/installed の 1 件。
type apkPackage struct {
	Name, Version, License, Origin, Commit string
}

// parseAPK は /lib/apk/db/installed を読む。1 件は空行で区切られ、各行は「1 文字の鍵:値」。
func parseAPK(data []byte) ([]apkPackage, error) {
	var pkgs []apkPackage
	var cur apkPackage
	flush := func() error {
		if cur == (apkPackage{}) {
			return nil
		}
		if cur.Name == "" || cur.Version == "" || cur.License == "" {
			return fmt.Errorf("apk-installed: 名前・版・ライセンスのどれかが無い項目がある（%+v）", cur)
		}
		pkgs = append(pkgs, cur)
		cur = apkPackage{}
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
		v := line[2:]
		switch line[0] {
		case 'P':
			cur.Name = v
		case 'V':
			cur.Version = v
		case 'L':
			cur.License = v
		case 'o':
			cur.Origin = v
		case 'c':
			cur.Commit = v
		}
	}
	if err := sc.Err(); err != nil {
		return nil, err
	}
	if err := flush(); err != nil {
		return nil, err
	}
	return pkgs, nil
}

// normalizeExpr は Alpine の L: の値を SPDX の式に直し、式の中の識別子を返す。
// 別名（空白を含むものもある）を先に置き換えてから、AND・OR・WITH・括弧で区切る。
func normalizeExpr(value string, aliases map[string]string) (string, []string, error) {
	keys := make([]string, 0, len(aliases))
	for k := range aliases {
		keys = append(keys, k)
	}
	// 長い別名から置き換え、短い別名が長い別名の一部に当たらないようにする
	slices.SortFunc(keys, func(a, b string) int {
		if len(a) != len(b) {
			return len(b) - len(a)
		}
		return strings.Compare(a, b)
	})
	s := " " + strings.NewReplacer("(", " ( ", ")", " ) ").Replace(value) + " "
	// 置き換えた先がほかの別名に当たって、もう一度置き換わらないよう、いったん印に替えてから戻す
	for i, k := range keys {
		s = strings.ReplaceAll(s, " "+k+" ", fmt.Sprintf(" \x00%d\x00 ", i))
	}
	for i, k := range keys {
		s = strings.ReplaceAll(s, fmt.Sprintf("\x00%d\x00", i), aliases[k])
	}
	var out []string
	var ids []string
	depth := 0
	wantID := true
	for _, tok := range strings.Fields(s) {
		switch tok {
		case "(":
			if !wantID {
				return "", nil, fmt.Errorf("式 %q: 括弧の前に演算子が無い", value)
			}
			depth++
		case ")":
			if wantID || depth == 0 {
				return "", nil, fmt.Errorf("式 %q: 括弧が合わない", value)
			}
			depth--
		case "AND", "OR", "WITH":
			if wantID {
				return "", nil, fmt.Errorf("式 %q: %s の前に識別子が無い", value, tok)
			}
			wantID = true
		default:
			if !wantID {
				return "", nil, fmt.Errorf("式 %q: 識別子 %s の前に演算子が無い（空白を含む値は別名に書く）", value, tok)
			}
			wantID = false
			if !slices.Contains(ids, tok) {
				ids = append(ids, tok)
			}
		}
		out = append(out, tok)
	}
	if wantID || depth != 0 {
		return "", nil, fmt.Errorf("式 %q: 途中で終わっている", value)
	}
	expr := strings.NewReplacer("( ", "(", " )", ")").Replace(strings.Join(out, " "))
	return expr, ids, nil
}
