# Codexex Privacy Policy

Last updated: 24 December 2026

Codexex is a local-first macOS and iOS companion for viewing Codex quota state, reset windows, local usage history, session burn, and forecasts.

The important bit: Codexex does not run a Magrathean cloud service for your OpenAI account or quota data. The app talks from your device to OpenAI/ChatGPT services for sign-in, token refresh, and quota lookup, and to Apple platform services for App Store operation. An optional wake service for iOS Live Activities stores an encrypted APNs device token, a random app-installation credential and, for about a day, a keyed hash of your network address. It receives no OpenAI credential, account identifier, email address, plan, quota value, or usage history. The app also sends crash reports and anonymous usage counts to Magrathean's own servers, as described below. Local history, preferences, preview-mode data, and account state remain on your device and in the backups you make of it, unless you choose to send material to us for support.

## Controller

MAGRATHEAN UK LTD., a company registered in England and Wales (Company No. 16955343) with registered office at 16 Caledonian Court, West Street, Watford, England, WD17 1RY is the controller for personal data we process for our website, support, security, licensing, App Store administration, and customer communications.

OpenAI, Apple, and any other third-party services you use with Codexex are separate controllers or providers for their own services. Your OpenAI/ChatGPT account, subscription, plan, quota, API responses, and account dashboard are controlled by OpenAI, not Magrathean.

## Data processed by Codexex on your device

Codexex may store or process the following on your device:

- ChatGPT/OpenAI sign-in state;
- OAuth access tokens, refresh tokens, account identifiers, email address, plan type, expiry times, and related authentication metadata;
- Codex quota snapshots, reset times, 5-hour, weekly, and 30-day history views;
- local Codex session usage data, project/model/session burn, cache-read pressure, tool-loop signals, model-overkill signals, and forecasts;
- preview-mode settings and sample preview data;
- appearance, onboarding, menu-bar, window, notification, and app preferences;
- local helper/XPC state needed by the macOS app and bundled helper;
- error messages and local logs visible on your machine;
- optional OpenAI API keys, billing-session credentials and selected organization identifiers;
- API validation results, usage and cost reports, and prepaid balance observations;
- optional billing sign-in cookies and website data in the app's own browser storage.

On iPhone and iPad, OAuth tokens are stored in the Apple Keychain for that device only. On the Mac, they are stored in a file inside the app's sandbox container that only your user account may read, and that Time Machine leaves out of backups. Local history and preferences are stored in the app sandbox. Backups of your iPhone, iPad or Mac, including iCloud Backup on iPhone and iPad, include history and preferences.

Each reading in the history carries a hash of the account's email address and, where OpenAI names one, its workspace, so that the readings of different accounts stay apart. The hash is not secret: someone who has the file and guesses the address can confirm the guess.

Saved API credentials are stored in the Keychain and are not synchronised. On iPhone and iPad they are available on that device only. On the Mac they are in your login Keychain, which can move to another Mac with Migration Assistant or a restored backup. API monitoring is separate from ChatGPT subscription sign-in. Optional billing sign-in uses a dedicated persistent browser inside the app. It copies the session token that the billing page at `platform.openai.com` uses. This token gives access to your OpenAI account. Codexex verifies it and keeps it in the Keychain until you replace it or disconnect monitoring. Codexex does not import another browser's cookies or inspect password fields.

On iOS, the app shares quota percentages, reset times, observation timestamps, API balance and preview/stale indicators with its widget extension through a local App Group. This cache contains no credentials, account identifiers, email addresses or session-log paths. The extension does not contact OpenAI.

On iOS, optional quota notifications are local notifications. Codexex decides on your device, from the quota readings it already holds, whether to schedule one with iOS, and nothing about them is sent to Magrathean or any other server. They are off until you turn them on in Settings, which is when iOS asks for permission. They are removed when you turn them off, sign out or reset the app.

Local iOS background diagnostics contain timestamps, registration and refresh outcomes, HTTP status codes, app state, background-refresh availability, protected-data availability and low-power status. They contain no provider credentials, installation secrets, account identifiers, quota values or usage history, and are not uploaded automatically.

When Codexex crashes, hangs or is stopped for using too much memory, or when the system records excessive processor use or disk writing by the app, it sends a report to Magrathean's own crash server, `crash.magrathean.uk` (the open-source sentry-cocoa SDK sending to a self-hosted GlitchTip): the stack trace, the app and system version, the device model and processor type, how much memory there was and how much was in use, how the app was installed, and whether it was in the foreground. It holds no account details, no list of what you touched, and no language or region. Reports hold no provider credentials, account details, usage numbers, user or install ID, device hash or IP address, and are kept for 90 days. There is no setting for this; only Magrathean can stop all uploads, remotely.

