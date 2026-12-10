// go-linux の計測（spikes/go-linux/probe）を iPhone 上で動かし、結果とメモリ使用量を表示する。
import SwiftUI
import Probe

@main
struct ProbeApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    @State private var output = "「計測」を押すと始まります"
    @State private var running = false
    @State private var guestMB = 128

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("ゲストのメモリ", selection: $guestMB) {
                    Text("128MB").tag(128)
                    Text("256MB").tag(256)
                }
                .pickerStyle(.segmented)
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
            .navigationTitle("go-linux probe")
            .toolbar { ShareLink(item: output) }
        }
        .onAppear {
            // シミュレータから自動で動かすための起動引数
            if ProcessInfo.processInfo.arguments.contains("-autorun") { start() }
        }
    }

    private func start() {
        running = true
        output = Memory.describe(label: "before")
        let mb = guestMB
        DispatchQueue.global(qos: .userInitiated).async {
            let sampler = Memory.PeakSampler()
            sampler.start()
            let path = Bundle.main.path(forResource: "base", ofType: "img") ?? ""
            let result = MobileRunProbe(path, mb)
            sampler.stop()
            let text = Memory.device() + "\n" + Memory.describe(label: "before") + "\n" + result
                + String(format: "peak phys_footprint=%.0fMB\n", sampler.peakMB)
                + Memory.describe(label: "after")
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

// jetsam が見る phys_footprint と、アプリがあとどれだけ使えるか（os_proc_available_memory）。
enum Memory {
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    static func describe(label: String) -> String {
        String(format: "%@: phys_footprint=%.0fMB available=%.0fMB", label, footprintMB(),
               Double(os_proc_available_memory()) / 1_048_576)
    }

    static func device() -> String {
        var sys = utsname()
        uname(&sys)
        let model = withUnsafeBytes(of: &sys.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "device=\(model) iOS \(UIDevice.current.systemVersion) RAM=\(ProcessInfo.processInfo.physicalMemory / 1_048_576)MB"
    }

    final class PeakSampler {
        private var timer: DispatchSourceTimer?
        private(set) var peakMB: Double = 0
        func start() {
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "peak"))
            t.schedule(deadline: .now(), repeating: .milliseconds(50))
            t.setEventHandler { [weak self] in
                guard let self else { return }
                self.peakMB = max(self.peakMB, Memory.footprintMB())
            }
            t.resume()
            timer = t
        }
        func stop() { timer?.cancel() }
    }
}
