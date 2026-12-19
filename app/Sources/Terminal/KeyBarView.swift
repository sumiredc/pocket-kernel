import PocketKernelKit
import SwiftTerm
import UIKit

/// ターミナルの補助バー（PRD UC-2）。キーボードの上に出す。
/// 左はスクロールするキーの列、右端はキーボードを閉じるボタン（スクロールの中に入れると見つけにくいので固定する）。
final class KeyBarView: UIInputView {
    private weak var terminal: TerminalView?
    private var ctrlButton: UIButton?
    private var observer: NSObjectProtocol?

    init(terminal: TerminalView) {
        self.terminal = terminal
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 44), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        build()
        // SwiftTerm は Ctrl を 1 文字送ると自動で戻す。そのときにボタンの見た目も戻す
        observer = NotificationCenter.default.addObserver(
            forName: .terminalViewControlModifierReset, object: terminal, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateCtrl() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 44) }

    private func build() {
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        let hide = makeHideButton()
        addSubview(hide)
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: separator.leadingAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1 / max(traitCollection.displayScale, 1)),
            separator.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            separator.trailingAnchor.constraint(equalTo: hide.leadingAnchor, constant: -4),
            // 横向きの Face ID の機種で、角の丸みやセンサーにかからないようにセーフエリアに合わせる
            hide.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -4),
            hide.centerYAnchor.constraint(equalTo: centerYAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        for key in BarKey.allCases {
            var config = UIButton.Configuration.gray()
            config.title = key.label
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.press(key) })
            button.accessibilityIdentifier = "key-\(key.label)"
            button.accessibilityLabel = key.accessibilityName
            stack.addArrangedSubview(button)
            if key == .ctrl { ctrlButton = button }
        }
    }

    // BarKey には入れない。BarKey は端末に送るキーの一覧で、このボタンは何も送らない
    private func makeHideButton() -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "keyboard.chevron.compact.down")
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.hideKeyboard() })
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityIdentifier = "key-hide-keyboard"
        button.accessibilityLabel = "キーボードを閉じる"
        return button
    }

    /// キーボードを閉じる。また出すにはターミナルをタップする（SwiftTerm の既定の動き）。
    /// Ctrl がオンのまま残ると、また開いた後の最初の 1 文字に気づかないうちに効くので、オフに戻す
    private func hideKeyboard() {
        guard let terminal else { return }
        if terminal.controlModifier {
            terminal.controlModifier = false
            updateCtrl()
        }
        _ = terminal.resignFirstResponder()
    }

    private func press(_ key: BarKey) {
        guard let terminal else { return }
        UIDevice.current.playInputClick()
        if let bytes = key.bytes {
            terminal.send(data: ArraySlice(bytes))
            return
        }
        switch key {
        case .ctrl:
            terminal.controlModifier.toggle()
            updateCtrl()
        case .up: terminal.sendKeyUp()
        case .down: terminal.sendKeyDown()
        case .left: terminal.sendKeyLeft()
        case .right: terminal.sendKeyRight()
        default: break
        }
    }

    private func updateCtrl() {
        guard let ctrlButton, let terminal else { return }
        var config = terminal.controlModifier ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
        config.title = BarKey.ctrl.label
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        ctrlButton.configuration = config
        ctrlButton.accessibilityValue = terminal.controlModifier ? "オン" : "オフ"
    }
}

extension BarKey {
    var accessibilityName: String {
        switch self {
        case .esc: "エスケープ"
        case .ctrl: "コントロール"
        case .tab: "タブ"
        case .ctrlC: "コントロール C"
        case .pipe: "縦線"
        case .slash: "スラッシュ"
        case .tilde: "チルダ"
        case .dash: "ハイフン"
        case .greater: "大なり"
        case .star: "アスタリスク"
        case .left: "左"
        case .right: "右"
        case .up: "上"
        case .down: "下"
        }
    }
}
