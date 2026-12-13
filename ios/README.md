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

## TestFlight (DK, one time)

`.github/workflows/ios-testflight.yml` archives the app with automatic signing and uploads it to App Store Connect. Until the secrets exist it only prints a notice and finishes green.

1. In App Store Connect create the app with bundle id `com.tanktiff.tifftok` (App Store Connect > Apps > +), then create an API key (Users and Access > Integrations > App Store Connect API, role App Manager). Download the `.p8` once.
2. Add four repository secrets (Settings > Secrets and variables > Actions): `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (the whole `.p8` file text), `APPLE_TEAM_ID`.
3. Push a tag such as `ios-v0.1.0` (`git tag ios-v0.1.0 && git push origin ios-v0.1.0`) or run the workflow by hand from the Actions tab. The build number is the workflow run number; the version comes from `MARKETING_VERSION` in `project.yml`. The build shows up in TestFlight after Apple's processing (about 10 minutes).

## Push notifications (APNs)

The app asks for permission after the first upload (or Home menu > Turn on alerts) and sends its device token to `POST /api/push/apns`. A tap on a notification opens that episode. Debug and simulator builds use `aps-environment: development`; the TestFlight workflow switches the generated entitlements to `production`, so set `APNS_SANDBOX` off on the Worker for TestFlight builds. The Worker needs `APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID` and `APNS_TOPIC` (the bundle id); see `worker/README.md`. The APNs key is a separate key from the App Store Connect one (Certificates, Identifiers & Profiles > Keys, with Apple Push Notifications service enabled).
