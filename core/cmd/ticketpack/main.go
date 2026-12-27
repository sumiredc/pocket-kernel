// ticketpack は、配信するチケットのファイルと署名付きの一覧を作り、検査する（docs/design.md 11.6）。
//
//	ticketpack keygen -out <秘密鍵のファイル>
//	ticketpack list -tickets <dir>                       # アプリに同梱するチケットの一覧（build の -bundled に渡す）
//	ticketpack build -tickets <dir> -manifest <file> -out <dir> -index <file> (-prev <index.json> | -first) (-bundled <file>... | -no-bundled)
//	ticketpack sign -in <file> -dir <dir> -key <番号> (-prev <index.json> | -first) (-server-time <Date ヘッダ> | -no-server-time)
//	ticketpack verify -dir <dir>
//
// 秘密鍵を使うのは sign だけで、環境変数 PK_DELIVERY_KEY から読む。
package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/sumiredc/pocket-kernel/core/delivery"
)

const keyEnv = "PK_DELIVERY_KEY"

func main() {
	if err := run(os.Args[1:], os.Stdout, time.Now()); err != nil {
		fmt.Fprintln(os.Stderr, "ticketpack:", err)
		os.Exit(1)
	}
}

// multi は、繰り返し渡せるフラグ。
type multi []string

func (m *multi) String() string     { return strings.Join(*m, ",") }
func (m *multi) Set(v string) error { *m = append(*m, v); return nil }

func run(args []string, out io.Writer, now time.Time) error {
	if len(args) == 0 {
		return errors.New("keygen・list・build・sign・verify のどれかを渡す")
	}
	cmd := args[0]
	fs := flag.NewFlagSet(cmd, flag.ContinueOnError)
	var pubs, bundled multi
	fs.Var(&pubs, "pub", "アプリに埋め込んだもののほかに信用する公開鍵（<番号>:<base64>）。確かめるときに使う")
	tickets := fs.String("tickets", "", "チケットのディレクトリ")
	outPath := fs.String("out", "", "出力先")
	manifest := fs.String("manifest", "", "配るチケットを書いた JSON")
	index := fs.String("index", "", "署名前の一覧の出力先")
	in := fs.String("in", "", "署名前の一覧")
	dir := fs.String("dir", "", "配信するディレクトリ")
	key := fs.Int("key", 0, "鍵の番号")
	prev := fs.String("prev", "", "今配っている index.json")
	first := fs.Bool("first", false, "まだ何も配っていない")
	serverTime := fs.String("server-time", "", "配信サーバーの Date ヘッダ。CI の時計のずれを確かめる")
	noServerTime := fs.Bool("no-server-time", false, "時計のずれを確かめない")
	fs.Var(&bundled, "bundled", "配信に対応したリリースに同梱したチケットの一覧（list の出力）")
	noBundled := fs.Bool("no-bundled", false, "配信に対応したリリースがまだ無い")
	if err := fs.Parse(args[1:]); err != nil {
		return err
	}
	if fs.NArg() > 0 {
		return fmt.Errorf("余分な引数: %v", fs.Args())
	}
	need := func(names ...string) error {
		for _, n := range names {
			if v := fs.Lookup(n).Value.String(); v == "" || v == "0" {
				return fmt.Errorf("%s には -%s が要る", cmd, n)
			}
		}
		return nil
	}
	keys, err := publicKeys(pubs)
	if err != nil {
		return err
	}

	switch cmd {
	case "keygen":
		if err := need("out"); err != nil {
			return err
		}
		return keygen(*outPath, out)
	case "list":
		if err := need("tickets"); err != nil {
			return err
		}
		rows, err := list(*tickets)
		if err != nil {
			return err
		}
		return writeJSON(out, rows)
	case "build":
		if err := need("tickets", "manifest", "out", "index"); err != nil {
			return err
		}
		_, old, err := previous(*prev, *first, keys)
		if err != nil {
			return err
		}
		// 渡し忘れや、取得に失敗して空になった値で、検査が黙って飛ぶのを防ぐ
		if (len(bundled) == 0) != *noBundled {
			return errors.New("-bundled に、配信に対応したリリースに同梱したチケットの一覧を渡す。そのリリースがまだ無いときだけ -no-bundled を渡す")
		}
		var shipped []row
		for _, p := range bundled {
			var rows []row
			if err := readJSON(p, &rows); err != nil {
				return err
			}
			if len(rows) == 0 {
				return fmt.Errorf("%s が空", p)
			}
			shipped = append(shipped, rows...)
		}
		ix, err := build(*tickets, *manifest, *outPath, old, shipped)
		if err != nil {
			return err
		}
		f, err := os.Create(*index)
		if err != nil {
			return err
		}
		if err := errors.Join(writeJSON(f, ix), f.Close()); err != nil {
			return err
		}
		fmt.Fprintf(out, "%d 行の一覧を作った（取り下げ %d）\n", len(ix.Tickets), len(ix.Withdrawn))
		return nil
	case "sign":
		if err := need("in", "dir", "key"); err != nil {
			return err
		}
		oldKey, old, err := previous(*prev, *first, keys)
		if err != nil {
			return err
		}
		if (*serverTime == "") != *noServerTime {
			return errors.New("-server-time に配信サーバーの Date ヘッダを渡す。確かめないときだけ -no-server-time を渡す")
		}
		if *serverTime != "" {
			t, err := http.ParseTime(*serverTime)
			if err != nil {
				return err
			}
			if d := now.Sub(t).Abs(); d > 10*time.Minute {
				return fmt.Errorf("時計が配信サーバーと %v ずれている", d)
			}
		}
		var ix delivery.Index
		if err := readJSON(*in, &ix); err != nil {
			return err
		}
		ix.Serial = now.Unix()
		if old != nil {
			if *key < oldKey {
				return fmt.Errorf("鍵 %d は、今配っている一覧の鍵 %d より古い", *key, oldKey)
			}
			if *key == oldKey && ix.Serial <= old.Serial {
				return fmt.Errorf("発行番号 %d が、今配っている一覧の %d より大きくない", ix.Serial, old.Serial)
			}
			// build の後に配っているものが変わっていないかを、もう一度確かめる
			if err := compare(old, &ix); err != nil {
				return err
			}
		}
		priv, err := privateKey(*key, keys)
		if err != nil {
			return err
		}
		if err := sign(ix, *dir, *key, priv); err != nil {
			return err
		}
		if err := verify(*dir, keys); err != nil {
			return err
		}
		fmt.Fprintf(out, "鍵 %d、発行番号 %d で署名した（%d 行）\n", *key, ix.Serial, len(ix.Tickets))
		return nil
	case "verify":
		if err := need("dir"); err != nil {
			return err
		}
		if err := verify(*dir, keys); err != nil {
			return err
		}
		fmt.Fprintln(out, "一覧の署名と、すべてのファイルが合っている")
		return nil
	}
	return fmt.Errorf("知らない操作 %q", cmd)
}

