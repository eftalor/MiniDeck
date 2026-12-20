import Foundation

/// Appends lines to ~/Library/Logs/MiniDeck.log (open it in Console.app).
enum Log {
    private static let queue = DispatchQueue(label: "minideck.log")
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/MiniDeck.log")

    /// Made once (formatters are slow to create) and only used on `queue`.
    nonisolated(unsafe) private static let stamp = ISO8601DateFormatter()

    /// Only used on `queue`. Starts at the limit so the first write checks the size.
    nonisolated(unsafe) private static var writesSinceCheck = 200
    private static let maxBytes = 1_000_000

    /// Every 200 lines: past 1 MB, the log becomes MiniDeck.log.1 (replacing the older one).
    private static func rotateIfNeeded() {
        writesSinceCheck += 1
        guard writesSinceCheck >= 200 else { return }
        writesSinceCheck = 0
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
              size.intValue > maxBytes else { return }
        let old = url.appendingPathExtension("1")
        try? fm.removeItem(at: old)
        try? fm.moveItem(at: url, to: old)
    }

    static func write(_ msg: String) {
        let now = Date()
        queue.async {
            rotateIfNeeded()
            guard let data = "\(stamp.string(from: now)) \(msg)\n".data(using: .utf8) else { return }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
}
