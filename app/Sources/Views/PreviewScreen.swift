import PocketKernelKit
import SwiftUI

/// 起動前の画面（PRD UC-2）。環境を起動せずに内容を出し、「対応を開始」で起動する。
/// 環境が無いと意味の無い操作（ターミナル・ヒント・報告・リセット・ギブアップ）は出さない。
struct PreviewScreen: View {
    let model: AppModel
    let preview: TicketPreview
    @State private var confirmDiscard = false

    var body: some View {
        TicketDetail(
            ticket: preview.ticket, symptom: preview.view.symptom,
            activity: [.filed(reporter: preview.ticket.reporter, source: preview.ticket.source, receivedMinutes: preview.ticket.receivedMinutes)]
        ) {
            Section {
                Button { Task { await start() } } label: {
                    Label("対応を開始", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isBusy)
                .accessibilityIdentifier("start-session")
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        .navigationTitle(preview.ticket.id)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.isBusy)
        // alert にする。iOS 26 の confirmationDialog はキャンセルのボタンを出さず、外を押して閉じる形になるため
        .alert("\(model.session?.ticket.id ?? "") を破棄しますか？", isPresented: $confirmDiscard) {
            Button("キャンセル", role: .cancel) {}
            Button("破棄して開始", role: .destructive) { Task { await model.discardAndStartPreview() } }
        } message: {
            Text("対応中の環境は失われます")
        }
    }

    private func start() async {
        if await model.startPreview() == .confirmDiscard { confirmDiscard = true }
    }
}
