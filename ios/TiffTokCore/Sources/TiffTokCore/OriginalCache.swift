import Foundation

/// Decisions for the originals the phone downloads from iCloud itself (task 27): the file name a
/// video is kept under, which older copies to delete, and the speed line for the log.
public enum OriginalCache {
    /// How many downloaded originals to keep. A podcast original is several GB, so two: the newest
    /// upload and the one before it, which is usually the episode being edited.
    public static let keep = 2

    /// The unfinished file for one download. Unique per download, so a download that was
    /// cancelled (Try again) can't delete the file of the one that replaced it.
    public static func partName(base: String, ext: String, download: UUID) -> String {
        "\(base).\(ext).\(download.uuidString.prefix(8).lowercased()).part"
    }

    /// A stable file name for one version of one Photos video. An edit in Photos changes
    /// `modified`, so an edited video gets a new name and the old copy is never reused.
    public static func baseName(localId: String, modified: Date?) -> String {
        let stamp = modified.map { String(Int64(($0.timeIntervalSince1970 * 1000).rounded())) } ?? "0"
        return "original-" + fnv1a("\(localId)|\(stamp)")
    }

    /// The files to delete so at most `keep` remain, newest kept. `protecting` (a file name) is
    /// never deleted and counts toward `keep`. Unfinished downloads (".part") are always deleted
    /// unless protected.
    public static func toRemove(
        _ files: [(name: String, modified: Date)], keep: Int = OriginalCache.keep, protecting: String? = nil
    ) -> [String] {
        toRemove(files, keep: keep, protecting: protecting.map { [$0] } ?? [])
    }

    /// The same, protecting every download still in progress (task 28): a second video's download
    /// must not delete the first one's unfinished file. Each protected file counts toward `keep`.
    public static func toRemove(
        _ files: [(name: String, modified: Date)], keep: Int = OriginalCache.keep, protecting: Set<String>
    ) -> [String] {
        var remove: [String] = []
        var finished: [(name: String, modified: Date)] = []
        for file in files where !protecting.contains(file.name) {
            if file.name.hasSuffix(".part") { remove.append(file.name) } else { finished.append(file) }
        }
        let room = max(0, keep - protecting.count)
        let sorted = finished.sorted { $0.modified > $1.modified }
        remove += sorted.dropFirst(room).map(\.name)
        return remove.sorted()
    }

    /// "14.2 MB/s" (decimal megabytes, like `StepLog.megabytes`).
    public static func rate(bytes: Int, seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "-" }
        return String(format: "%.1f MB/s", Double(bytes) / 1_000_000 / seconds)
    }

    /// 64-bit FNV-1a as 16 hex digits: short, stable across launches (unlike `hashValue`).
    static func fnv1a(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(format: "%016llx", hash)
    }
}
