import Foundation

/// `.focuscut` 工程包的读写。
///
/// 路径约定来自 spec.md §6.1。所有 JSON 写入一律走「临时文件 + rename」的原子替换（AGENTS.md）。
public struct ProjectPackage: Sendable {

    /// 工程包根目录。
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    // MARK: - 路径

    public var projectJSON: URL { root.appendingPathComponent("project.json") }
    public var timelineJSON: URL { root.appendingPathComponent("data/timeline.json") }
    public var transcriptJSON: URL { root.appendingPathComponent("data/transcript.json") }
    public var mouseEventsJSONL: URL { root.appendingPathComponent("data/mouse_events.jsonl") }
    public var scriptJSON: URL { root.appendingPathComponent("data/script.json") }
    public var prompterTelemetryJSON: URL { root.appendingPathComponent("data/prompter_telemetry.json") }
    public var redactionsJSON: URL { root.appendingPathComponent("data/redactions.json") }
    public var calloutsJSON: URL { root.appendingPathComponent("data/callouts.json") }
    public var expectedJSON: URL { root.appendingPathComponent("expected.json") }
    public var mediaDirectory: URL { root.appendingPathComponent("media") }
    public var dataDirectory: URL { root.appendingPathComponent("data") }
    public var historyDirectory: URL { root.appendingPathComponent("timeline.history") }
    public var derivedDirectory: URL { root.appendingPathComponent("derived") }
    public var proposalsDirectory: URL { derivedDirectory.appendingPathComponent("proposals") }
    public var assetsDirectory: URL { root.appendingPathComponent("assets") }

    /// 轨道文件相对工程包根目录的 URL。
    public func trackURL(_ track: Track) -> URL {
        root.appendingPathComponent(track.file)
    }

    // MARK: - 读

    /// 读 `project.json`。
    public func loadProject() throws -> Project {
        try JSONDecoder().decode(Project.self, from: Data(contentsOf: projectJSON))
    }

    /// 读 `data/timeline.json` 的原始字节（不解析，交给校验器）。
    public func loadTimelineData() throws -> Data {
        try Data(contentsOf: timelineJSON)
    }

    /// 读 `data/transcript.json`。
    public func loadTranscript() throws -> Transcript {
        try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: transcriptJSON))
    }

    /// 读 `data/mouse_events.jsonl`。
    public func loadMouseEvents() throws -> [MouseEvent] {
        try MouseEventJSONL.decode(String(contentsOf: mouseEventsJSONL, encoding: .utf8))
    }

    /// 读 `data/script.json`（若未配置提词脚本则返回 nil）。
    public func loadScript() throws -> ScriptDocument? {
        guard FileManager.default.fileExists(atPath: scriptJSON.path) else { return nil }
        return try JSONDecoder().decode(ScriptDocument.self, from: Data(contentsOf: scriptJSON))
    }

    /// 读 `data/prompter_telemetry.json`（若无遥测记录则返回 nil）。
    public func loadPrompterTelemetry() throws -> PrompterTelemetry? {
        guard FileManager.default.fileExists(atPath: prompterTelemetryJSON.path) else { return nil }
        return try JSONDecoder().decode(PrompterTelemetry.self, from: Data(contentsOf: prompterTelemetryJSON))
    }

    /// 读 `data/redactions.json`（若未配置打码区域则返回空数组）。
    public func loadRedactions() throws -> [RedactionRegion] {
        guard FileManager.default.fileExists(atPath: redactionsJSON.path) else { return [] }
        return try JSONDecoder().decode(RedactionDocument.self, from: Data(contentsOf: redactionsJSON)).regions
    }

    /// 读 `data/callouts.json`（若未配置 UI 标注框则返回空数组）。
    public func loadCallouts() throws -> [CalloutAnnotation] {
        guard FileManager.default.fileExists(atPath: calloutsJSON.path) else { return [] }
        return try JSONDecoder().decode(CalloutDocument.self, from: Data(contentsOf: calloutsJSON)).items
    }

    /// 原子写入提词脚本 `data/script.json`。
    public func saveScript(_ script: ScriptDocument) throws {
        try writeJSON(script, to: scriptJSON)
    }

    /// 原子写入提词器遥测 `data/prompter_telemetry.json`。
    public func savePrompterTelemetry(_ telemetry: PrompterTelemetry) throws {
        try writeJSON(telemetry, to: prompterTelemetryJSON)
    }

    /// 原子写入隐私打码区域 `data/redactions.json`。
    public func saveRedactions(_ regions: [RedactionRegion]) throws {
        try writeJSON(RedactionDocument(regions: regions), to: redactionsJSON)
    }

    /// 原子写入 UI 高亮标注框 `data/callouts.json`。
    public func saveCallouts(_ items: [CalloutAnnotation]) throws {
        try writeJSON(CalloutDocument(items: items), to: calloutsJSON)
    }

    /// 读合成样本的已知答案 `expected.json`。非合成样本没有这个文件。
    public func loadExpected() throws -> SampleExpectation {
        try JSONDecoder().decode(SampleExpectation.self, from: Data(contentsOf: expectedJSON))
    }

    /// 读一条轨道的音频文件。
    public func loadWave(for track: Track) throws -> PCMWaveFile {
        try PCMWaveFile(data: Data(contentsOf: trackURL(track)))
    }

    // MARK: - 写

    /// 原子写入：先写同目录下的临时文件，再 rename 覆盖。
    ///
    /// 写到一半崩溃时，目标文件要么是旧内容、要么是完整的新内容，不会出现半截 JSON。
    ///
    /// `FileManager.moveItem` 在目标已存在时会失败，所以改用 POSIX `rename(2)`：
    /// 它在同一文件系统内是原子的，且无条件覆盖目标——这正是原子替换需要的语义。
    public func writeAtomically(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try data.write(to: temporary, options: .atomic)
        defer { try? FileManager.default.removeItem(at: temporary) }

        guard rename(temporary.path, url.path) == 0 else {
            let code = errno
            throw ProjectPackageError.renameFailed(
                path: url.path,
                reason: String(cString: strerror(code))
            )
        }
    }

    /// 把对象编码成 JSON 并原子写入。
    public func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try writeAtomically(try encoder.encode(value), to: url)
    }
}

/// 工程包读写错误。
public enum ProjectPackageError: Error, Equatable, Sendable {
    case missingFile(String)
    case renameFailed(path: String, reason: String)
}
