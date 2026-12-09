import Foundation

/// Appends lines to ~/Library/Logs/MiniDeck.log (open it in Console.app).
enum Log {
    private static let queue = DispatchQueue(label: "minideck.log")
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/MiniDeck.log")

    /// Made once (formatters are slow to create) and only used on `queue`.
    nonisolated(unsafe) private static let stamp = ISO8601DateFormatter()

    static func write(_ msg: String) {
        let now = Date()
        queue.async {
            guard let data = "\(stamp.string(from: now)) \(msg)\n".data(using: .utf8) else { return }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
}
