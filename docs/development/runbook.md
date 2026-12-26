# Codexex Runbook

The version and build numbers for each target are in `project.yml`. Regenerate
the Xcode project after changing them. Check the
[App Store listing](https://apps.apple.com/gb/app/codexex/id6762058457) for
the current store version, availability and pricing.

## Architecture map

- `Sources/CodexMeterCore/` owns quota models, formatting, binary lookup, and service contracts.
- `Sources/CodexMeterApp/Support/` owns auth state, usage history, launch-at-login, XPC client, and menu bar model.
- `Sources/CodexMeterApp/UI/` and `Windows/` own popup, settings, onboarding, and status item presentation.
- `Helper/CodexexHelper/` is the Rust helper for ChatGPT sign-in, implemented as an OAuth device-code flow, and quota reads.
- `Sources/CodexexXPCService/` is the sandbox-safe bridge that launches the helper inside the app bundle.

## Build loop

Building the apps needs:

- Xcode with the iOS 27 SDK. The deployment target is iOS 26, but the widgets read
  an environment value that iOS 27 introduced, so an older Xcode cannot compile
  them. `Package.swift` needs Swift 6.4, which Xcode 27 brings.
  The current design was checked with Xcode 27.3.
- XcodeGen. The repository does not record which version generated the project, so
  read the project diff after regenerating it.
- rustup with the `stable` toolchain and both Apple targets:
  `rustup target add --toolchain stable aarch64-apple-darwin x86_64-apple-darwin`

Run the commands below from the repository root.

Swift package tests:

```bash
swift test
```

Rust helper tests:

```bash
cargo test --manifest-path Helper/CodexexHelper/Cargo.toml
```

The helper takes four crates from one `openai/codex` commit, which
`Helper/CodexexHelper/Cargo.toml` pins. To update it, move all four revisions
together, compare the `[patch.crates-io]` list with the upstream workspace, and
follow [Keeping this page current](../legal/third-party-notices.md#keeping-this-page-current),
including the version and crate counts in `NOTICE`. Reqwest stays on `0.12`
because the upstream custom-CA builder exposes that version's client types.
Keep the committed lock file: upstream pins Rama `0.3.0-alpha.4`, and its
`rama-error`, `rama-macros`, and `rama-utils` must stay on the matching alpha
versions. Their stable `0.3.0` releases are incompatible with this cohort.
Use `--locked` for repeatable verification and packaged helper builds.

Regenerate the Xcode project after `project.yml` changes:

```bash
xcodegen generate --spec project.yml
```

`Package.swift` is a local development and package-test adapter. Keep Xcode target wiring in `project.yml`.

Use builds and tests as the Swift typecheck gate. The existing
[helper workflow](../../.github/workflows/cargo-deny.yml) runs the Rust helper
tests and the `cargo-deny` licence, dependency-ban, and source checks on pushes
and pull requests to `main`. It does not build or test the apps or the Swift
package. No standalone formatter or linter configuration is supplied.

The workflow also lists advisories in its log, including those for unmaintained and
yanked crates, but they do not fail it. The security alerts open on GitHub in
December 2026 are in crates that the pinned Codex revision brings in. Codex
0.180.0 still requires the affected versions and no lockfile change or patch
override can replace them, so only a later release of Codex or of its
dependencies can clear them:

- `hickory-proto` and `hickory-resolver` come only through the network proxy crate
  (`codex-network-proxy`), whose Rama `0.3.0-alpha.4` needs hickory `0.25`.
- `tar` comes only through the feedback crate (`codex-feedback`), which pins `=0.4.45`.
- `opentelemetry_sdk` belongs to telemetry exporters that the helper never starts.
- `jsonwebtoken` serves agent-identity sign-in and the network proxy.
- `crypto-bigint` `0.5` comes with `p256` `0.13` from the `age` and `hpke` crates.
- `curve25519-dalek` `4.1.3` is flagged for its AVX-512 backend, which a build
  with the stable toolchain does not compile.
- `heapless` comes through the Git libraries (`gix`), and `basic-toml` through
  the translation macros of `age`.
- `zbus_names` and `zvariant` serve the Linux keyring and are not in the Mac build.
- `chrono` is marked unmaintained. The helper also uses it directly, and Codex
  requires it either way.

The helper does not use the network proxy, the feedback upload or the telemetry
exporters.

Look into an alert for any other crate, above all for the TLS and HTTP crates.

## Local Codex usage path

Codexex reads official local Codex session logs under `~/.codex/sessions/`.
It parses `token_count` events, local rate-limit fields, project/model context, command counts, and context-window metadata.
This is separate from ChatGPT sign-in: authenticated quota responses provide account allowance data; local sessions provide token-usage context. Session totals are not a complete billing record.

The local reader stays sandbox-safe and does not read browser state, cookies, private APIs, or token stores.
It can surface:

- session, folder and model token burn (today and week in the status script only)
- cache-read pressure
- heavy shell/tool loops
- expensive max-model requests with small output (whole sessions in the status script)
- local reset-window, plan, and context-window pressure hints when present in session logs
- missing local sessions

## Companion commands

These are optional local helpers:

```bash
Scripts/codexex-status.sh
Scripts/check-codexex-companions.sh
Scripts/install-codexex-companions.sh
```

`codexex-status.sh` emits JSON derived from local session logs, including token totals, session summaries, usage signals, reset windows, plan type, and context-window pressure. The hook command records event metadata: event, working directory, tool, session ID, turn ID, and status. Working directory paths and identifiers can still be sensitive. It appends one JSONL file per day under `CODEXEX_HOOK_LOG_DIR`, or `$XDG_STATE_HOME/codexex/hooks` when that is unset, or the temporary directory when neither is set.

The installer uses `CODEX_HOME`, or `~/.codex` by default. It backs up an existing `hooks.json`, then replaces the `SessionStart`, `PermissionRequest`, `PostToolUse`, and `Stop` entries with Codexex commands. It may also back up and append a feature setting to an existing `config.toml`. Review those changes and the resulting TOML before using the hooks; installation is optional and changes user configuration. The installer copies `codexex-hook-event.sh` into the same folder and the commands run that copy, so the checkout can move. Run the installer again after the script has changed.

Build or test the app target:

```bash
xcodebuild -project CodexMeter.xcodeproj -scheme CodexMeterApp test
```

`script/build_and_run.sh` builds the Mac app and opens it. It writes to
`.build/xcode` unless `XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE` name
other folders. It fails before stopping or building the app if an output path is
relative or unwritable, or if an external output volume is unmounted or its
output parent is on another device.

The iOS target is wired through the `CodexMeteriOS` scheme in `project.yml`.
Pick an installed simulator destination before running iOS tests.

## iOS Live Activity

Widgets have separate `Subscription quota` and `API balance` configurations,
each supporting small and medium sizes; the subscription widget also supports
the circular, rectangular and inline Lock Screen sizes. The phone publishes a
display-only atomic App Group cache; the extension never reads credentials or
calls a provider. Successful source refreshes reload the timelines, while future
entries age the cached observation. Installed widgets also qualify for
BGAppRefresh without an active Live Activity. Keep the app and widget extension
provisioned for `group.com.magrathean.CodexexApp`.

WidgetKit timeline requests and BGAppRefresh grants are opportunistic, not a
five-minute polling guarantee. The existing relay still uses silent app wakes
while a live activity is registered; it does not send direct ActivityKit or
WidgetKit content pushes. API-only Live Activity content is not implemented.

Live Activity starts explicitly from the iOS dashboard or Settings after a valid quota refresh.
While it runs, the app schedules on-device background refresh and registers
for background notification wakes at the configured relay endpoint. The
registration request carries an APNs token, its environment, and an opaque
installation credential. It does not carry OpenAI credentials, account
identity, quota, or usage history. The relay's documented data handling is in
[PRIVACY.md](../../PRIVACY.md); its server implementation and deployment are outside
this repository.

After a wake, the phone attempts a direct quota refresh and updates the
activity. ActivityKit is requested with `pushType: nil`: these are app wake
notifications, not direct ActivityKit content pushes. Timing is controlled by
iOS. Tapping a stale activity opens Codexex and requests a manual refresh.
The activity shows account quota, not Mac-only session-log token usage.
Silent wakes fetch subscription quota without waiting for API billing requests.
BGAppRefresh also fetches quota first. It then checks the API balance only when the API
balance widget is installed and the billing sign-in with balance access can answer.
Settings shows `Background updates` as Disabled, Pending or Registered; only an
accepted relay registration is Registered. Reopening the app retries both SDK
token registration and a pending relay request without discarding its retry. An
unchanged token that the relay accepted less than a day ago is not sent again.
`Test background update` requests a content-free wake for this installation only,
then instructs the owner to background the app. The relay delays delivery by
15 seconds and limits tests to once a minute. A successful request is not a
successful phone refresh; inspect the subsequent local receipt.

The card's Updated time comes from the last quota snapshot fetched on the
device; receiving a wake alone does not advance it. For physical-device
verification, all builds overwrite `Library/Caches/CodexexAPNsWake.json`
inside the app container with only the most recent wake's timestamps and
result. A `refreshed` receipt must have a `snapshotCapturedAt` after
`receivedAt`. Read only this file when checking delivery; it contains no
account, token, quota, or history. Settings also displays the last wake outcome.
APNs acceptance, registration renewal, and an unchanged percentage alone do
not prove that a background quota refresh completed.

Relevant history: `73f4632` (2026-08-09) repaired shared ActivityAttributes,
duplicate recovery and stale retention; `a3875d5` (2026-08-11) introduced
background refresh and adjusted freshness timing; `fca7629` (2026-08-26)
serialized ActivityKit work and rejected older completions after newer updates,
sign-out or reset. Relay commit `4b8b0963` (2026-09-26) prevented delayed invalid
token responses from deleting renewed registrations. The Home Screen widget
work also removes the requirement for an active Live Activity before an
installed widget can obtain a BGAppRefresh grant.

On 2026-10-13, a scoped aggregate query found no Codexex registrations in the
live relay. The existing distributed 6.1.1 build's container was inaccessible.
A new signed development build was installed and launched on the paired iPhone
after enabling the app and extension's matching App Group and APNs provisioning.
Enrollment and a fresh on-device background receipt must be checked separately;
a successful installation is not evidence of either.
The subsequent signed-device self-test received HTTP 202. The local receipt
records a wake at 22:54:46 BST and a newer quota observation about 0.63 seconds
later; an immediate retry returned 429. A subsequent Home Screen launch/test
received HTTP 202 at 23:15:14 BST. Its local receipt recorded `appState: background`
at 23:17:38 BST and a new quota observation at 23:17:39 BST, confirming refresh
while the app was backgrounded. The roughly 143-second delay is not a delivery
deadline. Protected data was available, so this receipt does not establish locked
execution. Diagnostic exports remain on the phone and contain no tokens,
installation IDs, provider IDs or quota values.

See Apple's [widget refresh guidance](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date),
[background notification guidance](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app),
and [Live Activity lifecycle](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities).

## Menu bar presentation

Settings opens at Accounts, with separate subscription and API setup. General,
Appearance, Data and About use native sidebar navigation and controls. On iOS,
grouped Settings separates Accounts, Appearance, Live Activity, Data and About;
API key, balance and report setup each has a dedicated form. Onboarding and device
sign-in use native navigation and focused actions. Custom stage transitions use
short opacity changes and honor Reduce Motion.

`SettingsDesignRenderTests` captures the Mac groups and setup stages in light and
dark appearance when `SETTINGS_DESIGN_RENDER_OUTPUT` names an existing output
folder. It uses isolated preferences and API preview mode. Review the captured
layouts alongside signed-phone navigation; compilation alone does not verify
touch targets, VoiceOver or device text scaling.

The macOS status item shows the main Codex 5-hour value when OpenAI reports that
window, regardless of plan name, and the weekly value beside it unless Settings
turns that off.
With a quota snapshot, the popup presents the reset dashboard, reported credits,
the last check and refresh controls. Settings → Data → Local activity contains
the Sessions folder access status, the chooser and Stop Reading, which also deletes
the saved index. The popup shows a Local activity
section once a scan has started, with or without a quota snapshot. Quota history
and forecasts are in the popup's History section on the Mac and in a separate
Usage history view on iPhone and iPad.

## Helper and XPC flow

- Prebuild script: `Scripts/build-codexex-helper.sh`
- Embed/sign script: `Scripts/embed-codexex-helper.sh`
- Helper crate: `Helper/CodexexHelper/`
- XPC service target: `Sources/CodexexXPCService/`

The normal path is:

1. Xcode prebuild compiles the helper in release mode.
2. The helper binary is staged in derived data.
3. The service target embeds that helper into its own `Contents/Helpers/`, and the app target refreshes that copy in the bundled XPC service. The app's own `Contents/Helpers/` holds none.
4. The embed script signs it when code signing is enabled, with the hardened runtime unless the build has only the local identity `-`.
5. The app talks to the helper through the bundled XPC service.

After a change of `Helper/CodexexHelper/Cargo.lock` or of the Sentry pin, run
`Scripts/generate-third-party-notices.py` with a checkout of the pinned sentry-cocoa
revision. It writes the licence texts that both apps show under About.

The hardened runtime applies only to a build with a real signing identity. On the
signed archive, confirm before a release that the helper starts and sign-in works.

Release builds follow Xcode's `ARCHS`: the helper is compiled for both
`arm64` and `x86_64`, then combined before signing. Keep both Rust standard
library targets installed (`aarch64-apple-darwin` and
`x86_64-apple-darwin`) so the helper matches the universal macOS app. The
build uses the `stable` rustup toolchain for both Cargo and rustc by default;
set `CODEXEX_RUSTUP_TOOLCHAIN` to select another installed toolchain or
`CODEXEX_RUSTUP_BIN` to select a specific rustup executable. The staged helper
is stripped with Apple's `strip` after its slices are combined; set
`CODEXEX_STRIP_BIN` only when selecting another compatible Apple strip tool.

`CodexAppServerProbe` in core is a legacy parity path only. App Store builds should stay on the helper plus XPC path.

## Release inputs

- Privacy text: `PRIVACY.md`
- App Store text bundle: `fastlane/metadata/up-6762058457/`. Rewrite both `whats_new.txt`
  files for each release; they name the version in `project.yml`.
- App entitlements: `AppStore/`

Keep review-facing copy in those files. Do not recreate `FEATURES.md`, `APP_REVIEW.md`, or ad hoc release notes.

### Store pictures

Before the next version is submitted, retake every set from the release commit. Most pictures in `AppStore/Screenshots/2027-01-ios27/` were taken before the redesign of 19 December 2026 and show an older popup, dashboard, history and settings on Mac, iPhone and iPad. No picture shows the menu bar meter, a widget, the Live Activity or a notification, so add pictures of those. `capture.zsh` has no scenes for these four yet: `all` only retakes the existing ones. Add each scene to `CodexiOSStoreRenderTests` or `MacStoreCaptureTests` and its caption to `copy/<family>.json` first.

The script needs ImageMagick (`magick`) and `asc-screens` besides the build tools. Check that `magick -version` answers before you start, because the script replaces the raw pictures before it first calls it.

```bash
SIMULATOR=<booted iOS simulator UDID> zsh AppStore/Screenshots/2027-01-ios27/capture.zsh all
```

The Mac capture test now shows the whole popup, with made-up readings. The [notes beside the set](../../AppStore/Screenshots/2027-01-ios27/README.md) describe the captures; record the new date and commit there.

## Packaging

The repo has no StoreKit products, entitlement-gated premium paths, paywall,
subscription, or in-app purchase target. Do not add one without approved product
identifiers, review copy, restore-purchase UX, and StoreKit tests.

Preview Mode must remain useful regardless of pricing so App Review can inspect
the reset dashboard, refresh controls, notifications settings, and account settings offline.

### Archive and export

Run the release smoke and the applicable checks above first. Set
`CODEXEX_SCHEME` to `CodexMeteriOS` or `CodexMeterApp`, and
`CODEXEX_DESTINATION` to `generic/platform=iOS` or `generic/platform=macOS`
respectively. Set `CODEXEX_PACKAGE_DIR` to a fresh directory outside the checkout
for this candidate. From the repository root, archive and export in one subshell:

```bash
(
  set -eu
  umask 022
  xcodebuild -project CodexMeter.xcodeproj \
    -scheme "${CODEXEX_SCHEME:?set scheme}" \
    -destination "${CODEXEX_DESTINATION:?set destination}" \
    -archivePath "${CODEXEX_PACKAGE_DIR:?set package directory}/Codexex.xcarchive" \
    archive
  xcodebuild -exportArchive \
    -archivePath "$CODEXEX_PACKAGE_DIR/Codexex.xcarchive" \
    -exportPath "$CODEXEX_PACKAGE_DIR/export" \
    -exportOptionsPlist AppStore/ExportOptions-AppStoreConnect.plist
)
```

The subshell limits `umask 022` to packaging. Prepare any temporary signing key
outside the archive and export directories in a private directory under
`umask 077`. When automatic provisioning requires an API key, add `-allowProvisioningUpdates`,
`-authenticationKeyPath`, `-authenticationKeyID` and
`-authenticationKeyIssuerID` to the applicable `xcodebuild` invocation using
that private key path. Remove temporary key material after use. Inspect the
exported app and extension versions and signing before recording the candidate
receipt.

Then upload the debug symbols, once for the iOS archive and once for the Mac
archive. Without them a crash report shows addresses instead of function names:

```bash
Scripts/upload-dsyms.sh codexex "$CODEXEX_PACKAGE_DIR/Codexex.xcarchive"
```

The script needs an upload token in `SENTRY_AUTH_TOKEN` and `sentry-cli` or
`sentry` on the path.

Crash reports arrive at `crash.magrathean.uk` and usage counts at
`data.magrathean.uk`. The apps follow `https://data.magrathean.uk/config.json`,
which can stop both for every installed copy without an app update. They send
nothing unless `usage` and `crash` are `true` there, at the top level and in the
entry `codexex`, and read it again at most once an hour.

On 27 November 2026, the first macOS package was rejected with error 90255:
the archive inherited umask 077, leaving CodeResources and the embedded profile
unreadable to other users. The successful recovery made the archive readable,
then re-exported it.

## Review smoke path

1. Launch the app.
2. Use `Preview Mode` or start ChatGPT sign-in from Settings.
3. Confirm the popup shows the reset dashboard: any plan leads with a reported 5-hour reset; an account with only a weekly window leads with weekly allowance and progress. Check that stale data is identified and the Refresh control works.
4. Confirm the settings window can sign out, change refresh cadence, switch System/Light/Dark appearance, and toggle menu bar labels.

## Scripted release smoke

Run the release guard before archiving:

```bash
Scripts/release-smoke.sh
```

This combines static checks, helper tests, and toolchain/build-settings checks. It is not full UI proof and can compile Rust test artifacts. It checks the project source of truth, App Store entitlements, helper build/embed wiring, `LSUIElement`, review metadata, privacy text, the versioned helper protocol markers, and the legacy-probe compile flag. It also preflights both macOS Rust targets, runs helper tests with that same rustup toolchain, and checks that the versions in the generated Xcode project match `project.yml` when `xcodebuild` is available.

## Legacy probe quarantine

Direct `codex app-server` capture is excluded from normal shipping builds unless `CODEXEX_ENABLE_LEGACY_PROBE` is explicitly defined. The reducer and payload support types stay in the tree only for that probe, and `CodexSnapshotParityTests` and `CodexSnapshotParsingTests` cover them. They do not test the shipped path. The Mac path is covered by the helper's protocol tests and `CodexServiceContractsTests`, the iPhone path by `CodexRateLimitPayloadMapperTests`.

## Guardrails

- Keep the app menu-bar-only and sandbox-safe.
- Use official Codex interfaces only.
- Do not add alternate sign-in flows, browser scraping, or token extraction. The one
  exception is the optional billing sign-in for the prepaid balance, which is unofficial,
  off by default and starts only after the person accepts its warning. Its limits are in
  [API setup and monitoring verification](api-monitoring.md#optional-unofficial-dollars-remaining);
  do not widen it.
- Update `project.yml` when target wiring changes; update helper scripts when helper packaging changes.
- Do not hand-edit `CodexMeter.xcodeproj`; regenerate it from `project.yml`.
- Do not add project-local Codex hooks; keep generated Xcode protection in the documented `project.yml` workflow.

## Validation scope

Run checks that cover the changed behavior. SwiftPM covers core and macOS package targets; Xcode also covers the XPC host and iOS target wiring. For iOS changes, run the `CodexMeteriOS` scheme against an installed simulator destination. For helper or packaging changes, include helper tests and the release smoke script.

Record the revision, command, result, and any blocker. A source review, passing unit test, or successful archive does not establish UI behavior, device background delivery, or App Store acceptance. Use the review smoke path and physical-device checks where those behaviors changed.
