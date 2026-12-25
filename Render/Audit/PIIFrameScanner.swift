import Foundation
import AVFoundation
import CoreGraphics
import Vision
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 基于源画面 Vision OCR 的隐私敏感信息扫描器，直接输出源坐标系 `RedactionRegion` 与双指纹 `EditProposal`。
public enum PIIFrameScanner {

    public static func scan(
        package: ProjectPackage,
        fromUs: Int64 = 0,
        toUs: Int64? = nil,
        everyUs: Int64 = 5_000_000,
        maxSamples: Int = 40,
        style: RedactionStyle = .mosaic
    ) async throws -> PIIScanReport {
        let project = try package.loadProject()
        let context = try ProjectContextExporter.export(package: package)
        let startUs = max(0, min(fromUs, max(0, project.sourceDurationUs - 1)))
        let endUs = min(project.sourceDurationUs, toUs ?? project.sourceDurationUs)
        let effectiveEndUs = max(startUs, endUs)
        let spanUs = max(0, effectiveEndUs - startUs)
        let baseStep = max(500_000, everyUs)
        let clampedLimit = max(1, maxSamples)
        let stepUs = max(baseStep, spanUs / Int64(clampedLimit))

        var sampleTimes: [Int64] = []
        var cursor = startUs
        while cursor <= effectiveEndUs && sampleTimes.count < clampedLimit {
            sampleTimes.append(cursor)
            if spanUs == 0 { break }
            cursor += stepUs
        }
        if sampleTimes.isEmpty { sampleTimes = [startUs] }

        let primaryTrack = project.tracks.first(where: { $0.type == .macScreen })
            ?? project.tracks.first(where: { $0.type == .iosScreen })

        var allDetections: [PIIDetection] = []
        var scannedFrames = 0

        var effectiveSampleStepUs = stepUs
        if let track = primaryTrack {
            if MediaTrackImageLoader.isImageTrack(track),
               let cgImage = MediaTrackImageLoader.loadCGImage(relativePath: track.file, in: package) {
                let observations = try recognizeObservations(in: cgImage)
                scannedFrames = 1
                let span = max(stepUs, effectiveEndUs - startUs)
                effectiveSampleStepUs = span * 2
                allDetections.append(contentsOf: PIIScanner.scanObservations(observations, atSourceUs: startUs + span / 2))
            } else if MediaTrackImageLoader.isVideoTrack(track) {
                let url = package.trackURL(track)
                if FileManager.default.fileExists(atPath: url.path) {
                    let asset = AVURLAsset(url: url)
                    let generator = AVAssetImageGenerator(asset: asset)
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 2560, height: 1440)
                    for tUs in sampleTimes {
                        let mediaUs = max(0, tUs - track.startOffsetUs)
                        let time = CMTime(value: mediaUs, timescale: 1_000_000)
                        guard let cgImage = (try? await generator.image(at: time))?.image else { continue }
                        scannedFrames += 1
                        let observations = try recognizeObservations(in: cgImage)
                        allDetections.append(contentsOf: PIIScanner.scanObservations(observations, atSourceUs: tUs))
                    }
                }
            }
        }

        let redactions = PIIScanner.mergeDetections(
            allDetections,
            sampleIntervalUs: effectiveSampleStepUs,
            sourceDurationUs: project.sourceDurationUs,
            style: style
        )

        let proposal: EditProposal? = redactions.isEmpty
            ? nil
            : EditProposal(
                projectFingerprint: context.projectFingerprint,
                contextFingerprint: context.contextFingerprint,
                summary: "自动隐私扫描发现 \(redactions.count) 处敏感信息打码区间",
                cuts: [],
                replacements: [],
                zooms: nil,
                redactions: redactions
            )

        return PIIScanReport(
            scannedFrames: scannedFrames,
            sampleIntervalUs: stepUs,
            detections: allDetections,
            redactions: redactions,
            proposal: proposal
        )
    }

    private static func recognizeObservations(in image: CGImage) throws -> [PIITextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.0
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let box = obs.boundingBox
            return PIITextObservation(
                text: top.string,
                x: Double(box.origin.x),
                y: Double(1.0 - box.origin.y - box.size.height),
                width: Double(box.size.width),
                height: Double(box.size.height),
                confidence: top.confidence
            )
        }
    }
}
