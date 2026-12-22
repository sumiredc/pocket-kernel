import PocketKernelKit
import SwiftUI

/// 対応画面（PRD UC-2・UC-4）。チケットとターミナルを切り替える。
/// どの入り口（開始・戻る・中断の再開・壊れた後の始め直し）でも作り直される（戻るは画面を積み直し、ほかは RootView が対応ごとに id を付ける）ので、いつもターミナル側で開く
struct SessionScreen: View {
    @Bindable var model: AppModel
    let session: ActiveSession
    @State private var tab: Tab = .terminal
    @State private var confirmReset = false
    @State private var confirmLowStorage = false
    @State private var confirmGiveUp = false
    @State private var showHints = false
    @State private var showReport = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    enum Tab: Hashable { case ticket, terminal }

    var body: some View {
        VStack(spacing: 0) {
            Picker("表示", selection: $tab) {
                Label("チケット", systemImage: "ticket").tag(Tab.ticket)
                Label(session.ticket.host, systemImage: "terminal").tag(Tab.terminal)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .accessibilityIdentifier("session-tabs")
            switch tab {
            case .ticket:
                TicketDetail(ticket: session.ticket, symptom: session.view?.symptom ?? "", activity: session.activity)
            case .terminal:
                terminal
            }
            // 横向きのターミナルはキーボードで高さが無くなるので、ヒントと報告はチケットの側から使う
            if !(tab == .terminal && verticalSizeClass == .compact) {
                actionBar
            }
        }
        .navigationTitle(session.ticket.id)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { confirmReset = true } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .named("リセット")
                .accessibilityIdentifier("reset")
                .disabled(model.isBusy || !(session.phase == .ready || session.phase == .stopped))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { confirmGiveUp = true } label: {
                    Image(systemName: "flag")
                }
                .named("ギブアップ")
                .accessibilityIdentifier("giveup")
                .disabled(model.isBusy || !(session.phase == .ready || session.phase == .stopped))
            }
        }
        .navigationBarBackButtonHidden(model.isBusy)
        .alert("ギブアップしますか？", isPresented: $confirmGiveUp) {
            Button("キャンセル", role: .cancel) {}
            Button("ギブアップ", role: .destructive) { Task { await model.giveUp() } }
        } message: {
            Text(model.saved.resolved.contains(session.ticket.id)
                 ? "正解を表示します。解決済みのまま変わりません"
                 : "正解を表示します。解決済みにはなりません")
        }
        .sheet(isPresented: $showHints) {
            HintSheet(model: model, session: session)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showReport) {
            ReportSheet(model: model, session: session)
                .presentationDetents([.large])
                .interactiveDismissDisabled(session.phase == .reporting)
        }
        .alert("リセットしますか？", isPresented: $confirmReset) {
            Button("キャンセル", role: .cancel) {}
            Button("リセット", role: .destructive) { Task { await model.reset() } }
        } message: {
            Text("環境を対応開始の直後に戻します。開いたヒント、報告した回数、コマンドの履歴とアクティビティは消えます")
        }
        .alert("リセットできませんでした", isPresented: brokenShown) {
            // 空きの確認はここで決める。async の結果を待つと、壊れた状態のままなので、この alert が出直して重なる
            Button("始め直す") {
                if model.storageIsLow { confirmLowStorage = true } else { Task { await model.restartAfterBroken() } }
            }
            Button("一覧に戻る", role: .cancel) { Task { await model.leaveAfterBroken() } }
        } message: {
            Text("今の環境は残っていません")
        }
        // やめたら一覧に戻る。壊れた環境のまま残すと、何も操作できない
        .lowStorageAlert(isPresented: $confirmLowStorage, onCancel: { Task { await model.leaveAfterBroken() } }) {
            Task { await model.restartAfterBroken(allowLowStorage: true) }
        }
        .overlay(alignment: .top) {
            if model.notice == .resetDone {
                Toast(text: "リセットしました")
                    .task {
                        try? await Task.sleep(for: .seconds(1.5))
                        if model.notice == .resetDone { model.notice = nil }
                    }
                    // 消える前に画面を離れても、次に開いたときにまた出さない
                    .onDisappear { if model.notice == .resetDone { model.notice = nil } }
            }
        }
        .overlay {
            if session.phase == .resetting {
                ProgressView().controlSize(.large)
            }
        }
    }

    /// ヒントと解決の報告（PRD 7 章: よく使う操作は直接押せる）
    private var actionBar: some View {
        let opened = session.view?.hints.count ?? 0
        let total = session.view?.hintTotal ?? 0
        return HStack(spacing: 12) {
            Button { showHints = true } label: {
                Label("\(opened)/\(total)", systemImage: "lightbulb")
            }
            .buttonStyle(.bordered)
            .named("ヒント \(opened)/\(total)")
            .disabled(model.isBusy)
            .accessibilityIdentifier("hints")
            Button { showReport = true } label: {
                Label("解決を報告", systemImage: "checkmark")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("report")
            // 停止の間は報告できない（コアも対応中だけ受け付ける）
            .disabled(session.phase != .ready && session.phase != .reporting)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var brokenShown: Binding<Bool> {
        Binding(get: { session.phase == .broken && model.session === session && !confirmLowStorage }, set: { _ in })
    }

    private var terminal: some View {
        VStack(spacing: 0) {
            Button { tab = .ticket } label: {
                HStack {
                    Image(systemName: "ticket")
                    Text(CodeSpan.plainText(session.view?.symptom ?? "")).lineLimit(1)
                    Spacer()
                }
                .font(.caption)
                .padding(.horizontal)
                .padding(.vertical, 6)
            }
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("symptom-strip")
            if session.phase == .stopped {
                Label("環境が止まりました。リセットすると使えるようになります", systemImage: "power")
                    .font(.footnote)
                    .frame(maxWidth: .infinity)
                    .padding(8)
                    .background(.orange.opacity(0.15))
                    .accessibilityIdentifier("machine-stopped")
            }
            TerminalHost(view: session.terminal as? PKTerminalView)
        }
    }
}

/// チケット側（件名・項目・内容・アクティビティ）。起動前の画面（PreviewScreen）でも使う
struct TicketDetail<Footer: View>: View {
    let ticket: TicketSummary
    let symptom: String
    let activity: [Activity]
    /// 内容の後に置くもの（起動前の画面の「対応を開始」）
    @ViewBuilder var footer: () -> Footer
    @State private var copied = 0

    var body: some View {
        List {
            Section {
                Text(ticket.title).font(.title3.bold())
                chips
                CommandText(text: symptom, textID: "symptom", buttonIDPrefix: "copy-symptom",
                            selectable: true) { copied += 1 }
            }
            footer()
            Section("アクティビティ") {
                ForEach(Array(activity.enumerated()), id: \.offset) { _, item in
                    ActivityRow(item: item) { copied += 1 }
                }
            }
        }
        .modifier(CopyToast(count: $copied))
    }

    private var chips: some View {
        let t = ticket
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                HStack(spacing: 4) { DifficultyBars(difficulty: t.difficulty); Text(t.difficulty.name) }
                if let g = Genre(rawValue: t.genre) {
                    Label(g.name, systemImage: g.symbol)
                }
                Label(t.host, systemImage: "server.rack").monospaced()
                Label(targetLabel(t.targetMinutes), systemImage: "clock")
                    .accessibilityLabel("目安時間 \(targetLabel(t.targetMinutes))")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func targetLabel(_ m: [Int]) -> String {
        m.count == 2 ? "\(m[0])〜\(m[1])分" : ""
    }
}

extension TicketDetail where Footer == EmptyView {
    init(ticket: TicketSummary, symptom: String, activity: [Activity]) {
        self.init(ticket: ticket, symptom: symptom, activity: activity) { EmptyView() }
    }
}

struct ActivityRow: View {
    let item: Activity
    /// ヒントの行のコマンドをコピーしたとき
    var onCopy: () -> Void = {}

    var body: some View {
        switch item {
        case let .filed(reporter, source, minutes):
            HStack {
                if let s = Source(rawValue: source) { NamedIcon(symbol: s.symbol, name: s.name) }
                Text(reporter)
                Spacer()
                Text("\(receivedLabel(minutes))前").foregroundStyle(.secondary)
            }
        case .started:
            Label("対応を開始", systemImage: "hammer")
                .accessibilityIdentifier("activity-started")
        case let .hint(level, text):
            Label {
                CommandText(text: text, lead: "ヒント \(level): ", textID: "activity-hint",
                            buttonIDPrefix: "copy-activity-hint-\(level)", onCopy: onCopy)
            } icon: {
                Image(systemName: "lightbulb")
            }
        case let .rejected(causes, envOK, causeOK):
            VStack(alignment: .leading, spacing: 4) {
                Label(causes.joined(separator: " / "), systemImage: "paperplane")
                HStack(spacing: 12) {
                    JudgeMark(symbol: "server.rack", name: "環境の復旧", ok: envOK)
                    JudgeMark(symbol: "scope", name: "根本原因", ok: causeOK)
                }
            }
            .accessibilityIdentifier("activity-rejected")
        }
    }
}

struct Toast: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.thinMaterial, in: Capsule())
            .padding(.top, 8)
            .accessibilityIdentifier("toast")
    }
}

/// 対応 1 件が持つターミナルの view を画面に出す
struct TerminalHost: UIViewRepresentable {
    let view: PKTerminalView?

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        if let view {
            view.removeFromSuperview()
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                view.topAnchor.constraint(equalTo: container.topAnchor),
                view.bottomAnchor.constraint(equalTo: container.keyboardLayoutGuide.topAnchor),
            ])
            DispatchQueue.main.async { _ = view.becomeFirstResponder() }
        }
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
