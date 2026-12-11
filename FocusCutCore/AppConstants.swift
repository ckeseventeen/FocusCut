import Foundation

/// 全项目唯一的常量声明处。
///
/// 业务代码和测试都从这里取值，禁止在别处出现字面量。
/// 对应 spec.md §7.5。
///
/// 时间相关的常量一律是 `Int64` 微秒（D2），禁止用 `TimeInterval` 表示时间点或时长。
public enum AppConstants {

    // MARK: - 采集

    /// 默认采集帧率（fps）。
    public static let defaultFrameRate: Int = 60

    /// 视频分片写入的片段间隔：2 秒一个片段（D6 崩溃恢复）。
    public static let movieFragmentIntervalUs: Int64 = 2_000_000

    // MARK: - 音频

    /// 切点两侧强制交叉淡化的时长：20 毫秒（D7）。
    public static let audioCrossfadeUs: Int64 = 20_000

    /// 气口（切点前后保留的静音）取值下限：120 毫秒。
    public static let breathMinUs: Int64 = 120_000

    /// 气口取值上限：200 毫秒。
    ///
    /// 上限的来源：实测人声自然停顿多在 150–250 毫秒，超过 200 毫秒的空白在粗剪里
    /// 听起来像卡顿，应该由剪辑决策删掉而不是靠气口保留。
    public static let breathMaxUs: Int64 = 200_000

    /// 气口的默认取值：160 毫秒。
    public static let breathDefaultUs: Int64 = 160_000

    // MARK: - 自动缩放

    /// 缩放倍数下限（1.0 = 不放大）。
    public static let zoomMinScale: Double = 1.0

    /// 缩放倍数上限。
    public static let zoomMaxScale: Double = 3.0

    /// 默认缩放倍数：点击处放大到 1.6 倍。
    public static let zoomDefaultScale: Double = 1.6

    /// 缩放推入 / 推出的过渡时长：450 毫秒。
    public static let zoomTransitionUs: Int64 = 450_000

    /// 鼠标事件空间聚类半径（归一化屏幕坐标，0–1）：0.06 约等于 1080p 屏上 115 像素。
    public static let zoomClusterRadius: Double = 0.06

    /// 鼠标事件聚类的时间窗：600 毫秒内的相邻事件视为同一次操作。
    public static let zoomClusterWindowUs: Int64 = 600_000

    /// 两次缩放区间之间的最小间隔：小于此值就合并，避免画面抖动。
    public static let zoomMinGapUs: Int64 = 800_000

    // MARK: - 撤销与快照

    /// `timeline.history/` 里保留的快照数量上限，超出后丢弃最旧的（D5）。
    public static let snapshotRetentionCount: Int = 50

    // MARK: - 工程包

    /// 当前工程包格式版本（D1）。
    public static let schemaVersion: Int = 1
}
