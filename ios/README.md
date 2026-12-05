# Portcullis iOS (native)

SwiftUI port of the Expo app in `../app`. See ARCHITECTURE.md §5.2.

- `Portcullis.xcodeproj` / `Portcullis/`: the app target (screens, components, theme, `Resources/Localizable.xcstrings`).
- `PortcullisKit/`: Swift package — `PortcullisDevice` (BLE, Noise, OPAQUE, trust, pinned sessions; ported from
  `app/modules/portcullis-device/ios`), `PortcullisAPI` (generated client), `PortcullisCore` (flows, reducers, query
  layer, dependencies), `PortcullisMedia` (Nuke/AVPlayer sources, and the live
  video stream: `WS /camera/live` decoded with `AVSampleBufferDisplayLayer`, see `api/live-video-v1.md`).

```sh
cd ios/PortcullisKit && swift test          # 164 Core + 35 device tests on macOS
cd ios/PortcullisKit && xcodebuild test -scheme PortcullisKit-Package -skipPackagePluginValidation \
  -destination 'platform=iOS Simulator,name=iPhone 17'   # the same tests on the simulator (CI)
cd ios && xcodebuild -project Portcullis.xcodeproj -scheme Portcullis \
  -destination 'generic/platform=iOS Simulator' -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO build
ios/scripts/lint.sh                        # SwiftLint, strict (CI); `--fix` autocorrects
node ios/scripts/convert-i18n.mjs          # regenerate the catalog from the Expo strings (migration only)
```

SwiftLint is configured in `.swiftlint.yml` (relaxed further for tests and `OpaqueInterop`). Its version is pinned by
the `SwiftLintPlugins` package dependency, so no separate install is needed.

Contract notes: `api/openapi.yaml` was adjusted for the generator (nullable `type: [T, 'null']` instead of
`anyOf` with null, `items` instead of `items: false`, `unknown` added to display-only `recordingStatus` enums).
Icons are SF Symbols instead of Lucide (mapping in ASSETS.md). Previews (`Components/Previews.swift`)
replace Storybook and run on the swift-dependencies preview values.

Not yet verified on a physical iPhone: BLE setup, APNs, universal links, media proxy playback.

## Releasing to TestFlight

Run the **Release iOS (native)** workflow (`.github/workflows/release-ios-native.yml`, manual trigger). It runs
`fastlane beta` (`ios/fastlane/Fastfile`): imports the signing identity into a temporary keychain, switches the
`Portcullis` target to manual signing for the Release build only, sets the build number to the latest TestFlight
build + 1 (shared with EAS uploads of the Expo app, same bundle identifier), archives, and uploads. The lane refuses to
run outside CI because it replaces the default keychain.

Repository secrets (the CI key never manages certificates, so it needs no Admin role):

| Secret | What |
| --- | --- |
| `IOS_DIST_CERT_P12_BASE64` | Apple Distribution certificate with its private key, exported as `.p12`, base64 |
| `IOS_DIST_CERT_PASSWORD` | Password of that `.p12` |
| `IOS_APPSTORE_PROFILE_BASE64` | App Store provisioning profile for `com.sventschui.portcullis`, base64 |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | App Store Connect API key (Developer role; App Manager if uploads are refused) |
| `ASC_KEY_P8_BASE64` | That key's `.p8` file, base64 |

One-time setup on a Mac signed in to the team:

1. Create a distribution certificate **dedicated to CI** (do not export the one Xcode uses locally). Distribution
   certificates are team-wide and cannot be scoped to an app; a separate one can be revoked after a leak without
   breaking local signing (revoking does not affect apps already on the App Store). Apple allows only a few per team.
   The key never enters your login keychain. In a private scratch directory:

   ```sh
   umask 077 && mkdir -p ~/portcullis-ci-signing && cd ~/portcullis-ci-signing
   openssl req -new -newkey rsa:2048 -nodes -keyout ci.key -out ci.csr -subj "/CN=Portcullis CI"
   ```

   - developer.apple.com → Certificates → **+** → *Apple Distribution* → upload `ci.csr` → download the
     certificate as `distribution.cer` into the same directory.
   - Bundle key and certificate into a `.p12`. The SHA1/3DES options keep it importable by macOS `security`, which
     the lane uses (both the system LibreSSL and Homebrew OpenSSL accept them):

   ```sh
   openssl x509 -inform der -in distribution.cer -out distribution.pem
   openssl pkcs12 -export -inkey ci.key -in distribution.pem -name "Portcullis CI" -out portcullis-ci.p12 \
     -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1   # prompts for the export password
   base64 -i portcullis-ci.p12 | gh secret set IOS_DIST_CERT_P12_BASE64
   gh secret set IOS_DIST_CERT_PASSWORD                          # paste the export password
   ```

   - Delete the directory once the secrets are set (`rm -rf ~/portcullis-ci-signing`). GitHub holds the only copy;
     if it is ever needed again, revoke the certificate and create a new one.
2. developer.apple.com → Profiles → new **App Store Connect** profile for `com.sventschui.portcullis`, selecting
   **only the CI certificate**. This profile is what limits the certificate to Portcullis builds. The App ID must have
   Push Notifications and Associated Domains enabled (see
   `Config/Portcullis.entitlements`). Download it, then `base64 -i Portcullis_AppStore.mobileprovision | pbcopy`.
3. App Store Connect → Users and Access → Integrations → App Store Connect API → **Team Keys** → new key, name e.g.
   "Portcullis CI", access **Developer** (App Manager only if uploads or the build-number lookup are refused). Use a
   team key, not an individual one: an individual key always carries your own (Account Holder/Admin) permissions,
   while a team key gets just the role picked here and can be revoked on its own. The first team key needs the
   Account Holder to request API access once. Download the `.p8` (possible only once), note the Key ID and the Issuer
   ID shown above the list, then `base64 -i AuthKey_XXXX.p8 | pbcopy` and delete the file.
4. Add the remaining values with `gh secret set NAME` (pasting the clipboard): `IOS_APPSTORE_PROFILE_BASE64`,
   `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8_BASE64`.

Renewal: the profile and certificate expire after a year. Regenerate the profile (and the certificate when it
expires), then update the two secrets. A new App ID capability also needs a regenerated profile.

If the secrets leak: revoke the CI certificate and the API key (App Store Connect → Integrations), delete the profile,
and check TestFlight for unexpected builds. Then repeat the setup above.
