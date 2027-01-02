import Foundation

/// 逐字稿按段落预归组的只读桶（消除渲染期 `O(S * W)` 全量扫描）。
struct SegmentWordBucket: Equatable, Identifiable {
    let segment: Segment
    let wordIndices: [Int]

    var id: String { segment.id }
}

extension EditorModel {

    func rebuildAllDerivedCaches() {
        rebuildSortedZooms()
        rebuildTranscriptBuckets()
        refreshPlayheadIndices()
    }

    func rebuildSortedZooms() {
        let zooms = timeline.zooms
        var isAlreadySorted = true
        if zooms.count > 1 {
            for idx in 1..<zooms.count where zooms[idx].sourceStartUs < zooms[idx - 1].sourceStartUs {
                isAlreadySorted = false
                break
            }
        }
        sortedZooms = isAlreadySorted ? zooms : zooms.sorted { $0.sourceStartUs < $1.sourceStartUs }
    }

    func rebuildTranscriptBuckets() {
        let words = transcript.words
        let segments = timeline.segments
        var sortedByStart = true
        if words.count > 1 {
            for idx in 1..<words.count where words[idx].startUs < words[idx - 1].startUs {
                sortedByStart = false
                break
            }
        }
        areWordsSortedByStart = sortedByStart

        var mapping = [Int?](repeating: nil, count: words.count)
        var bucketLists = [[Int]](repeating: [], count: segments.count)
        var orphans: [Int] = []

        if !segments.isEmpty {
            let maxSource = project.sourceDurationUs
            for (wordIdx, word) in words.enumerated() {
                let wordStart = max(0, word.startUs)
                let wordEnd = max(wordStart, word.endUs)
                let rawMid = wordStart + (wordEnd - wordStart) / 2
                let clampedMid = maxSource > 0 ? min(maxSource - 1, rawMid) : rawMid
                if let segIdx = TimelineSegmentBuilder.segmentIndex(atSourceUs: clampedMid, in: segments) {
                    mapping[wordIdx] = segIdx
                    bucketLists[segIdx].append(wordIdx)
                } else {
                    orphans.append(wordIdx)
                }
            }
        } else {
            orphans = Array(words.indices)
        }

        wordSegmentIndices = mapping
        orphanedWordIndices = orphans
        transcriptSegmentBuckets = segments.enumerated().map { idx, seg in
            SegmentWordBucket(segment: seg, wordIndices: bucketLists[idx])
        }
    }

    func refreshPlayheadIndices() {
        let nextSegmentID = TimelineSegmentBuilder.segment(atSourceUs: storedPlayheadUs, in: timeline.segments)?.id
        if activeSegmentID != nextSegmentID {
            activeSegmentID = nextSegmentID
        }
        let nextWordIdx = findActiveWordIndex(atUs: storedPlayheadUs)
        if activeWordIndex != nextWordIdx {
            activeWordIndex = nextWordIdx
        }
    }

    private func findActiveWordIndex(atUs us: Int64) -> Int? {
        let words = transcript.words
        guard !words.isEmpty else { return nil }
        guard areWordsSortedByStart else {
            return words.firstIndex { $0.range.contains(us) }
        }

        var low = 0
        var high = words.count - 1
        var candidate = -1
        while low <= high {
            let mid = low + (high - low) / 2
            if words[mid].startUs <= us {
                candidate = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        if candidate >= 0 && words[candidate].range.contains(us) {
            return candidate
        }
        // 兼容相邻词时间戳轻微重叠的情况
        if candidate >= 1 {
            for back in stride(from: candidate - 1, through: max(0, candidate - 2), by: -1) {
                if words[back].range.contains(us) { return back }
            }
        }
        return nil
    }
}
