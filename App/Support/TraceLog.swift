import Foundation

/// Writes what the tracker heard and did to a file, when launched with EYELINE_TRACE set.
/// Used to review a live reading afterwards. Contains recognised words, so it is off by default.
nonisolated enum TraceLog {
    static let url: URL? = {
        guard ProcessInfo.processInfo.environment["EYELINE_TRACE"] != nil else { return nil }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = documents.appending(path: "eyeline-trace.log")
        try? "".write(to: url, atomically: true, encoding: .utf8)
        return url
    }()

    private static let start = Date()
    private static let queue = DispatchQueue(label: "eyeline.trace")

    static func write(_ message: @autoclosure () -> String) {
        guard let url else { return }
        let line = String(format: "%7.2f ", Date().timeIntervalSince(start)) + message() + "\n"
        queue.async {
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }

    private static let levelLock = NSLock()
    nonisolated(unsafe) private static var peak: Float = 0
    nonisolated(unsafe) private static var lastLevelLine = Date.distantPast

    /// Records the loudest input level of each half second, to check the voice gate against.
    static func level(_ value: Float) {
        guard url != nil else { return }
        let line: String? = levelLock.withLock {
            peak = max(peak, value)
            guard Date().timeIntervalSince(lastLevelLine) >= 0.5 else { return nil }
            defer { peak = 0; lastLevelLine = Date() }
            return String(format: "level peak=%.3f", peak)
        }
        if let line { write(line) }
    }
}
