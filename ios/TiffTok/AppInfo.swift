import Foundation

/// The product name shown in the UI. It lives in one place, `CFBundleDisplayName` in project.yml,
/// so renaming the app is a one-line change.
enum AppInfo {
    static let name: String = {
        if let n = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, !n.isEmpty {
            return n
        }
        return "Podcast editor"
    }()
}
