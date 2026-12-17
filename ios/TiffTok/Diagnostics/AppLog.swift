import Foundation
import os

/// TiffTok's step log (task 25, fixes E and F).
///
/// Every line goes to the unified log (Console on a Mac: filter by subsystem `com.tanktiff.tifftok`)
/// and to a small file of the last 500 lines, which the Diagnostics screen shows and shares.
/// Lines name steps, sizes, durations and HTTP statuses only: never tokens, emails or file names.
final class AppLog: @unchecked Sendable {
    enum Category: String, CaseIterable, Sendable {
        case app, upload, media, render, api
    }

    struct Line: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        let at: Date
        let category: String
        let isError: Bool
        let text: String
    }

    static let shared = AppLog()
    static let subsystem = Bundle.main.bundleIdentifier ?? "com.tanktiff.tifftok"
    static let maxLines = 500

    private let lock = NSLock()
    private var lines: [Line] = []
    private let fileURL: URL?
    private let queue = DispatchQueue(label: "com.tanktiff.tifftok.applog", qos: .utility)
    private let loggers: [Category: Logger]

    private init() {
        var map: [Category: Logger] = [:]
        for c in Category.allCases { map[c] = Logger(subsystem: Self.subsystem, category: c.rawValue) }
        loggers = map
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        fileURL = dir?.appendingPathComponent("diagnostics-log.json")
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([Line].self, from: data) {
            lines = Array(saved.suffix(Self.maxLines))
        }
    }

    static func info(_ category: Category, _ text: String) { shared.add(category, text, isError: false) }
    static func error(_ category: Category, _ text: String) { shared.add(category, text, isError: true) }

    /// "TiffTok 1.0 (2), iOS 26.1".
    static var versionLine: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "\(AppInfo.name) \(version) (\(build)), iOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    func add(_ category: Category, _ text: String, isError: Bool) {
        let logger = loggers[category] ?? Logger(subsystem: Self.subsystem, category: category.rawValue)
        if isError {
            logger.error("\(text, privacy: .public)")
        } else {
            logger.info("\(text, privacy: .public)")
        }
        lock.lock()
        lines.append(Line(at: Date(), category: category.rawValue, isError: isError, text: text))
        if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
        let snapshot = lines
        lock.unlock()
        save(snapshot)
    }

    func recent() -> [Line] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    func clear() {
        lock.lock()
        lines = []
        lock.unlock()
        save([])
    }

    /// Plain text for Share: a header with the app and iOS version, then one line per entry.
    func exportText() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out = [Self.versionLine, ""]
        for l in recent() {
            out.append("\(f.string(from: l.at)) [\(l.category)]\(l.isError ? " ERROR" : "") \(l.text)")
        }
        return out.joined(separator: "\n")
    }

    private func save(_ snapshot: [Line]) {
        guard let fileURL else { return }
        queue.async {
            try? FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: fileURL, options: .atomic)
            }
        }
    }
}
