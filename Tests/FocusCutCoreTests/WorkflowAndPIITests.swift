import Foundation
import Testing
@testable import FocusCutCore

@Suite("ContentFactory 工作流路由、章节条样式与 PII 自动打码测试")
struct WorkflowAndPIITests {

    @Test("WorkspaceRouting 自动发现项目录制目录并智能路由导出至 04-导出")
    func workspaceRoutingAndSmartExport() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-routing-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let projA = root.appendingPathComponent("2026-12-24_alpha", isDirectory: true)
        let projARec = projA.appendingPathComponent(AppConstants.contentFactoryRecordingSubdir, isDirectory: true)
        let projAExp = projA.appendingPathComponent(AppConstants.contentFactoryExportSubdir, isDirectory: true)
        let projBRec = root
            .appendingPathComponent("2026-12-25_beta", isDirectory: true)
            .appendingPathComponent(AppConstants.contentFactoryRecordingSubdir, isDirectory: true)
        let fallbackDir = root.appendingPathComponent("custom_exports", isDirectory: true)

        for dir in [projARec, projAExp, projBRec, fallbackDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // 从 01-进行中 根目录扫描
        let fromRoot = WorkspaceRouting.discoverRecordingTargets(near: root)
        #expect(fromRoot.count == 2)
        #expect(Set(fromRoot.map(\.title)) == ["2026-12-24_alpha", "2026-12-25_beta"])

        // 切进单个项目的 02-录制-FocusCut 后仍能看到同级全部项目
        let fromInside = WorkspaceRouting.discoverRecordingTargets(near: projARec)
        #expect(fromInside.count == 2)
        #expect(WorkspaceRouting.displayLabel(for: projARec) == "2026-12-24_alpha / 02-录制-FocusCut")

        // 位于 02-录制-FocusCut 下的工程优先导出到同级 04-导出
        let pkgInProject = projARec.appendingPathComponent("demo.focuscut", isDirectory: true)
        let resolvedProjectExport = WorkspaceRouting.resolveDefaultExportDirectory(
            for: pkgInProject,
            lastExportDirectory: fallbackDir,
            desktopDirectory: root
        )
        #expect(resolvedProjectExport == projAExp.standardizedFileURL)

        // 普通目录下的工程复用上次导出目录
        let pkgNormal = root.appendingPathComponent("plain.focuscut", isDirectory: true)
        let resolvedLastExport = WorkspaceRouting.resolveDefaultExportDirectory(
            for: pkgNormal,
            lastExportDirectory: fallbackDir,
            desktopDirectory: root
        )
        #expect(resolvedLastExport == fallbackDir.standardizedFileURL)
    }

    @Test("Style 旧版 JSON 缺省解码 chapterBarEnabled 为 false，且支持往返保存")
    func styleChapterBarBackwardCompat() throws {
        let legacyJSON = """
        {
          "wallpaper": "gradient_midnight",
          "paddingPx": 60,
          "cornerRadiusPx": 20,
          "portraitMode": "circle",
          "iosBezelEnabled": false
        }
        """
        let decoded = try JSONDecoder().decode(Style.self, from: Data(legacyJSON.utf8))
        #expect(decoded.chapterBarEnabled == false)

        var updated = decoded
        updated.chapterBarEnabled = true
        let reencoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(Style.self, from: reencoded)
        #expect(roundTripped.chapterBarEnabled == true)
    }

    @Test("PIIScanner 精准检出邮箱/密钥/IP/手机号并脱敏合并为有效打码区间")
    func piiDetectionAndTemporalMerge() {
        let frame1: [PIITextObservation] = [
            .init(text: "user: alice.dev@example.com", x: 0.10, y: 0.20, width: 0.20, height: 0.03, confidence: 0.95),
            .init(text: "OPENAI_API_KEY=sk-proj1234567890abcdef1234", x: 0.10, y: 0.40, width: 0.30, height: 0.03, confidence: 0.90),
            .init(text: "http://127.0.0.1:8080/health", x: 0.10, y: 0.50, width: 0.20, height: 0.03, confidence: 0.90),
            .init(text: "LAN: 192.168.10.42", x: 0.50, y: 0.10, width: 0.15, height: 0.03, confidence: 0.85),
            .init(text: "手机 13800138000", x: 0.60, y: 0.70, width: 0.15, height: 0.03, confidence: 0.92),
            .init(text: "普通中文菜单按钮", x: 0.20, y: 0.80, width: 0.10, height: 0.03, confidence: 1.0)
        ]
        let frame2: [PIITextObservation] = [
            .init(text: "alice.dev@example.com", x: 0.105, y: 0.202, width: 0.20, height: 0.03, confidence: 0.94)
        ]

        let hits1 = PIIScanner.scanObservations(frame1, atSourceUs: 5_000_000)
        let hits2 = PIIScanner.scanObservations(frame2, atSourceUs: 10_000_000)

        // 应命中 email / api_key / ipv4(非回环) / phone，忽略 127.0.0.1 与普通文本
        #expect(hits1.count == 4)
        #expect(Set(hits1.map(\.category)) == ["email", "api_key", "ipv4", "phone"])
        for hit in hits1 {
            #expect(!hit.maskedText.contains("alice.dev"))
            #expect(!hit.maskedText.contains("1234567890"))
            #expect(!hit.maskedText.contains("13800138000"))
        }

        let merged = PIIScanner.mergeDetections(
            hits1 + hits2,
            sampleIntervalUs: 5_000_000,
            sourceDurationUs: 20_000_000,
            style: .mosaic
        )
        #expect(merged.count == 4)
        let allValid = merged.allSatisfy(\.isValid)
        #expect(allValid)

        let emailRegion = merged.first { $0.label == "PII: email" }
        #expect(emailRegion != nil)
        // frame1 (5s) 与 frame2 (10s) 合并，外扩半个步长 (2.5s) => [2.5s, 12.5s]
        #expect(emailRegion?.sourceStartUs == 2_500_000)
        #expect(emailRegion?.sourceEndUs == 12_500_000)
    }
}
