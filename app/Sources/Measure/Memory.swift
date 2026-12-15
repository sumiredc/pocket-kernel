#if DEBUG || MEASURE
import Foundation
import UIKit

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

    static func availableMB() -> Double {
        Double(os_proc_available_memory()) / 1_048_576
    }

    static func device() -> String {
        var sys = utsname()
        uname(&sys)
        let model = withUnsafeBytes(of: &sys.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        // シミュレータの uname は Mac の値を返すので、シミュレートしている端末の名前を添える
        let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"].map { " simulator=\($0)" } ?? ""
        return "device=\(model)\(simulated) iOS \(UIDevice.current.systemVersion) RAM=\(ProcessInfo.processInfo.physicalMemory / 1_048_576)MB"
    }

    // 50ms ごとに phys_footprint の最大と available の最小を記録する
    final class Sampler {
        private var timer: DispatchSourceTimer?
        private let lock = NSLock()
        private var peak: Double = 0
        private var minAvailable: Double = .greatestFiniteMagnitude

        func start() {
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "memory-sampler"))
            t.schedule(deadline: .now(), repeating: .milliseconds(50))
            t.setEventHandler { [weak self] in self?.sample() }
            t.resume()
            timer = t
        }

        func stop() {
            timer?.cancel()
            sample()
        }

        private func sample() {
            let f = Memory.footprintMB(), a = Memory.availableMB()
            lock.lock()
            peak = max(peak, f)
            minAvailable = min(minAvailable, a)
            lock.unlock()
        }

        var summary: String {
            lock.lock()
            defer { lock.unlock() }
            return String(format: "peak phys_footprint=%.0fMB min available=%.0fMB", peak, minAvailable)
        }
    }
}
#endif
