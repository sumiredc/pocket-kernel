import PocketKernelKit
import SwiftUI

// アイコンの対応（PRD 7 章の表）。同じ情報はどの画面でも同じアイコンで示す。
// アイコンだけのものにも名前を付け、長押しと VoiceOver で読めるようにする（PRD 3 章「アイコンの名前」）。

extension Genre {
    var symbol: String {
        switch self {
        case .log: "doc.text"
        case .process: "cpu"
        case .service: "wrench.and.screwdriver"
        case .storage: "internaldrive"
        case .network: "globe"
        }
    }

    var name: String {
        switch self {
        case .log: "ログ解析"
        case .process: "プロセス・リソース"
        case .service: "サービス・設定"
        case .storage: "ストレージ・権限"
        case .network: "ネットワーク"
        }
    }
}

extension Source {
    var symbol: String {
        switch self {
        case .alert: "bell"
        case .inquiry: "bubble.left"
        case .request: "person"
        }
    }

    var name: String {
        switch self {
        case .alert: "監視アラート"
        case .inquiry: "問い合わせ"
        case .request: "他チームからの依頼"
        }
    }
}

extension TicketStatus {
    var symbol: String {
        switch self {
        case .new: "circle.fill"
        case .active: "play.fill"
        case .interrupted: "pause.fill"
        case .resolved: "checkmark"
        }
    }

    var name: String {
        switch self {
        case .new: "新規"
        case .active: "対応中"
        case .interrupted: "中断"
        case .resolved: "解決済み"
        }
    }

    var tint: Color {
        switch self {
        case .new: .blue
        case .active: .green
        case .interrupted: .orange
        case .resolved: .secondary
        }
    }
}

extension Difficulty {
    var name: String {
        switch self {
        case .easy: "Easy"
        case .medium: "Medium"
        case .hard: "Hard"
        }
    }

    var tint: Color {
        switch self {
        case .easy: .green
        case .medium: .orange
        case .hard: .red
        }
    }

    var bars: Int {
        switch self {
        case .easy: 1
        case .medium: 2
        case .hard: 3
        }
    }
}

extension View {
    /// アイコンだけのボタンや表示に名前を付ける。VoiceOver で読み、長押しで出す（PRD 3 章「アイコンの名前」）
    func named(_ name: String) -> some View {
        accessibilityLabel(name)
            .contextMenu { Text(name) }
    }
}

/// アイコンだけで示す表示
struct NamedIcon: View {
    let symbol: String
    let name: String
    var tint: Color = .secondary

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(tint)
            .named(name)
    }
}

/// 難易度の 3 本のバー
struct DifficultyBars: View {
    let difficulty: Difficulty

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...3, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i <= difficulty.bars ? difficulty.tint : Color.secondary.opacity(0.25))
                    .frame(width: 3, height: CGFloat(4 + i * 3))
            }
        }
        .accessibilityElement()
        .named("難易度 \(difficulty.name)")
    }
}

func receivedLabel(_ minutes: Int) -> String {
    if minutes < 60 { return "\(minutes)分" }
    if minutes < 60 * 24 { return "\(minutes / 60)時間" }
    return "\(minutes / (60 * 24))日"
}
