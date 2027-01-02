import SwiftUI
import AppKit

/// 逐字稿词块流式容器：支持单点定位、Shift 连选、横向/跨行拖拽划选与右键单字修订。
struct TranscriptWordFlow: View {

    @Environment(\.designTokens) private var tokens
    let spaceID: String
    let model: EditorModel
    let wordIndices: [Int]
    let activeWordIndex: Int?
    let searchQuery: String
    let onFocusTranscript: () -> Void
    let onBeginRename: (Int) -> Void

    @State private var wordFrames: [Int: CGRect] = [:]

    var body: some View {
        FlowLayout(spacing: 3, lineSpacing: 5) {
            ForEach(wordIndices, id: \.self) { index in
                TranscriptWordChip(
                    index: index,
                    word: model.words[index],
                    isCut: model.isWordCut(index),
                    isSelected: model.isWordSelected(index),
                    atPlayhead: activeWordIndex == index,
                    isSearchMatch: !searchQuery.isEmpty && model.words[index].text.localizedCaseInsensitiveContains(searchQuery),
                    onTap: {
                        onFocusTranscript()
                        let extend = NSEvent.modifierFlags.contains(.shift)
                        if model.isWordCut(index),
                           let segmentIndex = model.segmentIndex(containingWordAt: index) {
                            model.restore(segmentID: model.timeline.segments[segmentIndex].id)
                        } else {
                            model.select(wordAt: index, extend: extend)
                        }
                    },
                    onBeginRename: { onBeginRename(index) },
                    onCutSelection: {
                        if !model.isWordSelected(index) {
                            model.select(wordAt: index, extend: false)
                        }
                        model.cutSelection()
                    },
                    onRestoreSegment: {
                        if let segmentIndex = model.segmentIndex(containingWordAt: index) {
                            model.restore(segmentID: model.timeline.segments[segmentIndex].id)
                        }
                    }
                )
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: WordBoundsPreferenceKey.self,
                            value: [index: proxy.frame(in: .named(spaceID))]
                        )
                    }
                )
            }
        }
        .coordinateSpace(name: spaceID)
        .onPreferenceChange(WordBoundsPreferenceKey.self) { updated in
            wordFrames = updated
        }
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named(spaceID))
                .onChanged { value in
                    onFocusTranscript()
                    guard let startIdx = closestWordIndex(at: value.startLocation),
                          let endIdx = closestWordIndex(at: value.location) else {
                        return
                    }
                    model.selectWordRange(from: startIdx, to: endIdx)
                }
        )
    }

    private func closestWordIndex(at point: CGPoint) -> Int? {
        if let hit = wordFrames.first(where: { $0.value.insetBy(dx: -2, dy: -2).contains(point) }) {
            return hit.key
        }
        let sameRow = wordFrames.filter { abs(point.y - $0.value.midY) <= ($0.value.height * 0.65) }
        let candidates = sameRow.isEmpty ? Array(wordFrames) : Array(sameRow)
        return candidates.min { lhs, rhs in
            let d1 = hypot(lhs.value.midX - point.x, lhs.value.midY - point.y)
            let d2 = hypot(rhs.value.midX - point.x, rhs.value.midY - point.y)
            return d1 < d2
        }?.key
    }
}

struct TranscriptSegmentCardView: View {

    @Environment(\.designTokens) private var tokens
    @Environment(\.isOffscreenShot) private var isOffscreenShot
    let segment: Segment
    let wordIndices: [Int]
    let model: EditorModel
    let query: String
    let onFocusTranscript: () -> Void
    let onBeginRename: (Int) -> Void

