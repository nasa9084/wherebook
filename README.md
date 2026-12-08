# Wherebook

A personal location-logging app for iOS. It records your location in the background, and lets you look the records up by time or on a map. It records location points only; it does not record stays (CLVisit). Records are kept on the device; the only thing that leaves it is an optional backup to your own Google Drive.

The app target is `LocationLogApp`.

| | Bundle ID |
| --- | --- |
| App | `tech.web-apps.wherebook` |

There is no App Group (there are no extensions to share data with).

## Installing

Wherebook is on the [App Store](https://apps.apple.com/jp/app/wherebook/id6842855283) (Japan). Test builds go out through TestFlight (see `docs/release.md`).

1. Install Wherebook from the App Store
2. Choose "Always" for the location permission to keep recording while the app is closed ("While Using" still records while the app is open)

To move over from "Ashiato" in Capsulets (SideStore), export a backup in Capsulets (Ashiato → Settings → Backup) and import it from the same section in Wherebook. Wherebook names its exports `wherebook-<date>.json`, and it can also import files with the name Capsulets used. Old backups that contain stays can be imported, but the stays are dropped (only the points are imported). Stay records left on the device by earlier versions are deleted once at launch.

## Background recording

When the location permission is "Always", in both the `coarse` and `detailed` recording modes, iOS wakes the app in the background on significant location changes (`startMonitoringSignificantLocationChanges`), relaunching it even if it was terminated. On launch, `LocationRecorder.start()` resumes recording.

## Google Drive backup

Optional (Settings → Backup → Google Drive). Signing in uses OAuth 2.0 with PKCE through `ASWebAuthenticationSession`, with no SDK (`GoogleAuth.swift`); the client is the iOS OAuth client of the Google Cloud project `wherebook` (its ID is in `GoogleAuth.clientID`; not a secret). The only scope is `drive.file`, so the app sees only the files and folders it created. The refresh token is kept in the keychain (this device only).

Records go to the configured folder as monthly files (`YYYY-MM.json.gz`, the same format as a manual export, so they can be imported as they are). The first time a folder is used, every month with records is sent; after that, this month and last month are replaced on each run. A run starts once the scheduled time has passed, when the app becomes active, when iOS wakes it for a location update, or from a background app refresh (`tech.web-apps.wherebook.backup`). The Wi-Fi-only setting is applied with `allowsCellularAccess` / `allowsExpensiveNetworkAccess`.

## Layout

- `project.yml` — XcodeGen spec (`Wherebook.xcodeproj` is generated on Actions; the project file is not committed)
- `Apps/LocationLogApp/` — the app's `@main`, `Info.plist` (location usage descriptions, background mode, localized in `*.lproj/InfoPlist.strings`), and the privacy manifest
- `Sources/Wherebook/` — screens, recording, storage, search, and backup. The UI strings are in `Localizable.xcstrings` (English and Japanese; see `docs/testing.md`). Records are stored at `LocationLog/default.store` in Application Support; settings are stored in the app's own UserDefaults
- `Tests/` — tests, including the App Store screenshot test (see `docs/testing.md`)
- `docs/` — `testing.md` (tests and screenshots), `release.md` (TestFlight uploads and signing)
- `website/` — the app's web page, <https://wherebook.web-apps.tech/> (plain HTML, Japanese at `/`, English at `/en/`)

## CI

- `.github/workflows/build.yml` — on PRs and pushes to main: an unsigned Release build and checks on the app's Info.plist. Distributes nothing
- `.github/workflows/test.yml` — `unit app-launch` on PRs and pushes; `all` nightly and on manual runs (see `docs/testing.md`)
- `.github/workflows/pages.yml` — publishes `website/` to GitHub Pages when it changes on main. The Pages site (source: GitHub Actions, custom domain) is managed in nasa9084/infrastructure. `build.yml` and `test.yml` skip changes that only touch `website/`
- `.github/workflows/screenshots.yml` — manual (and on PRs that change the screenshot setup). Takes the App Store screenshots with made-up records on simulators (see `docs/testing.md`)
- `.github/workflows/testflight.yml` — manual only. Signs a build from main and uploads it to TestFlight, using the secrets in the `testflight` environment. The build number is the run number + 100 (see `docs/release.md`)

## History

This repository was split out of [nasa9084/capsulets](https://github.com/nasa9084/capsulets) at `aad80714bd8cc67e672a45653e5f517cd4df32e7` with `git filter-repo`, keeping the history of the files related to Ashiato.
PR numbers in commit messages from before the split were rewritten to `nasa9084/capsulets#<number>` (they refer to PRs in capsulets).
