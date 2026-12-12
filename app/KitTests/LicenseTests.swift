import Foundation
import PocketKernelKit
import XCTest

final class LicenseTests: XCTestCase {
    private let json = """
    {"items":[
      {"name":"pocket-kernel","version":"","category":"app","license":"GPL-2.0-only","texts":["app"],"source":"release"},
      {"name":"musl","version":"1.2.5-r10","category":"alpine","license":"MIT AND BSD-3-Clause","texts":["MIT","BSD-3-Clause"],"source":"release"},
      {"name":"github.com/goccy/go-yaml","version":"v1.19.2","category":"go","license":"MIT","texts":["go:github.com/goccy/go-yaml"],"source":"url","source_url":"https://github.com/goccy/go-yaml"},
      {"name":"busybox","version":"1.37.0-r31","category":"alpine","license":"GPL-2.0-only","texts":["GPL-2.0-only"],"source":"release"}
    ],"texts":{"app":"GPLv2","MIT":"MIT の文","BSD-3-Clause":"BSD の文","GPL-2.0-only":"GPLv2","go:github.com/goccy/go-yaml":"go-yaml の文"}}
    """

    private func catalog() throws -> LicenseCatalog {
        try JSONDecoder().decode(LicenseCatalog.self, from: Data(json.utf8))
    }

    func testDecodesItemsAndTexts() throws {
        let c = try catalog()
        XCTAssertEqual(c.items.count, 4)
        XCTAssertEqual(c.items[2].sourceURL, "https://github.com/goccy/go-yaml")
        XCTAssertNil(c.items[0].sourceURL)
        XCTAssertEqual(c.texts(of: c.items[1]).map(\.text), ["MIT の文", "BSD の文"])
    }

    func testSectionsKeepFirstAppearanceOrder() throws {
        let s = try catalog().sections
        XCTAssertEqual(s.map(\.category), ["app", "alpine", "go"])
        XCTAssertEqual(s[1].items.map(\.name), ["musl", "busybox"])
    }

    /// TestFlight では同じ版でビルド番号だけを上げて配るので、タグにビルド番号まで入れる
    func testReleaseSourceUsesVersionAndBuild() throws {
        let c = try catalog()
        XCTAssertEqual(LicenseSource.url(for: c.items[0], shortVersion: "0.1.0", build: "7")?.absoluteString,
                       "https://github.com/sumiredc/pocket-kernel/releases/tag/v0.1.0-7")
        XCTAssertEqual(LicenseSource.url(for: c.items[2], shortVersion: "0.1.0", build: "7")?.absoluteString,
                       "https://github.com/goccy/go-yaml")
    }

    /// Debug のビルドで licenses.json を作っていないときは、無いとして扱う（画面に案内を出す）
    func testMissingFileIsNil() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID()).json")
        XCTAssertNil(try LicenseCatalog.load(from: missing))
        XCTAssertNil(try LicenseCatalog.load(from: nil))
    }

    func testLoadsFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("licenses-\(UUID()).json")
        try Data(json.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try LicenseCatalog.load(from: url)?.items.count, 4)
    }

    func testScreenStateMissingShowsHowToBuild() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID()).json")
        XCTAssertEqual(LicenseScreenState.load(from: missing), .missing)
        XCTAssertTrue(LicenseScreenState.missingMessage.contains("scripts/build-licenses.sh"))
    }

    func testTextTitleHidesInternalKeys() {
        XCTAssertEqual(LicenseScreenState.textTitle(of: "go:github.com/goccy/go-yaml"), "ライセンス文")
        XCTAssertEqual(LicenseScreenState.textTitle(of: "go-linux:licenses/unkernel/LICENSE"), "ライセンス文")
        XCTAssertEqual(LicenseScreenState.textTitle(of: "app"), "ライセンス文")
        XCTAssertEqual(LicenseScreenState.textTitle(of: "GPL-2.0-only"), "GPL-2.0-only")
    }

    func testScreenStateBrokenFileFails() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("broken-\(UUID()).json")
        try Data("{".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        guard case .failed = LicenseScreenState.load(from: url) else { return XCTFail("壊れた一覧を読めてしまった") }
    }
}
