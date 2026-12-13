import Foundation
import CryptoKit

/// 原始素材只读完整性校验错误（D4）。
public enum MediaIntegrityError: Error, Equatable, Sendable, CustomStringConvertible {
    case missingChecksumManifest
    case missingMediaFile(String)
    case invalidManifestPath(String)
    case unexpectedMediaFile(String)
    case checksumMismatch(file: String, expected: String, actual: String)

    public var description: String {
        switch self {
        case .missingChecksumManifest:
            return "缺少 derived/media_checksums.json 校验清单"
        case .missingMediaFile(let file):
            return "原始素材缺失：\(file)"
        case .invalidManifestPath(let path):
            return "校验清单包含非法路径：\(path)"
        case .unexpectedMediaFile(let file):
            return "media/ 中存在未记录在校验清单里的文件：\(file)"
        case .checksumMismatch(let file, let expected, let actual):
            return "原始素材 \(file) 被篡改（期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…）"
        }
    }
}

/// 原始素材 SHA-256 只读保护与校验（D4 / spec.md §4）。
public enum MediaIntegrity {

    private static let manifestFilename = "media_checksums.json"
    private static let chunkSize = 1_048_576

    public static func manifestURL(in package: ProjectPackage) -> URL {
        package.derivedDirectory.appendingPathComponent(manifestFilename)
    }

    /// 流式计算 `media/` 目录下全部常规文件的 SHA-256（大文件不会爆内存）。
    public static func computeChecksums(in package: ProjectPackage) throws -> [String: String] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: package.mediaDirectory.path) else {
            return [:]
        }

        let files = try manager.contentsOfDirectory(
            at: package.mediaDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )

        var result: [String: String] = [:]
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let relative = "media/\(file.lastPathComponent)"
            result[relative] = try sha256Hex(of: file)
        }
        return result
    }

    /// 计算并原子保存校验清单到 `derived/media_checksums.json`。
    @discardableResult
    public static func recordChecksums(in package: ProjectPackage) throws -> [String: String] {
        let checksums = try computeChecksums(in: package)
        try package.writeJSON(checksums, to: manifestURL(in: package))
        return checksums
    }

    /// 校验 `media/` 下文件是否与已保存清单逐字节一致（防路径穿越与清单漏项）。
    public static func verify(in package: ProjectPackage) throws {
        let url = manifestURL(in: package)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MediaIntegrityError.missingChecksumManifest
        }
        let expected = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
        let actualChecksums = try computeChecksums(in: package)
        let canonicalMediaRoot = package.mediaDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let mediaPrefix = canonicalMediaRoot.hasSuffix("/") ? canonicalMediaRoot : canonicalMediaRoot + "/"

        for (relative, expectedHash) in expected.sorted(by: { $0.key < $1.key }) {
            guard relative.hasPrefix("media/"), !relative.contains(".."), !relative.hasPrefix("/") else {
                throw MediaIntegrityError.invalidManifestPath(relative)
            }
            let fileURL = package.root.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
            guard fileURL.path.hasPrefix(mediaPrefix) else {
                throw MediaIntegrityError.invalidManifestPath(relative)
            }
            guard let actualHash = actualChecksums[relative] else {
                throw MediaIntegrityError.missingMediaFile(relative)
            }
            if actualHash != expectedHash {
                throw MediaIntegrityError.checksumMismatch(
                    file: relative,
                    expected: expectedHash,
                    actual: actualHash
                )
            }
        }

        for actualFile in actualChecksums.keys.sorted() where expected[actualFile] == nil {
            throw MediaIntegrityError.unexpectedMediaFile(actualFile)
        }
    }

    public static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
