import Foundation

/// 单个演示步骤的实际执行与旁白时间记录（微秒 `Int64`）。
public struct DemoStepTiming: Codable, Equatable, Sendable {
    public let stepIndex: Int
    public let chapter: String?
    public let narrate: String?
    public let startUs: Int64
    public let audioDurationUs: Int64
    public let endUs: Int64

    public init(
        stepIndex: Int,
        chapter: String?,
        narrate: String?,
        startUs: Int64,
        audioDurationUs: Int64,
        endUs: Int64
    ) {
        self.stepIndex = stepIndex
        self.chapter = chapter
        self.narrate = narrate
        self.startUs = startUs
        self.audioDurationUs = audioDurationUs
        self.endUs = endUs
    }
}

/// AI 自动演示时间轴与音画事件构建器（纯逻辑，零系统框架依赖）。
public enum DemoTimelineBuilder {

    /// 按各步实际录制起点将分步配音 WAV 精准拼装为单条 48kHz 24-bit 单声道 PCM 音轨。
    public static func assembleNarrationTrack(
        clips: [(startUs: Int64, wave: PCMWaveFile)],
        totalDurationUs: Int64,
        sampleRate: Int = AppConstants.defaultAudioSampleRate
    ) -> PCMWaveFile {
        let maxClipEndUs = clips.reduce(Int64(0)) { acc, clip in
            max(acc, clip.startUs + clip.wave.durationUs)
        }
        let durationUs = max(100_000, max(totalDurationUs, maxClipEndUs))
        let totalFrames = max(1, Int((durationUs * Int64(sampleRate)) / 1_000_000))
        var mix = [Double](repeating: 0.0, count: totalFrames)

        for (startUs, wave) in clips {
            guard wave.frameCount > 0 else { continue }
            let startFrame = max(0, Int((max(0, startUs) * Int64(sampleRate)) / 1_000_000))
            let ratio = Double(wave.sampleRate) / Double(sampleRate)
            let outFrames = max(1, Int((Double(wave.frameCount) / ratio).rounded()))
            let channels = max(1, wave.channels)

            for i in 0..<outFrames {
                let destIdx = startFrame + i
                guard destIdx < totalFrames else { break }
                let srcPos = Double(i) * ratio
                let srcIdx = min(wave.frameCount - 1, max(0, Int(srcPos)))
                var monoSum = 0.0
                for ch in 0..<channels {
                    monoSum += Double(wave.samples[srcIdx * channels + ch])
                }
                mix[destIdx] += monoSum / Double(channels)
            }
        }

        let maxSample = 8_388_607.0
        let minSample = -8_388_608.0
        let samples: [Int32] = mix.map { val in
            Int32(max(minSample, min(maxSample, val.rounded())))
        }
        return PCMWaveFile(sampleRate: sampleRate, channels: 1, bitsPerSample: 24, samples: samples)
    }

    /// 根据各步精确旁白起止时长生成零错字、字/词级时间轴 `Transcript`。
    public static func buildTranscript(
        timings: [DemoStepTiming],
        language: String = "zh-CN",
        model: String = "demo_script_tts"
    ) -> Transcript {
        var words: [Word] = []
        var silences: [Silence] = []
        var prevSpeechEndUs: Int64 = 0

        for timing in timings.sorted(by: { $0.startUs < $1.startUs }) {
            let text = (timing.narrate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, timing.audioDurationUs > 0 else { continue }

            if timing.startUs - prevSpeechEndUs >= AppConstants.silenceMinDurationUs {
                silences.append(Silence(startUs: prevSpeechEndUs, endUs: timing.startUs))
            }

            let tokens = tokenizeForSubtitles(text)
            guard !tokens.isEmpty else { continue }
            let weights = tokens.map { max(1, $0.count) }
            let totalWeight = max(1, weights.reduce(0, +))

            var cursorUs = timing.startUs
            let speechEndUs = timing.startUs + timing.audioDurationUs
            for (idx, token) in tokens.enumerated() {
                let wEndUs: Int64
                if idx == tokens.count - 1 {
                    wEndUs = max(cursorUs + 10_000, speechEndUs)
                } else {
                    let frac = Int64(weights[idx]) * timing.audioDurationUs / Int64(totalWeight)
                    wEndUs = min(speechEndUs, max(cursorUs + 10_000, cursorUs + frac))
                }
                words.append(Word(text: token, startUs: cursorUs, endUs: wEndUs, confidence: 1.0))
                cursorUs = wEndUs
            }
            prevSpeechEndUs = max(prevSpeechEndUs, speechEndUs)
        }

        return Transcript(language: language, model: model, words: words, silences: silences)
    }

    /// 从步骤时间记录提取章节标记，直接驱动 `ChapterGenerator` 与原生顶部章节进度条。
    public static func buildTelemetry(timings: [DemoStepTiming]) -> PrompterTelemetry {
        var markers: [PrompterChapterMarker] = []
        for timing in timings.sorted(by: { $0.startUs < $1.startUs }) {
            guard let raw = timing.chapter?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { continue }
            markers.append(PrompterChapterMarker(title: raw, timeUs: timing.startUs))
        }
        return PrompterTelemetry(chapterMarkers: markers)
    }

    /// 生成三次缓动平滑鼠标移动轨迹事件，消除瞬移感并精确供 `CursorSmoother` 渲染。
    public static func smoothPointerEvents(
        from start: (x: Double, y: Double),
        to end: (x: Double, y: Double),
        startUs: Int64,
        durationUs: Int64,
        steps: Int = 24
    ) -> [MouseEvent] {
        let clampedSteps = max(2, steps)
        let dur = max(16_000, durationUs)
        var result: [MouseEvent] = []
        result.reserveCapacity(clampedSteps + 1)
        for i in 0...clampedSteps {
            let t = Double(i) / Double(clampedSteps)
            // 三次缓入缓出（smoothstep / cubic ease-in-out）
            let eased = t < 0.5 ? 4.0 * t * t * t : 1.0 - pow(-2.0 * t + 2.0, 3.0) / 2.0
            let x = max(0.0, min(1.0, start.x + (end.x - start.x) * eased))
            let y = max(0.0, min(1.0, start.y + (end.y - start.y) * eased))
            let tUs = startUs + Int64((Double(dur) * t).rounded())
            result.append(MouseEvent(tUs: tUs, type: .move, x: x, y: y))
        }
        return result
    }

    /// 把中英文混合旁白切分为适合字幕折行和删词的细粒度词列表。
    private static func tokenizeForSubtitles(_ text: String) -> [String] {
        var tokens: [String] = []
        var latinBuffer = ""

        func flushLatin() {
            if !latinBuffer.isEmpty {
                tokens.append(latinBuffer)
                latinBuffer = ""
            }
        }

        for ch in text {
            if ch.isWhitespace {
                flushLatin()
                continue
            }
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ".") {
                latinBuffer.append(ch)
            } else {
                flushLatin()
                tokens.append(String(ch))
            }
        }
        flushLatin()
        return tokens
    }
}
