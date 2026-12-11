package session

import (
	"fmt"
	"os"

	linux "github.com/goccy/go-linux"
	"github.com/goccy/go-linux/oci"
)

// Image は同梱イメージ（base.img）。ファイルから読むので、イメージをヒープに載せない。
type Image struct {
	file  *os.File
	image linux.Image
}

// OpenImage は imagebuild が書いた base.img を開く。違う版の go-linux で作ったイメージなら、
// oci.Read のエラーを包んで返す（docs/design.md 8 章）。
func OpenImage(path string) (*Image, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	im, err := oci.Read(f)
	if err != nil {
		f.Close()
		return nil, fmt.Errorf("session: %s を読めない: %w", path, err)
	}
	return &Image{file: f, image: im}, nil
}

// Close はイメージのファイルを閉じる。このイメージで動かした VM をすべて閉じてから呼ぶ。
func (i *Image) Close() error { return i.file.Close() }
