import Foundation

/// チケットの文の 1 片。バッククォートで囲んだ部分（コードスパン）と、地の文の中で見つけたパス・URL を
/// コピーできる部分にし、それ以外を地の文にする（docs/design.md 2.1 のバッククォートの約束）。markdown としては読まない。`*` や `_` を解釈すると、チケットの文が変わるため。
public enum TextSegment: Equatable, Sendable {
    case plain(String)
    /// display は画面に出す文字（バッククォートの中のまま、またはパス・URL そのもの）。copy はコピーする文字（前後の空白を除き、中の改行を空白 1 つにしたもの）
    case code(display: String, copy: String)

    /// 画面に出す文字
    public var display: String {
        switch self {
        case let .plain(s): s
        case let .code(display, _): display
        }
    }
}

public enum CodeSpan {
    /// 文を地の文とコードスパンに分ける。
    /// - バッククォート 1 つで始まり、次のバッククォートで終わる。改行をまたいでもよい
    /// - コピーする文字が空になるもの（空・空白だけ）はコードスパンにせず、バッククォートごと地の文に残す
    /// - 閉じていないバッククォートは、地の文に文字のまま残す
    /// - バッククォートの外の地の文からは、絶対パスと URL を見つけてコードスパンと同じ扱いにする（`links`）
    public static func split(_ text: String) -> [TextSegment] {
        splitBackquotes(text).enumerated().flatMap { i, seg -> [TextSegment] in
            // 2 片目以降の地の文はコードスパンの直後（ASCII の記号の直後）なので、頭からは始めない
            if case let .plain(s) = seg { return links(s, atLineStart: i == 0) }
            return [seg]
        }
    }

    // MARK: パスと URL

    /// パスと URL に含める文字。全角の文字・空白で止まる（「/var/log/app（32MB）」の括弧や「です。」を拾わない）
    private static let linkChars = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-~<>:?=&%+@#")
    /// 末尾にあれば外す文字（文の区切りの記号）
    private static let trailing = Set(".,:")

    /// 地の文を、絶対パス・URL とそれ以外に分ける。
    /// - 始まるのは、行頭・空白・ASCII 以外の文字・`(` の直後だけ（`TCP/IP` や `1/3` の途中の `/` から拾わない）
    /// - 絶対パスは `/` の後に 1 文字以上続くもの。ただし ASCII 以外の文字の直後では、`/` を 2 つ以上含むものだけ
    ///   （「メモリ/CPU」の `/CPU` を拾わないため。「設定（/etc/app/app.conf）」は拾う）
    /// - URL は `http://`・`https://`・`localhost:数字` で始まるもの
    /// - ホスト名やホストとポートの組（`db.internal:5432` など）は普通の語と見分けにくいので拾わない
    static func links(_ text: String, atLineStart: Bool = true) -> [TextSegment] {
        let chars = Array(text)
        var out: [TextSegment] = []
        var plain = ""
        var i = 0
        while i < chars.count {
            if canStart(chars, i, atLineStart: atLineStart), let end = linkEnd(chars, i) {
                if !plain.isEmpty { out.append(.plain(plain)); plain = "" }
                let link = String(chars[i ..< end])
                out.append(.code(display: link, copy: link))
                i = end
            } else {
                plain.append(chars[i])
                i += 1
            }
        }
        if !plain.isEmpty { out.append(.plain(plain)) }
        return out
    }

    private static func canStart(_ chars: [Character], _ i: Int, atLineStart: Bool) -> Bool {
        guard i > 0 else { return atLineStart }
        let prev = chars[i - 1]
        return prev.isWhitespace || !prev.isASCII || prev == "("
    }

    /// i から始まるパス・URL の終わり（含まない位置）。無ければ nil
    private static func linkEnd(_ chars: [Character], _ i: Int) -> Int? {
        var end = i
        while end < chars.count, linkChars.contains(chars[end]) { end += 1 }
        while end > i, trailing.contains(chars[end - 1]) { end -= 1 }
        let word = String(chars[i ..< end])
        if word.hasPrefix("/") {
            guard word.count >= 2 else { return nil }
            let afterNonASCII = i > 0 && !chars[i - 1].isASCII
            return afterNonASCII && word.filter({ $0 == "/" }).count < 2 ? nil : end
        }
        if word.hasPrefix("http://") { return word.count > 7 ? end : nil }
        if word.hasPrefix("https://") { return word.count > 8 ? end : nil }
        if word.hasPrefix("localhost:"), let c = word.dropFirst("localhost:".count).first, c.isASCII, c.isNumber { return end }
        return nil
    }

    // MARK: バッククォート

    private static func splitBackquotes(_ text: String) -> [TextSegment] {
        var out: [TextSegment] = []
        var plain = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "`") {
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: "`") else { break }
            let inner = String(rest[afterOpen ..< close])
            let copy = normalize(inner)
            if copy.isEmpty {
                plain += rest[..<rest.index(after: close)]
            } else {
                plain += rest[..<open]
                if !plain.isEmpty { out.append(.plain(plain)); plain = "" }
                out.append(.code(display: inner, copy: copy))
            }
            rest = rest[rest.index(after: close)...]
        }
        plain += rest
        if !plain.isEmpty { out.append(.plain(plain)) }
        return out
    }

    /// コピーのボタンにするコマンドの一覧。出てきた順で、同じものは 1 つにする
    public static func commands(_ text: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for case let .code(_, copy) in split(text) where seen.insert(copy).inserted {
            out.append(copy)
        }
        return out
    }

    /// バッククォートを除いた、画面に出す文字だけの文（1 行の表示などに使う）
    public static func plainText(_ text: String) -> String {
        split(text).map(\.display).joined()
    }

    // 前後の空白を除き、中の改行（とその前後の空白）を空白 1 つにする。改行が入ったまま貼ると、その場で実行されるため
    static func normalize(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}
