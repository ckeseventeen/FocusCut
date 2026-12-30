import Foundation

/// FCPXML 1.10 工程时间线导出器（B5：无缝衔接 Final Cut Pro / DaVinci Resolve）。
public enum FCPXMLExporter {

    /// 生成完整的 FCPXML 文档字符串，供精修或交接给专业非编软件。
    public static func export(
        project: Project,
        timeline: Timeline,
        projectRootURL: URL,
        eventName: String = "FocusCut"
    ) -> String {
        let fps = max(1, project.canvas.fps)
        let frameDuration = "1/\(fps)s"
        let sourceDurationStr = fcpxmlTime(us: project.sourceDurationUs, fps: fps)

        let primaryVideoTrack = project.tracks.first { $0.type == .macScreen }
            ?? project.tracks.first { $0.type == .iosScreen }
            ?? project.tracks.first { $0.type == .camera }
        let audioTrack = project.tracks.first { $0.type == .microphone }

        let primaryTrack = primaryVideoTrack ?? audioTrack
        let primaryPath = primaryTrack.map { projectRootURL.appendingPathComponent($0.file).absoluteString }
            ?? projectRootURL.absoluteString
        let hasVideo = primaryVideoTrack != nil
        let separateAudioTrack: Track? = (primaryVideoTrack != nil && audioTrack != nil && audioTrack?.file != primaryVideoTrack?.file)
            ? audioTrack
            : nil
        let primaryHasAudio = primaryTrack.map { $0.type == .microphone || $0.file.lowercased().hasSuffix(".wav") } ?? false

        let keepSegments = timeline.segments.filter { $0.status == .keep && $0.range.isOrdered }

        // 预先按帧精确累积 spine 偏移与总时长，避免独立向下取整产生空洞或 0 帧片段。
        struct ClipPlan {
            let segment: Segment
            let offsetFrames: Int64
            let startFrames: Int64
            let durationFrames: Int64
        }
        var clipPlans: [ClipPlan] = []
        var cursorFrames: Int64 = 0
        for segment in keepSegments {
            let startFrames = frameCountRounded(us: segment.sourceStartUs, fps: fps)
            let durationFrames = max(1, frameCountRounded(us: segment.range.durationUs, fps: fps))
            clipPlans.append(ClipPlan(
                segment: segment,
                offsetFrames: cursorFrames,
                startFrames: startFrames,
                durationFrames: durationFrames
            ))
            cursorFrames += durationFrames
        }
        let totalDurationStr = formatFrames(cursorFrames, fps: fps)

        var lines: [String] = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<!DOCTYPE fcpxml>",
            "<fcpxml version=\"1.10\">",
            "  <resources>",
            "    <format id=\"r1\" name=\"FFVideoFormat\(project.canvas.height)p\(fps)\" frameDuration=\"\(frameDuration)\" width=\"\(project.canvas.width)\" height=\"\(project.canvas.height)\" colorSpace=\"1-1-1 (Rec. 709)\"/>",
            "    <asset id=\"r2\" name=\"\(escapeXML(projectRootURL.lastPathComponent))\" start=\"0s\" duration=\"\(sourceDurationStr)\" hasVideo=\"\(hasVideo ? 1 : 0)\" hasAudio=\"\(primaryHasAudio ? 1 : 0)\" format=\"r1\">",
            "      <media-rep kind=\"original-media\" src=\"\(escapeXML(primaryPath))\"/>",
            "    </asset>"
        ]

        if let separateAudioTrack {
            let audioPath = projectRootURL.appendingPathComponent(separateAudioTrack.file).absoluteString
            lines.append(contentsOf: [
                "    <asset id=\"r3\" name=\"\(escapeXML(separateAudioTrack.id))\" start=\"0s\" duration=\"\(sourceDurationStr)\" hasVideo=\"0\" hasAudio=\"1\" audioSources=\"1\" audioChannels=\"1\" audioRate=\"\(AppConstants.defaultAudioSampleRate)\">",
                "      <media-rep kind=\"original-media\" src=\"\(escapeXML(audioPath))\"/>",
                "    </asset>"
            ])
        }

        lines.append(contentsOf: [
            "  </resources>",
            "  <library>",
            "    <event name=\"\(escapeXML(eventName))\">",
            "      <project name=\"\(escapeXML(projectRootURL.deletingPathExtension().lastPathComponent))\">",
            "        <sequence format=\"r1\" duration=\"\(totalDurationStr)\" tcStart=\"0s\" tcFormat=\"NDF\">",
            "          <spine>"
        ])

        for plan in clipPlans {
            let segment = plan.segment
            let offsetStr = formatFrames(plan.offsetFrames, fps: fps)
            let startStr = formatFrames(plan.startFrames, fps: fps)
            let durStr = formatFrames(plan.durationFrames, fps: fps)
            let clipName = escapeXML(segment.reason ?? segment.id)
            let nestedZooms = timeline.zooms.filter { segment.range.contains($0.range) }

            if nestedZooms.isEmpty && separateAudioTrack == nil {
                lines.append(
                    "            <asset-clip ref=\"r2\" offset=\"\(offsetStr)\" name=\"\(clipName)\" start=\"\(startStr)\" duration=\"\(durStr)\" format=\"r1\"/>"
                )
            } else {
                lines.append(
                    "            <asset-clip ref=\"r2\" offset=\"\(offsetStr)\" name=\"\(clipName)\" start=\"\(startStr)\" duration=\"\(durStr)\" format=\"r1\">"
                )
                if let separateAudioTrack {
                    let audioStartUs = max(0, segment.sourceStartUs - separateAudioTrack.startOffsetUs)
                    let audioStartStr = fcpxmlTime(us: audioStartUs, fps: fps)
                    lines.append(
                        "              <asset-clip ref=\"r3\" lane=\"-1\" offset=\"\(startStr)\" name=\"\(escapeXML(separateAudioTrack.id))\" start=\"\(audioStartStr)\" duration=\"\(durStr)\"/>"
                    )
                }
                for zoom in nestedZooms {
                    let markerStart = fcpxmlTime(us: zoom.sourceStartUs, fps: fps)
                    let markerDur = formatFrames(max(1, frameCountRounded(us: zoom.range.durationUs, fps: fps)), fps: fps)
                    let markerLabel = String(format: "Zoom %.1fx (%.2f, %.2f)", zoom.scale, zoom.targetPoint.x, zoom.targetPoint.y)
                    lines.append(
                        "              <marker start=\"\(markerStart)\" duration=\"\(markerDur)\" value=\"\(escapeXML(markerLabel))\"/>"
                    )
                }
                lines.append("            </asset-clip>")
            }
        }

        lines.append(contentsOf: [
            "          </spine>",
            "        </sequence>",
            "      </project>",
            "    </event>",
            "  </library>",
            "</fcpxml>"
        ])

        return lines.joined(separator: "\n") + "\n"
    }

    /// 把微秒精确换算为帧对齐的有理数时间字符串（如 `180/60s`），避免浮点误差（D2）。
    static func fcpxmlTime(us: Int64, fps: Int) -> String {
        formatFrames(frameCountRounded(us: us, fps: fps), fps: fps)
    }

    private static func frameCountRounded(us: Int64, fps: Int) -> Int64 {
        guard us > 0 else { return 0 }
        return (us * Int64(fps) + 500_000) / 1_000_000
    }

    private static func formatFrames(_ frames: Int64, fps: Int) -> String {
        guard frames > 0 else { return "0s" }
        return "\(frames)/\(fps)s"
    }

    private static func escapeXML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
