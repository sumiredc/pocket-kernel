#if DEBUG
import Core
import Foundation

// Core の公開 API だけを呼んで、時間とメモリを測る（docs/measurements.md）。
// 正解には触れない: 採点は修復前の Report（rejected）だけを測り、選ぶ原因は SessionView の選択肢の先頭にする。
final class Measurement {
    static let repeats = 5

    private let log: (String) -> Void
    private var lines: [String] = []

    init(log: @escaping (String) -> Void) {
        self.log = log
    }

    // メインスレッド以外から呼ぶ（Core の呼び出しは完了まで戻らない。docs/design.md 3 章）
    func run() -> String {
        emit(Memory.device())
        emit(String(format: "before: phys_footprint=%.0fMB available=%.0fMB", Memory.footprintMB(), Memory.availableMB()))
        let sampler = Memory.Sampler()
        sampler.start()
        measure()
        sampler.stop()
        emit(sampler.summary)
        return lines.joined(separator: "\n")
    }

    private func measure() {
        let bundle = Bundle.main
        guard let image = bundle.path(forResource: "base", ofType: "img"),
              let tickets = bundle.resourceURL?.appendingPathComponent("Tickets").path
        else {
            emit("error: base.img か Tickets/ が同梱されていない")
            return
        }

        var err: NSError?
        let newCoreStart = DispatchTime.now()
        guard let core = MobileNewCore(image, tickets, &err) else {
            emit("error: NewCore: \(err?.localizedDescription ?? "?")")
            return
        }
        emit("NewCore: \(ms(since: newCoreStart))")

        do {
            let ids = try ticketIDs(core)
            var memTotalShown = false
            for id in ids {
                var start: [Double] = [], reset: [Double] = [], report: [Double] = [], giveUp: [Double] = []
                for seed in 1...Int64(Self.repeats) {
                    let out = TerminalBuffer()
                    var t = DispatchTime.now()
                    let view = try json(try call { core.start(id, seed: seed, rows: 24, cols: 80, out_: out, error: $0) })
                    start.append(elapsed(since: t))

                    if !memTotalShown {
                        emit("guest MemTotal: \(try memTotal(core, out))")
                        memTotalShown = true
                    }

                    let causes = view["causes"] as? [[String: Any]] ?? []
                    let first = (causes.first?["id"] as? String) ?? ""
                    let causeJSON = String(data: try JSONSerialization.data(withJSONObject: [first]), encoding: .utf8)!
                    t = DispatchTime.now()
                    let result = try json(try call { core.report(causeJSON, error: $0) })
                    report.append(elapsed(since: t))
                    if result["outcome"] as? String != "rejected" {
                        emit("warning: \(id) seed=\(seed) 修復前の Report が rejected でない: \(result)")
                    }

                    t = DispatchTime.now()
                    try core.reset()
                    reset.append(elapsed(since: t))

                    t = DispatchTime.now()
                    _ = try call { core.giveUp($0) }
                    giveUp.append(elapsed(since: t))

                    try core.discard()
                }
                emit("\(id): Start \(median(start)) / Report(rejected) \(median(report)) / Reset \(median(reset)) / GiveUp \(median(giveUp))  [ms, median of \(Self.repeats)]")
            }
        } catch {
            emit("error: \(error.localizedDescription)")
            try? core.discard()
        }
    }

    // gomobile は文字列を返すメソッドを throws にしないので、NSError を受けて投げ直す
    private func call(_ f: (NSErrorPointer) -> String) throws -> String {
        var err: NSError?
        let s = f(&err)
        if let err { throw err }
        return s
    }

    private func emit(_ line: String) {
        lines.append(line)
        log(line)
    }

    private func ticketIDs(_ core: MobileCore) throws -> [String] {
        let data = try call { core.listTicketsJSON($0) }.data(using: .utf8)!
        let items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        return items.compactMap { $0["id"] as? String }
    }

    private func json(_ s: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: s.data(using: .utf8)!) as? [String: Any] ?? [:]
    }

    // ゲストの /proc/meminfo をターミナルから読む。ビルド時に埋め込んだゲストのメモリが効いているかを確かめるため
    private func memTotal(_ core: MobileCore, _ out: TerminalBuffer) throws -> String {
        try core.writeInput("grep MemTotal /proc/meminfo\n".data(using: .utf8))
        // 入力のエコーには数字が無いので、数字の付いた行だけが結果の行
        let pattern = try NSRegularExpression(pattern: #"MemTotal:\s+(\d+) kB"#)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let text = out.text
            if let m = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let r = Range(m.range(at: 1), in: text), let kb = Int(text[r]) {
                return "\(kb / 1024)MB (\(kb) kB)"
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return "不明（10 秒以内に出力が届かなかった）"
    }

    private func elapsed(since t: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1_000_000
    }

    private func ms(since t: DispatchTime) -> String {
        String(format: "%.0f ms", elapsed(since: t))
    }

    private func median(_ xs: [Double]) -> String {
        let s = xs.sorted()
        return String(format: "%.0f", s[s.count / 2])
    }
}

// ターミナルの出力をためる。Go の goroutine から呼ばれる
final class TerminalBuffer: NSObject, MobileTerminalOutputProtocol {
    private let lock = NSLock()
    private var data = Data()

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }

    func onOutput(_ d: Data?) {
        guard let d else { return }
        lock.lock()
        data.append(d)
        lock.unlock()
    }

    func onShellRestart() {}
    func onMachineStopped() {}
}
#endif
