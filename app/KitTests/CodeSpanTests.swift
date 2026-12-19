import XCTest
@testable import PocketKernelKit

/// チケットの文のコードスパン（issue #62、docs/design.md 2.1）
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
}
