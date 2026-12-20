import PocketKernelKit
import SwiftUI

/// 結果の画面（PRD UC-6）。解決かギブアップの後に出す。環境はもう破棄している。
struct ResultScreen: View {
    let model: AppModel
    let result: ResultState
    @State private var copied = 0

    var body: some View {
        List {
                Section {
                    HStack(spacing: 16) {
                        if result.resolved {
                            Label("解決", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        } else {
                            Label("ギブアップ", systemImage: "flag.fill").foregroundStyle(.orange)
                        }
                        Spacer()
                        Label("\(result.review.hintsOpened)/\(result.hintTotal)", systemImage: "lightbulb")
                            .named("開いたヒント \(result.review.hintsOpened)/\(result.hintTotal)")
                        Label("\(result.review.reports)", systemImage: "paperplane")
                            .named("報告した回数 \(result.review.reports)")
                    }
                    .accessibilityIdentifier(result.resolved ? "result-resolved" : "result-giveup")
                    if !result.resolved && !result.wasResolvedBefore {
                        Text("未解決のままです").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("根本原因") {
                    ForEach(result.review.correct, id: \.id) { cause in
                        Label(cause.text, systemImage: "scope")
                            .accessibilityIdentifier("correct-\(cause.id)")
                    }
                }
                Section("解説") {
                    CommandText(text: result.review.explanation, textID: "explanation",
                                buttonIDPrefix: "copy-explanation", selectable: true) { copied += 1 }
                }
                Section("模範的な手順") {
                    // 識別子の N は表示の順番（チケットに書いた番号ではない）。番号の無い手順は「・」で示す
                    ForEach(Array(Step.parse(result.review.steps).enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(step.number.map { "\($0)." } ?? "・")
                                .font(.callout.monospacedDigit().bold())
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 22, alignment: .trailing)
                                .accessibilityHidden(step.number == nil)
                            CommandText(text: step.text, textID: "step-\(i + 1)",
                                        buttonIDPrefix: "copy-step-\(i + 1)", selectable: true) { copied += 1 }
                                .font(.callout)
                        }
                    }
                }
                Section("入力したコマンド") {
                    if result.review.history.isEmpty {
                        Text("なし").foregroundStyle(.secondary)
                    }
                    ForEach(Array(result.review.history.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.callout.monospaced())
                    }
                }
            }
            .navigationTitle("結果")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { model.closeResult() } label: { Image(systemName: "chevron.left") }
                        .named("一覧へ")
                        .accessibilityIdentifier("result-close")
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button { model.closeResult() } label: {
                    Label("一覧に戻る", systemImage: "list.bullet").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .padding()
                .accessibilityIdentifier("result-back-to-list")
            }
            .navigationBarBackButtonHidden()
            .modifier(CopyToast(count: $copied))
    }
}
