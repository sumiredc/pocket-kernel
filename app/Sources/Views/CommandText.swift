import PocketKernelKit
import SwiftUI
import UIKit

/// チケットの文を出し、バッククォートで囲んだコマンドと地の文のパス・URL をコピーのボタンにして下に並べる（PRD UC-2・UC-3・UC-6、docs/design.md 2.1）。
/// 文の中の一部のタップは指で押せる大きさにできないので、ボタンは文の下に折り返して並べる。
struct CommandText: View {
    let text: String
    /// 文の前に付ける地の文（アクティビティの「ヒント 1: 」など）
    var lead: String = ""
    /// 文の要素の識別子。ボタンを含む親に付けると子の識別子を上書きするので、文にだけ付ける
    let textID: String
    /// ボタンの識別子の頭。後ろに -1、-2…（出てきた順）を付ける
    let buttonIDPrefix: String
    var selectable = false
    let onCopy: () -> Void

    var body: some View {
        let commands = CodeSpan.commands(text)
        VStack(alignment: .leading, spacing: 8) {
            styled
                .accessibilityIdentifier(textID)
                .modifier(Selectable(on: selectable))
            if !commands.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(Array(commands.enumerated()), id: \.offset) { i, cmd in
                        Button { copy(cmd) } label: {
                            Label {
                                Text(cmd).font(.footnote.monospaced()).lineLimit(1).truncationMode(.middle)
                            } icon: {
                                Image(systemName: "doc.on.doc").font(.footnote)
                            }
                        }
                        // List の行の中なので、行全体ではなくボタンだけが反応するようにする
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("\(cmd) をコピー")
                        .accessibilityIdentifier("\(buttonIDPrefix)-\(i + 1)")
                    }
                }
            }
        }
    }

    // 地の文はそのまま、コードは等幅に背景色を付けて出す（大きさは親のフォントを引き継ぐ）。バッククォートは出さない。
    // 部分ごとの背景色は Text の修飾子では付けられないので、AttributedString の属性で付ける
    private var styled: Text {
        CodeSpan.split(text).reduce(Text(lead)) { acc, seg in
            switch seg {
            case let .plain(s): Text("\(acc)\(Text(s))")
            case let .code(display, _): Text("\(acc)\(Text(Self.code(display)).monospaced())")
            }
        }
    }

    private static func code(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        a.backgroundColor = Color(.tertiarySystemFill)
        return a
    }

    private func copy(_ cmd: String) {
        UIPasteboard.general.string = cmd
        // VoiceOver はトーストを読まないので、同じ文を読み上げる
        UIAccessibility.post(notification: .announcement, argument: "コピーしました")
        onCopy()
    }
}

private struct Selectable: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.textSelection(.enabled) } else { content }
    }
}

/// 子を横に並べ、幅が足りなければ折り返す
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // 幅の提案が無いか無限なら、1 行に並べた幅を返す
        let limit = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let rows = arrange(width: limit ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: limit ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
                x += min(size.width, bounds.width) + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            let w = min(size.width, width)
            if !row.indices.isEmpty && row.width + spacing + w > width {
                rows.append(row)
                row = Row()
            }
            row.width += (row.indices.isEmpty ? 0 : spacing) + w
            row.height = max(row.height, size.height)
            row.indices.append(i)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

/// コピーしたことを画面の上に短く出す。ボタンを置いた画面（チケット側・ヒントのシート・結果画面）がそれぞれ持つ。
/// 対応画面の Toast はシートの上に出ないため
/// 出している間にもう一度コピーしたら、そこから出し直す
struct CopyToast: ViewModifier {
    @Binding var count: Int

    // List に直接 overlay を付けると、中の要素が UI テストと VoiceOver から見えないので、外側の ZStack に重ねる
    func body(content: Content) -> some View {
        ZStack { content }.overlay(alignment: .top) {
            if count > 0 {
                Toast(text: "コピーしました")
                    .task(id: count) {
                        try? await Task.sleep(for: .seconds(1.5))
                        if !Task.isCancelled { count = 0 }
                    }
            }
        }
    }
}
