<p align="center">
  <img src=".github/icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Codexex</h1>

<p align="center">Menu bar, iPhone and iPad monitor for AI coding quota windows, reset times and local usage history.</p>

<p align="center">
  <a href="https://magrathean.uk/solutions/codexex/">Website</a> ·
  <a href="https://apps.apple.com/gb/app/codexex/id6762058457">App Store</a> ·
  <a href="https://github.com/magrathean-uk/Codexex/tree/main/docs">Documentation</a> ·
  <a href="https://magrathean.uk/solutions/codexex/privacy/">Privacy</a>
</p>

- Native **macOS** menu bar app with an iPhone and iPad companion, written in Swift and SwiftUI.
- A bundled **Rust** helper handles sign-in and quota requests behind a sandboxed XPC service.
- Tokens, quota history and local session analysis stay on the device. The Keychain holds saved API credentials and the iPhone and iPad sign-in; the Mac app keeps its ChatGPT sign-in in an owner-only file inside its sandbox container.
- Talks to ChatGPT and the OpenAI API. The optional iOS Live Activity registers an encrypted push token with `push.magrathean.uk`, which receives no account, quota or usage data; see [PRIVACY.md](PRIVACY.md).

## Getting the app

Codexex is on the [App Store](https://apps.apple.com/gb/app/codexex/id6762058457) for Mac,
iPhone and iPad. It needs macOS 26, iOS 26 or iPadOS 26, or a later version.

## Documentation

The [documentation index](docs/index.md) links the runbook, architecture notes, legal
notices and the [privacy notes](PRIVACY.md). [Usage and data handling](docs/usage.md)
covers sign-in modes, local activity and the optional companion scripts.
[Architecture](docs/architecture.md) holds the repository map and widget behaviour.

To test the code and regenerate the Xcode project, run from the repository root:

```bash
swift test
cargo test --manifest-path Helper/CodexexHelper/Cargo.toml
xcodegen generate --spec project.yml
```

Project rules for contributors are in [AGENTS.md](AGENTS.md); the contribution workflow
is in [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md) and support in
[.github/SUPPORT.md](.github/SUPPORT.md).

## Features

- Reported 5-hour quota, weekly allowance and reset timing in the macOS menu bar and popup.
- Extra-usage credits shown next to subscription quota when a balance is reported.
- Native iPhone and iPad quota views, Preview Mode and an optional Live Activity.
- Home Screen widgets for quota and API balance.
- On-device usage history and forecasts on Mac, iPhone and iPad.
- Local session analysis on macOS: token burn, project and model activity, context-window pressure.
- Sign in with a ChatGPT subscription (device-code flow) or with OpenAI API access.
- Optional quota notifications and appearance settings on Mac, iPhone and iPad, and launch at login on macOS.

Quota and forecast values are informational and can be delayed, rounded or unavailable.

## Screenshots

<p>
  <img src="AppStore/Screenshots/2026-10-ios/framed-final/en-US/iphone/01-quota.png" width="200" alt="Quota view on iPhone">
  <img src="AppStore/Screenshots/2026-10-ios/framed-final/en-US/iphone/03-history.png" width="200" alt="Usage history on iPhone">
  <img src="AppStore/Screenshots/2026-10-ios/framed-final/en-US/iphone/05-settings.png" width="200" alt="Settings on iPhone">
</p>

More are in [AppStore/Screenshots](AppStore/Screenshots/2026-10-ios/framed-final/en-US).

## Security

Report vulnerabilities privately; see [SECURITY.md](.github/SECURITY.md).

## Licence

Proprietary; all rights reserved. See [LICENSE](LICENSE) and [NOTICE](NOTICE). Codexex
is independent from OpenAI, Anthropic and Apple.

## Credits

Built by [Magrathean UK](https://magrathean.uk). The helper uses crates from
[openai/codex](https://github.com/openai/codex) under Apache-2.0; the full inventory is in
[third-party notices](docs/legal/third-party-notices.md).
