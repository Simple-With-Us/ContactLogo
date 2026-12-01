# Auto-Update (Sparkle 2)

Owner ruling, Tue, Sep 29, 2026: every fleet Mac app updates itself seamlessly, through Sparkle 2, from signed releases that CI publishes on each merge to `main`.  CodeCaps piloted the pattern; HogHunter carries a live copy; this document is how ContactLogo implements it.

## What Happens

1. A PR merges to `main` and changes the Mac app (`apps/macos/`, `Sources/`, `project.yml`, or the build scripts).
2. `.github/workflows/mac-release.yml` builds an Apple Silicon Release bundle with `xcodegen` + `xcodebuild`, signs it with the Developer ID Application certificate (hardened runtime, secure timestamp, nested code signed inside-out), notarizes and staples the app and the DMG, and writes an appcast whose one item is the new ZIP, signed with ContactLogo's EdDSA key.
3. The workflow publishes a GitHub release tagged `v<VERSION>-build.<N>`, marked latest, carrying `ContactLogo.zip`, `ContactLogo.dmg`, their `.sha256` files, and `appcast.xml`, then confirms the live feed names build N.
4. Every installed copy checks `https://github.com/Simple-With-Us/ContactLogo/releases/latest/download/appcast.xml` once an hour, downloads the new ZIP in the background, verifies its EdDSA signature before unpacking it, and checks that it is signed by the same Developer ID team.
5. As soon as ContactLogo is not the frontmost app, `AppUpdater` installs the update and relaunches.  If the owner is using ContactLogo at that moment, the install waits until they switch away.

Settings shows an "Automatic updates: On/Off" line and a **Check For Updates…** button.  The same command is in the app menu after About.

