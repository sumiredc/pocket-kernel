import PocketKernelKit
import SwiftUI

/// 製品の画面の根。コアを作り、一覧と対応画面を出す。
struct RootView: View {
    @Bindable var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    /// アプリに 1 つだけ作る（PocketKernelApp が持つ）
    @MainActor
    static func makeModel(stateURL: URL) -> AppModel {
        let box = ModelBox()
        let model = AppModel(store: StateStore(url: stateURL), makeTerminal: {
            let view = PKTerminalView()
            view.onInput = { [weak box] data in box?.model?.write(data) }
            view.onResize = { [weak box] rows, cols in box?.model?.resize(rows: rows, cols: cols) }
            return view
        }, availableStorage: { LaunchOptions.availableStorage() }, delivery: !LaunchOptions.delivers ? nil : TicketDelivery(
            fetcher: URLSessionFetcher(base: LaunchOptions.deliveryBase),
            log: DeliveryLog(url: LaunchOptions.deliveredDir.appendingPathComponent("last-update.json"), build: LaunchOptions.build)
        ))
        box.model = model
        return model
    }

    var body: some View {
        Group {
            switch model.load {
            case .loading:
                ProgressView()
            case .failed(let message):
                ContentUnavailableView {
                    Label("起動できませんでした", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                }
            case .ready:
                NavigationStack {
                    TicketListView(model: model)
                        .navigationDestination(isPresented: $model.isSessionPresented) {
                            // 結果の画面は対応画面と同じページで差し替える。確認の alert が閉じる途中に
                            // 別の画面を present すると、その present が落ちることがあるため
                            if let result = model.result {
                                ResultScreen(model: model, result: result)
                            } else if let preview = model.preview {
                                // 別のチケットが対応中でも、開いたチケットの起動前の画面を出す
                                PreviewScreen(model: model, preview: preview)
                            } else if let session = model.session {
                                // 対応ごとに別の画面として作り、最初のタブ（ターミナル）から始める
                                SessionScreen(model: model, session: session)
                                    .id(session.id)
                            }
                        }
                }
            }
        }
        .overlay {
            if let ticket = model.booting {
                BootingView(host: ticket.host)
            }
        }
        .background {
            // Start に渡すターミナルの大きさを、画面の大きさから見積もる。実際の大きさはターミナルを出したときの Resize で直る
            GeometryReader { proxy in
                Color.clear
                    .onAppear { model.terminalSize = PKTerminalView.gridSize(for: proxy.size) }
                    .onChange(of: proxy.size) { _, size in model.terminalSize = PKTerminalView.gridSize(for: size) }
            }
        }
        .alert(startFailedTitle, isPresented: startFailedShown) {
            Button("OK") { model.notice = nil }
        } message: {
            if case .startFailed(let message) = model.notice { Text(message) }
        }
        .alert("チケットを開けませんでした", isPresented: previewFailedShown) {
            Button("OK") { model.notice = nil }
        } message: {
            if case .previewFailed(let message) = model.notice { Text(message) }
        }
        .alert("結果を表示できませんでした", isPresented: resultUnavailableShown) {
            Button("OK") { model.notice = nil }
        } message: {
            if case .resultUnavailable(let resolved) = model.notice {
                Text(resolved ? "解決済みとして記録しました" : "ギブアップとして記録しました")
            }
        }
        .task { await loadCore() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.updateTickets() } }
        }
    }

    private var resultUnavailableShown: Binding<Bool> {
        Binding(get: {
            if case .resultUnavailable = model.notice { return true }
            return false
        }, set: { if !$0 { model.notice = nil } })
    }

    private var previewFailedShown: Binding<Bool> {
        Binding(get: {
            if case .previewFailed = model.notice { return true }
            return false
        }, set: { if !$0 { model.notice = nil } })
    }

    private let startFailedTitle = "起動できませんでした"

    private var startFailedShown: Binding<Bool> {
        Binding(
            get: { if case .startFailed = model.notice { true } else { false } },
            set: { if !$0 { model.notice = nil } }
        )
    }

    private func loadCore() async {
        do {
            let core = try await Task.detached(priority: .userInitiated) {
                var dir = LaunchOptions.deliveredDir
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                // 取り直せるので、バックアップに入れない
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? dir.setResourceValues(values)
                return try RealCore(deliveredDir: dir, build: LaunchOptions.build)
            }.value
            await model.attach(core: core)
            await model.updateTickets()
        } catch {
            model.failLoad(error.localizedDescription)
        }
    }
}

/// makeTerminal の中から、後で作る AppModel を参照するための入れ物
@MainActor
private final class ModelBox {
    weak var model: AppModel?
}

/// 起動中の画面（モックのとおり、対象ホストの名前と進みの表示）
struct BootingView: View {
    let host: String

    var body: some View {
        ZStack {
            Rectangle().fill(.regularMaterial).ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "server.rack").font(.largeTitle).foregroundStyle(.secondary)
                Text(host).font(.headline.monospaced())
                ProgressView()
            }
        }
        .accessibilityIdentifier("booting")
    }
}
