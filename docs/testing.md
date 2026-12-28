# Testing

There is no Mac, so tests run only on GitHub Actions (`.github/workflows/test.yml`).

## Test targets

| Target | What it covers | Host app |
| --- | --- | --- |
| `AppUnitTests` | The app's logic (searching, backup, and storage of location records; the offline parts of Google sign-in and the Drive backup) | `AppTestHost` |
| `LocationLogAppUITests` | Wherebook launches and shows its screen, and asks for no location permission on launch or when opening Settings | `LocationLogApp` (the same target that is distributed) |
| `ScreenshotUITests` | Not a test: takes the App Store screenshots (see below). Not in any suite | `LocationLogApp` (Debug) |

- `AppTestHost` is a plain app that contains the app's logic (no App Group, same as Wherebook). It has no screen and does not start recording
- It is for tests only and is not part of the distributed app. Its Bundle IDs are `tech.web-apps.wherebook.tests.*` (used only on the simulator)
- Tests that launch `LocationLogApp` get the app to launch from the test target (dependencies in `project.yml`, via `XCUIApplication()`).
  No Bundle ID is written in the tests, so changing the IDs at the top of `project.yml` needs no test changes
- Tests that launch `LocationLogApp` are built with a separate scheme (`AppLaunchTests`), not the `Tests` scheme used for PRs

## Build check (`.github/workflows/build.yml`)

Apart from the tests, `build.yml` also runs on every PR and push to main. It distributes nothing (distribution happens only when `testflight.yml` is run manually).

- `build` job: builds Wherebook (scheme `Wherebook`) as an unsigned Release build
- Then it checks the app's Info.plist and contents (PrivacyInfo.xcprivacy is present, iPhone only, Bundle ID, location usage descriptions and background location, the Live Activity widget as the only extension, the home-screen name is Wherebook with no localized override, and so on). The job fails if anything differs
- It shares nothing with the test workflow (no caches or artifacts)

## What runs when

| When | Suites |
| --- | --- |
| PRs and pushes to main | `unit app-launch` |
| Nightly at 2:23 JST | `all` (one job per suite) |
| Manual | Whatever you choose |

- There are no external package dependencies, so builds are short. The time taken is in the Actions run Summary (run duration)
- Suites
  - `unit`: `AppUnitTests`
  - `app-launch`: launch checks for Wherebook (`LocationLogApp`) itself
  - `all`: `unit` and `app-launch`
- Unit test and UI test suites run in separate `xcodebuild test-without-building` invocations (the build happens only once)
- UI tests rerun only the failed tests once (the simulator occasionally fails to launch the app). A test fails only if it fails both times. Tests that passed on the rerun show up as `Test Case ... failed` in the log
- A failed nightly run stays in Actions as a failed run
- Setting the repository variable `UI_TESTS_ON_PUSH` to `false` stops `app-launch` on PRs and pushes, leaving only `unit`
- When something fails, the run's `test-results` artifact contains the `.xcresult` bundles

## Running manually

In Actions → Test → Run workflow, choose the branch and enter the suites to run (space-separated, e.g. `unit app-launch`).

```sh
gh workflow run test.yml --ref <branch> -f suites="unit app-launch"
```

## Adding tests

- Anything that can be checked through logic goes in unit tests (`Tests/AppUnitTests/`). They are fast and stable
- Only what needs real interaction with the screen goes in UI tests. Wait for the display to change instead of waiting a fixed time
- New test classes are picked up by the existing suites automatically
- New files placed in a folder listed in `project.yml` join that target
- When adding a test hook to production code, make sure it changes nothing unless a test sets it

## App Store screenshots

`.github/workflows/screenshots.yml` takes the App Store screenshots: Actions → Screenshots → Run workflow (it also runs on PRs that change the screenshot setup). Each matrix job (display × language) uploads five images (`01-by-time`, `02-by-map`, `03-settings`, `04-daily-counts`, `05-backup`) as `screenshots-<display>-<language>`, such as `screenshots-medium-en`. The language is `ja` or `en`:

| Display | Simulator | Size | App Store Connect slot |
| --- | --- | --- | --- |
| `medium` | iPhone … Pro | 1206 × 2622 | iPhone with Dynamic Island (medium display), the required one |
| `large` | iPhone … Pro Max | 1320 × 2868 | iPhone with Dynamic Island (large display) |
| `duo` | iPhone Duo | 1398 × 2034 | iPhone Duo, outer display |

- The records are made up (`Sources/Wherebook/DemoData.swift`, compiled into Debug builds only). Launching with `-WherebookDemoData` replaces the records and a few settings, opens the by-time screen on the demo day, and stops recording (so the simulator's own location is not added). The demo lists only the places of each walk around central Tokyo; the paths between them come from Apple Maps' walking directions, looked up on a first launch with `-WherebookDemoGenerate` that saves the records and quits
- `Tests/Screenshots/ScreenshotTests.swift` launches twice (generate, then take the screenshots) and keeps each screenshot as an attachment. The language is passed from `take-screenshots.sh` as `TEST_RUNNER_SCREENSHOT_LANGUAGE` and the app is launched with `-AppleLanguages` for it; the labels the test taps are listed per language in the test. `.github/scripts/take-screenshots.sh` picks the simulator (general iOS runtimes first, then device-specific ones such as iPhone Duo's), fixes the status bar at 9:41, sets the location to Ueno Park, grants "Always", runs the test (retrying once if the app fails to launch), and exports the attachments. It fails unless all five images were taken
- The iPhone Duo simulator boots folded and cannot be unfolded from the command line or XCTest, so its inner display (2007 × 2853) is not captured

## Languages

The app is in English and Japanese. The strings are in `Sources/Wherebook/Localizable.xcstrings`. The keys are the Japanese text written in the code, and each key lists its English translation and its Japanese (the same text as the key; without it, the build makes no `ja.lproj` and Japanese devices see English). The location usage descriptions are in `Apps/LocationLogApp/{en,ja}.lproj/InfoPlist.strings`. The development region is English, so a device in a language the app lacks shows English.

- A new Japanese string in the code needs its English translation and its Japanese in the catalog. The build workflow checks this (`.github/scripts/check-localization.py`). Text built with `String` (not a SwiftUI title) needs `String(localized:)`
- The unit tests run in Japanese (the `Tests` scheme), so their expected display strings are Japanese; `LocalizationTests` reads the English strings from `en.lproj`
- The launch test runs in Japanese, English, and German (which falls back to English)
