# Architecture

## Repository map

- `Sources/CodexMeterCore/` contains shared quota models, formatting, local usage parsing, service contracts, and the ChatGPT sign-in, token renewal and quota requests of both apps.
- `Sources/CodexMeterApp/` contains the macOS menu bar app, onboarding, Settings, history, and local diagnostics.
- `Sources/CodexMeteriOS/` contains the iPhone and iPad app.
- `Sources/CodexMeterWidgets/` contains small/medium Home Screen quota and API-balance widgets, Lock Screen quota widgets and the Live Activity presentation.
- `Sources/CodexexXPCService/` contains the sandboxed XPC service that runs the sign-in and quota code for the Mac app.
- `Scripts/` contains release checks and optional local companion scripts.
- `Tests/` contains Swift and XPC tests.
- `project.yml` is the Xcode project source of truth. `Package.swift` is the Swift Package Manager adapter for local package tests.
- `fastlane/metadata/` contains App Store metadata inputs.

## Sign-in and quota

The Mac app and the iPhone and iPad app use the same Swift code in `Sources/CodexMeterCore/`,
mainly `CodexSignInService.swift` and `CodexCredentialStore.swift`, to sign in with a device
code, renew tokens and read quota. It uses `URLSession` and no third-party package, so the
system's proxy settings apply to the connection and proxy environment variables do not.

On the Mac this code runs inside the sandboxed XPC service
`com.magrathean.CodexexApp.CodexexXPCService`, which accepts only the signed app.
Its `Info.plist` sets `JoinExistingSession`, because a service in a session of its own finds the login
Keychain locked. macOS may ask about the Keychain only during a sign-in; a background check fails instead.
`CodexMacAccountSession.swift` maps the results for the Mac app. The sign-in is kept in the
login Keychain under the service `com.magrathean.CodexexApp.macOS` and is not synchronised.
Earlier versions kept it in `auth.json` inside the sandbox container; the first check after
the update moves it to the Keychain and deletes the file (`CodexLegacySignInFile.swift`).
A sign-in that OpenAI no longer accepts is removed from the iPhone or iPad; the Mac keeps it until a new sign-in or a sign-out.

## Widgets

Home Screen widgets share only display values and observation timestamps through
`group.com.magrathean.CodexexApp`; credentials remain in the app. They update after
app refreshes. An installed widget requests background refresh, independently of
Live Activity, while a check can still read what it shows: a saved sign-in for the quota
widget, a billing sign-in with balance access for the balance widget. iOS controls when
those background requests run. Timelines mark
old observations stale after twice the refresh interval, at least 30 minutes, or after a
quota reset, and never invent a new balance. A reading from more than a minute ahead of the
device clock is stale until the clock catches up. Tap a widget to open the app and refresh. Enable the matching App Group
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
xcodegen generate --spec project.yml
```

See the [runbook](development/runbook.md) for the full build loop, release checks,
and the XPC flow.
