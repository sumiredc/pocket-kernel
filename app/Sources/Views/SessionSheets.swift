import PocketKernelKit
import SwiftUI

/// ヒント（PRD UC-3）。1 段階目から順に開く。
struct HintSheet: View {
    let model: AppModel
    let session: ActiveSession
    @State private var copied = false

    var body: some View {
        let hints = session.view?.hints ?? []
        let total = session.view?.hintTotal ?? 0
        NavigationStack {
            List {
                ForEach(Array(hints.enumerated()), id: \.offset) { i, text in
                    HStack(alignment: .top) {
                        Text("\(i + 1)").bold().frame(width: 20)
                        CommandText(text: text, textID: "hint-\(i + 1)", buttonIDPrefix: "copy-hint-\(i + 1)") { copied = true }
                    }
                }
                if hints.count < total {
                    Button { Task { await model.openHint() } } label: {
                        Label("ヒント \(hints.count + 1) を見る", systemImage: "lightbulb")
                    }
                    .accessibilityIdentifier("open-hint")
                    .disabled(model.isBusy)
                    ForEach(hints.count + 1 ..< total, id: \.self) { i in
                        HStack {
                            Text("\(i + 1)").bold().frame(width: 20)
                            Image(systemName: "lock").foregroundStyle(.secondary).named("未開封")
                        }
                    }
                }
            }
            .modifier(CopyToast(shown: $copied))
            .navigationTitle("ヒント \(hints.count)/\(total)")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// 解決の報告（PRD UC-5）。根本原因を複数選べる。
struct ReportSheet: View {
    let model: AppModel
    let session: ActiveSession
    @State private var selected: Set<String> = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let last = session.lastReport, session.phase != .reporting {
                    judge(last)
                }
                Section {
                    ForEach(session.view?.causes ?? [], id: \.id) { cause in
                        Button { toggle(cause.id) } label: {
                            HStack {
                                Image(systemName: selected.contains(cause.id) ? "checkmark.square.fill" : "square")
                                Text(cause.text).foregroundStyle(.primary)
                            }
                        }
                        .accessibilityIdentifier("cause-\(cause.id)")
                        .accessibilityValue(selected.contains(cause.id) ? "選択" : "未選択")
                    }
                } header: {
                    Text("根本原因は？（複数可）")
                }
                .disabled(session.phase == .reporting)
            }
            .navigationTitle("解決を報告")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button { submit() } label: {
                    if session.phase == .reporting {
                        HStack { ProgressView(); Text("確認中") }.frame(maxWidth: .infinity)
                    } else {
                        Label("報告", systemImage: "paperplane").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .padding()
                .accessibilityIdentifier("submit-report")
                // 1 つも選んでいなければ報告できない。確認中の 2 回目も受け付けない
                .disabled(selected.isEmpty || session.phase != .ready)
            }
        }
        .onChange(of: session.phase) { _, phase in
            // 採点の途中で止まったら閉じる。停止は対応画面の表示で伝わる
            if phase == .stopped { dismiss() }
        }
    }

    private func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func submit() {
        let ids = (session.view?.causes ?? []).map(\.id).filter { selected.contains($0) }
        Task {
            if await model.report(causeIDs: ids) == .failed { dismiss() }
        }
    }

    @ViewBuilder
    private func judge(_ outcome: ReportOutcome) -> some View {
        switch outcome {
        case let .rejected(env, cause):
            Section {
                JudgeMark(symbol: "server.rack", name: "環境の復旧", ok: env)
                JudgeMark(symbol: "scope", name: "根本原因", ok: cause)
                Button { dismiss() } label: { Label("調査に戻る", systemImage: "terminal") }
            } header: {
                // Section に付けると中の要素の identifier を上書きするので、見出しに付ける
                Label("差し戻し", systemImage: "xmark.circle")
                    .accessibilityIdentifier("judge-rejected")
            }
        case .unverified:
            Section {
                Label("環境が応答しませんでした。もう一度報告できます", systemImage: "exclamationmark.triangle")
                    .accessibilityIdentifier("judge-unverified")
            }
        case .resolved, .failed:
            EmptyView()
        }
    }
}

/// 差し戻しの可否の 1 つ
struct JudgeMark: View {
    let symbol: String
    let name: String
    let ok: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(name)
            Image(systemName: ok ? "checkmark" : "xmark").foregroundStyle(ok ? .green : .red)
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) \(ok ? "満たしている" : "満たしていない")")
        .accessibilityIdentifier("judge-\(name)")
        .accessibilityValue(ok ? "ok" : "ng")
    }
}
