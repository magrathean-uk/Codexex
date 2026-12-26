# Third-party notices

This page lists the third-party material that Codexex ships and the licence each part is
under.

Last updated 26 December 2026.

The attribution and notice text that must accompany a Codexex distribution is in
[NOTICE](../../NOTICE). This page is the full inventory behind it.

## What ships

Codexex ships as a macOS app and an iOS app with its widgets. The macOS app embeds the Rust
helper (`Helper/CodexexHelper/`), built for `aarch64-apple-darwin` and
`x86_64-apple-darwin`, in the app bundle and in its XPC service. The iOS app does not
include the helper.

## Swift app

The Mac app and the iPhone and iPad app use one third-party Swift package, sentry-cocoa,
through `Packages/magrathean-telemetry`. Both `Package.resolved` files (the repository
root and `CodexMeter.xcodeproj`) pin it at 9.38.0. Its licence and notices are under
[sentry-cocoa](#sentry-cocoa-crash-reports) below.

| Component | Pinned version | Licence |
| --- | --- | --- |
| `sentry-cocoa` ([getsentry/sentry-cocoa](https://github.com/getsentry/sentry-cocoa) at `1864341857f35cf8fafa38fb9426bfa021323c8c`) | 9.38.0 | MIT, with the parts named [below](#sentry-cocoa-crash-reports) |

## Rust helper

The helper's dependencies are declared in `Helper/CodexexHelper/Cargo.toml` and pinned in
`Helper/CodexexHelper/Cargo.lock`. The repository's `cargo-deny` workflow checks their
licences, sources and bans on every push and pull request to `main`, against the allow-list
in `Helper/CodexexHelper/deny.toml`.

### Direct dependencies

| Dependency | Locked version | Licence |
| --- | --- | --- |
| `codex-protocol`, `codex-backend-client`, `codex-client`, `codex-login` ([openai/codex](https://github.com/openai/codex) at `cc8ab2ea5654c15673ca3095fee461c88429a0c3`) | 0.180.0 | Apache-2.0 |
| `anyhow` | 1.0.105 | MIT OR Apache-2.0 |
| `base64` | 0.23.1 | MIT OR Apache-2.0 |
| `chrono` | 0.4.46 | MIT OR Apache-2.0 |
| `httpdate` | 1.0.4 | MIT OR Apache-2.0 |
| `libc` | 0.2.192 | MIT OR Apache-2.0 |
| `reqwest` | 0.12.28 | MIT OR Apache-2.0 |
| `serde` | 1.0.230 | MIT OR Apache-2.0 |
| `serde_json` | 1.0.157 | MIT OR Apache-2.0 |
| `sha2` | 0.11.3 | MIT OR Apache-2.0 |
| `thiserror` | 2.0.24 | MIT OR Apache-2.0 |
| `tokio` | 1.55.0 | MIT |
| `urlencoding` | 2.1.3 | MIT |

`Cargo.toml` replaces two crates.io packages with forks:

| Crate | Fork and revision | Version | Licence |
| --- | --- | --- | --- |
| `tokio-tungstenite` | [openai-oss-forks/tokio-tungstenite](https://github.com/openai-oss-forks/tokio-tungstenite) at `7a920470d62138955446b64220c7609e46ad770e` | 0.28.0 | MIT |
| `tungstenite` | [openai-oss-forks/tungstenite-rs](https://github.com/openai-oss-forks/tungstenite-rs) at `e19950ef7828cb311e6d51a6bedcebf0192e055c` | 0.27.0 | MIT OR Apache-2.0 |

The development dependencies (`pretty_assertions`, `serial_test`, `tempfile`, `wiremock`
and the extra `tokio` test features) are used only for tests and do not ship.

### OpenAI Codex crates

The four direct `codex-*` dependencies bring in 57 crates from the
[openai/codex](https://github.com/openai/codex) repository at commit
`cc8ab2ea5654c15673ca3095fee461c88429a0c3`, all at version 0.180.0 and all under
Apache-2.0:

`codex-agent-identity`, `codex-api`, `codex-async-utils`, `codex-aws-auth`, `codex-backend-client`, `codex-backend-openapi-models`, `codex-client`, `codex-collaboration-mode-templates`, `codex-config`, `codex-context-fragments`, `codex-execpolicy-rules`, `codex-extension-items`, `codex-features`, `codex-feedback`, `codex-file-search`, `codex-file-system`, `codex-git-utils`, `codex-guardian-context`, `codex-history`, `codex-http-client`, `codex-http-headers-helper`, `codex-keyring-store`, `codex-login`, `codex-model-provider`, `codex-model-provider-info`, `codex-models-manager`, `codex-network-policy-types`, `codex-network-proxy`, `codex-otel`, `codex-prompts`, `codex-protocol`, `codex-response-debug-context`, `codex-rollout`, `codex-runtime-agent-instance`, `codex-secrets`, `codex-state`, `codex-terminal-detection`, `codex-thread-context-ids`, `codex-utils-absolute-path`, `codex-utils-cache`, `codex-utils-cached-str`, `codex-utils-home-dir`, `codex-utils-image`, `codex-utils-json-equality`, `codex-utils-model-facing-id`, `codex-utils-output-truncation`, `codex-utils-path`, `codex-utils-path-uri`, `codex-utils-process`, `codex-utils-pty`, `codex-utils-redacted-string`, `codex-utils-rustls-provider`, `codex-utils-stream-parser`, `codex-utils-string`, `codex-utils-template`, `codex-websocket-client`, `codex-workload-identity`

The repository's `NOTICE` file at that commit is reproduced verbatim in
[NOTICE](../../NOTICE).

### Licences with specific conditions

Every licence in the helper's dependency graph is permissive, except MPL-2.0, a file-level
copyleft licence that applies to the three crates noted below.

| Crate | Licence | How Codexex complies |
| --- | --- | --- |
| `moka` 0.12.16 | (MIT OR Apache-2.0) AND Apache-2.0 | Two of its files are under Apache-2.0 only. Its `NOTICE` file is reproduced verbatim in [NOTICE](../../NOTICE). |
| `nucleo` 0.5.0 | MPL-2.0 | Used unmodified. Its source code is available at [helix-editor/nucleo](https://github.com/helix-editor/nucleo/tree/4253de9faabb4e5c6d81d946a5e35a90f87347ee). |
| `nucleo-matcher` 0.3.1 | MPL-2.0 | Used unmodified. Its source code is in the `matcher` folder of [helix-editor/nucleo](https://github.com/helix-editor/nucleo/tree/4253de9faabb4e5c6d81d946a5e35a90f87347ee/matcher). |
| `option-ext` 0.2.0 | MPL-2.0 | Used unmodified. Its source code is available at [crates.io](https://crates.io/crates/option-ext/0.2.0) and [soc/option-ext](https://github.com/soc/option-ext). |
| `self_cell` 1.3.0 | Apache-2.0 OR GPL-2.0-only | Codexex uses it under Apache-2.0. |
| `webpki-roots` 1.0.12 | CDLA-Permissive-2.0 | The licence text is in the crate's `LICENSE` file and at <https://cdla.dev/permissive-2-0/>. |
| 23 crates from [unicode-org/icu4x](https://github.com/unicode-org/icu4x) | Unicode-3.0 | Listed in the inventory below; the licence text is in each crate's `LICENSE` file. |

### Full inventory

The table lists every crate compiled into the shipped helper binary or used to build it,
other than the OpenAI Codex crates above: 673 crates. It is the normal and build
dependency graph, procedural macros included, resolved from `Cargo.lock` for both release
targets with `cargo tree --locked --edges normal,build`, as `shipped_crates()` in
`Scripts/generate-third-party-notices.py` counts it. Licences are as declared in each
crate's manifest; a legacy `/` is written as `OR` and alternatives are sorted. Each crate's
full licence text and copyright notice are in its published source at the version shown.

| Crate | Version | Licence |
| --- | --- | --- |
| `adler2` | 2.0.1 | 0BSD OR Apache-2.0 OR MIT |
| `aead` | 0.5.2 | Apache-2.0 OR MIT |
| `aes` | 0.8.4 | Apache-2.0 OR MIT |
| `aes` | 0.9.4 | Apache-2.0 OR MIT |
| `aes-gcm` | 0.10.3 | Apache-2.0 OR MIT |
| `age` | 0.12.1 | Apache-2.0 OR MIT |
| `age-core` | 0.12.0 | Apache-2.0 OR MIT |
| `ahash` | 0.8.17 | Apache-2.0 OR MIT |
| `aho-corasick` | 1.1.5 | MIT OR Unlicense |
| `allocator-api2` | 0.2.22 | Apache-2.0 OR MIT |
| `anstream` | 1.0.1 | Apache-2.0 OR MIT |
| `anstyle` | 1.0.15 | Apache-2.0 OR MIT |
| `anstyle-parse` | 1.0.1 | Apache-2.0 OR MIT |
| `anstyle-query` | 1.1.6 | Apache-2.0 OR MIT |
| `anyhow` | 1.0.105 | Apache-2.0 OR MIT |
| `arc-swap` | 1.9.5 | Apache-2.0 OR MIT |
| `arrayvec` | 0.7.9 | Apache-2.0 OR MIT |
| `ascii` | 1.1.0 | Apache-2.0 OR MIT |
| `asn1-rs` | 0.7.2 | Apache-2.0 OR MIT |
| `asn1-rs-derive` | 0.6.0 | Apache-2.0 OR MIT |
| `asn1-rs-impl` | 0.2.0 | Apache-2.0 OR MIT |
| `async-channel` | 2.5.0 | Apache-2.0 OR MIT |
| `async-compression` | 0.4.55 | Apache-2.0 OR MIT |
| `async-trait` | 0.1.94 | Apache-2.0 OR MIT |
| `asynk-strim` | 0.1.5 | Apache-2.0 OR MIT |
| `atoi` | 2.0.0 | MIT |
| `atomic-waker` | 1.1.2 | Apache-2.0 OR MIT |
| `autocfg` | 1.5.2 | Apache-2.0 OR MIT |
| `aws-config` | 1.15.0 | Apache-2.0 |
| `aws-credential-types` | 1.4.0 | Apache-2.0 |
| `aws-lc-rs` | 1.20.0 | ISC AND (Apache-2.0 OR ISC) |
| `aws-lc-sys` | 0.48.0 | ISC AND (Apache-2.0 OR ISC) AND Apache-2.0 AND MIT AND BSD-3-Clause AND (Apache-2.0 OR ISC OR MIT) AND (Apache-2.0 OR ISC OR MIT-0) |
| `aws-runtime` | 1.12.0 | Apache-2.0 |
| `aws-sdk-signin` | 1.42.0 | Apache-2.0 |
| `aws-sdk-sso` | 1.127.0 | Apache-2.0 |
| `aws-sdk-ssooidc` | 1.129.0 | Apache-2.0 |
| `aws-sdk-sts` | 1.135.0 | Apache-2.0 |
| `aws-sigv4` | 1.7.2 | Apache-2.0 |
| `aws-smithy-async` | 1.3.1 | Apache-2.0 |
| `aws-smithy-http` | 0.64.4 | Apache-2.0 |
| `aws-smithy-http-client` | 1.6.2 | Apache-2.0 |
| `aws-smithy-json` | 0.65.3 | Apache-2.0 |
| `aws-smithy-observability` | 0.3.2 | Apache-2.0 |
| `aws-smithy-query` | 0.64.1 | Apache-2.0 |
| `aws-smithy-runtime` | 1.17.2 | Apache-2.0 |
| `aws-smithy-runtime-api` | 1.23.1 | Apache-2.0 |
| `aws-smithy-runtime-api-macros` | 1.2.0 | Apache-2.0 |
| `aws-smithy-schema` | 1.4.0 | Apache-2.0 |
| `aws-smithy-types` | 1.10.1 | Apache-2.0 |
| `aws-smithy-xml` | 0.64.3 | Apache-2.0 |
| `aws-types` | 1.8.0 | Apache-2.0 |
| `base16ct` | 0.2.0 | Apache-2.0 OR MIT |
| `base16ct` | 1.0.0 | Apache-2.0 OR MIT |
| `base64` | 0.22.1 | Apache-2.0 OR MIT |
| `base64` | 0.23.1 | Apache-2.0 OR MIT |
| `base64-simd` | 0.8.0 | MIT |
| `base64ct` | 1.8.3 | Apache-2.0 OR MIT |
| `basic-toml` | 0.1.10 | Apache-2.0 OR MIT |
| `bech32` | 0.11.1 | MIT |
| `bitflags` | 2.13.2 | Apache-2.0 OR MIT |
| `blake2` | 0.10.6 | Apache-2.0 OR MIT |
| `blake3` | 1.8.9 | Apache-2.0 OR Apache-2.0 WITH LLVM-exception OR CC0-1.0 |
| `block-buffer` | 0.10.4 | Apache-2.0 OR MIT |
| `block-buffer` | 0.12.3 | Apache-2.0 OR MIT |
| `block2` | 0.6.2 | MIT |
| `bstr` | 1.14.0 | Apache-2.0 OR MIT |
| `bumpalo` | 3.20.4 | Apache-2.0 OR MIT |
| `bytemuck` | 1.25.2 | Apache-2.0 OR MIT OR Zlib |
| `byteorder` | 1.5.1 | MIT OR Unlicense |
| `byteorder-lite` | 0.1.0 | MIT OR Unlicense |
| `bytes` | 1.12.2 | MIT |
| `bytes-utils` | 0.1.4 | Apache-2.0 OR MIT |
| `bzip2` | 0.6.1 | Apache-2.0 OR MIT |
| `bzip2-sys` | 0.1.13+1.0.8 | Apache-2.0 OR MIT |
| `caseless` | 0.2.2 | MIT |
| `cc` | 1.16.0 | Apache-2.0 OR MIT |
| `cfg-if` | 1.0.5 | Apache-2.0 OR MIT |
| `cfg_aliases` | 0.1.1 | MIT |
| `cfg_aliases` | 0.2.2 | MIT |
| `chacha20` | 0.10.2 | Apache-2.0 OR MIT |
| `chacha20` | 0.9.1 | Apache-2.0 OR MIT |
| `chacha20poly1305` | 0.10.1 | Apache-2.0 OR MIT |
| `chardetng` | 0.1.17 | Apache-2.0 OR MIT |
| `chrono` | 0.4.46 | Apache-2.0 OR MIT |
| `chunked_transfer` | 1.5.0 | Apache-2.0 OR MIT |
| `cipher` | 0.4.4 | Apache-2.0 OR MIT |
| `cipher` | 0.5.3 | Apache-2.0 OR MIT |
| `clap` | 4.6.10 | Apache-2.0 OR MIT |
| `clap_builder` | 4.6.10 | Apache-2.0 OR MIT |
| `clap_derive` | 4.6.9 | Apache-2.0 OR MIT |
| `clap_lex` | 1.1.2 | Apache-2.0 OR MIT |
| `clru` | 0.6.3 | MIT |
| `cmake` | 0.1.58 | Apache-2.0 OR MIT |
| `cmov` | 0.5.4 | Apache-2.0 OR MIT |
| `color_quant` | 1.1.0 | MIT |
| `colorchoice` | 1.0.6 | Apache-2.0 OR MIT |
| `compression-codecs` | 0.4.50 | Apache-2.0 OR MIT |
| `compression-core` | 0.4.34 | Apache-2.0 OR MIT |
| `concurrent-queue` | 2.5.0 | Apache-2.0 OR MIT |
| `const-hex` | 1.20.0 | Apache-2.0 OR MIT |
| `const-oid` | 0.10.3 | Apache-2.0 OR MIT |
| `const-oid` | 0.9.6 | Apache-2.0 OR MIT |
| `const_format` | 0.2.37 | Zlib |
| `const_format_proc_macros` | 0.2.37 | Zlib |
| `constant_time_eq` | 0.6.2 | Apache-2.0 OR CC0-1.0 OR MIT-0 |
| `cookie` | 0.18.4 | Apache-2.0 OR MIT |
| `cookie-factory` | 0.3.3 | MIT |
| `cookie_store` | 0.22.1 | Apache-2.0 OR MIT |
| `core-foundation` | 0.10.1 | Apache-2.0 OR MIT |
| `core-foundation` | 0.9.4 | Apache-2.0 OR MIT |
| `core-foundation-sys` | 0.8.7 | Apache-2.0 OR MIT |
| `core_detect` | 1.0.0 | Apache-2.0 OR MIT |
| `cpubits` | 0.1.1 | Apache-2.0 OR MIT |
| `cpufeatures` | 0.2.17 | Apache-2.0 OR MIT |
| `cpufeatures` | 0.3.2 | Apache-2.0 OR MIT |
| `crc` | 3.4.0 | Apache-2.0 OR MIT |
| `crc-catalog` | 2.5.0 | Apache-2.0 OR MIT |
| `crc32fast` | 1.5.6 | Apache-2.0 OR MIT |
| `critical-section` | 1.2.0 | Apache-2.0 OR MIT |
| `crossbeam-channel` | 0.5.17 | Apache-2.0 OR MIT |
| `crossbeam-deque` | 0.8.8 | Apache-2.0 OR MIT |
| `crossbeam-epoch` | 0.9.21 | Apache-2.0 OR MIT |
| `crossbeam-queue` | 0.3.14 | Apache-2.0 OR MIT |
| `crossbeam-utils` | 0.8.23 | Apache-2.0 OR MIT |
| `crypto-bigint` | 0.5.5 | Apache-2.0 OR MIT |
| `crypto-bigint` | 0.7.12 | Apache-2.0 OR MIT |
| `crypto-common` | 0.1.7 | Apache-2.0 OR MIT |
| `crypto-common` | 0.2.2 | Apache-2.0 OR MIT |
| `crypto_box` | 0.9.1 | Apache-2.0 OR MIT |
| `crypto_secretbox` | 0.1.1 | Apache-2.0 OR MIT |
| `csv` | 1.4.0 | MIT OR Unlicense |
| `csv-core` | 0.1.13 | MIT OR Unlicense |
| `ctr` | 0.9.2 | Apache-2.0 OR MIT |
| `ctutils` | 0.4.9 | Apache-2.0 OR MIT |
| `curve25519-dalek` | 4.1.3 | BSD-3-Clause |
| `curve25519-dalek-derive` | 0.1.1 | Apache-2.0 OR MIT |
| `darling` | 0.24.1 | MIT |
| `darling_core` | 0.24.1 | MIT |
| `darling_macro` | 0.24.1 | MIT |
| `data-encoding` | 2.11.1 | MIT |
| `debugid` | 0.8.0 | Apache-2.0 |
| `deflate64` | 0.1.12 | MIT |
| `der` | 0.7.10 | Apache-2.0 OR MIT |
| `der` | 0.8.3 | Apache-2.0 OR MIT |
| `der-parser` | 10.0.0 | Apache-2.0 OR MIT |
| `deranged` | 0.5.9 | Apache-2.0 OR MIT |
| `derive_more` | 2.1.1 | MIT |
| `derive_more-impl` | 2.1.1 | MIT |
| `digest` | 0.10.7 | Apache-2.0 OR MIT |
| `digest` | 0.11.3 | Apache-2.0 OR MIT |
| `dirs` | 6.0.0 | Apache-2.0 OR MIT |
| `dirs-sys` | 0.5.0 | Apache-2.0 OR MIT |
| `displaydoc` | 0.2.7 | Apache-2.0 OR MIT |
| `dns-lookup` | 3.0.1 | Apache-2.0 OR MIT |
| `document-features` | 0.2.12 | Apache-2.0 OR MIT |
| `dotenvy` | 0.15.7 | MIT |
| `downcast-rs` | 1.2.1 | Apache-2.0 OR MIT |
| `dunce` | 1.0.5 | Apache-2.0 OR CC0-1.0 OR MIT-0 |
| `dyn-clone` | 1.0.20 | Apache-2.0 OR MIT |
| `ecdsa` | 0.17.1 | Apache-2.0 OR MIT |
| `ed25519` | 2.2.3 | Apache-2.0 OR MIT |
| `ed25519-dalek` | 2.2.0 | BSD-3-Clause |
| `either` | 1.19.0 | Apache-2.0 OR MIT |
| `elliptic-curve` | 0.13.8 | Apache-2.0 OR MIT |
| `elliptic-curve` | 0.14.3 | Apache-2.0 OR MIT |
| `encoding_rs` | 0.8.44 | (Apache-2.0 OR MIT) AND BSD-3-Clause |
| `endian-type` | 0.2.0 | MIT |
| `enum-as-inner` | 0.6.1 | Apache-2.0 OR MIT |
| `equivalent` | 1.0.3 | Apache-2.0 OR MIT |
| `errno` | 0.3.15 | Apache-2.0 OR MIT |
| `event-listener` | 5.4.2 | Apache-2.0 OR MIT |
| `event-listener-strategy` | 0.5.4 | Apache-2.0 OR MIT |
| `eventsource-stream` | 0.2.3 | Apache-2.0 OR MIT |
| `faster-hex` | 0.10.1 | MIT |
| `faster-hex` | 2.2.0 | MIT |
| `fastrand` | 2.5.0 | Apache-2.0 OR MIT |
| `fdeflate` | 0.3.7 | Apache-2.0 OR MIT |
| `ff` | 0.13.1 | Apache-2.0 OR MIT |
| `ff` | 0.14.0 | Apache-2.0 OR MIT |
| `file-id` | 0.2.3 | Apache-2.0 OR MIT |
| `filedescriptor` | 0.8.3 | MIT |
| `filetime` | 0.2.30 | Apache-2.0 OR MIT |
| `find-crate` | 0.6.3 | Apache-2.0 OR MIT |
| `find-msvc-tools` | 0.1.18 | Apache-2.0 OR MIT |
| `fixed_decimal` | 0.7.3 | Unicode-3.0 |
| `flate2` | 1.1.11 | Apache-2.0 OR MIT |
| `fluent` | 0.17.0 | Apache-2.0 OR MIT |
| `fluent-bundle` | 0.16.0 | Apache-2.0 OR MIT |
| `fluent-langneg` | 0.13.1 | Apache-2.0 OR MIT |
| `fluent-syntax` | 0.12.0 | Apache-2.0 OR MIT |
| `flume` | 0.12.0 | Apache-2.0 OR MIT |
| `fnv` | 1.0.7 | Apache-2.0 OR MIT |
| `foldhash` | 0.2.0 | Zlib |
| `form_urlencoded` | 1.2.3 | Apache-2.0 OR MIT |
| `futures` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-channel` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-core` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-executor` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-intrusive` | 0.5.0 | Apache-2.0 OR MIT |
| `futures-io` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-macro` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-sink` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-task` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-util` | 0.3.34 | Apache-2.0 OR MIT |
| `generic-array` | 0.14.7 | MIT |
| `gethostname` | 1.1.0 | Apache-2.0 |
| `getrandom` | 0.2.17 | Apache-2.0 OR MIT |
| `getrandom` | 0.3.4 | Apache-2.0 OR MIT |
| `getrandom` | 0.4.4 | Apache-2.0 OR MIT |
| `ghash` | 0.5.1 | Apache-2.0 OR MIT |
| `gif` | 0.14.2 | Apache-2.0 OR MIT |
| `gix` | 0.90.0 | Apache-2.0 OR MIT |
| `gix-actor` | 0.44.1 | Apache-2.0 OR MIT |
| `gix-chunk` | 0.10.2 | Apache-2.0 OR MIT |
| `gix-command` | 0.12.2 | Apache-2.0 OR MIT |
| `gix-commitgraph` | 0.42.0 | Apache-2.0 OR MIT |
| `gix-config` | 0.62.2 | Apache-2.0 OR MIT |
| `gix-config-value` | 0.21.2 | Apache-2.0 OR MIT |
| `gix-date` | 0.18.1 | Apache-2.0 OR MIT |
| `gix-diff` | 0.70.0 | Apache-2.0 OR MIT |
| `gix-discover` | 0.57.1 | Apache-2.0 OR MIT |
| `gix-error` | 0.5.3 | Apache-2.0 OR MIT |
| `gix-fs` | 0.24.1 | Apache-2.0 OR MIT |
| `gix-glob` | 0.29.1 | Apache-2.0 OR MIT |
| `gix-hash` | 0.28.1 | Apache-2.0 OR MIT |
| `gix-hashtable` | 0.18.1 | Apache-2.0 OR MIT |
| `gix-lock` | 26.0.1 | Apache-2.0 OR MIT |
| `gix-macros` | 0.2.2 | Apache-2.0 OR MIT |
| `gix-object` | 0.66.1 | Apache-2.0 OR MIT |
| `gix-odb` | 0.87.0 | Apache-2.0 OR MIT |
| `gix-pack` | 0.77.0 | Apache-2.0 OR MIT |
| `gix-packetline` | 0.24.2 | Apache-2.0 OR MIT |
| `gix-parallel` | 0.50.2 | Apache-2.0 OR MIT |
| `gix-path` | 0.14.2 | Apache-2.0 OR MIT |
| `gix-protocol` | 0.68.0 | Apache-2.0 OR MIT |
| `gix-quote` | 0.10.2 | Apache-2.0 OR MIT |
| `gix-ref` | 0.69.1 | Apache-2.0 OR MIT |
| `gix-refspec` | 0.47.1 | Apache-2.0 OR MIT |
| `gix-revision` | 0.52.0 | Apache-2.0 OR MIT |
| `gix-revwalk` | 0.38.0 | Apache-2.0 OR MIT |
| `gix-sec` | 0.16.1 | Apache-2.0 OR MIT |
| `gix-shallow` | 0.15.1 | Apache-2.0 OR MIT |
| `gix-tempfile` | 26.0.1 | Apache-2.0 OR MIT |
| `gix-trace` | 0.3.2 | Apache-2.0 OR MIT |
| `gix-transport` | 0.62.0 | Apache-2.0 OR MIT |
| `gix-traverse` | 0.64.0 | Apache-2.0 OR MIT |
| `gix-url` | 0.40.1 | Apache-2.0 OR MIT |
| `gix-utils` | 0.5.3 | Apache-2.0 OR MIT |
| `gix-validate` | 0.13.2 | Apache-2.0 OR MIT |
| `gix-zlib` | 0.4.1 | Apache-2.0 OR MIT |
| `globset` | 0.4.22 | MIT OR Unlicense |
| `group` | 0.13.0 | Apache-2.0 OR MIT |
| `group` | 0.14.0 | Apache-2.0 OR MIT |
| `h2` | 0.4.21 | MIT |
| `hash32` | 0.3.1 | Apache-2.0 OR MIT |
| `hashbrown` | 0.16.1 | Apache-2.0 OR MIT |
| `hashbrown` | 0.17.2 | Apache-2.0 OR MIT |
| `hashlink` | 0.11.1 | Apache-2.0 OR MIT |
| `headers` | 0.4.2 | MIT |
| `headers-core` | 0.3.0 | MIT |
| `heapless` | 0.8.0 | Apache-2.0 OR MIT |
| `heck` | 0.5.0 | Apache-2.0 OR MIT |
| `hex` | 0.4.3 | Apache-2.0 OR MIT |
| `hickory-proto` | 0.25.2 | Apache-2.0 OR MIT |
| `hickory-resolver` | 0.25.2 | Apache-2.0 OR MIT |
| `hkdf` | 0.12.4 | Apache-2.0 OR MIT |
| `hmac` | 0.12.1 | Apache-2.0 OR MIT |
| `hmac` | 0.13.0 | Apache-2.0 OR MIT |
| `hpke` | 0.12.0 | Apache-2.0 OR MIT |
| `http` | 1.6.0 | Apache-2.0 OR MIT |
| `http-body` | 1.1.0 | MIT |
| `http-body-util` | 0.1.5 | MIT |
| `http-range-header` | 0.4.2 | MIT |
| `httparse` | 1.10.1 | Apache-2.0 OR MIT |
| `httpdate` | 1.0.4 | Apache-2.0 OR MIT |
| `hybrid-array` | 0.2.3 | Apache-2.0 OR MIT |
| `hybrid-array` | 0.4.16 | Apache-2.0 OR MIT |
| `hyper` | 1.13.1 | MIT |
| `hyper-rustls` | 0.27.11 | Apache-2.0 OR ISC OR MIT |
| `hyper-timeout` | 0.5.2 | Apache-2.0 OR MIT |
| `hyper-tls` | 0.6.0 | Apache-2.0 OR MIT |
| `hyper-util` | 0.1.22 | MIT |
| `i18n-config` | 0.4.8 | MIT |
| `i18n-embed` | 0.16.0 | MIT |
| `i18n-embed-fl` | 0.10.1 | MIT |
| `i18n-embed-impl` | 0.8.4 | MIT |
| `iana-time-zone` | 0.1.65 | Apache-2.0 OR MIT |
| `icu_collections` | 2.4.0 | Unicode-3.0 |
| `icu_decimal` | 2.4.0 | Unicode-3.0 |
| `icu_decimal_data` | 2.4.0 | Unicode-3.0 |
| `icu_locale_core` | 2.4.0 | Unicode-3.0 |
| `icu_locale_fallback` | 2.4.0 | Unicode-3.0 |
| `icu_locale_fallback_data` | 2.4.0 | Unicode-3.0 |
| `icu_normalizer` | 2.4.0 | Unicode-3.0 |
| `icu_normalizer_data` | 2.4.0 | Unicode-3.0 |
| `icu_properties` | 2.4.0 | Unicode-3.0 |
| `icu_properties_data` | 2.4.0 | Unicode-3.0 |
| `icu_provider` | 2.4.0 | Unicode-3.0 |
| `ident_case` | 1.0.1 | Apache-2.0 OR MIT |
| `idna` | 1.1.0 | Apache-2.0 OR MIT |
| `idna_adapter` | 1.2.2 | Apache-2.0 OR MIT |
| `ignore` | 0.4.35 | MIT OR Unlicense |
| `image` | 0.25.9 | Apache-2.0 OR MIT |
| `image-webp` | 0.2.5 | Apache-2.0 OR MIT |
| `indexmap` | 2.15.0 | Apache-2.0 OR MIT |
| `inout` | 0.1.4 | Apache-2.0 OR MIT |
| `inout` | 0.2.6 | Apache-2.0 OR MIT |
| `intl-memoizer` | 0.5.3 | Apache-2.0 OR MIT |
| `intl_pluralrules` | 7.0.2 | Apache-2.0 OR MIT |
| `io_tee` | 0.1.1 | Apache-2.0 OR MIT |
| `ipnet` | 2.12.3 | Apache-2.0 OR MIT |
| `iri-string` | 0.7.16 | Apache-2.0 OR MIT |
| `is_ci` | 1.2.0 | ISC |
| `is_terminal_polyfill` | 1.70.2 | Apache-2.0 OR MIT |
| `itertools` | 0.14.0 | Apache-2.0 OR MIT |
| `itertools` | 0.15.0 | Apache-2.0 OR MIT |
| `itoa` | 1.0.19 | Apache-2.0 OR MIT |
| `jiff` | 0.2.46 | MIT OR Unlicense |
| `jiff-core` | 0.1.8 | MIT OR Unlicense |
| `jobserver` | 0.1.36 | Apache-2.0 OR MIT |
| `jsonwebtoken` | 9.3.1 | MIT |
| `keccak` | 0.1.6 | Apache-2.0 OR MIT |
| `kem` | 0.3.0-pre.0 | Apache-2.0 OR MIT |
| `keyring` | 3.6.3 | Apache-2.0 OR MIT |
| `konst` | 0.2.20 | Zlib |
| `konst_macro_rules` | 0.2.19 | Zlib |
| `lazy_static` | 1.5.1 | Apache-2.0 OR MIT |
| `libbz2-rs-sys` | 0.2.8 | bzip2-1.0.6 |
| `libc` | 0.2.192 | Apache-2.0 OR MIT |
| `libsqlite3-sys` | 0.39.1 | MIT |
| `litemap` | 0.8.3 | Unicode-3.0 |
| `litrs` | 1.1.0 | Apache-2.0 OR MIT |
| `lock_api` | 0.4.14 | Apache-2.0 OR MIT |
| `log` | 0.4.35 | Apache-2.0 OR MIT |
| `lru` | 0.18.5 | MIT |
| `lzma-rust2` | 0.26.1 | Apache-2.0 |
| `matchers` | 0.2.0 | MIT |
| `matchit` | 0.9.2 | MIT AND BSD-3-Clause |
| `md5` | 0.8.1 | Apache-2.0 OR MIT |
| `memchr` | 2.8.4 | MIT OR Unlicense |
| `memmap2` | 0.9.12 | Apache-2.0 OR MIT |
| `mime` | 0.3.18 | Apache-2.0 OR MIT |
| `mime_guess` | 2.0.5 | MIT |
| `minimal-lexical` | 0.2.1 | Apache-2.0 OR MIT |
| `miniz_oxide` | 0.8.9 | Apache-2.0 OR MIT OR Zlib |
| `miniz_oxide` | 0.9.1 | Apache-2.0 OR MIT OR Zlib |
| `mio` | 1.2.6 | MIT |
| `ml-kem` | 0.2.3 | Apache-2.0 OR MIT |
| `moka` | 0.12.16 | (MIT OR Apache-2.0) AND Apache-2.0 |
| `moxcms` | 0.7.11 | Apache-2.0 OR BSD-3-Clause |
| `multimap` | 0.10.1 | Apache-2.0 OR MIT |
| `multiversion_no_op` | 1.0.0 | Apache-2.0 OR MIT |
| `native-tls` | 0.2.18 | Apache-2.0 OR MIT |
| `new_debug_unreachable` | 1.0.6 | MIT |
| `nibble_vec` | 0.1.0 | MIT |
| `nix` | 0.28.0 | MIT |
| `nix` | 0.31.4 | MIT |
| `nix` | 0.32.0 | MIT |
| `nom` | 7.1.3 | MIT |
| `nom` | 8.0.0 | MIT |
| `nonempty` | 0.12.0 | MIT |
| `nu-ansi-term` | 0.50.3 | MIT |
| `nucleo` | 0.5.0 | MPL-2.0 |
| `nucleo-matcher` | 0.3.1 | MPL-2.0 |
| `num-bigint` | 0.4.8 | Apache-2.0 OR MIT |
| `num-conv` | 0.2.2 | Apache-2.0 OR MIT |
| `num-integer` | 0.1.47 | Apache-2.0 OR MIT |
| `num-traits` | 0.2.19 | Apache-2.0 OR MIT |
| `num_threads` | 0.1.8 | Apache-2.0 OR MIT |
| `oauth2` | 5.0.0 | Apache-2.0 OR MIT |
| `objc2` | 0.6.5 | MIT |
| `objc2-app-kit` | 0.3.2 | Apache-2.0 OR MIT OR Zlib |
| `objc2-core-foundation` | 0.3.2 | Apache-2.0 OR MIT OR Zlib |
| `objc2-encode` | 4.1.0 | MIT |
| `objc2-foundation` | 0.3.2 | MIT |
| `oid-registry` | 0.8.1 | Apache-2.0 OR MIT |
| `once_cell` | 1.21.4 | Apache-2.0 OR MIT |
| `opaque-debug` | 0.3.1 | Apache-2.0 OR MIT |
| `opentelemetry` | 0.31.0 | Apache-2.0 |
| `opentelemetry-appender-tracing` | 0.31.1 | Apache-2.0 |
| `opentelemetry-http` | 0.31.0 | Apache-2.0 |
| `opentelemetry-otlp` | 0.31.1 | Apache-2.0 |
| `opentelemetry-proto` | 0.31.0 | Apache-2.0 |
| `opentelemetry-semantic-conventions` | 0.31.0 | Apache-2.0 |
| `opentelemetry_sdk` | 0.31.0 | Apache-2.0 |
| `option-ext` | 0.2.0 | MPL-2.0 |
| `os_info` | 3.15.0 | MIT |
| `outref` | 0.5.2 | MIT |
| `p256` | 0.13.2 | Apache-2.0 OR MIT |
| `p256` | 0.14.0 | Apache-2.0 OR MIT |
| `parking` | 2.2.1 | Apache-2.0 OR MIT |
| `parking_lot` | 0.12.5 | Apache-2.0 OR MIT |
| `parking_lot_core` | 0.9.12 | Apache-2.0 OR MIT |
| `pbkdf2` | 0.12.2 | Apache-2.0 OR MIT |
| `pbkdf2` | 0.13.0 | Apache-2.0 OR MIT |
| `pem` | 3.0.6 | MIT |
| `pem` | 4.0.1 | MIT |
| `pem-rfc7468` | 1.0.0 | Apache-2.0 OR MIT |
| `percent-encoding` | 2.3.2 | Apache-2.0 OR MIT |
| `phf_shared` | 0.14.0 | MIT |
| `pin-project` | 1.2.0 | Apache-2.0 OR MIT |
| `pin-project-internal` | 1.2.0 | Apache-2.0 OR MIT |
| `pin-project-lite` | 0.2.19 | Apache-2.0 OR MIT |
| `pkcs8` | 0.10.2 | Apache-2.0 OR MIT |
| `pkcs8` | 0.11.0 | Apache-2.0 OR MIT |
| `pkg-config` | 0.3.34 | Apache-2.0 OR MIT |
| `png` | 0.18.1 | Apache-2.0 OR MIT |
| `poly1305` | 0.8.0 | Apache-2.0 OR MIT |
| `polyval` | 0.6.2 | Apache-2.0 OR MIT |
| `portable-atomic` | 1.15.0 | Apache-2.0 OR MIT |
| `portable-pty` | 0.9.0 | MIT |
| `potential_utf` | 0.1.6 | Unicode-3.0 |
| `powerfmt` | 0.2.1 | Apache-2.0 OR MIT |
| `ppv-lite86` | 0.2.21 | Apache-2.0 OR MIT |
| `precomputed-hash` | 0.1.1 | MIT |
| `primefield` | 0.14.0 | Apache-2.0 OR MIT |
| `primeorder` | 0.13.6 | Apache-2.0 OR MIT |
| `primeorder` | 0.14.0 | Apache-2.0 OR MIT |
| `proc-macro-crate` | 3.5.0 | Apache-2.0 OR MIT |
| `proc-macro-error-attr3` | 3.2.0 | Apache-2.0 OR MIT |
| `proc-macro-error3` | 3.2.0 | Apache-2.0 OR MIT |
| `proc-macro2` | 1.0.110 | Apache-2.0 OR MIT |
| `prodash` | 31.0.1 | MIT |
| `prost` | 0.14.6 | Apache-2.0 |
| `prost-derive` | 0.14.6 | Apache-2.0 |
| `psl` | 2.1.284 | Apache-2.0 OR MIT |
| `psl-types` | 2.0.11 | Apache-2.0 OR MIT |
| `publicsuffix` | 2.3.0 | Apache-2.0 OR MIT |
| `pxfm` | 0.1.30 | Apache-2.0 OR BSD-3-Clause |
| `quick-error` | 2.0.1 | Apache-2.0 OR MIT |
| `quick-xml` | 0.41.0 | MIT |
| `quote` | 1.0.47 | Apache-2.0 OR MIT |
| `radix_trie` | 0.3.1 | MIT |
| `rama-core` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-dns` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-error` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-http` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-http-backend` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-http-core` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-http-headers` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-http-types` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-macros` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-net` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-socks5` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-tcp` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-tls-rustls` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-udp` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-unix` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-utils` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rand` | 0.10.5 | Apache-2.0 OR MIT |
| `rand` | 0.8.8 | Apache-2.0 OR MIT |
| `rand` | 0.9.5 | Apache-2.0 OR MIT |
| `rand_chacha` | 0.3.1 | Apache-2.0 OR MIT |
| `rand_chacha` | 0.9.0 | Apache-2.0 OR MIT |
| `rand_core` | 0.10.1 | Apache-2.0 OR MIT |
| `rand_core` | 0.6.4 | Apache-2.0 OR MIT |
| `rand_core` | 0.9.5 | Apache-2.0 OR MIT |
| `rand_regex` | 0.18.1 | MIT |
| `rayon` | 1.12.0 | Apache-2.0 OR MIT |
| `rayon-core` | 1.13.0 | Apache-2.0 OR MIT |
| `rcgen` | 0.14.12 | Apache-2.0 OR MIT |
| `ref-cast` | 1.0.27 | Apache-2.0 OR MIT |
| `ref-cast-impl` | 1.0.27 | Apache-2.0 OR MIT |
| `regex` | 1.13.2 | Apache-2.0 OR MIT |
| `regex-automata` | 0.4.19 | Apache-2.0 OR MIT |
| `regex-lite` | 0.1.9 | Apache-2.0 OR MIT |
| `regex-syntax` | 0.8.12 | Apache-2.0 OR MIT |
| `reqwest` | 0.12.28 | Apache-2.0 OR MIT |
| `resolv-conf` | 0.7.6 | Apache-2.0 OR MIT |
| `rfc6979` | 0.6.0 | Apache-2.0 OR MIT |
| `ring` | 0.17.14 | Apache-2.0 AND ISC |
| `rust-embed` | 8.14.0 | MIT |
| `rust-embed-impl` | 8.14.0 | MIT |
| `rust-embed-utils` | 8.14.0 | MIT |
| `rustc-hash` | 2.1.5 | Apache-2.0 OR MIT |
| `rustc_version` | 0.4.1 | Apache-2.0 OR MIT |
| `rusticata-macros` | 4.1.0 | Apache-2.0 OR MIT |
| `rustix` | 1.1.7 | Apache-2.0 OR Apache-2.0 WITH LLVM-exception OR MIT |
| `rustls` | 0.23.49 | Apache-2.0 OR ISC OR MIT |
| `rustls-native-certs` | 0.8.5 | Apache-2.0 OR ISC OR MIT |
| `rustls-pki-types` | 1.16.0 | Apache-2.0 OR MIT |
| `rustls-platform-verifier` | 0.7.1 | Apache-2.0 OR MIT |
| `rustls-webpki` | 0.103.17 | ISC |
| `rustversion` | 1.0.23 | Apache-2.0 OR MIT |
| `ryu` | 1.0.23 | Apache-2.0 OR BSL-1.0 |
| `salsa20` | 0.10.2 | Apache-2.0 OR MIT |
| `same-file` | 1.0.6 | MIT OR Unlicense |
| `schemars` | 0.8.22 | MIT |
| `schemars_derive` | 0.8.22 | MIT |
| `scopeguard` | 1.2.0 | Apache-2.0 OR MIT |
| `scrypt` | 0.11.0 | Apache-2.0 OR MIT |
| `sec1` | 0.7.3 | Apache-2.0 OR MIT |
| `sec1` | 0.8.1 | Apache-2.0 OR MIT |
| `secrecy` | 0.10.3 | Apache-2.0 OR MIT |
| `security-framework` | 3.7.0 | Apache-2.0 OR MIT |
| `security-framework-sys` | 2.17.0 | Apache-2.0 OR MIT |
| `self_cell` | 1.3.0 | Apache-2.0 OR GPL-2.0-only |
| `semver` | 1.0.28 | Apache-2.0 OR MIT |
| `sentry` | 0.46.2 | MIT |
| `sentry-core` | 0.46.2 | MIT |
| `sentry-types` | 0.46.2 | MIT |
| `serde` | 1.0.230 | Apache-2.0 OR MIT |
| `serde_core` | 1.0.230 | Apache-2.0 OR MIT |
| `serde_derive` | 1.0.230 | Apache-2.0 OR MIT |
| `serde_derive_internals` | 0.29.1 | Apache-2.0 OR MIT |
| `serde_html_form` | 0.3.2 | MIT |
| `serde_ignored` | 0.1.14 | Apache-2.0 OR MIT |
| `serde_json` | 1.0.157 | Apache-2.0 OR MIT |
| `serde_path_to_error` | 0.1.20 | Apache-2.0 OR MIT |
| `serde_spanned` | 1.1.3 | Apache-2.0 OR MIT |
| `serde_urlencoded` | 0.7.1 | Apache-2.0 OR MIT |
| `serde_with` | 3.25.0 | Apache-2.0 OR MIT |
| `serde_with_macros` | 3.25.0 | Apache-2.0 OR MIT |
| `serial2` | 0.2.41 | Apache-2.0 OR BSD-2-Clause |
| `sha1` | 0.10.7 | Apache-2.0 OR MIT |
| `sha1` | 0.11.0 | Apache-2.0 OR MIT |
| `sha1_smol` | 1.0.1 | BSD-3-Clause |
| `sha1dc` | 0.1.5 | Apache-2.0 OR MIT |
| `sha2` | 0.10.9 | Apache-2.0 OR MIT |
| `sha2` | 0.11.3 | Apache-2.0 OR MIT |
| `sha3` | 0.10.9 | Apache-2.0 OR MIT |
| `sharded-slab` | 0.1.7 | MIT |
| `shell-words` | 1.1.1 | Apache-2.0 OR MIT |
| `shlex` | 1.3.0 | Apache-2.0 OR MIT |
| `shlex` | 2.0.1 | Apache-2.0 OR MIT |
| `signal-hook-registry` | 1.4.9 | Apache-2.0 OR MIT |
| `signature` | 2.2.0 | Apache-2.0 OR MIT |
| `signature` | 3.0.0 | Apache-2.0 OR MIT |
| `simd-adler32` | 0.3.10 | MIT |
| `simdutf8` | 0.1.5 | Apache-2.0 OR MIT |
| `similar` | 2.7.0 | Apache-2.0 |
| `simple_asn1` | 0.6.4 | ISC |
| `siphasher` | 1.0.6 | Apache-2.0 OR MIT |
| `slab` | 0.4.12 | MIT |
| `smallvec` | 1.16.7 | Apache-2.0 OR MIT |
| `smol_str` | 0.3.7 | Apache-2.0 OR MIT |
| `socket2` | 0.6.7 | Apache-2.0 OR MIT |
| `spiffe` | 0.18.0 | Apache-2.0 |
| `spin` | 0.9.9 | MIT |
| `spki` | 0.7.3 | Apache-2.0 OR MIT |
| `spki` | 0.8.1 | Apache-2.0 OR MIT |
| `sqlx` | 0.9.1 | Apache-2.0 OR MIT |
| `sqlx-core` | 0.9.1 | Apache-2.0 OR MIT |
| `sqlx-macros` | 0.9.1 | Apache-2.0 OR MIT |
| `sqlx-macros-core` | 0.9.1 | Apache-2.0 OR MIT |
| `sqlx-sqlite` | 0.9.1 | Apache-2.0 OR MIT |
| `stable_deref_trait` | 1.2.1 | Apache-2.0 OR MIT |
| `string_cache` | 0.11.0 | Apache-2.0 OR MIT |
| `strsim` | 0.11.1 | MIT |
| `strum` | 0.27.2 | MIT |
| `strum_macros` | 0.27.2 | MIT |
| `strum_macros` | 0.28.0 | MIT |
| `subtle` | 2.6.1 | BSD-3-Clause |
| `supports-color` | 3.0.2 | Apache-2.0 |
| `syn` | 2.0.119 | Apache-2.0 OR MIT |
| `syn` | 3.0.10 | Apache-2.0 OR MIT |
| `sync_wrapper` | 1.0.3 | Apache-2.0 |
| `synstructure` | 0.13.2 | MIT |
| `synstructure` | 0.14.0 | MIT |
| `sys-locale` | 0.3.2 | Apache-2.0 OR MIT |
| `system-configuration` | 0.7.0 | Apache-2.0 OR MIT |
| `system-configuration` | 0.8.0 | Apache-2.0 OR MIT |
| `system-configuration-sys` | 0.6.0 | Apache-2.0 OR MIT |
| `tagptr` | 0.2.0 | Apache-2.0 OR MIT |
| `tar` | 0.4.45 | Apache-2.0 OR MIT |
| `tempfile` | 3.27.0 | Apache-2.0 OR MIT |
| `termcolor` | 1.4.1 | MIT OR Unlicense |
| `thiserror` | 1.0.69 | Apache-2.0 OR MIT |
| `thiserror` | 2.0.24 | Apache-2.0 OR MIT |
| `thiserror-impl` | 1.0.69 | Apache-2.0 OR MIT |
| `thiserror-impl` | 2.0.24 | Apache-2.0 OR MIT |
| `thread_local` | 1.1.10 | Apache-2.0 OR MIT |
| `time` | 0.3.55 | Apache-2.0 OR MIT |
| `time-core` | 0.1.9 | Apache-2.0 OR MIT |
| `time-macros` | 0.2.32 | Apache-2.0 OR MIT |
| `tiny_http` | 0.12.0 | Apache-2.0 OR MIT |
| `tinystr` | 0.8.5 | Unicode-3.0 |
| `tinyvec` | 1.13.3 | Apache-2.0 OR MIT OR Zlib |
| `tokio` | 1.55.0 | MIT |
| `tokio-graceful` | 0.2.2 | Apache-2.0 OR MIT |
| `tokio-macros` | 2.7.2 | MIT |
| `tokio-native-tls` | 0.3.1 | MIT |
| `tokio-rustls` | 0.26.6 | Apache-2.0 OR MIT |
| `tokio-stream` | 0.1.19 | MIT |
| `tokio-test` | 0.4.6 | MIT |
| `tokio-tungstenite` | 0.28.0 | MIT |
| `tokio-util` | 0.7.20 | MIT |
| `toml` | 0.5.11 | Apache-2.0 OR MIT |
| `toml` | 0.9.12+spec-1.1.0 | Apache-2.0 OR MIT |
| `toml_datetime` | 0.7.5+spec-1.1.0 | Apache-2.0 OR MIT |
| `toml_datetime` | 1.1.3+spec-1.1.0 | Apache-2.0 OR MIT |
| `toml_edit` | 0.24.1+spec-1.1.0 | Apache-2.0 OR MIT |
| `toml_edit` | 0.25.22+spec-1.1.0 | Apache-2.0 OR MIT |
| `toml_parser` | 1.1.7+spec-1.1.0 | Apache-2.0 OR MIT |
| `toml_writer` | 1.2.0+spec-1.1.0 | Apache-2.0 OR MIT |
| `tonic` | 0.14.11 | MIT |
| `tonic-prost` | 0.14.11 | MIT |
| `tower` | 0.5.3 | MIT |
| `tower-http` | 0.6.11 | MIT |
| `tower-layer` | 0.3.3 | MIT |
| `tower-service` | 0.3.3 | MIT |
| `tracing` | 0.1.45 | MIT |
| `tracing-attributes` | 0.1.32 | MIT |
| `tracing-core` | 0.1.37 | MIT |
| `tracing-log` | 0.2.0 | MIT |
| `tracing-opentelemetry` | 0.32.1 | MIT |
| `tracing-subscriber` | 0.3.24 | MIT |
| `try-lock` | 0.2.5 | MIT |
| `ts-rs` | 11.1.0 | MIT |
| `ts-rs-macros` | 11.1.0 | MIT |
| `tungstenite` | 0.27.0 | Apache-2.0 OR MIT |
| `type-map` | 0.5.1 | Apache-2.0 OR MIT |
| `typed-path` | 0.13.0 | Apache-2.0 OR MIT |
| `typenum` | 1.20.1 | Apache-2.0 OR MIT |
| `unic-langid` | 0.9.6 | Apache-2.0 OR MIT |
| `unic-langid-impl` | 0.9.6 | Apache-2.0 OR MIT |
| `unicase` | 2.10.0 | Apache-2.0 OR MIT |
| `unicode-bom` | 2.0.3 | Apache-2.0 |
| `unicode-general-category` | 1.1.0 | Apache-2.0 |
| `unicode-ident` | 1.0.27 | (Apache-2.0 OR MIT) AND Unicode-3.0 |
| `unicode-normalization` | 0.1.26 | (MIT OR Apache-2.0) AND Unicode-3.0 |
| `unicode-segmentation` | 1.14.0 | Apache-2.0 OR MIT |
| `unicode-xid` | 0.2.6 | Apache-2.0 OR MIT |
| `universal-hash` | 0.5.1 | Apache-2.0 OR MIT |
| `untrusted` | 0.7.1 | ISC |
| `untrusted` | 0.9.0 | ISC |
| `url` | 2.5.9 | Apache-2.0 OR MIT |
| `urlencoding` | 2.1.3 | MIT |
| `utf-8` | 0.7.6 | Apache-2.0 OR MIT |
| `utf8_iter` | 1.1.0 | Apache-2.0 OR MIT |
| `utf8parse` | 0.2.2 | Apache-2.0 OR MIT |
| `utf_types` | 1.0.0 | Apache-2.0 OR MIT |
| `uuid` | 1.30.0 | Apache-2.0 OR MIT |
| `vcpkg` | 0.2.15 | Apache-2.0 OR MIT |
| `version_check` | 0.9.5 | Apache-2.0 OR MIT |
| `vsimd` | 0.8.0 | MIT |
| `walkdir` | 2.5.1 | MIT OR Unlicense |
| `want` | 0.3.2 | MIT |
| `webbrowser` | 1.2.9 | Apache-2.0 OR MIT |
| `webpki-roots` | 1.0.12 | CDLA-Permissive-2.0 |
| `weezl` | 0.1.12 | Apache-2.0 OR MIT |
| `whoami` | 1.6.1 | Apache-2.0 OR BSL-1.0 OR MIT |
| `wildcard` | 0.3.0 | Apache-2.0 |
| `wildmatch` | 2.7.0 | MIT |
| `winnow` | 0.7.15 | MIT |
| `winnow` | 1.0.5 | MIT |
| `wnaf` | 0.14.1 | Apache-2.0 OR MIT |
| `writeable` | 0.6.4 | Unicode-3.0 |
| `x25519-dalek` | 2.0.1 | BSD-3-Clause |
| `x509-parser` | 0.18.1 | Apache-2.0 OR MIT |
| `xmlparser` | 0.13.6 | Apache-2.0 OR MIT |
| `yasna` | 0.6.0 | Apache-2.0 OR MIT |
| `yoke` | 0.8.4 | Unicode-3.0 |
| `yoke-derive` | 0.8.4 | Unicode-3.0 |
| `zerocopy` | 0.8.66 | Apache-2.0 OR BSD-2-Clause OR MIT |
| `zerofrom` | 0.1.8 | Unicode-3.0 |
| `zerofrom-derive` | 0.1.8 | Unicode-3.0 |
| `zeroize` | 1.9.2 | Apache-2.0 OR MIT |
| `zeroize_derive` | 1.5.0 | Apache-2.0 OR MIT |
| `zerotrie` | 0.2.5 | Unicode-3.0 |
| `zerovec` | 0.11.9 | Unicode-3.0 |
| `zerovec-derive` | 0.11.7 | Unicode-3.0 |
| `zip` | 9.10.1 | MIT |
| `zlib-rs` | 0.6.10 | Zlib |
| `zmij` | 1.0.23 | MIT |
| `zopfli` | 0.8.4 | Apache-2.0 |
| `zstd` | 0.13.6 | BSD-3-Clause |
| `zstd` | 0.14.6 | BSD-3-Clause |
| `zstd-safe` | 7.4.2 | BSD-3-Clause |
| `zstd-safe` | 8.5.0 | BSD-3-Clause |
| `zstd-sys` | 2.2.1+zstd.1.6.0 | BSD-3-Clause AND BSD-2-Clause |
| `zune-core` | 0.5.6 | Apache-2.0 OR MIT OR Zlib |
| `zune-jpeg` | 0.5.19 | Apache-2.0 OR MIT OR Zlib |

### Rust standard library

The helper also links the Rust standard library of the toolchain used to build it. The
standard library is licensed under Apache-2.0 OR MIT, with the exceptions listed in the
toolchain's `COPYRIGHT-library.html` (for example, `library/core/src/unicode` is under
Unicode-3.0).

## Keeping this page current

Regenerate the helper inventory whenever `Helper/CodexexHelper/Cargo.lock` changes, and
check any new licence or `NOTICE` file before the next release. This page reflects
`Cargo.lock` as changed for 2027.1.0 (OpenAI Codex crates at rust-v0.180.0).

## sentry-cocoa (crash reports)

Used through Magrathean's own magrathean-telemetry package, which pins sentry-cocoa 9.x (9.38.0 when
this was written) and links its prebuilt `Sentry` framework. Source: https://github.com/getsentry/sentry-cocoa.
Licence: MIT, Copyright (c) 2015 Sentry. The framework includes SentryCrash, a modified KSCrash (MIT, Karl
Stenerud), code derived from YANDEX LLC (MIT) and facebook/fishhook (BSD 3-Clause), and portions under the Apple
Public Source License 2.0; sentry-cocoa's own notices for those follow its licence, unchanged except that a
dash in one heading is written as a hyphen.

### sentry-cocoa LICENSE.md

```text
The MIT License (MIT)

Copyright (c) 2015 Sentry

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### sentry-cocoa THIRD_PARTY_NOTICES.md

```text
# Third-Party Software Notices and Information

The Sentry Cocoa SDK distribution includes software developed by third parties which carry their own copyright notices and license terms. These notices are provided below.

In the event that a required notice is missing or incorrect, please inform us by creating an issue [here](https://github.com/getsentry/sentry-cocoa/issues).

---

## KSCrash (MIT)

**Source:** https://github.com/kstenerud/KSCrash<br>
**License:** MIT License\
**Copyright:** © 2012 Karl Stenerud

### Scope

The Sentry Cocoa SDK includes SentryCrash, which is a modified version of KSCrash by Karl Stenerud. The KSCrash-originated code is licensed under the MIT License.

```
MIT License

Copyright (c) 2012 Karl Stenerud

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## YANDEX LLC (MIT)

**Source:** https://github.com/kstenerud/KSCrash (Cxa throw swapper implementation)\
**License:** MIT License\
**Copyright:** © 2019 YANDEX LLC

### Scope

The Sentry Cocoa SDK includes SentryCrash, which contains code for swapping `__cxa_throw` that is derived from work by YANDEX LLC. This code is used in `SentryCrashCxaThrowSwapper.c` and is licensed under the MIT License.

```
MIT License

Copyright (c) 2019 YANDEX LLC. All rights reserved.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall remain in place
in this source code.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## facebook/fishhook (BSD 3-Clause)

**Source:** https://github.com/facebook/fishhook<br>
**License:** BSD 3-Clause License\
**Copyright:** © 2013 Facebook, Inc.

### Scope

SentryCrash includes code in `SentryCrashCxaThrowSwapper.c` that is inspired by and derives from facebook/fishhook, which provides runtime symbol rebinding. The fishhook-originated portions are licensed under the BSD 3-Clause License.

```
Copyright (c) 2013, Facebook, Inc.
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:
  * Redistributions of source code must retain the above copyright notice,
    this list of conditions and the following disclaimer.
  * Redistributions in binary form must reproduce the above copyright notice,
    this list of conditions and the following disclaimer in the documentation
    and/or other materials provided with the distribution.
  * Neither the name Facebook nor the names of its contributors may be used to
    endorse or promote products derived from this software without specific
    prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

---

## SentryCrash - Apple-originated code (APSL 2.0)

**Source:** Apple Original Code\
**License:** Apple Public Source License, Version 2.0\
**Copyright:** © 1999-2007 Apple Inc. All Rights Reserved

### Scope

SentryCrash includes portions of source code that are subject to the Apple Public Source License 2.0 (APSL 2.0). This includes structures and constants derived from Apple’s objc4 and CoreFoundation (e.g. in `SentryCrashObjCApple.h` and `SentryCrashMach-O.c`).

```
APPLE PUBLIC SOURCE LICENSE
Version 2.0 - August 6, 2003

Please read this License carefully before downloading this software. By downloading or using this software, you are agreeing to be bound by the terms of this License. If you do not or cannot agree to the terms of this License, please do not download or use the software.

Apple Note: In January 2007, Apple changed its corporate name from "Apple Computer, Inc." to "Apple Inc." This change has been reflected below and copyright years updated, but no other changes have been made to the APSL 2.0.

1. General; Definitions. This License applies to any program or other work which Apple Inc. ("Apple") makes publicly available and which contains a notice placed by Apple identifying such program or work as "Original Code" and stating that it is subject to the terms of this Apple Public Source License version 2.0 ("License"). As used in this License:

1.1 "Applicable Patent Rights" mean: (a) in the case where Apple is the grantor of rights, (i) claims of patents that are now or hereafter acquired, owned by or assigned to Apple and (ii) that cover subject matter contained in the Original Code, but only to the extent necessary to use, reproduce and/or distribute the Original Code without infringement; and (b) in the case where You are the grantor of rights, (i) claims of patents that are now or hereafter acquired, owned by or assigned to You and (ii) that cover subject matter in Your Modifications, taken alone or in combination with Original Code.

1.2 "Contributor" means any person or entity that creates or contributes to the creation of Modifications.

1.3 "Covered Code" means the Original Code, Modifications, the combination of Original Code and any Modifications, and/or any respective portions thereof.

1.4 "Externally Deploy" means: (a) to sublicense, distribute or otherwise make Covered Code available, directly or indirectly, to anyone other than You; and/or (b) to use Covered Code, alone or as part of a Larger Work, in any way to provide a service, including but not limited to delivery of content, through electronic communication with a client other than You.

1.5 "Larger Work" means a work which combines Covered Code or portions thereof with code not governed by the terms of this License.

1.6 "Modifications" mean any addition to, deletion from, and/or change to, the substance and/or structure of the Original Code, any previous Modifications, the combination of Original Code and any previous Modifications, and/or any respective portions thereof. When code is released as a series of files, a Modification is: (a) any addition to or deletion from the contents of a file containing Covered Code; and/or (b) any new file or other representation of computer program statements that contains any part of Covered Code.

1.7 "Original Code" means (a) the Source Code of a program or other work as originally made available by Apple under this License, including the Source Code of any updates or upgrades to such programs or works made available by Apple under this License, and that has been expressly identified by Apple as such in the header file(s) of such work; and (b) the object code compiled from such Source Code and originally made available by Apple under this License

1.8 "Source Code" means the human readable form of a program or other work that is suitable for making modifications to it, including all modules it contains, plus any associated interface definition files, scripts used to control compilation and installation of an executable (object code).

1.9 "You" or "Your" means an individual or a legal entity exercising rights under this License. For legal entities, "You" or "Your" includes any entity which controls, is controlled by, or is under common control with, You, where "control" means (a) the power, direct or indirect, to cause the direction or management of such entity, whether by contract or otherwise, or (b) ownership of fifty percent (50%) or more of the outstanding shares or beneficial ownership of such entity.

2. Permitted Uses; Conditions & Restrictions. Subject to the terms and conditions of this License, Apple hereby grants You, effective on the date You accept this License and download the Original Code, a world-wide, royalty-free, non-exclusive license, to the extent of Apple's Applicable Patent Rights and copyrights covering the Original Code, to do the following:

2.1 Unmodified Code. You may use, reproduce, display, perform, internally distribute within Your organization, and Externally Deploy verbatim, unmodified copies of the Original Code, for commercial or non-commercial purposes, provided that in each instance:

(a) You must retain and reproduce in all copies of Original Code the copyright and other proprietary notices and disclaimers of Apple as they appear in the Original Code, and keep intact all notices in the Original Code that refer to this License; and

(b) You must include a copy of this License with every copy of Source Code of Covered Code and documentation You distribute or Externally Deploy, and You may not offer or impose any terms on such Source Code that alter or restrict this License or the recipients' rights hereunder, except as permitted under Section 6.

2.2 Modified Code. You may modify Covered Code and use, reproduce, display, perform, internally distribute within Your organization, and Externally Deploy Your Modifications and Covered Code, for commercial or non-commercial purposes, provided that in each instance You also meet all of these conditions:

(a) You must satisfy all the conditions of Section 2.1 with respect to the Source Code of the Covered Code;

(b) You must duplicate, to the extent it does not already exist, the notice in Exhibit A in each file of the Source Code of all Your Modifications, and cause the modified files to carry prominent notices stating that You changed the files and the date of any change; and

(c) If You Externally Deploy Your Modifications, You must make Source Code of all Your Externally Deployed Modifications either available to those to whom You have Externally Deployed Your Modifications, or publicly available. Source Code of Your Externally Deployed Modifications must be released under the terms set forth in this License, including the license grants set forth in Section 3 below, for as long as you Externally Deploy the Covered Code or twelve (12) months from the date of initial External Deployment, whichever is longer. You should preferably distribute the Source Code of Your Externally Deployed Modifications electronically (e.g. download from a web site).

2.3 Distribution of Executable Versions. In addition, if You Externally Deploy Covered Code (Original Code and/or Modifications) in object code, executable form only, You must include a prominent notice, in the code itself as well as in related documentation, stating that Source Code of the Covered Code is available under the terms of this License with information on how and where to obtain such Source Code.

2.4 Third Party Rights. You expressly acknowledge and agree that although Apple and each Contributor grants the licenses to their respective portions of the Covered Code set forth herein, no assurances are provided by Apple or any Contributor that the Covered Code does not infringe the patent or other intellectual property rights of any other entity. Apple and each Contributor disclaim any liability to You for claims brought by any other entity based on infringement of intellectual property rights or otherwise. As a condition to exercising the rights and licenses granted hereunder, You hereby assume sole responsibility to secure any other intellectual property rights needed, if any. For example, if a third party patent license is required to allow You to distribute the Covered Code, it is Your responsibility to acquire that license before distributing the Covered Code.

3. Your Grants. In consideration of, and as a condition to, the licenses granted to You under this License, You hereby grant to any person or entity receiving or distributing Covered Code under this License a non-exclusive, royalty-free, perpetual, irrevocable license, under Your Applicable Patent Rights and other intellectual property rights (other than patent) owned or controlled by You, to use, reproduce, display, perform, modify, sublicense, distribute and Externally Deploy Your Modifications of the same scope and extent as Apple's licenses under Sections 2.1 and 2.2 above.

4. Larger Works. You may create a Larger Work by combining Covered Code with other code not governed by the terms of this License and distribute the Larger Work as a single product. In each such instance, You must make sure the requirements of this License are fulfilled for the Covered Code or any portion thereof.

5. Limitations on Patent License. Except as expressly stated in Section 2, no other patent rights, express or implied, are granted by Apple herein. Modifications and/or Larger Works may require additional patent licenses from Apple which Apple may grant in its sole discretion.

6. Additional Terms. You may choose to offer, and to charge a fee for, warranty, support, indemnity or liability obligations and/or other rights consistent with the scope of the license granted herein ("Additional Terms") to one or more recipients of Covered Code. However, You may do so only on Your own behalf and as Your sole responsibility, and not on behalf of Apple or any Contributor. You must obtain the recipient's agreement that any such Additional Terms are offered by You alone, and You hereby agree to indemnify, defend and hold Apple and every Contributor harmless for any liability incurred by or claims asserted against Apple or such Contributor by reason of any such Additional Terms.

7. Versions of the License. Apple may publish revised and/or new versions of this License from time to time. Each version will be given a distinguishing version number. Once Original Code has been published under a particular version of this License, You may continue to use it under the terms of that version. You may also choose to use such Original Code under the terms of any subsequent version of this License published by Apple. No one other than Apple has the right to modify the terms applicable to Covered Code created under this License.

8. NO WARRANTY OR SUPPORT. The Covered Code may contain in whole or in part pre-release, untested, or not fully tested works. The Covered Code may contain errors that could cause failures or loss of data, and may be incomplete or contain inaccuracies. You expressly acknowledge and agree that use of the Covered Code, or any portion thereof, is at Your sole and entire risk. THE COVERED CODE IS PROVIDED "AS IS" AND WITHOUT WARRANTY, UPGRADES OR SUPPORT OF ANY KIND AND APPLE AND APPLE'S LICENSOR(S) (COLLECTIVELY REFERRED TO AS "APPLE" FOR THE PURPOSES OF SECTIONS 8 AND 9) AND ALL CONTRIBUTORS EXPRESSLY DISCLAIM ALL WARRANTIES AND/OR CONDITIONS, EXPRESS OR IMPLIED, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES AND/OR CONDITIONS OF MERCHANTABILITY, OF SATISFACTORY QUALITY, OF FITNESS FOR A PARTICULAR PURPOSE, OF ACCURACY, OF QUIET ENJOYMENT, AND NONINFRINGEMENT OF THIRD PARTY RIGHTS. APPLE AND EACH CONTRIBUTOR DOES NOT WARRANT AGAINST INTERFERENCE WITH YOUR ENJOYMENT OF THE COVERED CODE, THAT THE FUNCTIONS CONTAINED IN THE COVERED CODE WILL MEET YOUR REQUIREMENTS, THAT THE OPERATION OF THE COVERED CODE WILL BE UNINTERRUPTED OR ERROR-FREE, OR THAT DEFECTS IN THE COVERED CODE WILL BE CORRECTED. NO ORAL OR WRITTEN INFORMATION OR ADVICE GIVEN BY APPLE, AN APPLE AUTHORIZED REPRESENTATIVE OR ANY CONTRIBUTOR SHALL CREATE A WARRANTY. You acknowledge that the Covered Code is not intended for use in the operation of nuclear facilities, aircraft navigation, communication systems, or air traffic control machines in which case the failure of the Covered Code could lead to death, personal injury, or severe physical or environmental damage.

9. LIMITATION OF LIABILITY. TO THE EXTENT NOT PROHIBITED BY LAW, IN NO EVENT SHALL APPLE OR ANY CONTRIBUTOR BE LIABLE FOR ANY INCIDENTAL, SPECIAL, INDIRECT OR CONSEQUENTIAL DAMAGES ARISING OUT OF OR RELATING TO THIS LICENSE OR YOUR USE OR INABILITY TO USE THE COVERED CODE, OR ANY PORTION THEREOF, WHETHER UNDER A THEORY OF CONTRACT, WARRANTY, TORT (INCLUDING NEGLIGENCE), PRODUCTS LIABILITY OR OTHERWISE, EVEN IF APPLE OR SUCH CONTRIBUTOR HAS BEEN ADVISED OF THE POSSIBILITY OF SUCH DAMAGES AND NOTWITHSTANDING THE FAILURE OF ESSENTIAL PURPOSE OF ANY REMEDY. SOME JURISDICTIONS DO NOT ALLOW THE LIMITATION OF LIABILITY OF INCIDENTAL OR CONSEQUENTIAL DAMAGES, SO THIS LIMITATION MAY NOT APPLY TO YOU. In no event shall Apple's total liability to You for all damages (other than as may be required by applicable law) under this License exceed the amount of fifty dollars ($50.00).

10. Trademarks. This License does not grant any rights to use the trademarks or trade names "Apple", "Mac", "Mac OS", "QuickTime", "QuickTime Streaming Server" or any other trademarks, service marks, logos or trade names belonging to Apple (collectively "Apple Marks") or to any trademark, service mark, logo or trade name belonging to any Contributor. You agree not to use any Apple Marks in or as part of the name of products derived from the Original Code or to endorse or promote products derived from the Original Code other than as expressly permitted by and in strict compliance at all times with Apple's third party trademark usage guidelines which are posted at http://www.apple.com/legal/guidelinesfor3rdparties.html.

11. Ownership. Subject to the licenses granted under this License, each Contributor retains all rights, title and interest in and to any Modifications made by such Contributor. Apple retains all rights, title and interest in and to the Original Code and any Modifications made by or on behalf of Apple ("Apple Modifications"), and such Apple Modifications will not be automatically subject to this License. Apple may, at its sole discretion, choose to license such Apple Modifications under this License, or on different terms from those contained in this License or may choose not to license them at all.

12. Termination.

12.1 Termination. This License and the rights granted hereunder will terminate:

(a) automatically without notice from Apple if You fail to comply with any term(s) of this License and fail to cure such breach within 30 days of becoming aware of such breach;
(b) immediately in the event of the circumstances described in Section 13.5(b); or
(c) automatically without notice from Apple if You, at any time during the term of this License, commence an action for patent infringement against Apple; provided that Apple did not first commence an action for patent infringement against You in that instance.

12.2 Effect of Termination. Upon termination, You agree to immediately stop any further use, reproduction, modification, sublicensing and distribution of the Covered Code. All sublicenses to the Covered Code which have been properly granted prior to termination shall survive any termination of this License. Provisions which, by their nature, should remain in effect beyond the termination of this License shall survive, including but not limited to Sections 3, 5, 8, 9, 10, 11, 12.2 and 13. No party will be liable to any other for compensation, indemnity or damages of any sort solely as a result of terminating this License in accordance with its terms, and termination of this License will be without prejudice to any other right or remedy of any party.

13. Miscellaneous.

13.1 Government End Users. The Covered Code is a "commercial item" as defined in FAR 2.101. Government software and technical data rights in the Covered Code include only those rights customarily provided to the public as defined in this License. This customary commercial license in technical data and software is provided in accordance with FAR 12.211 (Technical Data) and 12.212 (Computer Software) and, for Department of Defense purchases, DFAR 252.227-7015 (Technical Data -- Commercial Items) and 227.7202-3 (Rights in Commercial Computer Software or Computer Software Documentation). Accordingly, all U.S. Government End Users acquire Covered Code with only those rights set forth herein.

13.2 Relationship of Parties. This License will not be construed as creating an agency, partnership, joint venture or any other form of legal association between or among You, Apple or any Contributor, and You will not represent to the contrary, whether expressly, by implication, appearance or otherwise.

13.3 Independent Development. Nothing in this License will impair Apple's right to acquire, license, develop, have others develop for it, market and/or distribute technology or products that perform the same or similar functions as, or otherwise compete with, Modifications, Larger Works, technology or products that You may develop, produce, market or distribute.

13.4 Waiver; Construction. Failure by Apple or any Contributor to enforce any provision of this License will not be deemed a waiver of future enforcement of that or any other provision. Any law or regulation which provides that the language of a contract shall be construed against the drafter will not apply to this License.

13.5 Severability. (a) If for any reason a court of competent jurisdiction finds any provision of this License, or portion thereof, to be unenforceable, that provision of the License will be enforced to the maximum extent permissible so as to effect the economic benefits and intent of the parties, and the remainder of this License will continue in full force and effect. (b) Notwithstanding the foregoing, if applicable law prohibits or restricts You from fully and/or specifically complying with Sections 2 and/or 3 or prevents the enforceability of either of those Sections, this License will immediately terminate and You must immediately discontinue any use of the Covered Code and destroy all copies of it that are in your possession or control.

13.6 Dispute Resolution. Any litigation or other dispute resolution between You and Apple relating to this License shall take place in the Northern District of California, and You and Apple hereby consent to the personal jurisdiction of, and venue in, the state and federal courts within that District with respect to this License. The application of the United Nations Convention on Contracts for the International Sale of Goods is expressly excluded.

13.7 Entire Agreement; Governing Law. This License constitutes the entire agreement between the parties with respect to the subject matter hereof. This License shall be governed by the laws of the United States and the State of California, except that body of California law concerning conflicts of law.

Where You are located in the province of Quebec, Canada, the following clause applies: The parties hereby confirm that they have requested that this License and all related documents be drafted in English. Les parties ont exigé que le présent contrat et tous les documents connexes soient rédigés en anglais.

EXHIBIT A.

"Portions Copyright (c) 1999-2007 Apple Inc. All Rights Reserved.

This file contains Original Code and/or Modifications of Original Code as defined in and that are subject to the Apple Public Source License Version 2.0 (the 'License'). You may not use this file except in compliance with the License. Please obtain a copy of the License at http://www.opensource.apple.com/apsl/ and read it before using this file.

The Original Code and all software distributed under the License are distributed on an 'AS IS' basis, WITHOUT WARRANTY OF ANY KIND, EITHER EXPRESS OR IMPLIED, AND APPLE HEREBY DISCLAIMS ALL SUCH WARRANTIES, INCLUDING WITHOUT LIMITATION, ANY WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE, QUIET ENJOYMENT OR NON-INFRINGEMENT. Please see the License for the specific language governing rights and limitations under the License."
```
```