Once a day, after the day ends, Codexex also sends anonymous usage counts to Magrathean's own statistics server, `data.magrathean.uk` (Umami): that it was opened that day (with the app and OS version, device class, and the language and region set on the device) and how it is set up (subscription, API key or both, Live Activity on or off, refresh interval, iOS or macOS). Once per installation, the first start that these counts see is counted too, with the app version only. There is no identifier of any kind and no account, usage number or balance. There is no setting for this either; only Magrathean can stop all uploads, remotely. Before it sends anything, the app asks our server whether sending is allowed. It does so when it starts and when you return to it, at most once an hour. On a Mac it also asks when a new day begins. The request carries the name and version of the app and nothing about your device.

## Data we do not collect from the app

Apart from the anonymous crash reports and usage counts above, Magrathean does not collect Codexex analytics, behavioural tracking, advertising identifiers, third-party ad data, cross-app tracking data, or quota history from the app.

Codexex does not send your OpenAI password to Magrathean. The app does not operate a relay for your OpenAI account or quota data. We do not sell personal data.

When you enable the iOS Live Activity, Codexex may register an APNs device token with `push.magrathean.uk`. The app sends the token over an encrypted connection. The service encrypts it for storage and also stores a one-way token fingerprint and a random installation credential. To limit abuse, the service stores a keyed hash of your network address (for IPv6, of its /64 network) with a request count and the times of the requests, and deletes it 24 hours after the last request. We do not link these values to your OpenAI account. The service sends content-free background wake notifications; your device then contacts OpenAI directly.

## Authentication

Codexex uses a ChatGPT/OpenAI sign-in flow. The app requests a device/user code, asks you to complete approval through the OpenAI/ChatGPT flow, exchanges the approved code for tokens, and refreshes tokens when required. The app uses those tokens to request quota and usage information for the signed-in account.

Your OpenAI password is handled by OpenAI's sign-in flow. Magrathean does not receive it.

## Network communication

Codexex may connect to:

- OpenAI/ChatGPT endpoints for authentication, token refresh, quota lookup, account selection, API access validation, organization usage and cost reports, optional billing reads, and related responses;
- Apple services for App Store distribution, purchase state where applicable, updates, platform crash reporting where handled by the operating system, and platform operation;
- `push.magrathean.uk`, hosted on Cloudflare, to register, renew or remove an APNs token, which the service encrypts for storage, and to request a test of the content-free iOS Live Activity wake notifications;
- `crash.magrathean.uk`, Magrathean's own crash server, to send the crash reports described above;
- `data.magrathean.uk`, Magrathean's own statistics server, to read the remote switch and to send the anonymous usage counts described above;
- other Magrathean websites only when you open legal, support, release-notes, or product links;
- support channels only when you deliberately send us a message or support material.

OpenAI, Apple, Cloudflare, your network provider, and infrastructure between your device and those endpoints may process connection metadata such as IP addresses under their own terms and privacy notices. Magrathean's own servers also see the IP address of a connection while they answer it. Crash reports do not contain it, and the wake service keeps only the keyed hash described above. Magrathean does not add app analytics or behavioural tracking to the wake service.

## Support data

If you email us, open a support request, report a security issue, or send logs/screenshots, we process the contact details and content you provide so we can respond, troubleshoot, protect the product, and keep records of the request.

Do not send OAuth tokens, refresh tokens, private account data, source code, customer data, or regulated data unless we have agreed a secure support route.

## Legal bases

For personal data we process as controller, we rely on:

- contract where processing is necessary to provide requested app, support, licensing, or customer services;
- legitimate interests to operate, secure, improve, document, defend, and support Codexex;
- consent where required for optional communications;
- legal obligation where we must keep records, respond to lawful requests, or comply with accounting, tax, company, consumer, or data-protection duties.

## Sharing

We do not sell personal data and do not use app data for advertising.

We may use service providers for email, hosting, security, issue tracking, legal, accounting, App Store administration, and operational support. Where a provider processes personal data for us, we use appropriate contractual controls.

OpenAI and Apple process data independently when you use their services.

## International transfers

We primarily operate from the United Kingdom. OpenAI, Apple, hosting, email, security, and support providers may process data outside the UK or EEA. Where required by data-protection law, we use appropriate safeguards such as adequacy regulations or standard contractual clauses.

You can contact us for more information about the safeguards used for a relevant international transfer and, where applicable, how to obtain a copy of those safeguards.
## Retention

