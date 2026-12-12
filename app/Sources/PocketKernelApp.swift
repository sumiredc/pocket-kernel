import SwiftUI

@main
struct PocketKernelApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if LaunchOptions.measure {
                // 計測の画面のときは製品の Core を作らない。VM を同時に 2 台動かさないため（docs/measurements.md）
                MeasureView()
            } else {
                RootView(stateURL: LaunchOptions.stateURL)
            }
            #else
            RootView(stateURL: LaunchOptions.stateURL)
            #endif
        }
    }
}

/// 起動引数。Debug ビルドだけで効く。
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

    #if DEBUG
    static var measure: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-measure") || args.contains("-autorun")
    }
    #endif
}
