import Testing
@testable import FocusCutCore

/// T-01 的占位测试：确认测试链路本身是通的。
/// T-02 之后这里会被真实的时间类型与模型测试替换。
@Suite("AppConstants")
struct AppConstantsTests {

    @Test("常量自洽：气口范围与默认值")
    func breathRangeIsOrdered() {
        #expect(AppConstants.breathMinUs < AppConstants.breathDefaultUs)
        #expect(AppConstants.breathDefaultUs < AppConstants.breathMaxUs)
    }

    @Test("常量自洽：缩放范围")
    func zoomRangeIsOrdered() {
        #expect(AppConstants.zoomMinScale <= AppConstants.zoomDefaultScale)
        #expect(AppConstants.zoomDefaultScale <= AppConstants.zoomMaxScale)
    }

    @Test("常量自洽：时间常量都是整数微秒")
    func timeConstantsAreIntegers() {
        #expect(AppConstants.audioCrossfadeUs > 0)
        #expect(AppConstants.zoomTransitionUs > 0)
        #expect(AppConstants.snapshotRetentionCount > 0)
    }
}
