import PocketKernelKit
import SwiftUI

/// 対応画面（PRD UC-2・UC-4）。チケットとターミナルを切り替える。
struct SessionScreen: View {
    @Bindable var model: AppModel
    let session: ActiveSession
    @State private var tab: Tab = .ticket
    @State private var confirmReset = false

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
                TicketDetail(session: session)
            case .terminal:
                terminal
            }
        }
        .navigationTitle(session.ticket.id)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { confirmReset = true } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .named("初期状態に戻す")
                .accessibilityIdentifier("reset")
                .disabled(!(session.phase == .ready || session.phase == .stopped))
            }
        }
        .alert("初期状態に戻しますか？", isPresented: $confirmReset) {
            Button("キャンセル", role: .cancel) {}
            Button("戻す", role: .destructive) { Task { await model.reset() } }
        } message: {
            Text("コマンドの履歴とアクティビティは残ります")
        }
        .alert("初期状態に戻せませんでした", isPresented: brokenShown) {
            Button("同じ seed で始め直す") { Task { await model.restartAfterBroken() } }
            Button("一覧に戻る", role: .cancel) { Task { await model.leaveAfterBroken() } }
        } message: {
            Text("今の環境は残っていません")
        }
        .overlay(alignment: .top) {
            if model.notice == .resetDone {
                Toast(text: "初期状態に戻しました")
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

    private var brokenShown: Binding<Bool> {
        Binding(get: { session.phase == .broken && model.session === session }, set: { _ in })
    }

    private var terminal: some View {
        VStack(spacing: 0) {
            Button { tab = .ticket } label: {
                HStack {
                    Image(systemName: "ticket")
                    Text(session.view?.symptom ?? "").lineLimit(1)
                    Spacer()
                }
                .font(.caption)
                .padding(.horizontal)
                .padding(.vertical, 6)
            }
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("symptom-strip")
            if session.phase == .stopped {
                Label("環境が止まりました。初期状態に戻すと再開できます", systemImage: "power")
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

/// チケット側（件名・項目・内容・アクティビティ）
struct TicketDetail: View {
    let session: ActiveSession

    var body: some View {
        List {
            Section {
                Text(session.ticket.title).font(.title3.bold())
                chips
                Text(session.view?.symptom ?? "")
                    .textSelection(.enabled)
                    .accessibilityIdentifier("symptom")
            }
            Section("アクティビティ") {
                ForEach(Array(session.activity.enumerated()), id: \.offset) { _, item in
                    ActivityRow(item: item)
                }
            }
        }
    }

    private var chips: some View {
        let t = session.ticket
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                HStack(spacing: 4) { DifficultyBars(difficulty: t.difficulty); Text(t.difficulty.name) }
                if let g = Genre(rawValue: t.genre) {
                    Label(g.name, systemImage: g.symbol)
                }
                Label(t.host, systemImage: "server.rack").monospaced()
                Label(String(session.seed), systemImage: "number")
                    .monospaced()
                    .accessibilityLabel("seed \(String(session.seed))")
                    .accessibilityIdentifier("seed")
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

struct ActivityRow: View {
    let item: Activity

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
            Label("対応を開始", systemImage: "play")
        case .reset:
            Label("環境をリセット", systemImage: "arrow.counterclockwise")
                .accessibilityIdentifier("activity-reset")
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
