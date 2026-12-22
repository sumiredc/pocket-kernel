import Foundation

/// アプリの外のページ。site/ を GitHub Pages で出す。URL は App Store Connect の欄（appstore/）と同じにする
enum SupportPages {
    static let support = URL(string: "https://sumiredc.github.io/pocket-kernel/")!
    static let privacy = URL(string: "https://sumiredc.github.io/pocket-kernel/privacy.html")!
}
