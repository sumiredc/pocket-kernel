# pocket-kernel

iPhone の中で本物の Linux を動かし、障害のチケットを調べて直す練習をする iOS アプリ。[App Store](https://apps.apple.com/jp/app/pocket-kernel/id6847644104) で配信している。
何を作るかは [PRD.md](PRD.md)、どう作るかは [docs/design.md](docs/design.md) が正。

## License

このリポジトリのコード（`tickets-sample/` の見本のチケットを含む）は **GPL-2.0-only**（GNU General Public License version 2 のみ。それより新しい版は選べない）で公開する。全文は [LICENSE](LICENSE)。

アプリには GPL-2.0-only の Linux カーネルが同じバイナリで入るため、この版にしている。製品に入れるチケットは、このリポジトリには置かない。
