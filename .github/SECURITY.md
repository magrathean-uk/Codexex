# Security Policy

## Reporting a vulnerability

Do not open a public issue, discussion or pull request for a suspected
vulnerability. Use GitHub's **Report a vulnerability** button on this
repository's Security and quality tab, or email <contact@magrathean.uk> with the
subject `SECURITY: Codexex`. Do not post credentials, private keys, signing
certificates, database dumps, or exploit details in public.

Include the affected version or commit, platform, reproduction steps, expected
impact, and redacted evidence. The repository does not establish a response or
remediation-time commitment.

## System and scope

Codexex is a macOS menu bar app with an iPhone and iPad companion that reads
Codex quota state. Its security-sensitive surfaces include ChatGPT device
authentication, token storage, local quota and session data, the macOS XPC
service, and the optional iOS APNs wake registration.

The macOS app signs in and reads quota through the sandboxed XPC service in
`Sources/CodexexXPCService/`, which runs the same Swift code as the iOS companion.
The XPC listener sets a code-signing requirement outside its debug-only development
bypass. Both platforms keep tokens in the Keychain; on the Mac this is the login
Keychain, without synchronisation. The iOS companion's pending auth records use
platform-protected storage. The optional iOS wake registration keeps an installation
credential in Keychain; the device sends the APNs device token to the configured
wake endpoint.

## Security properties

- Authentication tokens, refresh tokens, device codes, and account identifiers
  must not be exposed through logs, errors, analytics, or the wake service.
- The macOS XPC service must accept only the intended signed client in release
  builds, and XPC requests must not permit arbitrary process execution.
- Device-auth state and XPC requests must validate untrusted values and bound
  stored or parsed data.
- The iOS wake path is content-free. It must not send quota values, OpenAI
  credentials, account identity, or usage history to the wake service.
- Privileged or security-scoped local file access must remain limited to the
  user-approved resource and be released after use.

## Reportable findings

Report findings with realistic reachability and impact, including token or
account-data disclosure, XPC client-authentication bypass, unauthorized code
execution, authentication-flow manipulation, unsafe handling of local
security-scoped data, or a wake service request that exposes account or quota
content. Denial of service, privacy, and integrity issues are reportable when
they affect a supported app or XPC service path.

This policy describes source-level intent. It does not prove that a build,
deployment, Cloudflare relay, APNs delivery, signing configuration, or platform
control is operating as intended.

## Scope & Safe Harbour

Magrathean will not pursue a good-faith researcher for security disclosures that:

- Target non-production test systems or researcher-owned environments;
- Avoid persistence, destructive changes, denial of service, and access to
  personal or customer data;
- Report promptly and permit reasonable time for remediation;
- Do not condition non-disclosure on financial compensation.

We recognise good-faith security research only against your own installation of Codexex.
Testing anyone else's system, account or data, or a third-party service, OpenAI's
included, is not authorised by this policy and is not covered by it.

## Excluded Conduct

No safe harbour covers phishing, credential stuffing, accessing private production infrastructure, large-scale scanning, denial of service, or unlawful conduct.

## Limitations

The checkout shows an optional `push.magrathean.uk` integration but does not
establish its deployed configuration. Treat that as a deployment question rather
than a source-level assurance.
