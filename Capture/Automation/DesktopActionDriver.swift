import Foundation
import AppKit
import CoreGraphics
import ScreenCaptureKit
import Vision
#if canImport(FocusCutCore)
import FocusCutCore
#endif

public enum DesktopActionError: Error, LocalizedError, Sendable {
    case emergencyStopTriggered
    case displayUnavailable
    case targetNotFound(String)
    case invalidHotkey(String)
    case launchAppFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emergencyStopTriggered:
            return "检测到急停触发（鼠标进入屏幕左上角热区），已立即中止自动操作"
        case .displayUnavailable:
            return "未检测到可用的 macOS 主显示器"
        case .targetNotFound(let desc):
            return "屏幕 OCR 未找到目标元素：\(desc)"
        case .invalidHotkey(let desc):
            return "无法识别的快捷键：\(desc)"
        case .launchAppFailed(let app):
            return "无法启动或激活应用：\(app)"
        }
    }
}

/// macOS 原生桌面动作驱动器（NSWorkspace + CGEvent 平滑移鼠/键鼠模拟 + ScreenCaptureKit/Vision 实时 OCR 找按钮）。
public enum DesktopActionDriver {

    /// 在无界面 CLI 进程中初始化 WindowServer 连接，避免 ScreenCaptureKit / CoreGraphics 触发 `CGS_REQUIRE_INIT` 断言崩溃。
    @MainActor
    public static func ensureWindowServerConnection() {
        let app = NSApplication.shared
        if app.activationPolicy() == .regular { return }
        _ = app.setActivationPolicy(.accessory)
    }

    /// 检测鼠标是否进入屏幕左上角 (4×4 px) 急停安全区。
    public static func checkEmergencyStop() throws {
        if let loc = CGEvent(source: nil)?.location, loc.x <= 4 && loc.y <= 4 {
            throw DesktopActionError.emergencyStopTriggered
        }
    }

    /// 获取主显示器逻辑边界（点坐标系，左上角原点）。
    public static func mainDisplayBounds() throws -> CGRect {
        let displayID = CGMainDisplayID()
        let bounds = CGDisplayBounds(displayID)
        guard bounds.width > 0, bounds.height > 0 else {
            throw DesktopActionError.displayUnavailable
        }
        return bounds
    }

    /// 读取当前鼠标归一化坐标 `(0..1, 0..1)`。
    public static func currentNormalizedPointer() -> (x: Double, y: Double) {
        guard let bounds = try? mainDisplayBounds(),
              let loc = CGEvent(source: nil)?.location else {
            return (0.5, 0.5)
        }
        let nx = max(0.0, min(1.0, Double((loc.x - bounds.minX) / bounds.width)))
        let ny = max(0.0, min(1.0, Double((loc.y - bounds.minY) / bounds.height)))
        return (nx, ny)
    }

