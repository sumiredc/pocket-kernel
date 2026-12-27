package delivery

import "crypto/ed25519"

// PublicKeys は、アプリが信用する公開鍵（docs/design.md 11.5）。番号は増やすだけにする。
// 製品の鍵はまだ作っていないので空で、どの一覧も受け取らない。
var PublicKeys = map[int]ed25519.PublicKey{}