The iOS companion ships on the same trigger: `.github/workflows/ios-testflight.yml` archives and uploads to TestFlight on every merge to `main` that touches the iOS app (`apps/ios/**`, `Sources/ContactLogoKit/**`, `project.yml`, the ship tooling under `scripts/ios-fleet/`).  It needs no repository variable.  A scheduled catch-up (twice an hour, behind a path gate) ships a merge that landed inside the rate window.  See [iOS TestFlight](#ios-testflight).

## The Pieces

| Piece | Role |
|---|---|
| `project.yml` | Sparkle 2 (`https://github.com/sparkle-project/Sparkle`, from 2.10.0) as an xcodegen package dependency of the `ContactLogoMac` target only. |
| `apps/macos/AutoUpdate.swift` | `AutoUpdateAvailability` (should this build run Sparkle at all) and `AppUpdater` (owns `SPUStandardUpdaterController`, installs as soon as the app is idle). |
| `apps/macos/ContactLogoMacApp.swift` | Starts the updater first thing, adds **Check For Updates…** to the app menu. |
| `apps/macos/SettingsView.swift` | Settings shows the update status line and the check button. |
| `scripts/mac-release-build.sh` | xcodegen + xcodebuild an Apple Silicon Release, embed and assert `Sparkle.framework`, write the Sparkle Info.plist keys, sign inside-out, run `codesign --verify --deep --strict`, notarize with an App Store Connect API key when `NOTARY_KEY_*` are set, and run `spctl --assess` on the stapled app and DMG. |
| `scripts/make_appcast.sh` | Runs Sparkle's `generate_appcast` over one archive and checks the result: one item, EdDSA-signed, pointing at the right URL. |
| `.github/workflows/mac-release.yml` | The release job.  Also builds and verifies (never publishes) on PRs that touch the bundle. |
| `.github/actions/infisical-secrets`, `scripts/infisical-fetch.mjs` | Reads the signing certificate and the Sparkle private key from Infisical with scoped read-only service tokens, with same-named repository secrets as the fallback. |

## Info.plist Keys

`scripts/mac-release-build.sh` writes these into every staged bundle (local `xcodebuild` builds carry none of them, so a dev build never greets the owner with Sparkle's launch alert):

| Key | Value | Why |
|---|---|---|
| `SUFeedURL` | `https://github.com/Simple-With-Us/ContactLogo/releases/latest/download/appcast.xml` | Always the newest release's appcast. |
| `SUPublicEDKey` | `TyN3r1hjY7soNfaw5SCnbpbVLpyY7BKzdE8CyPUpRWg=` | Verifies each archive.  Public, committed in the build script. |
| `SUEnableAutomaticChecks` | true | No "check automatically?" prompt. |
| `SUAutomaticallyUpdate` | true | Download and install without asking. |
| `SUAllowsAutomaticUpdates` | true | Silent installs are permitted. |
| `SUScheduledCheckInterval` | 3600 | Hourly checks. |
| `SUVerifyUpdateBeforeExtraction` | true | EdDSA check before unpacking. |

## Secrets

Names only; no value is ever printed:

- `MAC_CERT_P12_BASE64`, `MAC_CERT_PASSWORD` — the Developer ID Application certificate for team `CC8UTF7ATG`.  Read at runtime from Fleet Secrets (Fleet-OPS Infisical project, `prod`, `/mac-certs`) by the dedicated `mac-release.yml` step, with the scoped read-only token `INFISICAL_MAC_CERTS_READ_TOKEN` and `INFISICAL_FLEET_OPS_PROJECT_ID`.  Same-named GitHub repository secrets are only the `GH_FALLBACK_` path.
- `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` — the App Store Connect API key.  `mac-release.yml` loads Fleet-OPS `prod` `/asc` with `INFISICAL_ASC_READ_TOKEN` in asc-mode, which stages `ASC_KEY_PATH` and does not put the raw PEM in `GITHUB_ENV`.  The TestFlight workflows load that same folder with the same token in plain mode, because `ship-testflight.sh` reads `ASC_KEY_P8` from the environment and does not treat `ASC_KEY_PATH` as a credential.  Those lanes keep same-named repository secrets as `GH_FALLBACK_`.
- `IOS_DIST_P12_BASE64`, `IOS_DIST_P12_PASSWORD` — the Apple Distribution certificate for the iOS archive.  Canonical home is Fleet Secrets (Fleet-OPS, `prod`, `/mac-certs`), read with `INFISICAL_MAC_CERTS_READ_TOKEN`.  Same-named repository secrets are the `GH_FALLBACK_` path.
- `SPARKLE_ED_PRIVATE_KEY` — the EdDSA private key (base64 of the 32-byte seed) that signs each update archive.  Read from the ContactLogo project (`prod`, `/`) with `INFISICAL_CONTACTLOGO_READ_TOKEN`, with the same-named repository secret as the fallback.  Generated 2026-10-15 for ContactLogo; the matching public key is committed above.

With any of them missing the Mac job still builds the bundle and verifies its signature, then skips publishing with a notice that names what is missing.

## Rollback

Every release is a GitHub release with its own appcast; rolling back is publishing the previous build's archive as the new latest (or re-running the workflow from the older commit).  The appcast never carries more than one item, so there is no feed history to rewrite.

## iOS TestFlight

`ios-testflight.yml` is the fleet pipeline (Usage-Monitor, Socratic.Trade, CodeCaps), not a custom script.  It calls `scripts/ios-ship-testflight.sh`, which runs the vendored `scripts/ios-fleet/ship-testflight.sh` for the app key `contactlogo` (bundle `com.contactlogo`, team `CC8UTF7ATG`, App Store Connect app `6804247582`, all in `scripts/ios-fleet/apps.json`).  That script owns the release rules:

- **Version.**  The marketing version and the build number are independent (owner directive 2026-10-24, AFC-517).  `MARKETING_VERSION` is the next patch on the app's train -- `<prefix>.<P+1>`, where `P` is the highest patch App Store Connect already holds on that train for the app's platform, counting both the App Store versions and the TestFlight trains and ignoring the retired `1.0.N (N)` drift trains.  `CFBundleVersion` is the repo's commit count, raised when needed so it stays above every build already in that train and above the app's own builds.  The two numbers never name each other, so App Store Connect no longer shows `1.0.N (N)`.  The committed `project.yml` value is not a source of truth:  the ship script overrides both on the `xcodebuild` line, and the project file is only read to report a disagreement.  UTC `YYYYMMDDHHmm` build stamps are retired.
- **Rate gate.**  One successful ship per app per interval (`DEFAULT_MIN_INTERVAL_SEC` in the script) and a skip when `HEAD` already shipped.  Both stay at the defaults;  never set `IOS_TF_MIN_INTERVAL_SEC` as a standing value.  The last-ship state lives in `~/.cache/ios-fleet` and is carried between hosted runs by `actions/cache`.
- **Ready to install.**  After the upload it runs `ensure-tf-ready`, which declares export compliance on the build that run uploaded, and publishes the mandatory What to Test notes (`IOS_TF_RELEASE_NOTES=1`).
- **Catch-up.**  `scripts/ios-fleet/scheduled-ship-gate.sh` takes the release workflow's full `on.push.paths` list and lets the cron ship when anything in it changed since the last successful ship, so a tooling-only merge a missed push never shipped still goes out.
- **Manual run.**  `workflow_dispatch` ships the current `main`;  its `export_only` input archives and exports without uploading, as a signing check.

The ASC key is read at runtime from Fleet Secrets (Fleet-OPS, `prod`, `/asc`) and the Apple Distribution certificate from `/mac-certs`.  The signing identity is cleared on the archive (`CODE_SIGN_IDENTITY=`), so Automatic signing picks Apple Distribution on the hosted runner.  The in-app update manifest is not published from the hosted runner (`publish-ios-versions.sh` is a stand-in);  refresh it from the Mac if the update prompt should name the new build.

## Mac TestFlight

Owner ask, Sat, Oct 17, 2026 (CL-203): a merge to `main` that changes the Mac app also uploads a fresh TestFlight build of ContactLogo for Mac, with no human step.  Sparkle and TestFlight are two channels for two audiences and both run on the same merge: Sparkle updates the copies installed from the signed GitHub release, TestFlight feeds the Mac App Store Connect record (ASC app 6804248235, bundle `com.contactlogo.macos`, internal testing).

### What Happens

1. A PR merges to `main` and touches `apps/macos/`, `apps/macos-app-store/`, `Sources/`, `project.yml`, or the ship tooling.
2. `.github/workflows/mac-testflight.yml` starts.  A cheap Linux job runs `scripts/ios-fleet/scheduled-ship-gate.sh`;  a push or a manual dispatch always passes it.
3. The macOS job loads the App Store Connect key, the Apple Distribution certificate and the Mac installer certificate from Fleet Secrets (Fleet-OPS, `prod`, `/asc` and `/mac-certs`), imports the certificates into a throwaway keychain, and runs `scripts/ios-fleet/ship-testflight.sh contactlogo-mac`.
4. The ship script regenerates the project with XcodeGen, installs the `ContactLogo for Mac AppStore` profile (`scripts/mac-install-appstore-profiles.sh`), archives the `ContactLogoMacAppStore` scheme, wraps the archive into a signed installer package (`scripts/mac-export-appstore-pkg.sh`), uploads it with `altool`, declares export compliance, and publishes the What to Test note.
5. Marketing version and build number are independent:  the marketing version is the next patch on the app's train (`<prefix>.<P+1>`) and the build number is the repo's commit count, raised above the App Store Connect floor -- so the pair never reads `1.0.N (N)`.

The ship script keeps its own limits: one TestFlight build per app per hour, and a skip when `HEAD` was already shipped.  No workflow sets `IOS_TF_MIN_INTERVAL_SEC`; the `force_ship` dispatch input is a per-run choice that defaults to off.  An hourly `schedule:` tick catches a merge that landed inside the hour of the previous ship, and a bot merge, which GitHub does not turn into a push event.  The tick ships when anything in the release workflow's push filter changed since the last successful ship, so a tooling-only merge still goes out, while a web, Android or docs-only commit never produces a build.

A run on any ref other than `main`, or a dispatch with `validate_only`, builds the signed package and has App Store Connect validate it (`altool --validate-app`) without uploading.

### Why The App Store Build Is A Separate Target

`ContactLogoMacAppStore` compiles the same sources and uses the same bundle id, Info.plist and assets as `ContactLogoMac`, with two differences:

- It does not link Sparkle.  The Mac App Store forbids a self-updating app, and Sparkle's `Autoupdate` and `Updater.app` executables are not sandboxed, which App Store Connect rejects.  `apps/macos-app-store/AutoUpdateStub.swift` replaces `AutoUpdate.swift` and defines the same two names (`AppUpdater`, `AutoUpdateAvailability`), so no call site changes.  Settings shows "Automatic updates: Off" and "Check For Updates…" stays greyed out.
- Its entitlements (`ContactLogoMacAppStore.entitlements`) drop the Sparkle InstallerLauncher mach-lookup exceptions.  Keep the two entitlement files in step for everything else.

Developer ID releases still ship the `ContactLogoMac` target from `mac-release.yml`.

### Signing

Xcode's provisioning service (`developerservices2.apple.com`) answers the fleet App Store Connect key with HTTP 401, so automatic signing cannot work on a hosted runner (found on Socratic-Trade 2026-09-30).  Release for the App Store target therefore signs manually: `CODE_SIGN_IDENTITY = Apple Distribution` and `PROVISIONING_PROFILE_SPECIFIER = ContactLogo for Mac AppStore`, a `MAC_APP_STORE` profile that holds the `group.com.contactlogo` App Group and the Apple Distribution and Mac Installer Distribution certificates.  `scripts/ios-fleet/mac-appstore-profiles.json` maps the bundle id to that profile name and `scripts/mac-install-appstore-profiles.sh` downloads it over the App Store Connect REST API.

The package is built with `productbuild`, not `xcodebuild -exportArchive`, which hangs on `productsign` on hosted runners (CodeCaps #95).

Renewal: the profile and both certificates expire on 2027-06-30.  When the fleet renews the certificates, create a new `MAC_APP_STORE` profile named `ContactLogo for Mac AppStore` for `com.contactlogo.macos` with the renewed Apple Distribution and Mac Installer Distribution certificates (the developer portal, or `POST /v1/profiles` through `scripts/ios-fleet/asc-api.mjs`).  A missing or expired profile fails the ship in `mac-install-appstore-profiles.sh` with a message that says so.

### The Vendored Ship Tooling

`scripts/ios-fleet/` holds the fleet ship tooling, vendored because a hosted runner has no checkout of the fleet's central ship tooling, and both TestFlight lanes ship through it:  the iOS lane (`ios-testflight.yml`, CL-204) with app key `contactlogo`, and this one with `contactlogo-mac`.  `ship-testflight.sh` is the central script plus the ContactLogo deltas listed in its header:  the iOS archive identity override, and the macOS manual-signing path described above (active only for a macOS app whose `apps.json` entry names an `appstoreProfilesMap`).  `asc-api.mjs`, `scheduled-ship-gate.sh`, the two `ExportOptions` plists and `apps.json` (the ship registry) sit beside it, with `mac-appstore-profiles.json`.  `scripts/ios-fleet.sha256` pins all of them;  `bash scripts/ios-fleet-pin.sh --update` refreshes the pin, and the change lands in a reviewed PR.  CI (`ship-tooling`) and the Mac ship job both check the pin.

The two lanes keep separate ship-state caches (`ios-fleet-contactlogo-*` and `ios-fleet-mac-contactlogo-*`).  The key prefixes must not overlap:  a restore matches by prefix, and one lane restoring the other's snapshot would lose its own last-ship record and re-upload.

`scripts/test-ios-scheduled-ship-gate.sh` exercises the gate offline against throwaway git repositories.  `scripts/check-mac-testflight-contract.py` runs in CI and fails when the workflow, `project.yml`, the registry and the profile map stop agreeing (a trigger path dropped, Sparkle linked into the store target, a profile name that no longer matches).

### Checking A Ship

- `gh workflow view mac-testflight.yml` must say `active`.  If the workflow is ever disabled, merges stop reaching TestFlight silently.
- The run's summary lists the marketing version, the build number, and the ship-gate decision.  `ship-gate: skip` is normal inside the hour of a previous ship; the hourly tick ships it later.
- `node scripts/ios-fleet/asc-api.mjs GET "/v1/builds?filter[app]=6804248235&sort=-uploadedDate&limit=3"` (with the App Store Connect credentials in the environment) lists the newest builds; the newest should be `VALID` and recent.

### Owner Actions

- The Mac record needs an internal TestFlight group with the owner in it for the build to appear in the TestFlight app on the Mac.  App Store Connect shows the build either way.
