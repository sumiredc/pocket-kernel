import Foundation

/// ターミナルの補助バーのキー（PRD UC-2）。並びはモックのとおり。
public enum BarKey: CaseIterable, Hashable, Sendable {
    case esc, ctrl, tab, ctrlC
    case pipe, slash, tilde, dash, greater, star
    case left, right, up, down

    public var label: String {
        switch self {
        case .esc: "Esc"
        case .ctrl: "Ctrl"
        case .tab: "Tab"
        case .ctrlC: "^C"
        case .pipe: "|"
        case .slash: "/"
        case .tilde: "~"
        case .dash: "-"
        case .greater: ">"
        case .star: "*"
        case .left: "←"
        case .right: "→"
        case .up: "↑"
        case .down: "↓"
        }
    }

    /// 決まったバイト列を送るキーのバイト列。
    /// Ctrl（次の 1 文字に効かせる）と矢印（端末のカーソルキーのモードで列が変わる）は SwiftTerm に任せるので nil。
    public var bytes: [UInt8]? {
        switch self {
        case .esc: [0x1b]
        case .tab: [0x09]
        case .ctrlC: [0x03]
        case .pipe: Array("|".utf8)
        case .slash: Array("/".utf8)
        case .tilde: Array("~".utf8)
        case .dash: Array("-".utf8)
        case .greater: Array(">".utf8)
        case .star: Array("*".utf8)
        case .ctrl, .left, .right, .up, .down: nil
        }
    }
}
