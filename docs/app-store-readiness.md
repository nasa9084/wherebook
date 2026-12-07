# What is left before the App Store release

The remaining work to release Wherebook on the App Store (via TestFlight along the way), and who does it (**owner** = the repository owner, in Apple's accounts and web UIs / **code** = changes to this repository).
Written on 2026-12-01 from Apple's documentation (moved over from the same document in nasa9084/capsulets, keeping only the Wherebook parts). Things that could not be confirmed in Apple's documentation are marked "unconfirmed", and personal judgment is marked "(opinion)".

## Targets and IDs

| Target | What it is | Permissions and extensions |
| --- | --- | --- |
| `LocationLogApp` | Wherebook, the location-log app | Location (Always) and background location (relaunch on significant location changes; no visit monitoring). No App Group, no extensions |

- The Bundle ID is `tech.web-apps.wherebook` (`LOCATIONLOG_APP_BUNDLE_ID` at the top of `project.yml`). There is no App Group
- The home-screen name is Wherebook in every language, Japanese included (`INFOPLIST_KEY_CFBundleDisplayName`; no localized `InfoPlist.strings`). In-app screen titles are decided separately. The App Store name (up to 30 characters) can be set separately in App Store Connect
- App Store names are limited to 30 characters ([App Review Guidelines 2.3.7](https://developer.apple.com/app-store/review/guidelines/)) and must not duplicate other apps. A Bundle ID cannot be changed after release
- This repository was split out of nasa9084/capsulets. Kanaria (the keyboard) and Capsulets live in their own repositories

## Common

| Task | Who | Status |
| --- | --- | --- |
| Join the Apple Developer Program; decide the name and Bundle ID | Owner | Done (Bundle ID `tech.web-apps.wherebook` decided 2026-12-04) |
| Signing on CI and uploading to TestFlight (see "Uploading to TestFlight" below) | Owner (steps below) + code | Done (first successful upload 2026-12-05) |
| Privacy manifest (`PrivacyInfo.xcprivacy`) | Code | Done (see "Privacy" below) |
| "App Privacy" answers in App Store Connect | Owner | Not yet (expected to be "Data Not Collected"; see "Privacy" below) |
| Privacy policy URL (required both in App Store Connect and inside the app) | Owner (App Store Connect) + code (in-app link) | Page: https://privacy.web-apps.tech/#wherebook. In-app link: Settings → このアプリについて. App Store Connect: not yet |
| Export compliance (encryption) | Code (done) + owner to confirm | `ITSAppUsesNonExemptEncryption = NO` is set |
| Screenshots, description, keywords, category, support URL, age rating | Owner | Not yet. Drafts in [app-store-listing.md](app-store-listing.md); support URL https://wherebook.web-apps.tech/ |
| Icon | Owner decides, code swaps it in | Done (2026-12-07) |

### Uploading to TestFlight (no Mac, CI only)

How it works (code is done):

- `.github/workflows/testflight.yml`. It runs only when triggered manually from Actions (`workflow_dispatch`; never on PRs or pushes). If run on a branch other than main, the job is skipped
- Secrets live in the GitHub environment `testflight` and are visible only to the `upload` job of this workflow. They are never passed to the jobs in `build.yml` / `test.yml` (which run code from PRs). The API key is written to a file only inside the signing and upload steps and deleted afterwards
- If the secrets or the team ID are missing, the workflow does nothing and exits without an error
- Signing: `xcodebuild archive` does not sign (`CODE_SIGNING_ALLOWED=NO`, no API key). Only `-exportArchive` signs, with automatic signing via `-allowProvisioningUpdates -authenticationKeyPath/-authenticationKeyID/-authenticationKeyIssuerID` (method `app-store-connect`). The distribution certificate is Apple's cloud-managed certificate ([Cloud-managed certificates](https://developer.apple.com/help/account/create-certificates/cloud-managed-certificates/)), so the private key never reaches CI. xcodebuild creates the profiles. The export `destination` is `upload`, so it goes straight to App Store Connect
  - Signing during archive needs an "Apple Development" certificate. A fresh CI machine has no private key for it, so xcodebuild created a new development certificate through the API on every run until it hit the limit and failed (2026-12). Using `CODE_SIGN_IDENTITY="Apple Distribution"` for the archive alone does not work with automatic signing ("conflicting code signing identity"; [Forums 713058](https://developer.apple.com/forums/thread/713058))
  - Export only carries over the entitlements embedded in the archive's signature (unsigned bundles lose things like App Groups). So after archiving, each bundle is ad-hoc signed (no certificate) with its target's entitlements before export. `$(…)` in the entitlements is expanded from build settings, and the workflow checks that they made it into the signature
- The version is `1.0`, and the build number is this workflow's run number + 100 (`BUILD_NUMBER_OFFSET`; builds 1–4 were uploaded from nasa9084/capsulets, so numbers must be larger). It increases with every upload. "Re-run" of a failed run reuses the same number, so start a new run with Run workflow to upload again
- The team ID is `APP_STORE_TEAM_ID` at the top of `project.yml` (it goes into `DEVELOPMENT_TEAM`). It is not a secret, so it is in the repository
- There are no external package dependencies, so no third-party code is built in the signing step

API key role (confirmed in Apple's documentation):

- According to the table in [Program Roles](https://developer.apple.com/help/account/access/roles/): uploading builds is allowed for Account Holder, Admin, App Manager, and Developer; registering App IDs for Account Holder, Admin, App Manager, and Developer (Developer only when allowed to use Certificates, Identifiers & Profiles); creating distribution profiles for Account Holder, Admin, and App Manager; creating cloud-managed certificates (other than Developer ID) for Account Holder, Admin, App Manager, and Developer
- However, using cloud-managed certificates requires the per-person permission "Access to Cloud Managed Distribution Certificate" (on the Cloud-managed certificates page above: "Additional permissions are available in App Store Connect"), and API keys have no field for it. There are reports that non-Admin keys fail with "You haven't been given access to cloud-managed distribution certificates" while Admin keys work ([Forums 698117](https://developer.apple.com/forums/thread/698117); no answer from Apple)
- **Conclusion: create a Team Key with the Admin role.** App Manager is enough according to the table, but is not expected to work with cloud-managed certificates for the reason above. Only the Account Holder and Admins can create keys
- (If you do not want an Admin key on CI) Creating the distribution certificate (.p12) and profile by hand, storing them in secrets, and signing manually would let an App Manager key handle the upload alone. That means more secrets and rotating the certificate every year (it expires after one year). The current workflow does not support this setup

What the API can do and what is done by hand (confirmed in Apple's documentation):

- **The app (the App Store Connect app record): created by hand.** The App Store Connect API has no create (POST) for Apps, only read and update; the docs point to [Add a new app](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app) ([Apps](https://developer.apple.com/documentation/appstoreconnectapi/apps)). Uploads fail without the record
- Bundle ID (App ID): can be created through the API (`POST /v1/bundleIds`), and automatic signing in xcodebuild creates it if missing. But the Bundle ID must be chosen when creating the app in App Store Connect, so creating it by hand first is simplest
- App Group: Wherebook does not use one

Owner's steps (in this order; never put key contents in chats or PRs). **All done (steps 1–5 on 2026-12-04, steps 6–7 on 2026-12-05).** The Apple-side steps (1–3a) were done together with Kanaria while in nasa9084/capsulets. The environment in step 4 also exists in this repository. The team ID is in `project.yml`:

1. [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list) → Identifiers
   0. **IDs registered with Apple must match `project.yml` exactly, including case** (Bundle IDs are matched case-sensitively)
   1. Register an App ID (Explicit): `tech.web-apps.wherebook`. Turn on no capabilities (no App Group)
2. [App Store Connect](https://appstoreconnect.apple.com/) → Apps → + → New App. Platform iOS, primary language Japanese, Bundle ID `tech.web-apps.wherebook` from above, any SKU (e.g. `wherebook`). The name is the one shown on the App Store (must not duplicate other apps; tweak it if taken)
3. App Store Connect → Users and Access → Integrations → App Store Connect API → Team Keys → +. Any name (e.g. `GitHub Actions`), access **Admin**. Note down three things: the key ID, the Issuer ID at the top of the page, and the .p8 file (**it can be downloaded only once**)
3a. (No longer needed) The archive used to create development profiles, which required registering a device in [Devices](https://developer.apple.com/account/resources/devices/list). The archive no longer signs, so this is not needed
4. GitHub → Settings → Environments → New environment → name it `testflight`
   1. Deployment branches and tags → Selected branches → add only `main`
   2. Add three environment secrets: `ASC_KEY_ID` (key ID), `ASC_ISSUER_ID` (Issuer ID), `ASC_KEY_P8` (the full contents of the .p8 opened as text, from `-----BEGIN PRIVATE KEY-----` to `-----END PRIVATE KEY-----`)
   3. (Optional) Adding yourself as a required reviewer makes every run wait for your approval before the key is handed over
5. Provide the team ID (Team ID in [Membership details](https://developer.apple.com/account#MembershipDetailsCard), 10 characters) and set it as `APP_STORE_TEAM_ID` in `project.yml`
6. Actions → "Upload to TestFlight (Wherebook)" → Run workflow (main)
7. The uploaded build shows up in TestFlight in App Store Connect (processing takes ten-odd minutes). The export compliance question is skipped thanks to `ITSAppUsesNonExemptEncryption = NO`. Add yourself as an internal tester to install it from the TestFlight app

Troubleshooting:

- Permission error about "cloud-managed distribution certificates": check that the key's role is Admin. If it still happens with Admin, there is a case where Apple had to update the permissions ([Forums 810658](https://developer.apple.com/forums/thread/810658); fixed by contacting Developer Technical Support)
- "No profiles for ...": check that the App ID from step 1 matches (including case) and that the team ID is correct
- "maximum number of certificates": development certificates created by earlier archives ("Apple Development" certificates marked "Created via API" in the Certificates list) have piled up. Revoke the unused ones (this does not affect apps already on the App Store)
- "No suitable application records were found": the app from step 2 is missing, or the Bundle ID differs

- Xcode: since 2026-04-28, apps uploaded to App Store Connect must be built with Xcode 26 or later and the iOS 26 SDK or later ([Upcoming requirements](https://developer.apple.com/news/upcoming-requirements/?id=04282026a)). CI uses the newest installed Xcode (27), which satisfies this. The minimum OS is iOS 17.0, above the required iOS 13
- Builds warn "All interface orientations must be supported unless the app requires full screen" (the app is iPhone-only and portrait-only). Whether this is a problem for App Store submission is unconfirmed

### Privacy

- Privacy manifest: `Apps/LocationLogApp/PrivacyInfo.xcprivacy` is included ([Describing use of required reason API](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)). "No tracking, no data collected"
  - The only required-reason API in the code is UserDefaults (read only by the app itself, `CA92.1`)
  - File timestamps, system boot time, and disk space are not used (file size via `fileSizeKey` is not covered)
  - Unconfirmed: the reason codes and the API list could not be checked on Apple's page directly; they were checked against a copy of Apple's page ([gist](https://gist.github.com/mironal/9169633fb09c06c2f8f781ebe01644b7), 2024-02) and [Microsoft's explanation](https://learn.microsoft.com/dotnet/maui/ios/privacy-manifest). If something is missing, Apple sends an email on upload
- "App Privacy" answers (**owner**): "collect" means transmitting data off the device in a way that makes it accessible to the developer or third parties for longer than needed to serve the request; data handled only on the device is not "collected" ([App privacy details](https://developer.apple.com/support/app-privacy-on-the-app-store))
  - Only location points are recorded (stays are not recorded; stay records from earlier versions are deleted at launch). Location records stay on the device. Exporting a backup only saves a file to a place the owner chooses in Files
  - The only network traffic is the optional automatic backup: when the user signs in with Google and turns it on, the monthly files go straight from the device to the user's own Google Drive (scope `drive.file`; no developer server). The developer never receives the data
  - (opinion) This is storage the user chose for their own data, not collection by the developer, so "Data Not Collected" still looks like the answer. Unconfirmed: Apple's page does not address backups to the user's own cloud account directly. If in doubt, declaring "Location → Precise Location, App Functionality, not linked to identity, not used for tracking" is the conservative choice
  - Google OAuth: the consent screen is published to production (refresh tokens in testing mode expire after 7 days). Branding uses https://wherebook.web-apps.tech/ and https://privacy.web-apps.tech/#wherebook

## The location-log app

| Task | Who |
| --- | --- |
| Explain on screen what the "Always" permission is used for before asking for it | Code (done: the permission is asked only after choosing a recording detail in Settings, under the explanation) |
| Explain the background location use in the review notes (including how to reach the screen that shows the records) | Owner (draft in [app-store-listing.md](app-store-listing.md)) |
| Confirm on a device that the app is usable with "While Using" or "Don't Allow" | Owner (device) |

- Background execution must be used only for its intended purpose (location) ([2.5.4](https://developer.apple.com/app-store/review/guidelines/)). Location should be used only when directly relevant to the features, with the purpose explained in the app (5.1.5). The usage descriptions (`NSLocation…UsageDescription`) are in place
- Apps should offer an alternative to people who do not grant permission (5.1.1(iv)). The settings screen says that with "While Using" the app still records while it is open
- (opinion) Apps that use location in the background at all times are often asked for reasons or a video during review. Stating in the review notes that records never leave the device should help

## Moving data

After switching to the paid team, the app is expected to install as a new app even with the same Bundle ID (unconfirmed), and separate apps cannot read each other's storage. Data is moved by exporting and importing a file (there is no automatic migration).

| App | Export / import | Not carried over |
| --- | --- | --- |
| Wherebook | Settings → Backup (as before) | The recording-detail setting (choose it again) |

From "Ashiato" in Capsulets on SideStore, export a backup there and import it in this app.

## Only verifiable on a device or with a paid account

- How the app behaves with "While Using"
- Importing an exported file in another app (via Files / Google Drive)
- The automatic Google Drive backup: signing in, the first upload of every month, the background runs (when iOS actually wakes the app), and the Wi-Fi-only setting
- ~~Signing on CI and uploading to TestFlight~~ (verified 2026-12-05)