func publicKeys(extra []string) (map[int]ed25519.PublicKey, error) {
	keys := map[int]ed25519.PublicKey{}
	for n, k := range delivery.PublicKeys {
		keys[n] = k
	}
	for _, s := range extra {
		num, b64, _ := strings.Cut(s, ":")
		n, err := strconv.Atoi(num)
		b, err2 := base64.StdEncoding.DecodeString(b64)
		if err != nil || err2 != nil || n < 1 || len(b) != ed25519.PublicKeySize {
			return nil, fmt.Errorf("公開鍵 %q は <番号>:<base64> で渡す", s)
		}
		if _, ok := keys[n]; ok {
			return nil, fmt.Errorf("公開鍵 %d はもうある", n)
		}
		keys[n] = b
	}
	return keys, nil
}

// privateKey は環境変数の秘密鍵を読み、アプリが信用する公開鍵の番号と合うかを確かめる。
// 合わない鍵で署名した一覧は、どのアプリも受け取らないため。
func privateKey(n int, keys map[int]ed25519.PublicKey) (ed25519.PrivateKey, error) {
	seed, err := base64.StdEncoding.DecodeString(strings.TrimSpace(os.Getenv(keyEnv)))
	if err != nil || len(seed) != ed25519.SeedSize {
		// 値はエラーに出さない
		return nil, fmt.Errorf("環境変数 %s に、keygen が作った秘密鍵が無い", keyEnv)
	}
	priv := ed25519.NewKeyFromSeed(seed)
	pub, ok := keys[n]
	if !ok || !pub.Equal(priv.Public()) {
		return nil, fmt.Errorf("秘密鍵が、アプリの信用する公開鍵 %d と合わない", n)
	}
	return priv, nil
}

// keygen は秘密鍵を新しいファイルに書き、公開鍵を出す。
func keygen(path string, out io.Writer) error {
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return err
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintln(f, base64.StdEncoding.EncodeToString(priv.Seed()))
	if err = errors.Join(err, f.Close()); err != nil {
		return err
	}
	fmt.Fprintf(out, "秘密鍵を %s に書いた。公開鍵:\n%s\n", path, base64.StdEncoding.EncodeToString(pub))
	return nil
}

func previous(path string, first bool, keys map[int]ed25519.PublicKey) (int, *delivery.Index, error) {
	// 比べる相手が無いまま進むと、番号の消失や中身の差し替えを見落とす
	if (path == "") != first {
		return 0, nil, errors.New("-prev に今配っている index.json を渡す。まだ何も配っていないときだけ -first を渡す")
	}
	if first {
		return 0, nil, nil
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return 0, nil, err
	}
	return delivery.Open(b, keys)
}

func readJSON(path string, v any) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	d := json.NewDecoder(f)
	d.DisallowUnknownFields()
	if err := d.Decode(v); err != nil {
		return fmt.Errorf("%s: %w", path, err)
	}
	return nil
}

func writeJSON(w io.Writer, v any) error {
	e := json.NewEncoder(w)
	e.SetIndent("", "  ")
	return e.Encode(v)
}
