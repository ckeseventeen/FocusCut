import Foundation

/// 脚本对齐的 AI 粗剪引擎（P1）：
/// 1. 对照 `ScriptDocument` 自动识别 NG 重录（卡壳前奏 + 完整终稿），生成删词建议；
/// 2. 保护 `PrompterTelemetry.offScriptIntervals` 自由发挥区间，绝不把即兴干货当成废片误删；
/// 3. 利用脚本中的技术术语词表修正语音识别拼写错误；
/// 4. 为云端 LLM 拼接带脚本与自由发挥上下文的增强指令。
public enum ScriptAlignedRoughCut {

    /// 生成基于脚本对齐与遥测保护的结构化粗剪建议。
    public static func analyze(
        transcript: Transcript,
        script: ScriptDocument,
        telemetry: PrompterTelemetry? = nil
    ) -> RoughCutSuggestion {
        guard !transcript.words.isEmpty else {
            return RoughCutSuggestion(actions: [], summary: "逐字稿为空，无脚本对齐建议。")
        }

        let offScriptRanges = (telemetry?.offScriptIntervals ?? []).map(\.timeRange)
        var actions: [RoughCutAction] = []
        var retakeCount = 0
        var termFixCount = 0

        // 1. 技术术语自动纠错（不改动时间戳，仅产出 replaceText）。
        let vocab = script.technicalVocabulary
        if !vocab.isEmpty {
            for (index, word) in transcript.words.enumerated() {
                let raw = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard raw.count >= 2 else { continue }
                let lower = raw.lowercased()
                if let matchedTerm = bestTechnicalTermMatch(for: lower, in: vocab),
                   matchedTerm != raw {
                    actions.append(.replaceText(wordIndex: index, corrected: matchedTerm))
                    termFixCount += 1
                }
            }
        }

        // 2. 检测卡壳 NG 重录：连续出现相同起始短语（2~5 词）且间隔较短，且未落在自由发挥保护区间内。
        let words = transcript.words
        var i = 0
        while i < words.count {
            if normalizeWord(words[i].text).isEmpty || isProtectedOffScript(word: words[i], offScriptRanges: offScriptRanges) {
                i += 1
                continue
            }

            if let retakeEnd = detectFalseStartEnd(
                startingAt: i,
                words: words,
                offScriptRanges: offScriptRanges
            ) {
                actions.append(.cutWordRange(
                    startIndex: i,
                    endIndex: retakeEnd,
                    reason: "脚本对齐：NG 重录前奏"
                ))
                retakeCount += 1
                i = retakeEnd + 1
            } else {
                i += 1
            }
        }

        let summary = "脚本对齐完成：检测到 \(retakeCount) 处 NG 重录、\(termFixCount) 处术语纠错（已保护 \(offScriptRanges.count) 段自由发挥区间）。"
        return RoughCutSuggestion(actions: actions, summary: summary)
    }

    /// 为在线 LLM 生成包含原稿和自由发挥保护声明的增强 Prompt。
    public static func buildAugmentedInstructions(
        script: ScriptDocument,
        telemetry: PrompterTelemetry?,
        baseInstructions: String
    ) -> String {
        var lines: [String] = [baseInstructions]
        if !script.technicalVocabulary.isEmpty {
            let terms = script.technicalVocabulary.prefix(30).joined(separator: ", ")
            lines.append("【专业术语词表（请按此准确拼写修正逐字稿）】：\(terms)")
        }
        if let intervals = telemetry?.offScriptIntervals, !intervals.isEmpty {
            let formatted = intervals.map { "\($0.startUs)...\($0.endUs)us" }.joined(separator: "; ")
            lines.append("【自由发挥保护区间（仅可清理明显口癖与长停顿，禁止当成偏离原稿的废片整段删除）】：\(formatted)")
        }
        let previewScript = script.sentences.prefix(40).map(\.text).joined(separator: "\n")
        if !previewScript.isEmpty {
            lines.append("【录制原稿参考】：\n\(previewScript)")
        }
        return lines.joined(separator: "\n\n")
    }

    // MARK: - 内部算法

    private static func bestTechnicalTermMatch(for normalizedWord: String, in vocab: [String]) -> String? {
        var best: (term: String, distance: Int)?
        for term in vocab {
            let normTerm = term.lowercased()
            if normTerm == normalizedWord {
                return term
            }
            // 短词（< 6 字符）仅做大小写精确归一化，避免误改 list/last、test/text 等常用词。
            guard normTerm.count >= 6 && normalizedWord.count >= 6 else { continue }
            let maxDist = normTerm.count >= 8 ? 2 : 1
            guard abs(normTerm.count - normalizedWord.count) <= maxDist else { continue }
            let dist = PrompterAlignmentEngine.levenshtein(normalizedWord, normTerm)
            if dist <= maxDist {
                if best == nil || dist < best!.distance {
                    best = (term, dist)
                }
            }
        }
        return best?.term
    }

    private static func isProtectedOffScript(word: Word, offScriptRanges: [TimeRange]) -> Bool {
        let midUs = word.startUs + (word.endUs - word.startUs) / 2
        return offScriptRanges.contains { $0.contains(midUs) }
    }

    /// 在 `start` 往后最多 14 个词内通过「字符滑动窗口」查找重复开头（支持中英文不同切词粒度，重录间隔 ≤ 8 秒），
    /// 若命中且未触及自由发挥保护区间，则返回前奏废片的结束下标。
    private static func detectFalseStartEnd(
        startingAt start: Int,
        words: [Word],
        offScriptRanges: [TimeRange]
    ) -> Int? {
        guard start + 1 < words.count else { return nil }
        guard let (prefix, prefixLastWord) = buildPrefixWindow(from: start, in: words, minChars: 4, maxWords: 3) else {
            return nil
        }

        let firstCandidate = prefixLastWord + 1
        let searchLimit = min(words.count - 1, start + 14)
        guard firstCandidate <= searchLimit else { return nil }

        for nextStart in firstCandidate...searchLimit {
            guard words[nextStart].startUs - words[start].startUs <= 8_000_000 else { break }
            guard let (candidateRaw, _) = buildPrefixWindow(
                from: nextStart,
                in: words,
                minChars: prefix.count,
                maxWords: 4
            ) else {
                continue
            }
            let candidatePrefix = String(candidateRaw.prefix(prefix.count))
            let maxDistance = prefix.count >= 6 ? 1 : 0
            let isMatch = candidatePrefix == prefix
                || (maxDistance > 0 && PrompterAlignmentEngine.levenshtein(prefix, candidatePrefix) <= maxDistance)
            if isMatch {
                let candidateEnd = nextStart - 1
                let touchesOffScript = (start...candidateEnd).contains {
                    isProtectedOffScript(word: words[$0], offScriptRanges: offScriptRanges)
                }
                if !touchesOffScript {
                    return candidateEnd
                }
            }
        }
        return nil
    }

    private static func buildPrefixWindow(
        from start: Int,
        in words: [Word],
        minChars: Int,
        maxWords: Int
    ) -> (text: String, lastWordIndex: Int)? {
        var buffer = ""
        var lastIdx = start
        let upper = min(words.count - 1, start + maxWords - 1)
        for idx in start...upper {
            let token = normalizeWord(words[idx].text)
            if token.isEmpty { continue }
            buffer += token
            lastIdx = idx
            if buffer.count >= minChars {
                return (buffer, lastIdx)
            }
        }
        return nil
    }

    private static func normalizeWord(_ text: String) -> String {
        text.lowercased()
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
    }
}
