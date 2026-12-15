#if DEBUG || MEASURE
import SwiftUI

// 計測の画面（Debug と Measure の構成のみ）。結果は共有ボタンで書き出す。手順は docs/measurements.md
struct MeasureView: View {
    @State private var output = "「計測」を押すと始まります"
    @State private var running = false

    // 結果のファイル。Measurement が 1 行ずつ書く
    private static let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
        .appendingPathComponent("result.txt")

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Button(running ? "計測中…" : "計測") { start() }
                    .buttonStyle(.borderedProminent)
                    .disabled(running)
                ScrollView {
                    Text(output)
                        .font(.system(size: 10, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding()
            .navigationTitle("計測")
            .toolbar { ShareLink(item: output) }
        }
        .onAppear {
            // シミュレータから自動で動かすための起動引数
            if ProcessInfo.processInfo.arguments.contains("-autorun") {
                start()
                return
            }
            if running { return }
            // 前回の結果を出す。jetsam で強制終了された回も、どこまで進んだかを共有できるように（実機ではファイルを Mac から読めない）
            if let file = Self.file, let text = try? String(contentsOf: file, encoding: .utf8), !text.isEmpty {
                output = "前回の結果（「計測」を押すと消える）:\n" + text
            }
        }
    }

    private func start() {
        running = true
        output = ""
        // 自動ロックで止まった時間が値に混ざらないようにする
        UIApplication.shared.isIdleTimerDisabled = true
        // シミュレータからは simctl get_app_container で取り出す
        let file = Self.file
        DispatchQueue.global(qos: .userInitiated).async {
            let text = Measurement(file: file, log: { line in
                DispatchQueue.main.async { output += line + "\n" }
            }).run()
            DispatchQueue.main.async {
                output = text
                running = false
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }
}
#endif
