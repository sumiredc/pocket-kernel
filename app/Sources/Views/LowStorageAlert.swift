import SwiftUI

extension View {
    /// 端末の空きが少ないときの、環境を起動する前の確認（PocketKernelKit の StorageCheck）。
    func lowStorageAlert(isPresented: Binding<Bool>, onCancel: @escaping () -> Void = {}, onContinue: @escaping () -> Void) -> some View {
        alert("端末の空きが少なくなっています", isPresented: isPresented) {
            Button("やめる", role: .cancel) { onCancel() }
            Button("続ける") { onContinue() }
                .accessibilityIdentifier("low-storage-continue")
        } message: {
            Text("対応の進捗を保存できないことがあります。続けますか？")
        }
    }
}
