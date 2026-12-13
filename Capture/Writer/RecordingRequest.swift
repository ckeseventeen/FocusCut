import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 录制会话配置（决定启用的轨道、输出工程包与磁盘预检策略）。
public struct RecordingRequest: Sendable {
    public let packageRoot: URL
    public let configuration: CaptureConfiguration
    public let includeMacScreen: Bool
    public let includeIOSScreen: Bool
    public let includeCamera: Bool
    public let includeMicrophone: Bool
    public let preflightDurationMinutes: Int
    public let bypassDiskSoftWarning: Bool
    public let initialStyle: Style?

    public init(
        packageRoot: URL,
        configuration: CaptureConfiguration,
        includeMacScreen: Bool = true,
        includeIOSScreen: Bool = false,
        includeCamera: Bool = false,
        includeMicrophone: Bool = true,
        preflightDurationMinutes: Int = AppConstants.defaultPreflightDurationMinutes,
        bypassDiskSoftWarning: Bool = false,
        initialStyle: Style? = nil
    ) {
        self.packageRoot = packageRoot
        self.configuration = configuration
        self.includeMacScreen = includeMacScreen
        self.includeIOSScreen = includeIOSScreen
        self.includeCamera = includeCamera
        self.includeMicrophone = includeMicrophone
        self.preflightDurationMinutes = max(1, preflightDurationMinutes)
        self.bypassDiskSoftWarning = bypassDiskSoftWarning
        self.initialStyle = initialStyle
    }
}
