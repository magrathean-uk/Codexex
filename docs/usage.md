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
  progress when an account reports no 5-hour window. OpenAI gives Plus and Business
  Standard both limits, and Pro and Business Premium only the weekly one. Go has a
  monthly allowance: the apps show it as "Monthly", and the menu bar as "Quota". The
  widgets, the Live Activity, the forecast and the notifications do not cover it. The
  usage history does not record it either, so the iPhone and iPad app shows no last
  reading at its next start until a check has succeeded.
- On Plus, Pro and Business Standard or Premium, ChatGPT and Codex have shared one
  allowance since 14 December 2026, so the figure also falls when ChatGPT is used for
  more than text replies on Instant. OpenAI rolls this out in stages. See
  [Using Codex with your ChatGPT plan](https://help.openai.com/en/articles/11369540).
- A reset that OpenAI grants, or one that you saved and use, can move the reset time in
  the middle of a period. The apps show the new time after their next check. See
  [How resets work in Codex](https://help.openai.com/en/articles/20001498).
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

## Intel Macs

The Mac app runs on Apple silicon and on the Intel Macs that support macOS 26. On
15 January 2027 OpenAI ends its support for the ChatGPT desktop app, the Codex CLI and
the Codex IDE extension on Intel Macs. Installed copies keep working, according to the
[ChatGPT release notes](https://help.openai.com/en/articles/6825453-chatgpt-release-notes)
of 18 December 2026. Codexex does not need any of them for quota. Local activity reads
the session files that they write, so on an Intel Mac it depends on an unsupported tool
from that date.

## Sign-in modes

- First-use choice of ChatGPT subscription sign-in or OpenAI API access. Public API mode
  checks model access and organization Admin usage/cost reports.
- ChatGPT sign-in uses an OAuth device-code flow. Both apps run the same Swift code; on the
  Mac it runs inside a sandboxed XPC service. The system's proxy settings apply to the
  connection; proxy environment variables do not.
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

### Where the sign-in is kept

On iPhone and iPad the ChatGPT sign-in is in the Keychain of that device only. On the Mac it
is in the login Keychain, like a saved API credential: it is not synchronised, but it can
move to another Mac with Migration Assistant or a restored login Keychain. Earlier versions
of the Mac app kept it in `auth.json` inside the sandbox container. At the first check after
the update the app moves that sign-in to the Keychain and deletes the file. An older version
of the app does not find the moved sign-in. A sign-in that OpenAI no longer accepts is
removed from the iPhone or iPad; the Mac keeps it until you sign in again or sign out.

### Signing out and removing the app

Signing out removes the ChatGPT sign-in from the device and asks OpenAI to revoke it. It
keeps the usage history on the device, stored apart for each account. Readings older than
90 days are deleted at the next start or check, also when nobody is signed in.
After seven days the app keeps only the highest reading of each window in every half hour,
and always the newest reading, which the history shows as the latest one.
Reset App deletes the history together with the settings, the sign-in and the API connection.

Deleting the app does not remove everything. On a Mac, sign out and disconnect the API
connection, or use Reset App, before you delete the app; otherwise the history stays in the
app's container folders, and the ChatGPT sign-in and a saved API credential stay in the
login Keychain. If an earlier version was deleted without an update in between, its sign-in
file is in `~/Library/Containers/com.magrathean.CodexexApp.CodexexXPCService`. On iPhone and
iPad, the ChatGPT sign-in and a saved API credential can stay in the Keychain, and a new
installation would use them again; sign out and disconnect monitoring, or use Reset App,
before you delete the app.

## Optional local companions

The status script inspects local Codex session data. The optional installer writes lifecycle hooks at the user level:

```bash
Scripts/codexex-status.sh
Scripts/install-codexex-companions.sh
```

The installer backs up an existing hooks file and backs up the user configuration when it needs to enable Codex hooks. It replaces entries for the four named lifecycle events it manages. Review the resulting user-level configuration before relying on the hooks; the [runbook](development/runbook.md#companion-commands) describes the changes. Hook metadata can still contain private paths and identifiers.
