# TiffTok for iPhone

SwiftUI app plus the `TiffTokCore` Swift package (API client, models, edit-time maths). Design and milestones: [`docs/ios.md`](../docs/ios.md); task: `docs/tasks/12-ios-audio-path.md`.

## CI (no Mac needed)

`.github/workflows/ios.yml` runs on a macOS runner for every change under `ios/`: `swift test` in `TiffTokCore`, then `xcodegen generate` and an unsigned `xcodebuild` for the iOS Simulator. The `.xcodeproj` is generated, never committed.

## On a Mac

```bash
brew install xcodegen
cd ios/TiffTokCore && swift test      # core tests (Foundation only, also run on Linux)
cd .. && xcodegen generate && open TiffTok.xcodeproj
```

Requires Xcode 26, iOS 17+ deployment target, no third-party dependencies. Sign-in uses the Cloudflare Access web login of the server named by `ServerURL` in `project.yml` and keeps `CF_Authorization` in the Keychain.
