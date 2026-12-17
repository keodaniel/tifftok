import SwiftUI

/// The step log on the phone (task 25, fix F): read it here, or share it as a text file.
struct DiagnosticsView: View {
    @State private var lines: [AppLog.Line] = []
    @State private var exportURL: URL?

    var body: some View {
        List {
            Section {
                Text(AppLog.versionLine).font(.footnote)
                Text("With the phone plugged into a Mac, Console shows the same lines live. Filter by \(AppLog.subsystem).")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
            }
            Section("Recent steps") {
                if lines.isEmpty {
                    Text("Nothing logged yet.").font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                ForEach(lines.reversed()) { line in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(line.text)
                            .font(.footnote)
                            .foregroundStyle(line.isError ? Color.red : Color.primary)
                        Text("\(line.at.formatted(date: .abbreviated, time: .standard)) · \(line.category)")
                            .font(.caption2)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Diagnostics")
        .toolbar {
            if let exportURL {
                ShareLink(item: exportURL) { Image(systemName: "square.and.arrow.up") }
                    .accessibilityIdentifier("diagnosticsShare")
            }
        }
        .refreshable { reload() }
        .onAppear { reload() }
        .accessibilityIdentifier("diagnostics")
    }

    private func reload() {
        lines = AppLog.shared.recent()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(AppInfo.name)-log.txt")
        if (try? AppLog.shared.exportText().write(to: url, atomically: true, encoding: .utf8)) != nil {
            exportURL = url
        }
    }
}
