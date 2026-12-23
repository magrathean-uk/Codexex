# Usage and data handling

Codexex is independent from OpenAI, Anthropic, and Apple. Quota and forecast values are
informational: they can be delayed, incomplete, rounded, unavailable, or different from
the source of truth in your OpenAI account dashboard or invoices.

## What the apps show

- On macOS, the menu bar shows the 5-hour quota value when OpenAI reports one, and
  the weekly value unless Settings turns it off. The connected popup shows quota
  and reset timing, reported credits, the last check and refresh controls.
  Settings includes notifications, appearance and launch-at-login controls.
- The apps show the reported 5-hour quota window when one is available, with weekly
  allowance and reset timing alongside it, and fall back to weekly allowance and
  progress when an account reports no 5-hour window.
- Native iPhone and iPad quota views, Preview Mode, settings, and an optional Live
  Activity for the Lock Screen and Dynamic Island.
- Codex extra-usage credits alongside subscription quota on Mac and iOS, refreshed
  from the same signed-in response when a credit balance is reported.
- On-device quota history and forecasts, in the popup's History section on the Mac and
  in the Usage history view on iPhone and iPad.
- On macOS, Settings → Data → Local activity shows access to the Codex sessions
  folder. The local reader can analyse token burn, folder and model activity (each
  Git worktree is its own folder), cache-read pressure, tool-loop signals and
  context-window pressure when the relevant data is present. Signals and
  context-window pressure describe the last 24 hours and never change the state of
  your quota. The popup shows a Local activity section once a scan has
  started, with or without a quota snapshot. Stop Reading ends local activity and
  deletes what Codexex saved about the folder. Your session files stay as they are,
  and nothing is read again until you choose a folder.

## Sign-in modes

- First-use choice of ChatGPT subscription sign-in or OpenAI API access. Public API mode
  checks model access and organization Admin usage/cost reports.
- ChatGPT sign-in uses an OAuth device-code flow; the macOS app uses a bundled Rust
  helper behind a sandboxed XPC service.
- An optional unofficial credit-balance reader is disabled until the user accepts a
  warning about account restriction, suspension or ban risk. It is not an official or
  provider-approved method. Validated credentials stay in the Keychain. On iPhone and
  iPad they are device-only; on the Mac they are in the login Keychain, which is not
  synchronised but can move to another Mac with Migration Assistant or a restored backup.
  Monitoring never generates content.

## Data handling

Sign-in, token storage, quota requests, quota history, and local session analysis run on
the device. Public API monitoring does not capture website sessions or import browser
cookies. After explicit consent, optional unofficial billing sign-in uses its own persistent
web view to observe the billing page's session authorization; it does not import an existing
browser's cookies or inspect password fields. Codexex does not send
OpenAI credentials, account identity, quota values, or usage history to a Magrathean
account service. The apps do send crash reports to `crash.magrathean.uk` and daily
anonymous usage counts to `data.magrathean.uk`, and they have no setting for this. See
the [privacy notice](https://magrathean.uk/solutions/codexex/privacy/)
and [PRIVACY.md](../PRIVACY.md) for the full picture, including the optional iOS Live
Activity wake path. The runbook records
the [13 October 2026 background refresh receipt](development/runbook.md#ios-live-activity)
and its locked-device limitation.

### Signing out and removing the app

Signing out removes the ChatGPT sign-in from the device and asks OpenAI to revoke it. It
keeps the usage history on the device, stored apart for each account. Readings older than
90 days are deleted when Codexex next opens or updates the history of a signed-in account.
Reset App deletes the history together with the settings, the sign-in and the API connection.

Deleting the app does not remove everything. On a Mac, sign out and disconnect the API
connection, or use Reset App, before you delete the app; otherwise the ChatGPT sign-in and
the history stay in the app's container folders, and a saved API credential stays in the
login Keychain. If you have already deleted it, the sign-in is in
`~/Library/Containers/com.magrathean.CodexexApp.CodexexXPCService`. On iPhone and iPad,
the ChatGPT sign-in and a saved API credential can stay in the Keychain, and a new
installation would use them again; sign out and disconnect monitoring, or use Reset App,
before you delete the app.

## Optional local companions

The status script inspects local Codex session data. The optional installer writes lifecycle hooks at the user level:

```bash
Scripts/codexex-status.sh
Scripts/install-codexex-companions.sh
```

The installer backs up an existing hooks file and backs up the user configuration when it needs to enable Codex hooks. It replaces entries for the four named lifecycle events it manages. Review the resulting user-level configuration before relying on the hooks; the [runbook](development/runbook.md#companion-commands) describes the changes. Hook metadata can still contain private paths and identifiers.
