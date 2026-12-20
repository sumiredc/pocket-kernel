import PocketKernelKit
import SwiftTerm
import UIKit

/// 対応 1 件のターミナル。対応 1 件の側（ActiveSession）が持ち、画面に出ていない間も出力を受ける。
final class PKTerminalView: TerminalView, TerminalSink, TerminalViewDelegate {
    /// 利用者の入力と、表示の大きさの変化をアプリに渡す
    var onInput: ((Data) -> Void)?
    var onResize: ((Int, Int) -> Void)?

    static let terminalFont = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 480), font: Self.terminalFont)
        terminalDelegate = self
        inputAccessoryView = KeyBarView(terminal: self)
        accessibilityIdentifier = "terminal-view"
        accessibilityLabel = "ターミナル"
        steadyCursor()
    }

    // カーソルは点滅させない。点滅は繰り返すアニメーションで、続く間 UI テストがアプリの落ち着くのを待ち続けるため
    private func steadyCursor() {
        setCursorStyle(.steadyBlock)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    // 画面に出ている文字を返す。UI テストが出力を確かめ、VoiceOver が読むため
    override var accessibilityValue: String? {
        get { String(decoding: getBufferAsData(kind: .active, encoding: .utf8), as: UTF8.self) }
        set {}
    }

    /// 画面の大きさから、Start に渡す行数と桁数を計算する
    static func gridSize(for size: CGSize) -> (rows: Int, cols: Int) {
        let probe = "W" as NSString
        let cell = probe.size(withAttributes: [.font: terminalFont])
        let cols = max(20, Int(size.width / max(cell.width, 1)))
        let rows = max(5, Int(size.height / max(terminalFont.lineHeight, 1)))
        return (rows, cols)
    }

    // 画面に出たら、今の行と列をコアに伝える。最初の見積もりと実際が同じだと sizeChanged が来ないため
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let d = self.terminalDimensions
            self.onResize?(d.rows, d.cols)
        }
    }

    // MARK: TerminalSink

    func feed(_ data: Data) {
        feed(byteArray: ArraySlice(data))
    }

    func clear() {
        resetToInitialState()
        // 押したままの Ctrl を、新しいセッションに持ち越さない（補助バーの見た目も通知で戻る）
        controlModifier = false
        steadyCursor()
    }

    // MARK: TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        onInput?(Data(data))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        onResize?(newRows, newCols)
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
