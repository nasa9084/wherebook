# Releasing

How builds get from this repository to TestFlight and the App Store. There is no Mac: everything is built and signed on GitHub Actions (`.github/workflows/testflight.yml`).

## Uploading a build

Actions → "Upload to TestFlight (Wherebook)" → Run workflow on `main` (or `gh workflow run testflight.yml --ref main`). The build appears in App Store Connect after ten-odd minutes of processing; it can then be tested through TestFlight and chosen for an App Store version.

- Manual runs only: never on PRs or pushes. On a branch other than `main`, the job is skipped
- The version is `MARKETING_VERSION` in `project.yml` (the workflows do not override it). The build number is the run number + 100 (`BUILD_NUMBER_OFFSET`; the first builds were uploaded from nasa9084/capsulets, so numbers must stay larger). "Re-run" of a failed run reuses the same number, so start a new run to upload again
- Export compliance is answered by `ITSAppUsesNonExemptEncryption = NO` in `Info.plist`

## How signing works

- `xcodebuild archive` does not sign (`CODE_SIGNING_ALLOWED=NO`) and gets no API key
- After archiving, each bundle is ad-hoc signed (no certificate) with its target's entitlements, because export only carries over the entitlements embedded in the archive's signature. `$(…)` in the entitlements is expanded from build settings, and the workflow checks that they made it into the signature
- Only `xcodebuild -exportArchive` signs: automatic signing with `-allowProvisioningUpdates` and the App Store Connect API key (method `app-store-connect`, destination `upload`). The distribution certificate is Apple's [cloud-managed certificate](https://developer.apple.com/help/account/create-certificates/cloud-managed-certificates/), so no private key reaches CI
- Why not sign during archive: on a fresh CI machine there is no private key for an "Apple Development" certificate, so xcodebuild created a new one through the API on every run until it hit the account limit. `CODE_SIGN_IDENTITY="Apple Distribution"` for the archive alone conflicts with automatic signing ([Forums 713058](https://developer.apple.com/forums/thread/713058))
- There are no external package dependencies, so no third-party code is built in the signing step

## Secrets and settings

- GitHub environment `testflight` (deployment branch: `main` only): `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (the whole .p8 file). They are visible only to the upload job, never to `build.yml` / `test.yml`, which run code from PRs. The key is written to a file only inside the signing and upload steps and deleted afterwards
- The App Store Connect API key is a Team Key with the **Admin** role. The role table says App Manager can upload, but API keys have no setting for "Access to Cloud Managed Distribution Certificate", and non-Admin keys are reported to fail with cloud-managed certificates ([Forums 698117](https://developer.apple.com/forums/thread/698117))
- The team ID is `APP_STORE_TEAM_ID` at the top of `project.yml` (not a secret)
- If the secrets or the team ID are missing, the workflow does nothing and exits without an error

## iCloud (automatic backup to iCloud Drive)

The app's entitlements (`Apps/LocationLogApp/LocationLogApp.entitlements`) use the iCloud container `iCloud.tech.web-apps.wherebook` with iCloud Documents. Set it up once in [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list) before uploading a build that has it:

1. Identifiers → "+" → iCloud Containers → description "Wherebook", identifier `iCloud.tech.web-apps.wherebook` → Register
2. Identifiers → the App ID `tech.web-apps.wherebook` → turn on iCloud (with CloudKit support) → Edit/Configure → tick `iCloud.tech.web-apps.wherebook` → Continue → Save (confirm the warning that profiles become invalid)
3. Nothing else: the export step makes new App Store profiles with iCloud (automatic signing)

The container cannot be deleted or renamed once registered. Nothing needs to be set in App Store Connect.

## Troubleshooting

- "You haven't been given access to cloud-managed distribution certificates": the key is not Admin. If it still happens with Admin, Apple may need to update the account ([Forums 810658](https://developer.apple.com/forums/thread/810658))
- "No profiles for …": the App ID registered with Apple must match the Bundle ID in `project.yml` exactly, including case; also check the team ID
- "maximum number of certificates": old "Created via API" development certificates have piled up (from the earlier signing method). Revoke the unused ones
- "Provisioning profile … doesn't support the iCloud capability" / "doesn't include the com.apple.developer.icloud-container-identifiers entitlement": the iCloud container is not registered or not assigned to the App ID (see "iCloud" above)
- "No suitable application records were found": the app record is missing in App Store Connect (it cannot be created through the API), or the Bundle ID differs

## Privacy manifest

`Apps/LocationLogApp/PrivacyInfo.xcprivacy` declares no tracking and no collected data. The only required-reason API in the code is UserDefaults, read only by the app itself (`CA92.1`). When adding code that uses another required-reason API (file timestamps, system boot time, disk space, …), add it there; Apple reports missing ones by email after an upload.

## App Store screenshots

Taken with made-up records by the "Screenshots" workflow; see [testing.md](testing.md#app-store-screenshots).
