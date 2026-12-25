import Foundation

/// Obsidian / 本地 Markdown 脚本库扫描器（纯 Foundation，便于 Core 单测与 UI 零耦合）。
public enum ScriptLibraryScanner {

    public struct ScriptFileEntry: Equatable, Hashable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let folder: String
        public let url: URL
        public let modifiedAt: Date

        public init(title: String, folder: String, url: URL, modifiedAt: Date) {
            let standardized = url.standardizedFileURL
            self.id = standardized.path
            self.title = title
            self.folder = folder
            self.url = standardized
            self.modifiedAt = modifiedAt
        }
    }

    public static func defaultObsidianScriptsDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(AppConstants.defaultObsidianScriptsRelativePath, isDirectory: true)
            .standardizedFileURL
    }

    /// 扫描目录及最多 3 层子目录中的 Markdown 脚本文件，按修改时间倒序返回。
    public static func scanScripts(in rootURL: URL, maxDepth: Int = 3, limit: Int = 30) -> [ScriptFileEntry] {
        let fm = FileManager.default
        let root = rootURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        var found: [ScriptFileEntry] = []

        func walk(dir: URL, depth: Int, relativeFolder: String) {
            guard depth <= maxDepth else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for item in items {
                let name = item.lastPathComponent
                if name.hasPrefix(".") || name == "templates" || name == "00-模板" { continue }
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                if values?.isDirectory == true {
                    let nextFolder = relativeFolder.isEmpty ? name : "\(relativeFolder)/\(name)"
                    walk(dir: item, depth: depth + 1, relativeFolder: nextFolder)
                } else if item.pathExtension.lowercased() == "md" {
                    let modDate = values?.contentModificationDate ?? .distantPast
                    let title = item.deletingPathExtension().lastPathComponent
                    found.append(ScriptFileEntry(
                        title: title,
                        folder: relativeFolder,
                        url: item,
                        modifiedAt: modDate
                    ))
                }
            }
        }

        walk(dir: root, depth: 0, relativeFolder: "")
        found.sort { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
            return lhs.title < rhs.title
        }
        return Array(found.prefix(max(1, limit)))
    }

    /// 读取 Obsidian Markdown 笔记并自动剔除顶部 YAML Frontmatter，避免属性元数据干扰提词器。
    public static func loadScriptMarkdown(from url: URL) throws -> String {
        let raw = try String(contentsOf: url, encoding: .utf8)
        return stripYAMLFrontmatter(raw)
    }

    public static func stripYAMLFrontmatter(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.hasPrefix("---\n") else { return normalized }
        let searchStart = normalized.index(normalized.startIndex, offsetBy: 4)
        if let endRange = normalized.range(of: "\n---\n", range: searchStart..<normalized.endIndex) {
            return String(normalized[endRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if normalized.hasSuffix("\n---") {
            return ""
        }
        return normalized
    }
}
