// imagebuild は docker save の tar を、go-linux が読むイメージファイル（base.img）に変換する。
// 書いたイメージは、同じ版の go-linux でしか読めない（docs/design.md 8 章）。
package main

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"

	"github.com/goccy/go-linux/oci"
)

func main() {
	tar := flag.String("tar", "", "docker save で書き出した tar")
	out := flag.String("out", "", "書き出す base.img")
	flag.Parse()
	if *tar == "" || *out == "" {
		flag.Usage()
		os.Exit(2)
	}
	if err := convert(*tar, *out); err != nil {
		fmt.Fprintln(os.Stderr, "imagebuild:", err)
		os.Exit(1)
	}
}

func convert(tar, out string) error {
	cache, err := os.MkdirTemp("", "pk-imagebuild-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(cache)
	im, err := oci.Load(tar, oci.Options{CacheDir: cache})
	if err != nil {
		return fmt.Errorf("load %s: %w", tar, err)
	}
	defer im.Close()

	// 途中で失敗したときに壊れた base.img を残さないよう、一時ファイルに書いてから置き換える。
	tmp, err := os.CreateTemp(filepath.Dir(out), ".base-*.img")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if _, err := im.WriteTo(tmp); err != nil {
		tmp.Close()
		return fmt.Errorf("write: %w", err)
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if err := verify(tmp.Name()); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), out)
}

// verify は書いたイメージを oci.Read で読み直せることを確かめる。
func verify(path string) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	if _, err := oci.Read(f); err != nil {
		return fmt.Errorf("書いたイメージを読み直せない: %w", err)
	}
	return nil
}
