import Foundation
import CoreGraphics
import ApplicationServices
import os
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 全局鼠标轨迹、点击、快捷键叠加及全局控制热键捕获器（CGEventTap + 60Hz 定时兜底）。
///
/// 满足 D6（append-only JSONL 实时追加）与 D12（不带任何并发压制注解）。
public final class MouseKeyEventTap: Sendable {

    private static let logger = Logger(subsystem: "local.focuscut.capture", category: "MouseKeyEventTap")

    private struct MutableState: Sendable {
        var sessionStartHostUs: Int64
        var pausedStartedHostUs: Int64?
        var accumulatedPauseUs: Int64 = 0
        var isPaused: Bool = false
        var isStopped: Bool = false
        var lastMoveUs: Int64 = -100_000
        var lastPoint: CGPoint
        var writeError: String?
    }

    private let state: OSAllocatedUnfairLock<MutableState>
    private let captureRect: CGRect
    private let recordKeystrokes: Bool
    private let eventContinuation: AsyncStream<MouseEvent>.Continuation
    private let writerTask: Task<Void, Never>
    private let onStopShortcut: @Sendable () -> Void

    public init(
        outputURL: URL,
        sessionStartHostUs: Int64,
        captureRect: CGRect,
        recordKeystrokes: Bool,
        onStopShortcut: @escaping @Sendable () -> Void
    ) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: outputURL.path) {
            try manager.removeItem(at: outputURL)
        }
        try manager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        manager.createFile(atPath: outputURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: outputURL)

        let initialPoint = CGPoint(x: captureRect.midX, y: captureRect.midY)
        let lockedState = OSAllocatedUnfairLock(
            initialState: MutableState(sessionStartHostUs: sessionStartHostUs, lastPoint: initialPoint)
        )
        self.state = lockedState
        self.captureRect = captureRect
        self.recordKeystrokes = recordKeystrokes
        self.onStopShortcut = onStopShortcut

        var cont: AsyncStream<MouseEvent>.Continuation!
        let stream = AsyncStream<MouseEvent> { cont = $0 }
        self.eventContinuation = cont

        // 单个异步消费任务顺序负责 append-only JSONL 写入，记录并保留首个磁盘错误。
        self.writerTask = Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            for await event in stream {
                do {
                    let data = try encoder.encode(event)
                    var lineData = data
                    lineData.append(0x0A)
                    try handle.write(contentsOf: lineData)
                } catch {
                    let msg = error.localizedDescription
                    lockedState.withLock { st in
                        if st.writeError == nil { st.writeError = msg }
                    }
                    MouseKeyEventTap.logger.error("mouse_events.jsonl 写入失败：\(msg, privacy: .public)")
                }
            }
            do {
                try handle.synchronize()
                try handle.close()
            } catch {
                let msg = error.localizedDescription
                lockedState.withLock { st in
                    if st.writeError == nil { st.writeError = msg }
                }
                MouseKeyEventTap.logger.error("mouse_events.jsonl 关闭失败：\(msg, privacy: .public)")
            }
        }
    }

    /// 在后台 RunLoop 线程启动 CGEventTap 与 60Hz 定时兜底（不依赖辅助功能也能至少靠兜底拿到位置）。
    public func start() -> Bool {
        guard AXIsProcessTrusted() else {
            startPollingFallbackOnly()
            return false
        }

        let thread = Thread { [weak self] in
            self?.runEventTapLoop()
        }
        thread.name = "local.focuscut.mousetap"
        thread.start()
        return true
    }

    public func pause() {
        let now = CaptureClock.hostNowUs()
        state.withLock { st in
            guard !st.isPaused, !st.isStopped else { return }
            st.isPaused = true
            st.pausedStartedHostUs = now
        }
    }

    public func resume() {
        let now = CaptureClock.hostNowUs()
        state.withLock { st in
            guard st.isPaused, !st.isStopped else { return }
            if let started = st.pausedStartedHostUs {
                st.accumulatedPauseUs += max(0, now - started)
            }
            st.pausedStartedHostUs = nil
            st.isPaused = false
        }
    }

    public func stop() async {
        state.withLock { $0.isStopped = true }
        eventContinuation.finish()
        await writerTask.value
    }

    public var lastWriteError: String? {
        state.withLock { $0.writeError }
    }

    // MARK: - 内部实现

    private func startPollingFallbackOnly() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "local.focuscut.mousepoll"))
        timer.schedule(deadline: .now(), repeating: .milliseconds(33))
        timer.setEventHandler { [weak self] in
            guard let self else {
                timer.cancel()
                return
            }
            if self.state.withLock({ $0.isStopped }) {
                timer.cancel()
                return
            }
            if let current = CGEvent(source: nil)?.location {
                self.recordPointer(type: .move, location: current, deltaY: nil)
            }
        }
        timer.resume()
    }

    private func runEventTapLoop() {
        final class TapContext {
            let owner: MouseKeyEventTap
            var tap: CFMachPort?
            init(owner: MouseKeyEventTap) { self.owner = owner }
        }

        let mask: CGEventMask =
            (1 << CGEventType.mouseMoved.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.scrollWheel.rawValue)
            | (1 << CGEventType.keyDown.rawValue)

        let context = TapContext(owner: self)
        let ref = Unmanaged.passRetained(context).toOpaque()
        defer { Unmanaged<TapContext>.fromOpaque(ref).release() }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let ctx = Unmanaged<TapContext>.fromOpaque(userInfo).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if !ctx.owner.state.withLock({ $0.isStopped }), let port = ctx.tap {
                        CGEvent.tapEnable(tap: port, enable: true)
                    }
                    return Unmanaged.passUnretained(event)
                }
                ctx.owner.handleCGEvent(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: ref
        ) else {
            startPollingFallbackOnly()
            return
        }
        context.tap = tap

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let currentLoop = CFRunLoopGetCurrent()

        // 定时兜底 Timer（16ms ≈ 60Hz），保证静止停顿或高速移动后能对齐最新坐标。
        let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 0.016, 0.016, 0, 0) { [weak self] _ in
            guard let self else { return }
            if let loc = CGEvent(source: nil)?.location {
                self.recordFallbackIfNeeded(location: loc)
            }
        }

        CFRunLoopAddSource(currentLoop, source, .commonModes)
        if let timer { CFRunLoopAddTimer(currentLoop, timer, .commonModes) }
        CGEvent.tapEnable(tap: tap, enable: true)

        while !state.withLock({ $0.isStopped }) {
            CFRunLoopRunInMode(.defaultMode, 0.05, false)
        }

        CGEvent.tapEnable(tap: tap, enable: false)
        if let timer { CFRunLoopTimerInvalidate(timer) }
        if let source { CFRunLoopRemoveSource(currentLoop, source, .commonModes) }
        CFMachPortInvalidate(tap)
    }

    private func handleCGEvent(type: CGEventType, event: CGEvent) {
        switch type {
        case .mouseMoved, .leftMouseDragged:
            recordPointer(type: .move, location: event.location, deltaY: nil)
        case .leftMouseDown:
            recordPointer(type: .leftDown, location: event.location, deltaY: nil)
        case .leftMouseUp:
            recordPointer(type: .leftUp, location: event.location, deltaY: nil)
        case .scrollWheel:
            let delta = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
            recordPointer(type: .scroll, location: event.location, deltaY: delta)
        case .keyDown:
            handleKeyEvent(event)
        default:
            break
        }
    }

    private func handleKeyEvent(_ event: CGEvent) {
        guard !state.withLock({ $0.isStopped }) else { return }
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return }

        let flags = event.flags
        let modifiers = flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        // 全局热键 ⌘⇧2 (keycode 19 = '2')：停止录制（精确匹配修饰键）
        if modifiers == [.maskCommand, .maskShift] && keyCode == 19 {
            onStopShortcut()
            return
        }
        // 全局热键 ⌥⌘Z (keycode 6 = 'Z')：快捷键打点缩放（精确匹配修饰键）
        if modifiers == [.maskAlternate, .maskCommand] && keyCode == 6 {
            let loc = CGEvent(source: nil)?.location ?? state.withLock { $0.lastPoint }
            recordPointer(type: .zoomBookmark, location: loc, deltaY: nil)
            return
        }

        guard recordKeystrokes else { return }
        if let combo = formatKeyCombo(keyCode: keyCode, flags: flags) {
            guard let mediaUs = currentMediaUs() else { return }
            let loc = state.withLock { $0.lastPoint }
            let normalized = normalize(loc)
            eventContinuation.yield(MouseEvent(
                tUs: mediaUs,
                type: .keyDown,
                x: normalized.x,
                y: normalized.y,
                keyCombo: combo
            ))
        }
    }

    private func recordFallbackIfNeeded(location: CGPoint) {
        guard let mediaUs = currentMediaUs() else { return }
        let shouldEmit = state.withLock { st -> Bool in
            st.lastPoint = location
            if mediaUs - st.lastMoveUs >= 50_000 {
                st.lastMoveUs = mediaUs
                return true
            }
            return false
        }
        guard shouldEmit else { return }
        let norm = normalize(location)
        eventContinuation.yield(MouseEvent(tUs: mediaUs, type: .move, x: norm.x, y: norm.y))
    }

    private func recordPointer(type: MouseEventType, location: CGPoint, deltaY: Double?) {
        guard let mediaUs = currentMediaUs() else { return }
        let shouldEmit = state.withLock { st -> Bool in
            st.lastPoint = location
            if type == .move {
                if mediaUs - st.lastMoveUs < 16_000 { return false }
                st.lastMoveUs = mediaUs
            }
            return true
        }
        guard shouldEmit else { return }
        let norm = normalize(location)
        eventContinuation.yield(MouseEvent(tUs: mediaUs, type: type, x: norm.x, y: norm.y, deltaY: deltaY))
    }

    private func currentMediaUs() -> Int64? {
        let now = CaptureClock.hostNowUs()
        return state.withLock { st in
            guard !st.isPaused, !st.isStopped else { return nil }
            return max(0, (now - st.sessionStartHostUs) - st.accumulatedPauseUs)
        }
    }

    private func normalize(_ point: CGPoint) -> (x: Double, y: Double) {
        let width = max(1.0, captureRect.width)
        let height = max(1.0, captureRect.height)
        let nx = min(max(0.0, (point.x - captureRect.minX) / width), 1.0)
        let ny = min(max(0.0, (point.y - captureRect.minY) / height), 1.0)
        return (nx, ny)
    }

    private func formatKeyCombo(keyCode: Int64, flags: CGEventFlags) -> String? {
        let hasModifier = flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskAlternate)
        guard hasModifier else { return nil }

        var prefix = ""
        if flags.contains(.maskControl) { prefix += "⌃" }
        if flags.contains(.maskAlternate) { prefix += "⌥" }
        if flags.contains(.maskShift) { prefix += "⇧" }
        if flags.contains(.maskCommand) { prefix += "⌘" }

        let keyMap: [Int64: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2",
            20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8",
            29: "0", 31: "O", 32: "U", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 40: "K",
            45: "N", 46: "M", 49: "Space", 51: "⌫", 53: "Esc"
        ]
        guard let label = keyMap[keyCode] else { return nil }
        return prefix + label
    }
}
