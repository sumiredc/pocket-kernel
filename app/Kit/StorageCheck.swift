/// 環境を起動する前に見る、端末の空きの判定。
///
/// 守るのは進捗の保存（Application Support の state.json、数 KB）。書けなくても利用者には見えず、
/// 対応中の記録を失うと中断に気づけないので、空きが少ないときは起動の前に知らせて、続けるかを選ばせる。
/// 空きを読めないときは知らせない。知らせるための確認で、読めないことを理由に学習を止めないため。
public enum StorageCheck {
    /// 10MB。state.json は原子的に書く（一時ファイルに書いてから置き換える）ので、ファイルの 2 つ分と
    /// ファイルシステムの管理の領域が要る。それを数千倍上回り、iOS が空きを空けるより前に知らせられる値
    public static let threshold: Int64 = 10_000_000

    public static func isLow(_ available: Int64?) -> Bool {
        guard let available else { return false }
        return available < threshold
    }
}
