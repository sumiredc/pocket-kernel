#if DEBUG
import SwiftUI

// 計測の画面（Debug ビルドのみ）。結果は共有ボタンで書き出す。手順は docs/measurements.md
struct MeasureView: View {
    @State private var output = "「計測」を押すと始まります"
    @State private var running = false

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
            if ProcessInfo.processInfo.arguments.contains("-autorun") { start() }
        }
    }

    private func start() {
        running = true
        output = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let text = Measurement(log: { line in
                DispatchQueue.main.async { output += line + "\n" }
            }).run()
            // シミュレータからは simctl get_app_container で取り出す
            if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                try? text.write(to: dir.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
            }
            DispatchQueue.main.async {
                output = text
                running = false
            }
        }
    }
}
#endif
