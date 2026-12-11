import SwiftUI

@main
struct PocketKernelApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            MeasureView()
            #else
            // Phase 3 で UI に置き換える。計測の画面は Debug ビルドにだけ入れる
            Text("準備中")
            #endif
        }
    }
}

let broken: Int = "not an int"
