# Codexex Privacy Policy

Last updated: 14 October 2026

Codexex is a local-first macOS and iOS companion for viewing Codex quota state, reset windows, local usage history, session burn, and forecasts.

The important bit: Codexex does not run a Magrathean cloud service for your OpenAI account or quota data. The app talks from your device to OpenAI/ChatGPT services for sign-in, token refresh, and quota lookup, and to Apple platform services for App Store operation. An optional wake service for iOS Live Activities stores an encrypted APNs device token and a random app-installation credential, but receives no OpenAI credential, account identifier, email address, plan, quota value, or usage history. Local history, preferences, preview-mode data, and account state remain on your device unless you choose to send material to us for support.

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

OAuth tokens are stored using Apple Keychain or platform-protected storage. Local history and preferences are stored in the app sandbox or equivalent local storage.

Saved API credentials use device-only Keychain storage with synchronization disabled. API monitoring is separate from ChatGPT subscription sign-in. Optional billing sign-in uses a dedicated persistent browser inside the app. It observes outgoing billing authorization from `platform.openai.com`, stores the verified credential locally, and does not import another browser's cookies or inspect password fields.

On iOS, the app shares quota percentages, reset times, observation timestamps, API balance and preview/stale indicators with its widget extension through a local App Group. This cache contains no credentials, account identifiers, email addresses or session-log paths. The extension does not contact OpenAI.

On iOS, optional quota notifications are local notifications. Codexex decides on your device, from the quota readings it already holds, whether to schedule one with iOS, and nothing about them is sent to Magrathean or any other server. They are off until you turn them on in Settings, which is when iOS asks for permission. They are removed when you turn them off, sign out or reset the app.

Local iOS background diagnostics contain timestamps, registration and refresh outcomes, HTTP status codes, app state, background-refresh availability, protected-data availability and low-power status. They contain no provider credentials, installation secrets, account identifiers, quota values or usage history, and are not uploaded automatically.

When Codexex crashes, hangs or is stopped for using too much memory, it sends a report to Magrathean's own crash server (the open-source sentry-cocoa SDK sending to a self-hosted GlitchTip): the stack trace, app and OS version and device model. Reports hold no provider credentials, account details, usage numbers, user or install ID, device hash or IP address, and are kept for 90 days. "Share anonymous usage and crash data" in Settings, on by default, turns this off and deletes reports not yet sent; Magrathean can stop all uploads remotely.

Once a day, after the day ends, Codexex also sends anonymous usage counts to Magrathean's own statistics server (Umami): that it was opened that day (with the app and OS version, device class, and the language and region set on the device) and how it is set up (subscription, API key or both, Live Activity on or off, refresh interval, iOS or macOS). There is no identifier of any kind and no account, usage number or balance. The same setting turns this off and deletes counts not yet sent.

## Data we do not collect from the app

Apart from the anonymous crash reports and usage counts above, Magrathean does not collect Codexex analytics, behavioural tracking, advertising identifiers, third-party ad data, cross-app tracking data, or quota history from the app.

Codexex does not send your OpenAI password to Magrathean. The app does not operate a relay for your OpenAI account or quota data. We do not sell personal data.

When you enable the iOS Live Activity, Codexex may register an APNs device token with `push.magrathean.uk`. The service stores the token encrypted at rest, a one-way token fingerprint, and a random installation credential. These values are not linked by us to your OpenAI account. The service sends content-free background wake notifications; your device then contacts OpenAI directly.

## Authentication

Codexex uses a ChatGPT/OpenAI sign-in flow. The app requests a device/user code, asks you to complete approval through the OpenAI/ChatGPT flow, exchanges the approved code for tokens, and refreshes tokens when required. The app uses those tokens to request quota and usage information for the signed-in account.

Your OpenAI password is handled by OpenAI's sign-in flow. Magrathean does not receive it.

## Network communication

Codexex may connect to:

- OpenAI/ChatGPT endpoints for authentication, token refresh, quota lookup, account selection, API access validation, organization usage and cost reports, optional billing reads, and related responses;
- Apple services for App Store distribution, purchase state where applicable, updates, platform crash reporting where handled by the operating system, and platform operation;
- `push.magrathean.uk`, hosted on Cloudflare, to register or remove an encrypted APNs token and receive content-free iOS Live Activity wake notifications;
- Magrathean websites only when you open legal, support, release-notes, or product links;
- support channels only when you deliberately send us a message or support material.

OpenAI, Apple, Cloudflare, your network provider, and infrastructure between your device and those endpoints may process connection metadata such as IP addresses under their own terms and privacy notices. Magrathean does not add app analytics or behavioural tracking to the wake service.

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

Local app data remains on your device until you clear it, sign out, remove the app, delete local history, or the operating system removes it.

OAuth tokens remain in Keychain or platform storage until sign-out, deletion, expiry, replacement, or app removal behaviour handled by the platform.

ChatGPT Sign out removes subscription sign-in; API monitoring is managed separately. Disable automatic balance stops monitoring and retains browser sign-in. Disconnect monitoring attempts to remove the API credential and clears its browser data. Remove saved browser sign-in clears browser website data, and Reset App attempts to clear both. Browser sign-in can persist across retries and restarts until cleared.

The Live Activity wake registration is removed when the Live Activity is stopped and the removal request succeeds. A registration that cannot be removed immediately expires automatically after 30 days unless the app renews it. Invalid APNs tokens are removed when Apple rejects them.

We keep support, security, legal, business, and communication records only for as long as needed for the purposes described in this policy, legal compliance, dispute handling, and auditability.

For controller records we hold, retention depends on the type of record and the risk involved. Support and customer communications are kept only while needed to answer the request, maintain the relationship, handle disputes, or preserve auditability. Security records are kept for investigation, defence, and abuse-prevention periods. Accounting, tax, company, contract, licensing, and business records are kept for the period required by law or for ordinary limitation periods, normally up to six years where relevant. We delete or anonymise records when they are no longer needed.
## Security

Codexex is designed around local storage, Apple sandboxing, Apple Keychain, a bundled helper/XPC model on macOS, no Magrathean account or quota relay, encrypted APNs-token storage for optional Live Activity wakes, and no app analytics SDK. No method of storage or transmission is completely secure. You remain responsible for securing your device, Apple ID, OpenAI account, local logs, local history, backups, and any support material you send.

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
