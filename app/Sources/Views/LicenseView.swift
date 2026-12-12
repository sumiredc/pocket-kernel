import PocketKernelKit
import SwiftUI

/// ライセンスの画面（PRD 3 章「ライセンスの表示」、docs/design.md 10 章）。
struct LicenseListView: View {
    // 遷移先はリンクを描くたびに作られるので、読むのは画面を開いたときにする
    @State private var state: LicenseScreenState?

    var body: some View {
        Group {
            switch state {
            case nil:
                ProgressView()
            case .loaded(let catalog)?:
                List {
                    ForEach(catalog.sections, id: \.category) { section in
                        Section(LicenseScreenState.title(of: section.category)) {
                            ForEach(section.items) { item in
                                NavigationLink {
                                    LicenseDetailView(item: item, catalog: catalog)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                        Text([item.version, item.license].filter { !$0.isEmpty }.joined(separator: "・"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .accessibilityIdentifier("license-\(item.id)")
                            }
                        }
                    }
                }
            case .missing?:
                ContentUnavailableView("一覧がありません", systemImage: "doc.text", description: Text(LicenseScreenState.missingMessage))
                    .accessibilityIdentifier("licenses-missing")
            case .failed(let message)?:
                ContentUnavailableView("一覧を読めません", systemImage: "exclamationmark.triangle", description: Text(message))
            }
        }
        .navigationTitle("ライセンス")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if state == nil {
                state = LicenseScreenState.load(from: Bundle.main.url(forResource: "licenses", withExtension: "json"))
            }
        }
    }
}

/// 1 件のライセンス文とソースの入手先。
struct LicenseDetailView: View {
    let item: LicenseItem
    let catalog: LicenseCatalog

    private var sourceURL: URL? {
        let info = Bundle.main.infoDictionary
        return LicenseSource.url(
            for: item,
            shortVersion: info?["CFBundleShortVersionString"] as? String ?? "",
            build: info?["CFBundleVersion"] as? String ?? "")
    }

    var body: some View {
        List {
            Section {
                LabeledContent("版", value: item.version.isEmpty ? "—" : item.version)
                LabeledContent("ライセンス", value: item.license)
                if let url = sourceURL {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("ソースの入手先").font(.caption).foregroundStyle(.secondary)
                        Link(url.absoluteString, destination: url)
                            .font(.footnote)
                            .accessibilityIdentifier("license-source")
                    }
                }
            }
            ForEach(catalog.texts(of: item), id: \.id) { entry in
                Section(LicenseScreenState.textTitle(of: entry.id)) {
                    Text(entry.text)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("license-text")
                }
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
