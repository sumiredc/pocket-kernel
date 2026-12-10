// Package mobile は gomobile bind で iOS アプリに渡す入口。gomobile が扱える型だけを使う。
package mobile

import (
	"strings"

	"pocketkernel/spikes/golinux/probe"
)

// RunProbe は imagePath のイメージで計測し、結果の文字列を返す。
func RunProbe(imagePath string, guestMemoryMB int) string {
	var b strings.Builder
	probe.Run(&b, probe.Options{
		ImagePath:   imagePath,
		Repeat:      5,
		GuestMemory: uint64(guestMemoryMB) << 20,
	})
	return b.String()
}
