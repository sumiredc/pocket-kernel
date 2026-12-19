import Foundation

/// チケットの文の 1 片。バッククォートで囲んだ部分（コードスパン）と、それ以外の地の文に分ける
/// （docs/design.md 2.1 のバッククォートの約束）。markdown としては読まない。`*` や `_` を解釈すると、チケットの文が変わるため。
public enum TextSegment: Equatable, Sendable {
    case plain(String)
    /// display は画面に出す文字（バッククォートの中のまま）。copy はコピーする文字（前後の空白を除き、中の改行を空白 1 つにしたもの）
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
    public static func split(_ text: String) -> [TextSegment] {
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
