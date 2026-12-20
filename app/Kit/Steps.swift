import Foundation

/// 結果画面の模範手順の 1 つ（PRD UC-6）。チケットの `steps` は「1. …」の行で書かれている
public struct Step: Equatable, Sendable {
    /// 行頭の番号（「1」など）。最初の番号の前にある行は nil
    public let number: String?
    /// 番号を除いた文。番号の無い続きの行は改行でつなぐ
    public let text: String

    init(number: String?, text: String) {
        self.number = number
        self.text = text
    }

    /// steps の文を手順に分ける。行頭の `数字.` と続く空白を番号として外す。
    /// 番号の無い行は前の手順の続きにし、最初の番号の前にある行は番号無しの手順にする。空行は捨てる
    public static func parse(_ steps: String) -> [Step] {
        var out: [(number: String?, lines: [String])] = []
        for raw in steps.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if let (number, rest) = numbered(line) {
                out.append((number, [rest]))
            } else if out.isEmpty {
                out.append((nil, [line]))
            } else {
                out[out.count - 1].lines.append(line)
            }
        }
        return out.map { Step(number: $0.number, text: $0.lines.joined(separator: "\n")) }
    }

    private static func numbered(_ line: String) -> (String, String)? {
        let digits = line.prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty else { return nil }
        let after = line.dropFirst(digits.count)
        guard after.first == "." else { return nil }
        let rest = after.dropFirst()
        // 「1.5 秒」のような数字を番号と取り違えないよう、後ろに空白と文が要る
        guard rest.first?.isWhitespace == true else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (String(digits), text)
    }
}
