import PocketKernelKit
import SwiftUI

/// 結果の画面（PRD UC-6）。解決かギブアップの後に出す。環境はもう破棄している。
struct ResultScreen: View {
    let model: AppModel
    let result: ResultState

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
                    Text(result.review.explanation).accessibilityIdentifier("explanation")
                }
                Section("模範的な手順") {
                    Text(result.review.steps).font(.callout.monospaced()).accessibilityIdentifier("steps")
                }
                Section("入力したコマンド") {
                    if result.historyLines.isEmpty {
                        Text("なし").foregroundStyle(.secondary)
                    }
                    ForEach(Array(result.historyLines.enumerated()), id: \.offset) { _, line in
                        switch line {
                        case .command(let text):
                            Text(text).font(.callout.monospaced())
                        case .reset:
                            Label("環境をリセット", systemImage: "arrow.counterclockwise")
                                .font(.footnote).foregroundStyle(.secondary)
                                .accessibilityIdentifier("history-reset")
                        }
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
                Button { Task { await model.restartFromResult() } } label: {
                    Label("同じ seed でもう一度", systemImage: "repeat").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .padding()
                .accessibilityIdentifier("result-restart")
                .disabled(model.isBusy)
            }
            .navigationBarBackButtonHidden()
    }
}
