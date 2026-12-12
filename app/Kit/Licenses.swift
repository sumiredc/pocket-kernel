import Foundation

// ライセンスの一覧（build/licenses.json。core/cmd/licenses が作る。docs/design.md 10 章）。

/// licenses.json の 1 件。
public struct LicenseItem: Decodable, Equatable, Identifiable, Sendable {
    public let name: String
    public let version: String
    public let category: String
    public let license: String
    public let texts: [String]
    /// "release"（このリポジトリの、その版のリリース）か "url"
    public let source: String
    public let sourceURL: String?

    public var id: String { category + "/" + name }

    enum CodingKeys: String, CodingKey {
        case name, version, category, license, texts, source
        case sourceURL = "source_url"
    }

    public init(name: String, version: String, category: String, license: String, texts: [String], source: String, sourceURL: String?) {
        self.name = name
        self.version = version
        self.category = category
        self.license = license
        self.texts = texts
        self.source = source
        self.sourceURL = sourceURL
    }
}

/// licenses.json の全体。文は識別子をキーにした表で持つ。
public struct LicenseCatalog: Decodable, Equatable, Sendable {
    public let items: [LicenseItem]
    public let texts: [String: String]

    public init(items: [LicenseItem], texts: [String: String]) {
        self.items = items
        self.texts = texts
    }

    /// 同梱した licenses.json を読む。無ければ nil（Debug のビルドで作っていないとき）。
    public static func load(from url: URL?) throws -> LicenseCatalog? {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(LicenseCatalog.self, from: Data(contentsOf: url))
    }

    /// 1 件の文を、項目に書かれた順に並べる。
    public func texts(of item: LicenseItem) -> [(id: String, text: String)] {
        item.texts.map { ($0, texts[$0] ?? "") }
    }

    /// 分類ごとにまとめ、分類は licenses.json に出てくる順に並べる。
    public var sections: [(category: String, items: [LicenseItem])] {
        var order: [String] = []
        var grouped: [String: [LicenseItem]] = [:]
        for item in items {
            if grouped[item.category] == nil { order.append(item.category) }
            grouped[item.category, default: []].append(item)
        }
        return order.map { ($0, grouped[$0]!) }
    }
}

/// ソースの入手先。
public enum LicenseSource {
    /// このリポジトリのリリース。TestFlight では同じ版のままビルド番号だけを上げて配れるので、タグにビルド番号も入れる
    public static func releaseURL(shortVersion: String, build: String) -> URL? {
        URL(string: "https://github.com/sumiredc/pocket-kernel/releases/tag/v\(shortVersion)-\(build)")
    }

    /// 1 件の入手先。release はアプリの版から組み立て、url はそのまま使う。
    public static func url(for item: LicenseItem, shortVersion: String, build: String) -> URL? {
        if item.source == "release" { return releaseURL(shortVersion: shortVersion, build: build) }
        return item.sourceURL.flatMap(URL.init(string:))
    }
}

/// ライセンスの画面に出すもの。
public enum LicenseScreenState: Equatable {
    case loaded(LicenseCatalog)
    /// licenses.json が同梱されていない（Debug のビルドで作っていない）。Release ではビルドが止まるので起きない
    case missing
    case failed(String)

    public static let missingMessage = "ライセンスの一覧がありません。scripts/build-licenses.sh で build/licenses.json を作ってからビルドしてください。"

    public static func load(from url: URL?) -> LicenseScreenState {
        do {
            guard let catalog = try LicenseCatalog.load(from: url) else { return .missing }
            return .loaded(catalog)
        } catch {
            return .failed("ライセンスの一覧を読めません: \(error.localizedDescription)")
        }
    }

    /// 文の見出し。SPDX の識別子はそのまま出し、内部の鍵（go:… など）は出さない
    public static func textTitle(of id: String) -> String {
        let isInternalKey = ["app", "gomobile", "go-runtime"].contains(id) || ["go:", "go-linux:", "swift:"].contains { id.hasPrefix($0) }
        return isInternalKey ? "ライセンス文" : id
    }

    /// 分類の見出し
    public static func title(of category: String) -> String {
        switch category {
        case "app": "このアプリ"
        case "go-linux": "Linux カーネルと同梱物（go-linux）"
        case "go": "Go のモジュール"
        case "gomobile": "gomobile"
        case "go-runtime": "Go のランタイム"
        case "swift": "Swift のパッケージ"
        case "alpine": "イメージのパッケージ（Alpine Linux）"
        default: category
        }
    }
}
