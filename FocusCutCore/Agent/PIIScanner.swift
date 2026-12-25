import Foundation

/// OCR 文本框输入（纯值类型，解耦 Vision 框架便于 Core 单元测试）。
public struct PIITextObservation: Equatable, Sendable {
    public let text: String
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let confidence: Float

    public init(text: String, x: Double, y: Double, width: Double, height: Double, confidence: Float) {
        self.text = text
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.confidence = confidence
    }
}

/// 单帧命中的敏感信息条目（摘要自动脱敏，避免日志二次泄露）。
public struct PIIDetection: Codable, Equatable, Sendable {
    public let sourceUs: Int64
    public let category: String
    public let maskedText: String
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let confidence: Float

    public init(
        sourceUs: Int64,
        category: String,
        maskedText: String,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        confidence: Float
    ) {
        self.sourceUs = sourceUs
        self.category = category
        self.maskedText = maskedText
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.confidence = confidence
    }
}

/// `scan-pii` 扫描报告（含脱敏命中清单、合并后打码区间与带双指纹的 `EditProposal`）。
public struct PIIScanReport: Codable, Equatable, Sendable {
    public let scannedFrames: Int
    public let sampleIntervalUs: Int64
    public let detectionCount: Int
    public let redactionCount: Int
    public let detections: [PIIDetection]
    public let redactions: [RedactionRegion]
    public let proposal: EditProposal?

    public init(
        scannedFrames: Int,
        sampleIntervalUs: Int64,
        detections: [PIIDetection],
        redactions: [RedactionRegion],
        proposal: EditProposal?
    ) {
        self.scannedFrames = scannedFrames
        self.sampleIntervalUs = sampleIntervalUs
        self.detectionCount = detections.count
        self.redactionCount = redactions.count
        self.detections = detections
        self.redactions = redactions
        self.proposal = proposal
    }
}

/// 纯逻辑敏感信息检测与时空合并器（API Key / Token / 邮箱 / IPv4 / 手机号 / UUID）。
public enum PIIScanner {

    private struct Rule {
        let category: String
        let regex: NSRegularExpression
    }

