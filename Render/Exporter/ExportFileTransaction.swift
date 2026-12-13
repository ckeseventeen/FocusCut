import Foundation
import Darwin

/// 先写同目录临时文件，完整成功后以原子 rename 替换目标文件。
enum ExportFileTransaction {

    static func temporaryURL(for outputURL: URL) -> URL {
        let baseName = outputURL.deletingPathExtension().lastPathComponent
        let fileExtension = outputURL.pathExtension
        let filename = ".\(baseName).\(UUID().uuidString).partial.\(fileExtension)"
        return outputURL.deletingLastPathComponent().appendingPathComponent(filename)
    }

    static func commit(temporaryURL: URL, to outputURL: URL) throws {
        let result = temporaryURL.path.withCString { sourcePath in
            outputURL.path.withCString { destinationPath in
                Darwin.rename(sourcePath, destinationPath)
            }
        }
        guard result == 0 else {
            let code = errno
            let detail = String(cString: strerror(code))
            throw VideoExportError.cannotCreateWriter(
                "无法安全替换导出文件 \(outputURL.lastPathComponent)：\(detail)"
            )
        }
    }

    static func discard(temporaryURL: URL, because originalError: Error) throws {
        guard FileManager.default.fileExists(atPath: temporaryURL.path) else { return }
        do {
            try FileManager.default.removeItem(at: temporaryURL)
        } catch {
            throw VideoExportError.writerFailed(
                "\(originalError.localizedDescription)；清理临时导出文件失败（\(temporaryURL.path)）：\(error.localizedDescription)"
            )
        }
    }
}
