import PocketKernelKit
import SwiftUI

@main
struct PocketKernelApp: App {
    // 画面の状態はアプリに 1 つだけ作る。計測の画面のときは製品の Core もモデルも作らない（VM を同時に 2 台動かさないため、docs/measurements.md）
    @State private var model: AppModel? = LaunchOptions.measure ? nil : RootView.makeModel(stateURL: LaunchOptions.stateURL)

    var body: some Scene {
        WindowGroup {
            if let model {
                RootView(model: model)
            } else {
                #if DEBUG || MEASURE
                MeasureView()
                #endif
            }
        }
    }
}

/// 起動引数。Debug ビルドで効く（`-autorun` は Measure の構成の計測の画面でも効く）。Measure の構成では、起動引数が無くても計測の画面を出す。
enum LaunchOptions {
    static var stateURL: URL {
        #if DEBUG
        // UI テストがテストごとに空の保存ファイルで始めるため。正解を渡す口ではない
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-pk-state-dir"), i + 1 < args.count {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent(args[i + 1], isDirectory: true)
                .appendingPathComponent("state.json")
        }
        #endif
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("state.json")
    }

    /// 配信で取り込んだチケットの置き場所（docs/design.md 11.3）。保存ファイルと同じ場所に置く
    static var deliveredDir: URL { stateURL.deletingLastPathComponent().appendingPathComponent("Delivered", isDirectory: true) }

    static let deliveryBase = URL(string: "https://pocket-kernel.sumire.pink/v1/")!

    /// 配信からチケットを取り込むか。Debug では `-pk-delivery` を渡したときだけ。
    /// UI テストが外のサーバーに頼らず、見本のチケットに製品のものが混ざらないようにするため
    static var delivers: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-pk-delivery")
        #else
        return true
        #endif
    }

    /// 整数のビルド番号。計測用の「<ビルド番号>.<MB>」は整数の部分を使う（docs/design.md 11.4）
    static var build: Int {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return Int(v.prefix { $0 != "." }) ?? 0
    }

    static var measure: Bool {
        #if MEASURE
        // TestFlight で入れたアプリには起動引数を渡せないため（docs/measurements.md）
        return true
        #elseif DEBUG
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-measure") || args.contains("-autorun")
        #else
        return false
        #endif
    }

    /// 進捗の保存先がある volume の空き（バイト）。読めなければ nil（PrivacyInfo.xcprivacy の E174.1）
    static func availableStorage() -> Int64? {
        #if DEBUG
        // UI テストが、空きの少ない端末を差し替えるため
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-pk-free-bytes"), i + 1 < args.count { return Int64(args[i + 1]) }
        #endif
        // state.json と Application Support はまだ無いことがあるので、必ずあるホームディレクトリで読む（同じ volume）
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        return try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }
}