    private static let rules: [Rule] = {
        let specs: [(String, String)] = [
            ("api_key", #"(?:(?i:sk)\s*[-\u2010-\u2015\u2212]\s*[A-Za-z0-9_-]{14,}|gh[pousr]_[A-Za-z0-9]{20,}|AIza[0-9A-Za-z_-]{20,}|AKIA[0-9A-Z]{16})"#),
            ("secret_token", #"(?i:Bearer)\s+[A-Za-z0-9._-]{16,}"#),
            ("email", #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#),
            ("ipv4", #"\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b"#),
            ("phone", #"(?<!\d)1[3-9]\d{9}(?!\d)"#),
            ("uuid", #"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#)
        ]
        return specs.compactMap { category, pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
            return Rule(category: category, regex: regex)
        }
    }()

    /// 检查单段 OCR 文本是否包含敏感信息，返回类别与脱敏预览。
    public static func match(in text: String) -> (category: String, masked: String)? {
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        for rule in rules {
            guard let m = rule.regex.firstMatch(in: text, options: [], range: fullRange) else { continue }
            let raw = nsText.substring(with: m.range)
            if rule.category == "ipv4" && isTrivialVersionOrLoopback(raw) {
                continue
            }
            return (rule.category, mask(raw, category: rule.category))
        }
        return nil
    }

    /// 扫描单帧全部 OCR 框。
    public static func scanObservations(
        _ observations: [PIITextObservation],
        atSourceUs sourceUs: Int64
    ) -> [PIIDetection] {
        observations.compactMap { obs in
            guard let hit = match(in: obs.text) else { return nil }
            return PIIDetection(
                sourceUs: sourceUs,
                category: hit.category,
                maskedText: hit.masked,
                x: obs.x,
                y: obs.y,
                width: obs.width,
                height: obs.height,
                confidence: obs.confidence
            )
        }
    }

    /// 将多帧命中的相邻敏感框做外扩、时空聚类合并为平滑的 `RedactionRegion` 列表。
    public static func mergeDetections(
        _ detections: [PIIDetection],
        sampleIntervalUs: Int64,
        sourceDurationUs: Int64,
        style: RedactionStyle = .mosaic
    ) -> [RedactionRegion] {
        guard !detections.isEmpty, sourceDurationUs > 0 else { return [] }
        let stepUs = max(100_000, sampleIntervalUs)
        let halfStepUs = stepUs / 2
        let mergeGapUs = Int64(Double(stepUs) * 1.6)
        let sorted = detections.sorted { $0.sourceUs < $1.sourceUs }

        struct Cluster {
            var category: String
            var startUs: Int64
            var endUs: Int64
            var minX: Double
            var minY: Double
            var maxX: Double
            var maxY: Double
        }

        var clusters: [Cluster] = []
        for item in sorted {
            let padX = 0.008
            let padY = 0.006
            let x1 = max(0.0, item.x - padX)
            let y1 = max(0.0, item.y - padY)
            let x2 = min(1.0, item.x + item.width + padX)
            let y2 = min(1.0, item.y + item.height + padY)
            guard x2 > x1, y2 > y1 else { continue }

            if let idx = clusters.lastIndex(where: { cluster in
                cluster.category == item.category
                    && item.sourceUs - cluster.endUs <= mergeGapUs
                    && boxesNearOrOverlap(
                        (cluster.minX, cluster.minY, cluster.maxX, cluster.maxY),
                        (x1, y1, x2, y2)
                    )
            }) {
                clusters[idx].endUs = max(clusters[idx].endUs, item.sourceUs)
                clusters[idx].minX = min(clusters[idx].minX, x1)
                clusters[idx].minY = min(clusters[idx].minY, y1)
                clusters[idx].maxX = max(clusters[idx].maxX, x2)
                clusters[idx].maxY = max(clusters[idx].maxY, y2)
            } else {
                clusters.append(Cluster(
                    category: item.category,
                    startUs: item.sourceUs,
                    endUs: item.sourceUs,
                    minX: x1,
                    minY: y1,
                    maxX: x2,
                    maxY: y2
                ))
            }
        }

        return clusters.enumerated().compactMap { index, c in
            let sUs = max(0, c.startUs - halfStepUs)
            let eUs = min(sourceDurationUs, max(sUs + 100_000, c.endUs + halfStepUs))
            guard eUs > sUs else { return nil }
            let region = RedactionRegion(
                id: String(format: "redact_pii_%04d", index + 1),
                sourceStartUs: sUs,
                sourceEndUs: eUs,
                x: c.minX,
                y: c.minY,
                width: min(1.0 - c.minX, c.maxX - c.minX),
                height: min(1.0 - c.minY, c.maxY - c.minY),
                style: style,
                label: "PII: \(c.category)"
            )
            return region.isValid ? region : nil
        }
    }

    private static func isTrivialVersionOrLoopback(_ ip: String) -> Bool {
        ip == "0.0.0.0" || ip == "127.0.0.1" || ip == "1.0.0.0" || ip == "255.255.255.0"
    }

    private static func mask(_ raw: String, category: String) -> String {
        if category == "email", let at = raw.firstIndex(of: "@") {
            let prefix = raw[..<at].prefix(2)
            return "\(prefix)***\(raw[at...])"
        }
        if raw.count <= 6 { return "***" }
        return "\(raw.prefix(4))***\(raw.suffix(2))"
    }

    private static func boxesNearOrOverlap(
        _ a: (Double, Double, Double, Double),
        _ b: (Double, Double, Double, Double)
    ) -> Bool {
        let tol = 0.025
        let overlapX = a.0 - tol <= b.2 && b.0 - tol <= a.2
        let overlapY = a.1 - tol <= b.3 && b.1 - tol <= a.3
        return overlapX && overlapY
    }
}