Signing out keeps the usage history on your device. Readings older than 90 days are deleted the next time Codexex starts or checks your quota. Reset App deletes the history together with the settings, the sign-in and the API credential. Backups that you have made keep their own copies. On a Mac, what Codexex saved about your sessions folder stays until you choose Stop Reading in Settings or use Reset App.

OAuth tokens remain on the device until you sign out, use Reset App or sign in again. On iPhone and iPad they are also removed when OpenAI no longer accepts them. A saved API credential remains until you replace it, disconnect monitoring or use Reset App.

Deleting the app does not remove everything. Before you delete it, sign out and disconnect monitoring, or use Reset App. Deleting the app from an iPhone or iPad removes its history and settings, but the ChatGPT sign-in and a saved API credential can stay in the Keychain, and a new installation would use them again. On a Mac, the history, the settings and the sign-in stay in the folders `com.magrathean.CodexexApp` and `com.magrathean.CodexexApp.CodexexXPCService` in `~/Library/Containers`, and a saved API credential stays in the login Keychain. If you have already deleted the Mac app, you can delete these two folders.

ChatGPT Sign out removes the subscription sign-in from the device and asks OpenAI to revoke its refresh token. If that request fails, for example without a connection, the sign-in is still removed from the device, but the token can stay valid at OpenAI until it expires there. API monitoring is managed separately. Disable automatic balance stops monitoring and retains browser sign-in. Disconnect monitoring attempts to remove the API credential and clears its browser data. This removes Codexex's own copy only: an API key stays valid until you delete it at OpenAI, and a billing session can stay valid there until it ends. Remove saved browser sign-in clears browser website data, and Reset App attempts to clear both. Browser sign-in can persist across retries and restarts until cleared.

The Live Activity wake registration is removed when the Live Activity is stopped and the removal request succeeds. A registration that cannot be removed immediately expires automatically after 30 days unless the app renews it. Invalid APNs tokens are removed when Apple rejects them.

We keep support, security, legal, business, and communication records only for as long as needed for the purposes described in this policy, legal compliance, dispute handling, and auditability.

For controller records we hold, retention depends on the type of record and the risk involved. Support and customer communications are kept only while needed to answer the request, maintain the relationship, handle disputes, or preserve auditability. Security records are kept for investigation, defence, and abuse-prevention periods. Accounting, tax, company, contract, licensing, and business records are kept for the period required by law or for ordinary limitation periods, normally up to six years where relevant. We delete or anonymise records when they are no longer needed.
## Security

Codexex is designed around local storage, Apple sandboxing, Apple Keychain, a bundled helper/XPC model on macOS, no Magrathean account or quota relay, encrypted APNs-token storage for optional Live Activity wakes, and no advertising or third-party analytics service. No method of storage or transmission is completely secure. You remain responsible for securing your device, Apple ID, OpenAI account, local logs, local history, backups, and any support material you send.

## App Tracking Transparency

Codexex does not track your activity across other companies' apps or websites for advertising or data-broker purposes and does not request Apple's App Tracking Transparency permission.

## Children

Codexex is not directed to children under 13. We do not knowingly collect personal data from children through the app.

## Automated decision-making

We do not make decisions about you based solely on automated processing, including profiling, that produce legal effects or similarly significant effects. Quota readings, reset timing, history, session-burn analytics, forecast values, warnings, and diagnostics are informational outputs for human review and do not replace OpenAI account records, invoices, dashboards, or contractual notices.

## Your rights

Under the UK GDPR and the Data Protection Act 2018, you may have rights to access, rectification, erasure, restriction, objection, portability where applicable, and withdrawal of consent where processing is based on consent.

To exercise rights against personal data we control, contact the email address listed below. We may need information to verify the request. Where the relevant data is controlled by your employer, customer, tenant owner, data-source operator, Apple, OpenAI, Microsoft, Google, TeslaMate, MyTeslaMate, a server owner, or another third party, you should direct the request to that controller.

You also have the right to object to processing based on our legitimate interests. This right applies to controller processing we carry out for support, security, product administration, business records, and similar purposes. We will stop that processing unless we can show compelling legitimate grounds that override your interests, rights, and freedoms, or unless the processing is needed for legal claims.

## Complaints

You may complain to the UK Information Commissioner's Office at `ico.org.uk/make-a-complaint`. We would prefer a chance to fix the issue first.

## Changes

We may update this policy. The "Last updated" date shows when the current version took effect. Material changes may be notified through the app, website, App Store listing, release notes, customer channel, or another appropriate route.


## Contact

Questions: `contact+codexex@magrathean.uk`.
