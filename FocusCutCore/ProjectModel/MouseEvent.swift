import Foundation

/// `mouse_events.jsonl` 的单行模型（spec.md §6.4）。
///
/// 文件是 append-only 的 JSONL：录制中持续追加，每行一个事件。
/// `tUs` 是主机时钟时间戳换算到媒体时间后的微秒值；坐标是相对捕获源的归一化值。
public struct MouseEvent: Codable, Equatable, Sendable {

    public var tUs: Int64
    public var type: MouseEventType
    public var x: Double
    public var y: Double
    /// 滚动量，仅 `scroll` 事件有。
    public var deltaY: Double?
    /// 快捷键组合文本（如 `⌘K`），仅 `key_down` 事件有。
    public var keyCombo: String?

    public init(
        tUs: Int64,
        type: MouseEventType,
        x: Double,
        y: Double,
        deltaY: Double? = nil,
        keyCombo: String? = nil
    ) {
        self.tUs = tUs
        self.type = type
        self.x = x
        self.y = y
        self.deltaY = deltaY
        self.keyCombo = keyCombo
    }
}

/// 鼠标与快捷键事件类型。
public enum MouseEventType: String, Codable, Equatable, Sendable, CaseIterable {
    case move
    case leftDown = "left_down"
    case leftUp = "left_up"
    case scroll
    case keyDown = "key_down"
    case zoomBookmark = "zoom_bookmark"
}

/// JSONL 读写。
///
/// 读的时候跳过空行；写的时候一行一个对象、不带换行符（由调用方决定怎么落盘）。
/// 解码失败要抛出带行号的错误，不能静默跳过——录制数据丢一行就可能丢一个点击。
public enum MouseEventJSONL {

    /// 把事件序列编码成 JSONL 文本（每行一个 JSON 对象，末尾带换行）。
    public static func encode(_ events: [MouseEvent]) throws -> String {
        let encoder = JSONEncoder()
        // 键排序让输出稳定，便于快照对比。
        encoder.outputFormatting = [.sortedKeys]
        var lines: [String] = []
        lines.reserveCapacity(events.count)
        for event in events {
            let data = try encoder.encode(event)
            guard let line = String(data: data, encoding: .utf8) else {
                throw MouseEventJSONLError.encodingFailed(tUs: event.tUs)
            }
            lines.append(line)
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    /// 解析 JSONL 文本。
    ///
    /// - Throws: ``MouseEventJSONLError``，带出错行号（从 1 开始）。
    public static func decode(_ text: String) throws -> [MouseEvent] {
        let decoder = JSONDecoder()
        var events: [MouseEvent] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            guard let data = line.data(using: .utf8) else {
                throw MouseEventJSONLError.invalidUTF8(line: index + 1)
            }
            do {
                events.append(try decoder.decode(MouseEvent.self, from: data))
            } catch {
                throw MouseEventJSONLError.malformedLine(line: index + 1, underlying: String(describing: error))
            }
        }
        return events
    }
}

/// JSONL 解析错误。
public enum MouseEventJSONLError: Error, Equatable, Sendable {
    case encodingFailed(tUs: Int64)
    case invalidUTF8(line: Int)
    case malformedLine(line: Int, underlying: String)
}
