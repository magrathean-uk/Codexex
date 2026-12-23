# Codexex

Codexex is a macOS menu bar app with an iPhone and iPad companion. It shows how much of a ChatGPT Codex plan is used, when each window resets and how fast the allowance is going. It is proprietary, ships through the App Store, and this repository is public.

## Layout

- `Sources/CodexMeterCore/`: models, parsing, formatting, freshness rules and service contracts, compiled for both platforms.
- `Sources/CodexMeterApp/`: the Mac app. `Support/` holds the model, history, notifications and XPC client; `UI/` and `Windows/` hold the views.
- `Sources/CodexMeteriOS/`: the iPhone and iPad app. It signs in and fetches quota itself, in Swift, without the helper.
- `Sources/CodexMeterWidgets/`: Home Screen widgets and the Live Activity views.
- `Sources/CodexDesign/`: colours, type and motion for the iOS app.
- `Sources/CodexexXPCService/` and `Helper/CodexexHelper/`: the Mac helper boundary. A sandboxed service starts the Rust helper, which does the device-code sign-in and the quota requests.
- `Packages/`: copies of two telemetry packages that are maintained elsewhere. Report a defect in them instead of fixing it here, because the next copy overwrites the change.
- `Tests/`: Swift tests for core, the Mac app, the XPC service and the iOS app. The helper's tests are in its crate.
- `Scripts/`, `script/`: helper build and embedding, release checks, store captures and the optional companion hooks.
- `AppStore/`, `fastlane/metadata/`: entitlements, export options, screenshots and store text.
- `docs/`: architecture, usage, runbook and legal notes. `docs/index.md` lists them.
- `Prototypes/MatrixQuota/`: a web sketch of the Matrix theme with its own `AGENTS.md`. Nothing in it ships.

`project.yml` is the source of the generated Xcode project. The iOS target also compiles files from `Sources/CodexMeterApp/` (listed under `CodexMeteriOS` in `project.yml`), so a change to one of them has to build on both platforms.

## Commands

Run these from the repository root.

```sh
# Core and Mac app tests; add --filter CodexMeterCoreTests for core alone
swift test

# Helper tests (local mock server only)
cargo test --locked --manifest-path Helper/CodexexHelper/Cargo.toml

# The dependency check that CI runs
cargo deny --manifest-path Helper/CodexexHelper/Cargo.toml check licenses bans sources

# After any change to project.yml, or to the list of files in a target
xcodegen generate --spec project.yml

# Mac app, XPC service and embedded helper (this also builds the helper)
xcodebuild -project CodexMeter.xcodeproj -scheme CodexMeterApp -destination 'platform=macOS' build

# XPC service tests, which `swift test` does not include
xcodebuild -project CodexMeter.xcodeproj -scheme CodexMeterApp -destination 'platform=macOS' test -only-testing:CodexexXPCServiceTests

# iPhone, iPad and widgets; use an installed simulator, or `build` instead of `test` to compile only
xcodebuild -project CodexMeter.xcodeproj -scheme CodexMeteriOS -destination 'platform=iOS Simulator,name=<device>' test

# After a change to a companion script; works in a temporary folder
bash Scripts/check-codexex-companions.sh
```

The Mac build compiles the helper with the rustup `stable` toolchain. There is no linter or formatter configuration. CI covers only the Rust helper and code scanning, so a green pull request does not show that the apps build or that their tests pass.

## What must stay true

- Keep the reported usage window, the time a reading was taken and the account it belongs to visible through parsing, storage and display. People plan their work around these numbers, and a number without them can be wrong without looking wrong.
- An unavailable reading is not zero usage. Keep it optional up to the view, and say that it is unavailable.
- Readings, history, forecasts and reminders of one account never mix with those of another.
- A change to any of this is tested with stale data, with a reset boundary and with a switch between two synthetic accounts, because those are the cases that have gone wrong.
- Fixtures, screenshots and issues use made-up accounts only. This repository is public, and session logs and quota history describe a real person's work.
- Tokens, API keys and account details never reach a log, a crash report, a usage event, the push relay, the widgets' shared storage or the diagnostics copy. The relay gets a push token and an opaque installation credential, and its wake-up carries no content.
- The XPC service accepts only the signed app, and widgets read only display values from the App Group. A shortcut around either one gives another process the person's sign-in.
- `PRIVACY.md`, both `PrivacyInfo.xcprivacy` files and the store text describe what the apps send. A new host, event or field comes with a proposed change to them in the same pull request.
- `project.yml` holds the version and build number in three places (all targets, the iOS app, the widgets). They have to match, or the store rejects the build.
- The helper's crates from `openai/codex` are pinned by Git revision and by `Cargo.lock`. Build and test with `--locked`, because an unlocked run can pick a set that upstream never tested. A new Rust source file is also added to both helper script steps in `project.yml`, or Xcode does not rebuild the helper when it changes.

## Take care on a person's own machine

- Running the Mac app uses the sign-in, quota and session logs of whoever is logged in. Use Preview Mode, `swift test` or the iOS simulator when you need to see something, and never copy what a live copy shows.
- `script/build_and_run.sh` quits every running copy of Codexex before it builds. Ask first.
- `Scripts/install-codexex-companions.sh` rewrites the person's own Codex hooks and configuration. Run it only when they ask for it.
- Tests and checks never call a live provider, the push relay or the telemetry hosts, and never read or change the login Keychain, the saved preferences, the real history or the person's temporary folder. A Mac test runs as the person who starts it, so give the code under test a stand-in for each of these.

## What needs separate approval

- Archiving, uploading, submitting, tagging or releasing a build, or replacing one. Keep earlier signed archives, submission receipts and store material as they are, because they are the only proof of what shipped.
- Store text, screenshots and price, licence files, legal notes and the wording of `PRIVACY.md`.
- A new sign-in flow, a new use of an undocumented endpoint, or a wider reach of the billing web view.
- New telemetry, a new dependency, or a payment or subscription feature.
- A command that removes or rewrites a person's stored history.

## Where decisions and state live

- `docs/architecture.md` explains the parts and `docs/development/runbook.md` the build, the helper packaging and the release steps. Read the runbook before a release task.
- `project.yml` holds the current version, `fastlane/metadata/` the store text, and GitHub issues the open work.

## Done means

The checks for the changed area ran and passed: `swift test` for core and Mac code, the `CodexexXPCServiceTests` for the XPC service, the helper tests for the crate, an Xcode build of every app that compiles a changed file, and the iOS tests for the phone. The report names the device types that were exercised and anything that was not run. The documents and privacy text match the change, and nothing was published.
