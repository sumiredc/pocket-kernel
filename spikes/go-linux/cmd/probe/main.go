// probe は macOS とシミュレータで probe.Run を動かすコマンド。
// -tar を渡すと、docker save の tar を go-linux のイメージファイル（-img）に変換してから計測する。
package main

import (
	"flag"
	"fmt"
	"os"

	"github.com/goccy/go-linux/oci"

	"pocketkernel/spikes/golinux/probe"
)

func main() {
	tar := flag.String("tar", "", "docker save の tar（指定すると -img に変換して書き出す）")
	img := flag.String("img", "base.img", "go-linux のイメージファイル")
	n := flag.Int("n", 5, "起動・復元を繰り返す回数")
	mem := flag.Uint64("mem", 128<<20, "ゲストの RAM（バイト）")
	flag.Parse()

	if *tar != "" {
		if err := convert(*tar, *img); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	}
	err := probe.Run(os.Stdout, probe.Options{ImagePath: *img, Repeat: *n, GuestMemory: *mem})
	if err != nil {
		os.Exit(1)
	}
}

func convert(tar, img string) error {
	im, err := oci.Load(tar, oci.Options{CacheDir: os.TempDir() + "/pk-oci-cache"})
	if err != nil {
		return err
	}
	defer im.Close()
	f, err := os.Create(img)
	if err != nil {
		return err
	}
	defer f.Close()
	_, err = im.WriteTo(f)
	return err
}
