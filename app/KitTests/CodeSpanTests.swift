import XCTest
@testable import PocketKernelKit

/// チケットの文のコードスパンと、地の文のパス・URL（issue #62・#75、docs/design.md 2.1）
final class CodeSpanTests: XCTestCase {
    func testNoSpan() {
        XCTAssertEqual(CodeSpan.split("nginx を確認する"), [.plain("nginx を確認する")])
        XCTAssertEqual(CodeSpan.commands("nginx を確認する"), [])
    }

    func testOneSpan() {
        XCTAssertEqual(CodeSpan.split("`nginx -t` で検査"), [.code(display: "nginx -t", copy: "nginx -t"), .plain(" で検査")])
        XCTAssertEqual(CodeSpan.commands("`nginx -t` で検査"), ["nginx -t"])
        XCTAssertEqual(CodeSpan.plainText("`nginx -t` で検査"), "nginx -t で検査")
    }

    func testManySpansInOrder() {
        let t = "`df` と `du` を比べる"
        XCTAssertEqual(CodeSpan.split(t), [
            .code(display: "df", copy: "df"), .plain(" と "), .code(display: "du", copy: "du"), .plain(" を比べる"),
        ])
        XCTAssertEqual(CodeSpan.commands(t), ["df", "du"])
    }

    func testDuplicateMakesOneCommand() {
        let t = "`ps aux` を見て、もう一度 `ps aux` を見る"
        XCTAssertEqual(CodeSpan.commands(t), ["ps aux"])
        XCTAssertEqual(CodeSpan.split(t).count, 4)
    }

    func testUnclosedStaysPlain() {
        XCTAssertEqual(CodeSpan.split("`ls` と `cat"), [.code(display: "ls", copy: "ls"), .plain(" と `cat")])
        XCTAssertEqual(CodeSpan.split("`cat"), [.plain("`cat")])
    }

    func testEmptyAndBlankStayPlain() {
        XCTAssertEqual(CodeSpan.split("a `` b"), [.plain("a `` b")])
        XCTAssertEqual(CodeSpan.split("a `   ` b"), [.plain("a `   ` b")])
        XCTAssertEqual(CodeSpan.commands("a `` b `  ` c"), [])
    }

    func testSurroundingSpacesTrimmedForCopyOnly() {
        XCTAssertEqual(CodeSpan.split("` nginx -t `"), [.code(display: " nginx -t ", copy: "nginx -t")])
    }

    func testNewlineBecomesOneSpaceForCopy() {
        let t = "`tail -n 5\n  /var/log/app.log` を見る"
        XCTAssertEqual(CodeSpan.split(t).first, .code(display: "tail -n 5\n  /var/log/app.log", copy: "tail -n 5 /var/log/app.log"))
        XCTAssertEqual(CodeSpan.commands(t), ["tail -n 5 /var/log/app.log"])
    }

    /// 地の文とコードの画面に出す文字をつなぎ直すと、コードスパンになったバッククォートを除いた元の文になる
    func testRejoinEqualsOriginalWithoutBackquotes() {
        let cases = [
            ("監視から `curl -s localhost:8080` が失敗", "監視から curl -s localhost:8080 が失敗"),
            ("`a` `b`", "a b"),
            ("` x ` と `y\nz`", " x  と y\nz"),
            ("`` と `ok` と `未完", "`` と ok と `未完"),
            ("", ""),
        ]
        for (text, want) in cases {
            XCTAssertEqual(CodeSpan.plainText(text), want, text)
        }
    }

    // MARK: 地の文のパスと URL（issue #75）

    private func links(_ t: String) -> [String] {
        CodeSpan.split(t).compactMap { if case let .code(_, copy) = $0 { return copy } else { return nil } }
    }

    func testPathInJapaneseSentence() {
        XCTAssertEqual(CodeSpan.split("ログは /var/log/app/app.log にあります"), [
            .plain("ログは "), .code(display: "/var/log/app/app.log", copy: "/var/log/app/app.log"), .plain(" にあります"),
        ])
        XCTAssertEqual(links("\n/var/log/app/app.log に接続エラー"), ["/var/log/app/app.log"], "日本語が空白無しで続いても止まる")
    }

    func testTrailingPunctuationAndFullWidthStop() {
        XCTAssertEqual(links("アプリの設定は /etc/app/app.conf です。"), ["/etc/app/app.conf"])
        XCTAssertEqual(links("設定は /etc/app/app.conf."), ["/etc/app/app.conf"], "末尾の . を含まない")
        XCTAssertEqual(links("/etc/a, /etc/b: 両方"), ["/etc/a", "/etc/b"], "末尾の , と : を含まない")
        XCTAssertEqual(links("/var/log/app（32MB）が"), ["/var/log/app"], "全角の括弧で止まる")
        XCTAssertEqual(links("場所（/var/log/app）"), ["/var/log/app"], "全角の括弧の直後から始まる")
        XCTAssertEqual(links("(see /tmp/x)"), ["/tmp/x"])
    }

    func testURLs() {
        XCTAssertEqual(links("監視から localhost:8080 への応答が無い"), ["localhost:8080"])
        XCTAssertEqual(links("http://localhost:8080/health が失敗"), ["http://localhost:8080/health"])
        XCTAssertEqual(links("https://example.com/a?b=1&c=2。"), ["https://example.com/a?b=1&c=2"])
    }

    func testPlaceholderKept() {
        XCTAssertEqual(links("fd は /proc/<PID>/fd/ にある"), ["/proc/<PID>/fd/"])
    }

    func testNotLinks() {
        XCTAssertEqual(links("TCP/IP の 1/3 を / で区切る"), [])
        XCTAssertEqual(links("DB（127.0.0.1:5432）と db.internal:5432"), [])
        XCTAssertEqual(links("localhost:abc と http:// と https:// だけ"), [])
        XCTAssertEqual(links("http://a と https://b"), ["http://a", "https://b"])
        XCTAssertEqual(links("メモリ/CPU の使用率"), [], "日本語の直後の / が 1 つだけなら拾わない")
        XCTAssertEqual(links("ログは/var/log/app.log"), ["/var/log/app.log"])
        XCTAssertEqual(links("`ls`/tmp"), ["ls"], "コードスパンの直後からは始めない")
    }

    func testBackquotesUnchangedAndOrderAndDuplicates() {
        let t = "`cat /etc/hosts` と /etc/hosts と `ls`、もう一度 /etc/hosts"
        XCTAssertEqual(CodeSpan.commands(t), ["cat /etc/hosts", "/etc/hosts", "ls"], "囲みの中はそのまま、出てきた順で重複は 1 つ")
        XCTAssertEqual(CodeSpan.plainText(t), "cat /etc/hosts と /etc/hosts と ls、もう一度 /etc/hosts")
    }
}
