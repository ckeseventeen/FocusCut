import Foundation

/// 校验器使用的取值边界。
///
/// **为什么单独放一份，而不是直接读 `AppConstants` 里的缩放常量**：
/// spec.md §6.3 规定 `scale` 的合法范围是 `[1.0, 4.0]`，这是**数据格式的接受边界**——
/// 人工编辑或 LLM 产出的 EDL 只要不超出它就算合法。
/// 而 `AppConstants.zoomMaxScale`（3.0）是**我们自己的生成边界**——缩放聚类算法产出的区间不会超过它。
/// 生成端比校验端更严，是有意的：给人工微调留出余量，同时保证自动产出的结果一定落在合法范围内。
///
/// §6.3 是锁定决策，改动前必须先请示。
public enum SchemaLimits {

    /// `scale` 的下限。
    public static let scaleMin: Double = 1.0

    /// `scale` 的上限。
    public static let scaleMax: Double = 4.0

    /// `targetPoint` 坐标的下限。
    public static let targetPointMin: Double = 0.0

    /// `targetPoint` 坐标的上限。
    public static let targetPointMax: Double = 1.0

    /// `status` 的合法取值。
    public static let allowedStatuses: Set<String> = ["keep", "cut"]

    /// `layout` 的合法取值。MVP 只有两种（spec.md §6.3）。
    public static let allowedLayouts: Set<String> = ["mac_with_pip", "ios_showcase"]

    /// `easing` 的合法取值。spec.md §6.3 目前只出现 `spring`。
    public static let allowedEasings: Set<String> = ["spring"]
}
