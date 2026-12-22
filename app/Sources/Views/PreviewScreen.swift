import PocketKernelKit
import SwiftUI

/// 起動前の画面（PRD UC-2）。環境を起動せずに内容を出し、「対応を開始」で起動する。
/// 環境が無いと意味の無い操作（ターミナル・ヒント・報告・リセット・ギブアップ）は出さない。
struct PreviewScreen: View {
    let model: AppModel
    let preview: TicketPreview
    @State private var confirmDiscard = false
    @State private var confirmLowStorage = false

    var body: some View {
        TicketDetail(
            ticket: preview.ticket, symptom: preview.view.symptom,
            activity: [.filed(reporter: preview.ticket.reporter, source: preview.ticket.source, receivedMinutes: preview.ticket.receivedMinutes)]
        ) {
            Section {
                // この行（余白なしの行に置いた横幅いっぱいのボタン）では、Label の既定の見た目だとアイコンが消え、
                // その幅だけ文字が中央からずれた。アイコンと文字を出す見た目を明示する
                Button { Task { await start() } } label: {
                    Label("対応を開始", systemImage: "play.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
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
            Button("破棄して開始", role: .destructive) { Task { await model.discardAndStartPreview(allowLowStorage: true) } }
        } message: {
            Text("対応中の環境は失われます")
        }
        .lowStorageAlert(isPresented: $confirmLowStorage) { Task { await start(allowLowStorage: true) } }
    }

    /// 空きの確認を先に出す。続けると選んだ後は、破棄の確認でも空きを聞き直さない
    private func start(allowLowStorage: Bool = false) async {
        switch await model.startPreview(allowLowStorage: allowLowStorage) {
        case .confirmLowStorage: confirmLowStorage = true
        case .confirmDiscard: confirmDiscard = true
        default: break
        }
    }
}
