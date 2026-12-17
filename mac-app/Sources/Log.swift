import Foundation
import os.log

final class Log {
    static let logger = Logger(subsystem: "io.github.lei1024.proximityunlock", category: "main")
    private static let fileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ProximityUnlock.log")
    }()
    private static let queue = DispatchQueue(label: "proximityunlock.log")

    static func write(_ message: String) {
        let line = "[\(Self.formatter.string(from: Date()))] \(message)\n"
        logger.info("\(message, privacy: .public)")
        queue.async {
            if let data = line.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: fileURL.path),
                   let h = try? FileHandle(forWritingTo: fileURL) {
                    _ = try? h.seekToEnd()
                    try? h.write(contentsOf: data)
                    try? h.close()
                } else {
                    try? data.write(to: fileURL)
                }
            }
        }
    }

    static var filePath: String { fileURL.path }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
}