    /// 启动或切前台指定 macOS 应用（支持应用名或 Bundle Identifier）。
    public static func launchOrActivateApp(named name: String) async throws {
        try checkEmergencyStop()
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame
                || $0.bundleIdentifier?.caseInsensitiveCompare(name) == .orderedSame
        }) {
            running.activate(options: [.activateAllWindows])
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", name]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw DesktopActionError.launchAppFailed(name)
        }
    }

    /// 截取当前主显示器高清帧并通过 Vision OCR 查找文字按钮中心归一化坐标。
    public static func locateTextByOCR(_ query: String, occurrence: Int = 0) async throws -> (x: Double, y: Double) {
        try checkEmergencyStop()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw DesktopActionError.displayUnavailable
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = min(2560, display.width * 2)
        config.height = min(1440, display.height * 2)
        config.showsCursor = false
        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.0
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let results = request.results ?? []
        var exactMatches: [(Double, Double)] = []
        var containsMatches: [(Double, Double)] = []

        for obs in results {
            guard let top = obs.topCandidates(1).first else { continue }
            let candidate = top.string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let box = obs.boundingBox
            let cx = Double(box.origin.x + box.size.width * 0.5)
            let cy = Double(1.0 - (box.origin.y + box.size.height * 0.5))
            if candidate == needle {
                exactMatches.append((cx, cy))
            } else if candidate.contains(needle) {
                containsMatches.append((cx, cy))
            }
        }

        let pool = !exactMatches.isEmpty ? exactMatches : containsMatches
        guard !pool.isEmpty else {
            throw DesktopActionError.targetNotFound(query)
        }
        let idx = max(0, min(pool.count - 1, occurrence))
        return pool[idx]
    }

    /// 解析目标（优先显式归一化坐标，否则实时 OCR 定位）。
    public static func resolveTarget(_ target: DemoTarget) async throws -> (x: Double, y: Double) {
        if let x = target.x, let y = target.y {
            return (max(0.0, min(1.0, x)), max(0.0, min(1.0, y)))
        }
        if let ocr = target.ocrText, !ocr.isEmpty {
            return try await locateTextByOCR(ocr, occurrence: target.ocrOccurrence ?? 0)
        }
        throw DesktopActionError.targetNotFound("未提供有效坐标或 OCR 文本")
    }

    /// 沿三次缓动曲线丝滑移动真实光标到归一化坐标 `(x, y)`。
    public static func smoothMove(
        to target: (x: Double, y: Double),
        durationMs: Int64 = 420
    ) async throws {
        let bounds = try mainDisplayBounds()
        let start = currentNormalizedPointer()
        let clampedMs = max(40, min(3_000, durationMs))
        let steps = max(8, Int(clampedMs / 16))
        let sleepNs = UInt64(max(4_000_000, (clampedMs * 1_000_000) / Int64(steps)))

        for i in 1...steps {
            try checkEmergencyStop()
            let t = Double(i) / Double(steps)
            let eased = t < 0.5 ? 4.0 * t * t * t : 1.0 - pow(-2.0 * t + 2.0, 3.0) / 2.0
            let nx = start.x + (target.x - start.x) * eased
            let ny = start.y + (target.y - start.y) * eased
            let pt = CGPoint(x: bounds.minX + bounds.width * nx, y: bounds.minY + bounds.height * ny)
            if let ev = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
                ev.post(tap: .cghidEventTap)
            }
            try await Task.sleep(nanoseconds: sleepNs)
        }
    }

    /// 在指定归一化坐标执行左键/双击/右键点击。
    public static func click(
        at target: (x: Double, y: Double),
        rightButton: Bool = false,
        clickCount: Int = 1
    ) async throws {
        try checkEmergencyStop()
        let bounds = try mainDisplayBounds()
        let pt = CGPoint(x: bounds.minX + bounds.width * target.x, y: bounds.minY + bounds.height * target.y)
        let downType: CGEventType = rightButton ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = rightButton ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = rightButton ? .right : .left

        for count in 1...max(1, clickCount) {
            if let down = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: pt, mouseButton: button) {
                down.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                down.post(tap: .cghidEventTap)
            }
            try await Task.sleep(nanoseconds: 35_000_000)
            if let up = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: pt, mouseButton: button) {
                up.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                up.post(tap: .cghidEventTap)
            }
            if count < clickCount {
                try await Task.sleep(nanoseconds: 55_000_000)
            }
        }
    }

    /// 模拟平滑打字输入（支持中英文与符号）。
    public static func typeText(_ text: String, charDelayMs: UInt64 = 28) async throws {
        for scalar in text {
            try checkEmergencyStop()
            var utf16 = Array(String(scalar).utf16)
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true) {
                down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
                down.post(tap: .cghidEventTap)
            }
            if let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
                up.post(tap: .cghidEventTap)
            }
            try await Task.sleep(nanoseconds: charDelayMs * 1_000_000)
        }
    }

    /// 发送组合快捷键（例如 `["cmd", "k"]`），并返回供角标渲染的符号串（如 `"⌘K"`）。
    public static func sendHotkey(_ keys: [String]) async throws -> String {
        try checkEmergencyStop()
        var flags: CGEventFlags = []
        var symbols: [String] = []
        var primaryKeyCode: CGKeyCode?
        var primarySymbol: String = ""

        for raw in keys {
            let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch lower {
            case "cmd", "command", "⌘":
                flags.insert(.maskCommand); symbols.append("⌘")
            case "shift", "⇧":
                flags.insert(.maskShift); symbols.append("⇧")
            case "opt", "option", "alt", "⌥":
                flags.insert(.maskAlternate); symbols.append("⌥")
            case "ctrl", "control", "⌃":
                flags.insert(.maskControl); symbols.append("⌃")
            default:
                guard let code = keyCode(for: lower) else {
                    throw DesktopActionError.invalidHotkey(raw)
                }
                primaryKeyCode = code
                primarySymbol = displayKeySymbol(for: lower)
            }
        }
        guard let code = primaryKeyCode else {
            throw DesktopActionError.invalidHotkey(keys.joined(separator: "+"))
        }

        if let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) {
            down.flags = flags
            down.post(tap: .cghidEventTap)
        }
        try await Task.sleep(nanoseconds: 45_000_000)
        if let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) {
            up.flags = flags
            up.post(tap: .cghidEventTap)
        }
        return symbols.joined() + primarySymbol
    }

    /// 发送平滑滚轮滚动事件（`deltaY < 0` 向下滚，`deltaY > 0` 向上滚）。
    public static func scroll(deltaY: Double) async throws {
        try checkEmergencyStop()
        let steps = 8
        let perStep = Int32((deltaY / Double(steps)).rounded())
        let unit = perStep == 0 ? (deltaY >= 0 ? Int32(1) : Int32(-1)) : perStep
        for _ in 0..<steps {
            try checkEmergencyStop()
            if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: unit, wheel2: 0, wheel3: 0) {
                ev.post(tap: .cghidEventTap)
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    private static func displayKeySymbol(for lower: String) -> String {
        switch lower {
        case "enter", "return": return "↩"
        case "esc", "escape": return "⎋"
        case "tab": return "⇥"
        case "space": return "Space"
        case "delete", "backspace": return "⌫"
        default: return lower.uppercased()
        }
    }

    private static func keyCode(for lower: String) -> CGKeyCode? {
        let map: [String: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
            "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
            "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "enter": 36,
            "return": 36, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, "tab": 48,
            "space": 49, "delete": 51, "backspace": 51, "esc": 53, "escape": 53,
            "left": 123, "right": 124, "down": 125, "up": 126
        ]
        return map[lower]
    }
}
