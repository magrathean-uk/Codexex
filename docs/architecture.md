# Architecture

## Repository map

- `Sources/CodexMeterCore/` contains shared quota models, formatting, local usage parsing, and service contracts.
- `Sources/CodexMeterApp/` contains the macOS menu bar app, onboarding, Settings, history, and local diagnostics.
- `Sources/CodexMeteriOS/` contains the iPhone and iPad app.
- `Sources/CodexMeterWidgets/` contains small/medium Home Screen quota and API-balance widgets, Lock Screen quota widgets and the Live Activity presentation.
- `Sources/CodexexXPCService/` contains the sandbox bridge to the helper.
- `Helper/CodexexHelper/` contains the Rust authentication and quota helper.
- `Scripts/` contains helper packaging and optional local companion scripts.
- `Tests/` contains Swift and XPC tests.
- `project.yml` is the Xcode project source of truth. `Package.swift` is the Swift Package Manager adapter for local package tests.
- `fastlane/metadata/` contains App Store metadata inputs.

## Widgets

Home Screen widgets share only display values and observation timestamps through
`group.com.magrathean.CodexexApp`; credentials remain in the app. They update after
app refreshes and request background refresh when installed, independently of
Live Activity. iOS controls when those background requests run. Timelines mark
old observations stale after twice the refresh interval, at least 30 minutes, or after a
quota reset, and never invent a new balance. Tap a widget to open the app and refresh. Enable the matching App Group
for both app and extension when provisioning a signed device build.
API keys and billing sessions can be read once the phone has been unlocked after
a restart. Until then, widgets keep the last observed balance with its original
timestamp, and the age limit alone marks it as old.

## Matrix theme

The optional Matrix theme on iPhone and iPad is native Swift. `CodexiOSMatrixQuotaView.swift`
draws it, `CodexiOSMatrixGeometry.swift` holds its shapes and motion, and
`CodexiOSMatrixPresentation.swift` holds its text and states. These files in
`Sources/CodexMeteriOS/` decide how the theme looks and moves; there is no other design source.

## Build and test

Run commands from the repository root:

```bash
swift test
cargo test --manifest-path Helper/CodexexHelper/Cargo.toml
xcodegen generate --spec project.yml
```

See the [runbook](development/runbook.md) for the full build loop, release checks,
and the helper/XPC flow.
