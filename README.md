<p align="center">
  <img src=".github/icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Codexex</h1>

<p align="center">See how much of your ChatGPT and Codex allowance is left, when it resets and how fast you are using it.</p>

<p align="center">
  <a href="https://magrathean.uk/solutions/codexex/">Website</a> ·
  <a href="https://apps.apple.com/gb/app/codexex/id6762058457">App Store</a> ·
  <a href="https://github.com/magrathean-uk/Codexex/tree/main/docs">Documentation</a> ·
  <a href="https://magrathean.uk/solutions/codexex/privacy/">Privacy</a>
</p>

- Native **macOS** menu bar app with an iPhone and iPad companion, written in Swift and SwiftUI.
- Both apps sign in and read quota with the same Swift code, which on the Mac runs inside a sandboxed XPC service.
- Sign-in, quota history and local session analysis run and are stored on the device. The Keychain holds saved API credentials and the ChatGPT sign-in.
- Backups of an iPhone or iPad include the usage history and settings. The sign-in and the saved API credentials cannot move to another device with such a backup. On a Mac, both are in the login Keychain, which is not synchronised but can move to another Mac with Migration Assistant or a restored login Keychain.
- Talks to ChatGPT and the OpenAI API. The optional iOS Live Activity registers the device's push token with `push.magrathean.uk`, which encrypts the token for storage and receives no account, quota or usage data.
- Sends crash reports and daily anonymous usage counts to Magrathean's own servers, `crash.magrathean.uk` and `data.magrathean.uk`. The app has no setting for this; [PRIVACY.md](PRIVACY.md) describes what is sent.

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
xcodegen generate --spec project.yml
```

Project rules for contributors are in [AGENTS.md](AGENTS.md); the contribution workflow
is in [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md) and support in
[.github/SUPPORT.md](.github/SUPPORT.md).

## Features

- Reported 5-hour quota, weekly allowance and reset timing in the macOS menu bar and popup. An account that has only a weekly limit shows only that one.
- Extra-usage credits shown next to subscription quota when a balance is reported.
- Native iPhone and iPad quota views, Preview Mode and an optional Live Activity.
- Home Screen widgets for quota and API balance, and Lock Screen widgets for quota.
- On-device usage history and forecasts on Mac, iPhone and iPad.
- Local session analysis on macOS: token burn, folder and model activity, context-window pressure.
- Sign in with a ChatGPT subscription (device-code flow), connect an OpenAI API key, or both.
- Optional prepaid API balance check. It is unofficial, off by default and may breach OpenAI account terms; the app explains the risk before you switch it on.
- Optional quota notifications and appearance settings on Mac, iPhone and iPad, and launch at login on macOS.

Quota and forecast values are informational and can be delayed, rounded or unavailable.

## Security

Report vulnerabilities privately; see [SECURITY.md](.github/SECURITY.md).

## Licence

Proprietary; all rights reserved. See [LICENSE](LICENSE) and [NOTICE](NOTICE). Codexex
is independent from OpenAI, Anthropic and Apple.

## Credits

Built by [Magrathean UK](https://magrathean.uk). Crash reports use
[sentry-cocoa](https://github.com/getsentry/sentry-cocoa); the licences are in the
[third-party notices](docs/legal/third-party-notices.md).
