package delivery

import (
	"crypto/ed25519"
	"encoding/base64"
)

// PublicKeys は、アプリが信用する製品の公開鍵（docs/design.md 11.5）。1 が今の鍵、2 が予備の鍵。番号は増やすだけにする。
var PublicKeys = map[int]ed25519.PublicKey{
	1: mustKey("3MQZNvcEfnusQ0baKIrBiUH0q1hWLACSbCXyM86wyOw="),
	2: mustKey("rQmwZemqmHQa0bC080X76ZKv/YWb2kUwL+TSsh9ubZM="),
}

func mustKey(s string) ed25519.PublicKey {
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil || len(b) != ed25519.PublicKeySize {
		panic("公開鍵を読めない: " + s)
	}
	return b
}
