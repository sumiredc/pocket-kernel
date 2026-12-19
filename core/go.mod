module github.com/sumiredc/pocket-kernel/core

go 1.26.0

require (
	github.com/goccy/go-linux v0.2.0
	github.com/goccy/go-yaml v1.19.2
)

require (
	github.com/goccy/linuxwasm2go v0.2.0 // indirect
	golang.org/x/mobile v0.0.0-20261210021432-8278c22f72ca // indirect
	golang.org/x/mod v0.44.0 // indirect
	golang.org/x/sync v0.25.0 // indirect
	golang.org/x/tools v0.54.0 // indirect
)

tool (
	golang.org/x/mobile/cmd/gobind
	golang.org/x/mobile/cmd/gomobile
)