    var body: some View {
        let isCut = segment.status == .cut
        let isActive = model.activeSegmentID == segment.id
        let activeWordIdx = isActive ? model.activeWordIndex : nil

        VStack(alignment: .leading, spacing: tokens.spacing.xs) {
            HStack(spacing: 6) {
                Button(Timecode.string(us: segment.sourceStartUs)) {
                    model.playheadUs = segment.sourceStartUs
                }
                .font(.caption.monospacedDigit())
                .buttonStyle(.plain)
                .foregroundStyle(isCut ? Color.secondary : Color.accentColor)

                if let reason = segment.reason, !reason.isEmpty {
                    Text(reason)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(isCut ? tokens.palette.textWeak : tokens.palette.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if isCut {
                    Button("恢复", systemImage: "arrow.uturn.backward") {
                        model.restore(segmentID: segment.id)
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else if let layout = segment.layout {
                    Button(layout == .iosShowcase ? "iOS" : "Mac", systemImage: layout == .iosShowcase ? "iphone" : "macbook") {
                        model.toggleLayout(segmentID: segment.id)
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("切换该段画面布局")
                }
            }

            if !wordIndices.isEmpty {
                TranscriptWordFlow(
                    spaceID: "seg-\(segment.id)",
                    model: model,
                    wordIndices: wordIndices,
                    activeWordIndex: activeWordIdx,
                    searchQuery: query,
                    onFocusTranscript: onFocusTranscript,
                    onBeginRename: onBeginRename
                )
            }
        }
        .modifier(SegmentGroupStyle(isCut: isCut, isActive: isActive, isOffscreenShot: isOffscreenShot))
    }
}

struct TranscriptOrphanFlowCardView: View {

    let wordIndices: [Int]
    let model: EditorModel
    let query: String
    let onFocusTranscript: () -> Void
    let onBeginRename: (Int) -> Void

    var body: some View {
        let activeWordIdx = model.activeSegmentID == nil ? model.activeWordIndex : nil
        GroupBox {
            TranscriptWordFlow(
                spaceID: "orphan-flow",
                model: model,
                wordIndices: wordIndices,
                activeWordIndex: activeWordIdx,
                searchQuery: query,
                onFocusTranscript: onFocusTranscript,
                onBeginRename: onBeginRename
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TranscriptWordChip: View {

    @Environment(\.designTokens) private var tokens
    let index: Int
    let word: Word
    let isCut: Bool
    let isSelected: Bool
    let atPlayhead: Bool
    let isSearchMatch: Bool
    let onTap: () -> Void
    let onBeginRename: () -> Void
    let onCutSelection: () -> Void
    let onRestoreSegment: () -> Void

    var body: some View {
        Button(action: onTap) {
            Text(word.text)
                .font(.system(size: tokens.type.body, weight: isSelected || atPlayhead ? .semibold : .regular))
                .foregroundStyle(wordColor)
                .strikethrough(isCut, color: tokens.palette.textWeak)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(backgroundColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(borderColor, lineWidth: 1)
                )
                .overlay(alignment: .bottom) {
                    if atPlayhead {
                        Capsule()
                            .fill(tokens.palette.accent)
                            .frame(height: 2)
                            .padding(.horizontal, 2)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(word.text)，\(isCut ? "已剪除" : "保留")，\(Timecode.string(us: word.startUs))")
        .accessibilityHint("单击定位和选择；按住 Shift 或拖拽划选")
        .help("单击定位；拖拽或 Shift 单击连选；右键改字或剪除")
        .animation(.easeOut(duration: 0.16), value: isCut)
        .contextMenu {
            Button("修改文字…", action: onBeginRename)
            Divider()
            if isCut {
                Button("恢复该段", action: onRestoreSegment)
            } else {
                Button("剪除选中文字", role: .destructive, action: onCutSelection)
            }
        }
    }

    private var wordColor: Color {
        isCut ? tokens.palette.textWeak : (isSelected ? tokens.palette.accent : tokens.palette.textPrimary)
    }

    private var backgroundColor: Color {
        if isSelected { return tokens.palette.accentGlow }
        if isSearchMatch { return tokens.palette.warning.opacity(0.22) }
        return .clear
    }

    private var borderColor: Color {
        if isSelected { return tokens.palette.accent.opacity(0.6) }
        if isSearchMatch { return tokens.palette.warning.opacity(0.75) }
        return .clear
    }
}

private struct WordBoundsPreferenceKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]

    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct SegmentGroupStyle: ViewModifier {

    @Environment(\.designTokens) private var tokens
    let isCut: Bool
    let isActive: Bool
    let isOffscreenShot: Bool

    func body(content: Content) -> some View {
        if isOffscreenShot {
            content
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tokens.palette.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                        .stroke(
                            isActive && !isCut ? tokens.palette.accent.opacity(0.6) : tokens.palette.border,
                            lineWidth: isActive && !isCut ? 1.25 : 0.75
                        )
                )
                .opacity(isCut ? 0.6 : 1)
        } else {
            GroupBox { content.padding(8) }
                .opacity(isCut ? 0.65 : 1)
                .overlay(alignment: .leading) {
                    if isActive && !isCut {
                        Rectangle()
                            .fill(tokens.palette.accent)
                            .frame(width: 2)
                            .padding(.vertical, 4)
                    }
                }
        }
    }
}
