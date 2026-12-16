# Third-party notices

This page lists the third-party material that Codexex ships and the licence each part is
under.

Last updated 2 December 2026.

The attribution and notice text that must accompany a Codexex distribution is in
[NOTICE](../../NOTICE). This page is the full inventory behind it.

## What ships

Codexex ships as a macOS app and an iOS app with its widgets. The macOS app embeds the Rust
helper (`Helper/CodexexHelper/`), built for `aarch64-apple-darwin` and
`x86_64-apple-darwin`, in the app bundle and in its XPC service. The iOS app does not
include the helper.

The MatrixQuota prototype (`Prototypes/MatrixQuota/`) is not part of any app target or
build script and is not distributed; its npm dependencies do not ship.

## Swift app

`Package.swift` declares no third-party Swift packages, and both `Package.resolved` files
(the repository root and `CodexMeter.xcodeproj`) contain no pinned packages.

### Icon asset

The OpenAI/Codex mark shown in the macOS menu bar
(`Sources/CodexMeterApp/Assets.xcassets/OpenAILogo.imageset/openai-logo.svg`) is adapted
from CodexBar's `ProviderIcon-codex.svg`.

| Component | Licence | Copyright |
| --- | --- | --- |
| CodexBar `ProviderIcon-codex.svg` ([steipete/CodexBar](https://github.com/steipete/CodexBar)) | MIT | Copyright (c) 2026 Peter Steinberger |

The full MIT licence text is reproduced in [NOTICE](../../NOTICE).

## Rust helper

The helper's dependencies are declared in `Helper/CodexexHelper/Cargo.toml` and pinned in
`Helper/CodexexHelper/Cargo.lock`. The repository's `cargo-deny` workflow checks their
licences, sources and bans on every push and pull request to `main`, against the allow-list
in `Helper/CodexexHelper/deny.toml`.

### Direct dependencies

| Dependency | Locked version | Licence |
| --- | --- | --- |
| `codex-protocol`, `codex-backend-client`, `codex-client`, `codex-login` ([openai/codex](https://github.com/openai/codex) at `1009efd55b938f3e7c7e04d2ca19e4e54b2d389d`) | 0.178.0 | Apache-2.0 |
| `anyhow` | 1.0.104 | MIT OR Apache-2.0 |
| `base64` | 0.23.1 | MIT OR Apache-2.0 |
| `chrono` | 0.4.45 | MIT OR Apache-2.0 |
| `httpdate` | 1.0.3 | MIT OR Apache-2.0 |
| `libc` | 0.2.191 | MIT OR Apache-2.0 |
| `reqwest` | 0.12.28 | MIT OR Apache-2.0 |
| `serde` | 1.0.229 | MIT OR Apache-2.0 |
| `serde_json` | 1.0.154 | MIT OR Apache-2.0 |
| `thiserror` | 2.0.21 | MIT OR Apache-2.0 |
| `tokio` | 1.54.1 | MIT |
| `urlencoding` | 2.1.3 | MIT |

`Cargo.toml` replaces four crates.io packages with forks or pinned upstream revisions:

| Crate | Fork and revision | Version | Licence |
| --- | --- | --- | --- |
| `tokio-tungstenite` | [openai-oss-forks/tokio-tungstenite](https://github.com/openai-oss-forks/tokio-tungstenite) at `7a920470d62138955446b64220c7609e46ad770e` | 0.28.0 | MIT |
| `tungstenite` | [openai-oss-forks/tungstenite-rs](https://github.com/openai-oss-forks/tungstenite-rs) at `e19950ef7828cb311e6d51a6bedcebf0192e055c` | 0.27.0 | MIT OR Apache-2.0 |
| `sqlx-core` | [transact-rs/sqlx](https://github.com/transact-rs/sqlx) at `10462fa4414c6c7f1ed1d39bb31678e3b726878c` | 0.9.0 | MIT OR Apache-2.0 |
| `sqlx-sqlite` | [transact-rs/sqlx](https://github.com/transact-rs/sqlx) at `10462fa4414c6c7f1ed1d39bb31678e3b726878c` | 0.9.0 | MIT OR Apache-2.0 |

The development dependencies (`pretty_assertions`, `serial_test`, `tempfile`, `wiremock`
and the extra `tokio` test features) are used only for tests and do not ship.

### OpenAI Codex crates

The four direct `codex-*` dependencies bring in 57 crates from the
[openai/codex](https://github.com/openai/codex) repository at commit
`1009efd55b938f3e7c7e04d2ca19e4e54b2d389d`, all at version 0.178.0 and all under
Apache-2.0:

`codex-agent-identity`, `codex-api`, `codex-async-utils`, `codex-aws-auth`, `codex-backend-client`, `codex-backend-openapi-models`, `codex-client`, `codex-collaboration-mode-templates`, `codex-config`, `codex-context-fragments`, `codex-execpolicy-rules`, `codex-extension-items`, `codex-features`, `codex-feedback`, `codex-file-search`, `codex-file-system`, `codex-git-utils`, `codex-guardian-context`, `codex-history`, `codex-http-client`, `codex-http-headers-helper`, `codex-keyring-store`, `codex-login`, `codex-model-provider`, `codex-model-provider-info`, `codex-models-manager`, `codex-network-policy-types`, `codex-network-proxy`, `codex-otel`, `codex-prompts`, `codex-protocol`, `codex-response-debug-context`, `codex-rollout`, `codex-runtime-agent-instance`, `codex-secrets`, `codex-state`, `codex-terminal-detection`, `codex-thread-context-ids`, `codex-utils-absolute-path`, `codex-utils-cache`, `codex-utils-cached-str`, `codex-utils-home-dir`, `codex-utils-image`, `codex-utils-model-facing-id`, `codex-utils-output-truncation`, `codex-utils-path`, `codex-utils-path-uri`, `codex-utils-process`, `codex-utils-pty`, `codex-utils-redacted-string`, `codex-utils-rustls-provider`, `codex-utils-stream-parser`, `codex-utils-string`, `codex-utils-template`, `codex-websocket-client`, `codex-windows-sandbox`, `codex-workload-identity`

The repository's `NOTICE` file at that commit is reproduced verbatim in
[NOTICE](../../NOTICE).

### Licences with specific conditions

Every licence in the helper's dependency graph is permissive, except the one file-level
copyleft licence noted below.

| Crate | Licence | How Codexex complies |
| --- | --- | --- |
| `moka` 0.12.16 | (MIT OR Apache-2.0) AND Apache-2.0 | Two of its files are under Apache-2.0 only. Its `NOTICE` file is reproduced verbatim in [NOTICE](../../NOTICE). |
| `option-ext` 0.2.0 | MPL-2.0 | Used unmodified. Its source code is available at [crates.io](https://crates.io/crates/option-ext/0.2.0) and [soc/option-ext](https://github.com/soc/option-ext). |
| `self_cell` 1.3.0 | Apache-2.0 OR GPL-2.0-only | Codexex uses it under Apache-2.0. |
| `webpki-roots` 1.0.10 | CDLA-Permissive-2.0 | The licence text is in the crate's `LICENSE` file and at <https://cdla.dev/permissive-2-0/>. |
| 20 crates from [unicode-org/icu4x](https://github.com/unicode-org/icu4x) | Unicode-3.0 | Listed in the inventory below; the licence text is in each crate's `LICENSE` file. |

### Full inventory

The table lists every crate compiled into the shipped helper binary, other than the
OpenAI Codex crates above: 575 crates. It is the normal (non-development, non-build-script,
non-procedural-macro) dependency graph resolved from `Cargo.lock` for both release targets
with `cargo tree --locked --edges normal,no-proc-macro`. Licences are as declared in each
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
| `ahash` | 0.8.12 | Apache-2.0 OR MIT |
| `aho-corasick` | 1.1.5 | MIT OR Unlicense |
| `allocator-api2` | 0.2.21 | Apache-2.0 OR MIT |
| `anstream` | 1.0.0 | Apache-2.0 OR MIT |
| `anstyle` | 1.0.14 | Apache-2.0 OR MIT |
| `anstyle-parse` | 1.0.0 | Apache-2.0 OR MIT |
| `anstyle-query` | 1.1.5 | Apache-2.0 OR MIT |
| `anyhow` | 1.0.104 | Apache-2.0 OR MIT |
| `arc-swap` | 1.9.3 | Apache-2.0 OR MIT |
| `arrayref` | 0.3.9 | BSD-2-Clause |
| `arrayvec` | 0.7.8 | Apache-2.0 OR MIT |
| `ascii` | 1.1.0 | Apache-2.0 OR MIT |
| `asn1-rs` | 0.7.2 | Apache-2.0 OR MIT |
| `async-channel` | 2.5.0 | Apache-2.0 OR MIT |
| `async-compression` | 0.4.54 | Apache-2.0 OR MIT |
| `asynk-strim` | 0.1.5 | Apache-2.0 OR MIT |
| `atoi` | 2.0.0 | MIT |
| `atomic-waker` | 1.1.2 | Apache-2.0 OR MIT |
| `aws-config` | 1.13.0 | Apache-2.0 |
| `aws-credential-types` | 1.3.1 | Apache-2.0 |
| `aws-lc-rs` | 1.18.2 | ISC AND (Apache-2.0 OR ISC) |
| `aws-lc-sys` | 0.46.0 | ISC AND (Apache-2.0 OR ISC) AND Apache-2.0 AND MIT AND BSD-3-Clause AND (Apache-2.0 OR ISC OR MIT) AND (Apache-2.0 OR ISC OR MIT-0) |
| `aws-runtime` | 1.10.2 | Apache-2.0 |
| `aws-sdk-signin` | 1.30.0 | Apache-2.0 |
| `aws-sdk-sso` | 1.117.0 | Apache-2.0 |
| `aws-sdk-ssooidc` | 1.119.0 | Apache-2.0 |
| `aws-sdk-sts` | 1.122.0 | Apache-2.0 |
| `aws-sigv4` | 1.6.3 | Apache-2.0 |
| `aws-smithy-async` | 1.3.1 | Apache-2.0 |
| `aws-smithy-http` | 0.64.2 | Apache-2.0 |
| `aws-smithy-http-client` | 1.5.1 | Apache-2.0 |
| `aws-smithy-json` | 0.65.0 | Apache-2.0 |
| `aws-smithy-observability` | 0.3.0 | Apache-2.0 |
| `aws-smithy-query` | 0.64.0 | Apache-2.0 |
| `aws-smithy-runtime` | 1.16.1 | Apache-2.0 |
| `aws-smithy-runtime-api` | 1.19.1 | Apache-2.0 |
| `aws-smithy-schema` | 1.1.0 | Apache-2.0 |
| `aws-smithy-types` | 1.9.0 | Apache-2.0 |
| `aws-smithy-xml` | 0.64.0 | Apache-2.0 |
| `aws-types` | 1.7.0 | Apache-2.0 |
| `base16ct` | 0.2.0 | Apache-2.0 OR MIT |
| `base64` | 0.22.1 | Apache-2.0 OR MIT |
| `base64` | 0.23.1 | Apache-2.0 OR MIT |
| `base64-simd` | 0.8.0 | MIT |
| `base64ct` | 1.8.3 | Apache-2.0 OR MIT |
| `bech32` | 0.11.1 | MIT |
| `bitflags` | 2.13.2 | Apache-2.0 OR MIT |
| `blake2` | 0.10.6 | Apache-2.0 OR MIT |
| `blake3` | 1.8.2 | Apache-2.0 OR Apache-2.0 WITH LLVM-exception OR CC0-1.0 |
| `block-buffer` | 0.10.4 | Apache-2.0 OR MIT |
| `block-buffer` | 0.12.1 | Apache-2.0 OR MIT |
| `block2` | 0.6.2 | MIT |
| `bstr` | 1.13.1 | Apache-2.0 OR MIT |
| `bumpalo` | 3.20.3 | Apache-2.0 OR MIT |
| `bytemuck` | 1.25.2 | Apache-2.0 OR MIT OR Zlib |
| `byteorder` | 1.5.0 | MIT OR Unlicense |
| `byteorder-lite` | 0.1.0 | MIT OR Unlicense |
| `bytes` | 1.12.1 | MIT |
| `bytes-utils` | 0.1.4 | Apache-2.0 OR MIT |
| `bzip2` | 0.6.1 | Apache-2.0 OR MIT |
| `bzip2-sys` | 0.1.13+1.0.8 | Apache-2.0 OR MIT |
| `caseless` | 0.2.2 | MIT |
| `cfg-if` | 1.0.5 | Apache-2.0 OR MIT |
| `chacha20` | 0.9.1 | Apache-2.0 OR MIT |
| `chacha20poly1305` | 0.10.1 | Apache-2.0 OR MIT |
| `chardetng` | 0.1.17 | Apache-2.0 OR MIT |
| `chrono` | 0.4.45 | Apache-2.0 OR MIT |
| `chunked_transfer` | 1.5.0 | Apache-2.0 OR MIT |
| `cipher` | 0.4.4 | Apache-2.0 OR MIT |
| `cipher` | 0.5.2 | Apache-2.0 OR MIT |
| `clap` | 4.6.7 | Apache-2.0 OR MIT |
| `clap_builder` | 4.6.7 | Apache-2.0 OR MIT |
| `clap_lex` | 1.1.1 | Apache-2.0 OR MIT |
| `clru` | 0.6.3 | MIT |
| `cmov` | 0.5.4 | Apache-2.0 OR MIT |
| `color_quant` | 1.1.0 | MIT |
| `colorchoice` | 1.0.5 | Apache-2.0 OR MIT |
| `compression-codecs` | 0.4.49 | Apache-2.0 OR MIT |
| `compression-core` | 0.4.34 | Apache-2.0 OR MIT |
| `concurrent-queue` | 2.5.0 | Apache-2.0 OR MIT |
| `const-hex` | 1.19.3 | Apache-2.0 OR MIT |
| `const-oid` | 0.10.2 | Apache-2.0 OR MIT |
| `const-oid` | 0.9.6 | Apache-2.0 OR MIT |
| `const_format` | 0.2.36 | Zlib |
| `constant_time_eq` | 0.3.1 | Apache-2.0 OR CC0-1.0 OR MIT-0 |
| `constant_time_eq` | 0.6.2 | Apache-2.0 OR CC0-1.0 OR MIT-0 |
| `cookie` | 0.18.3 | Apache-2.0 OR MIT |
| `cookie-factory` | 0.3.3 | MIT |
| `cookie_store` | 0.22.1 | Apache-2.0 OR MIT |
| `core-foundation` | 0.10.1 | Apache-2.0 OR MIT |
| `core-foundation` | 0.9.4 | Apache-2.0 OR MIT |
| `core-foundation-sys` | 0.8.7 | Apache-2.0 OR MIT |
| `core_detect` | 1.0.0 | Apache-2.0 OR MIT |
| `cpubits` | 0.1.1 | Apache-2.0 OR MIT |
| `cpufeatures` | 0.2.17 | Apache-2.0 OR MIT |
| `cpufeatures` | 0.3.1 | Apache-2.0 OR MIT |
| `crc` | 3.4.0 | Apache-2.0 OR MIT |
| `crc-catalog` | 2.5.0 | Apache-2.0 OR MIT |
| `crc32fast` | 1.5.3 | Apache-2.0 OR MIT |
| `critical-section` | 1.2.0 | Apache-2.0 OR MIT |
| `crossbeam-channel` | 0.5.17 | Apache-2.0 OR MIT |
| `crossbeam-deque` | 0.8.8 | Apache-2.0 OR MIT |
| `crossbeam-epoch` | 0.9.21 | Apache-2.0 OR MIT |
| `crossbeam-queue` | 0.3.14 | Apache-2.0 OR MIT |
| `crossbeam-utils` | 0.8.23 | Apache-2.0 OR MIT |
| `crypto-bigint` | 0.5.5 | Apache-2.0 OR MIT |
| `crypto-common` | 0.1.7 | Apache-2.0 OR MIT |
| `crypto-common` | 0.2.2 | Apache-2.0 OR MIT |
| `crypto_box` | 0.9.1 | Apache-2.0 OR MIT |
| `crypto_secretbox` | 0.1.1 | Apache-2.0 OR MIT |
| `csv` | 1.4.0 | MIT OR Unlicense |
| `csv-core` | 0.1.13 | MIT OR Unlicense |
| `ctr` | 0.9.2 | Apache-2.0 OR MIT |
| `ctutils` | 0.4.5 | Apache-2.0 OR MIT |
| `curve25519-dalek` | 4.1.3 | BSD-3-Clause |
| `data-encoding` | 2.11.1 | MIT |
| `debugid` | 0.8.0 | Apache-2.0 |
| `deflate64` | 0.1.12 | MIT |
| `der` | 0.7.10 | Apache-2.0 OR MIT |
| `der-parser` | 10.0.0 | Apache-2.0 OR MIT |
| `deranged` | 0.5.9 | Apache-2.0 OR MIT |
| `derive_more` | 2.1.1 | MIT |
| `digest` | 0.10.7 | Apache-2.0 OR MIT |
| `digest` | 0.11.3 | Apache-2.0 OR MIT |
| `dirs` | 6.0.0 | Apache-2.0 OR MIT |
| `dirs-sys` | 0.5.0 | Apache-2.0 OR MIT |
| `dns-lookup` | 3.0.1 | Apache-2.0 OR MIT |
| `downcast-rs` | 1.2.1 | Apache-2.0 OR MIT |
| `dunce` | 1.0.5 | Apache-2.0 OR CC0-1.0 OR MIT-0 |
| `dyn-clone` | 1.0.20 | Apache-2.0 OR MIT |
| `ecdsa` | 0.16.9 | Apache-2.0 OR MIT |
| `ed25519` | 2.2.3 | Apache-2.0 OR MIT |
| `ed25519-dalek` | 2.2.0 | BSD-3-Clause |
| `either` | 1.19.0 | Apache-2.0 OR MIT |
| `elliptic-curve` | 0.13.8 | Apache-2.0 OR MIT |
| `encoding_rs` | 0.8.42 | (Apache-2.0 OR MIT) AND BSD-3-Clause |
| `endian-type` | 0.2.0 | MIT |
| `equivalent` | 1.0.3 | Apache-2.0 OR MIT |
| `errno` | 0.3.14 | Apache-2.0 OR MIT |
| `event-listener` | 5.4.2 | Apache-2.0 OR MIT |
| `event-listener-strategy` | 0.5.4 | Apache-2.0 OR MIT |
| `eventsource-stream` | 0.2.3 | Apache-2.0 OR MIT |
| `faster-hex` | 0.10.1 | MIT |
| `faster-hex` | 2.1.0 | MIT |
| `fastrand` | 2.5.0 | Apache-2.0 OR MIT |
| `fdeflate` | 0.3.7 | Apache-2.0 OR MIT |
| `ff` | 0.13.1 | Apache-2.0 OR MIT |
| `file-id` | 0.2.3 | Apache-2.0 OR MIT |
| `filedescriptor` | 0.8.3 | MIT |
| `filetime` | 0.2.29 | Apache-2.0 OR MIT |
| `fixed_decimal` | 0.7.3 | Unicode-3.0 |
| `flate2` | 1.1.10 | Apache-2.0 OR MIT |
| `fluent` | 0.17.0 | Apache-2.0 OR MIT |
| `fluent-bundle` | 0.16.0 | Apache-2.0 OR MIT |
| `fluent-langneg` | 0.13.1 | Apache-2.0 OR MIT |
| `fluent-syntax` | 0.12.0 | Apache-2.0 OR MIT |
| `flume` | 0.12.0 | Apache-2.0 OR MIT |
| `fnv` | 1.0.7 | Apache-2.0 OR MIT |
| `foldhash` | 0.2.0 | Zlib |
| `form_urlencoded` | 1.2.2 | Apache-2.0 OR MIT |
| `futures` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-channel` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-core` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-executor` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-intrusive` | 0.5.0 | Apache-2.0 OR MIT |
| `futures-io` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-sink` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-task` | 0.3.34 | Apache-2.0 OR MIT |
| `futures-util` | 0.3.34 | Apache-2.0 OR MIT |
| `generic-array` | 0.14.7 | MIT |
| `gethostname` | 1.1.0 | Apache-2.0 |
| `getrandom` | 0.2.17 | Apache-2.0 OR MIT |
| `getrandom` | 0.3.4 | Apache-2.0 OR MIT |
| `getrandom` | 0.4.3 | Apache-2.0 OR MIT |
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
| `globset` | 0.4.20 | MIT OR Unlicense |
| `group` | 0.13.0 | Apache-2.0 OR MIT |
| `h2` | 0.4.20 | MIT |
| `hash32` | 0.3.1 | Apache-2.0 OR MIT |
| `hashbrown` | 0.16.1 | Apache-2.0 OR MIT |
| `hashbrown` | 0.17.1 | Apache-2.0 OR MIT |
| `hashlink` | 0.11.1 | Apache-2.0 OR MIT |
| `headers` | 0.4.2 | MIT |
| `headers-core` | 0.3.0 | MIT |
| `heapless` | 0.8.0 | Apache-2.0 OR MIT |
| `hex` | 0.4.3 | Apache-2.0 OR MIT |
| `hickory-proto` | 0.25.2 | Apache-2.0 OR MIT |
| `hickory-resolver` | 0.25.2 | Apache-2.0 OR MIT |
| `hkdf` | 0.12.4 | Apache-2.0 OR MIT |
| `hmac` | 0.12.1 | Apache-2.0 OR MIT |
| `hmac` | 0.13.0 | Apache-2.0 OR MIT |
| `hpke` | 0.12.0 | Apache-2.0 OR MIT |
| `http` | 1.5.0 | Apache-2.0 OR MIT |
| `http-body` | 1.1.0 | MIT |
| `http-body-util` | 0.1.5 | MIT |
| `http-range-header` | 0.4.2 | MIT |
| `httparse` | 1.10.1 | Apache-2.0 OR MIT |
| `httpdate` | 1.0.3 | Apache-2.0 OR MIT |
| `hybrid-array` | 0.2.3 | Apache-2.0 OR MIT |
| `hybrid-array` | 0.4.15 | Apache-2.0 OR MIT |
| `hyper` | 1.12.0 | MIT |
| `hyper-rustls` | 0.27.10 | Apache-2.0 OR ISC OR MIT |
| `hyper-timeout` | 0.5.2 | Apache-2.0 OR MIT |
| `hyper-tls` | 0.6.0 | Apache-2.0 OR MIT |
| `hyper-util` | 0.1.21 | MIT |
| `i18n-embed` | 0.16.0 | MIT |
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
| `idna` | 1.1.0 | Apache-2.0 OR MIT |
| `idna_adapter` | 1.2.2 | Apache-2.0 OR MIT |
| `ignore` | 0.4.33 | MIT OR Unlicense |
| `image` | 0.25.9 | Apache-2.0 OR MIT |
| `image-webp` | 0.2.4 | Apache-2.0 OR MIT |
| `indexmap` | 2.14.2 | Apache-2.0 OR MIT |
| `inout` | 0.1.4 | Apache-2.0 OR MIT |
| `inout` | 0.2.6 | Apache-2.0 OR MIT |
| `intl-memoizer` | 0.5.3 | Apache-2.0 OR MIT |
| `intl_pluralrules` | 7.0.2 | Apache-2.0 OR MIT |
| `io_tee` | 0.1.1 | Apache-2.0 OR MIT |
| `ipnet` | 2.12.2 | Apache-2.0 OR MIT |
| `iri-string` | 0.7.14 | Apache-2.0 OR MIT |
| `is_ci` | 1.2.0 | ISC |
| `is_terminal_polyfill` | 1.70.2 | Apache-2.0 OR MIT |
| `itertools` | 0.14.0 | Apache-2.0 OR MIT |
| `itoa` | 1.0.18 | Apache-2.0 OR MIT |
| `jiff` | 0.2.38 | MIT OR Unlicense |
| `jiff-core` | 0.1.1 | MIT OR Unlicense |
| `jsonwebtoken` | 9.3.1 | MIT |
| `keccak` | 0.1.6 | Apache-2.0 OR MIT |
| `kem` | 0.3.0-pre.0 | Apache-2.0 OR MIT |
| `keyring` | 3.6.3 | Apache-2.0 OR MIT |
| `konst` | 0.2.20 | Zlib |
| `konst_macro_rules` | 0.2.19 | Zlib |
| `lazy_static` | 1.5.1 | Apache-2.0 OR MIT |
| `libbz2-rs-sys` | 0.2.7 | bzip2-1.0.6 |
| `libc` | 0.2.191 | Apache-2.0 OR MIT |
| `libsqlite3-sys` | 0.39.1 | MIT |
| `litemap` | 0.8.3 | Unicode-3.0 |
| `lock_api` | 0.4.14 | Apache-2.0 OR MIT |
| `log` | 0.4.34 | Apache-2.0 OR MIT |
| `lru` | 0.18.5 | MIT |
| `lzma-rust2` | 0.25.0 | Apache-2.0 |
| `matchers` | 0.2.0 | MIT |
| `matchit` | 0.9.2 | MIT AND BSD-3-Clause |
| `md5` | 0.8.1 | Apache-2.0 OR MIT |
| `memchr` | 2.8.3 | MIT OR Unlicense |
| `memmap2` | 0.9.12 | Apache-2.0 OR MIT |
| `mime` | 0.3.17 | Apache-2.0 OR MIT |
| `mime_guess` | 2.0.5 | MIT |
| `minimal-lexical` | 0.2.1 | Apache-2.0 OR MIT |
| `miniz_oxide` | 0.8.9 | Apache-2.0 OR MIT OR Zlib |
| `miniz_oxide` | 0.9.1 | Apache-2.0 OR MIT OR Zlib |
| `mio` | 1.2.4 | MIT |
| `ml-kem` | 0.2.3 | Apache-2.0 OR MIT |
| `moka` | 0.12.16 | (MIT OR Apache-2.0) AND Apache-2.0 |
| `moxcms` | 0.7.11 | Apache-2.0 OR BSD-3-Clause |
| `multimap` | 0.10.1 | Apache-2.0 OR MIT |
| `native-tls` | 0.2.18 | Apache-2.0 OR MIT |
| `new_debug_unreachable` | 1.0.6 | MIT |
| `nibble_vec` | 0.1.0 | MIT |
| `nix` | 0.28.0 | MIT |
| `nix` | 0.31.3 | MIT |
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
| `parking` | 2.2.1 | Apache-2.0 OR MIT |
| `parking_lot` | 0.12.5 | Apache-2.0 OR MIT |
| `parking_lot_core` | 0.9.12 | Apache-2.0 OR MIT |
| `pbkdf2` | 0.12.2 | Apache-2.0 OR MIT |
| `pbkdf2` | 0.13.0 | Apache-2.0 OR MIT |
| `pem` | 3.0.6 | MIT |
| `pem` | 4.0.0 | MIT |
| `pem-rfc7468` | 0.7.0 | Apache-2.0 OR MIT |
| `percent-encoding` | 2.3.2 | Apache-2.0 OR MIT |
| `phf_shared` | 0.14.0 | MIT |
| `pin-project` | 1.1.13 | Apache-2.0 OR MIT |
| `pin-project-lite` | 0.2.17 | Apache-2.0 OR MIT |
| `pkcs8` | 0.10.2 | Apache-2.0 OR MIT |
| `png` | 0.18.1 | Apache-2.0 OR MIT |
| `poly1305` | 0.8.0 | Apache-2.0 OR MIT |
| `polyval` | 0.6.2 | Apache-2.0 OR MIT |
| `portable-atomic` | 1.15.0 | Apache-2.0 OR MIT |
| `portable-pty` | 0.9.0 | MIT |
| `potential_utf` | 0.1.6 | Unicode-3.0 |
| `powerfmt` | 0.2.1 | Apache-2.0 OR MIT |
| `ppv-lite86` | 0.2.21 | Apache-2.0 OR MIT |
| `precomputed-hash` | 0.1.1 | MIT |
| `primeorder` | 0.13.6 | Apache-2.0 OR MIT |
| `prodash` | 31.0.1 | MIT |
| `prost` | 0.14.4 | Apache-2.0 |
| `psl` | 2.1.245 | Apache-2.0 OR MIT |
| `psl-types` | 2.0.11 | Apache-2.0 OR MIT |
| `publicsuffix` | 2.3.0 | Apache-2.0 OR MIT |
| `pxfm` | 0.1.30 | Apache-2.0 OR BSD-3-Clause |
| `quick-error` | 2.0.1 | Apache-2.0 OR MIT |
| `quick-xml` | 0.41.0 | MIT |
| `radix_trie` | 0.3.0 | MIT |
| `rama-core` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-dns` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-error` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-http` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-http-backend` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-http-core` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-http-headers` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-http-types` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-net` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-socks5` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-tcp` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-tls-rustls` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-udp` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-unix` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rama-utils` | 0.3.0-alpha.4 | Apache-2.0 OR MIT |
| `rand` | 0.8.8 | Apache-2.0 OR MIT |
| `rand` | 0.9.5 | Apache-2.0 OR MIT |
| `rand_chacha` | 0.3.1 | Apache-2.0 OR MIT |
| `rand_chacha` | 0.9.0 | Apache-2.0 OR MIT |
| `rand_core` | 0.6.4 | Apache-2.0 OR MIT |
| `rand_core` | 0.9.5 | Apache-2.0 OR MIT |
| `rand_regex` | 0.18.1 | MIT |
| `rayon` | 1.12.0 | Apache-2.0 OR MIT |
| `rayon-core` | 1.13.0 | Apache-2.0 OR MIT |
| `rcgen` | 0.14.10 | Apache-2.0 OR MIT |
| `ref-cast` | 1.0.27 | Apache-2.0 OR MIT |
| `regex` | 1.13.1 | Apache-2.0 OR MIT |
| `regex-automata` | 0.4.18 | Apache-2.0 OR MIT |
| `regex-lite` | 0.1.9 | Apache-2.0 OR MIT |
| `regex-syntax` | 0.8.11 | Apache-2.0 OR MIT |
| `reqwest` | 0.12.28 | Apache-2.0 OR MIT |
| `resolv-conf` | 0.7.6 | Apache-2.0 OR MIT |
| `rfc6979` | 0.4.0 | Apache-2.0 OR MIT |
| `ring` | 0.17.14 | Apache-2.0 AND ISC |
| `rust-embed` | 8.13.0 | MIT |
| `rust-embed-utils` | 8.13.0 | MIT |
| `rustc-hash` | 2.1.3 | Apache-2.0 OR MIT |
| `rusticata-macros` | 4.1.0 | Apache-2.0 OR MIT |
| `rustix` | 1.1.5 | Apache-2.0 OR Apache-2.0 WITH LLVM-exception OR MIT |
| `rustls` | 0.23.46 | Apache-2.0 OR ISC OR MIT |
| `rustls-native-certs` | 0.8.5 | Apache-2.0 OR ISC OR MIT |
| `rustls-pki-types` | 1.15.1 | Apache-2.0 OR MIT |
| `rustls-webpki` | 0.103.16 | ISC |
| `ryu` | 1.0.23 | Apache-2.0 OR BSL-1.0 |
| `salsa20` | 0.10.2 | Apache-2.0 OR MIT |
| `same-file` | 1.0.6 | MIT OR Unlicense |
| `schemars` | 0.8.22 | MIT |
| `scopeguard` | 1.2.0 | Apache-2.0 OR MIT |
| `scrypt` | 0.11.0 | Apache-2.0 OR MIT |
| `sec1` | 0.7.3 | Apache-2.0 OR MIT |
| `secrecy` | 0.10.3 | Apache-2.0 OR MIT |
| `security-framework` | 3.7.0 | Apache-2.0 OR MIT |
| `security-framework-sys` | 2.17.0 | Apache-2.0 OR MIT |
| `self_cell` | 1.3.0 | Apache-2.0 OR GPL-2.0-only |
| `sentry` | 0.46.2 | MIT |
| `sentry-core` | 0.46.2 | MIT |
| `sentry-types` | 0.46.2 | MIT |
| `serde` | 1.0.229 | Apache-2.0 OR MIT |
| `serde_core` | 1.0.229 | Apache-2.0 OR MIT |
| `serde_html_form` | 0.3.2 | MIT |
| `serde_ignored` | 0.1.14 | Apache-2.0 OR MIT |
| `serde_json` | 1.0.157 | Apache-2.0 OR MIT |
| `serde_path_to_error` | 0.1.20 | Apache-2.0 OR MIT |
| `serde_spanned` | 1.1.2 | Apache-2.0 OR MIT |
| `serde_urlencoded` | 0.7.1 | Apache-2.0 OR MIT |
| `serde_with` | 3.24.0 | Apache-2.0 OR MIT |
| `serial2` | 0.2.38 | Apache-2.0 OR BSD-2-Clause |
| `sha1` | 0.10.7 | Apache-2.0 OR MIT |
| `sha1` | 0.11.0 | Apache-2.0 OR MIT |
| `sha1_smol` | 1.0.1 | BSD-3-Clause |
| `sha1dc` | 0.1.5 | Apache-2.0 OR MIT |
| `sha2` | 0.10.9 | Apache-2.0 OR MIT |
| `sha2` | 0.11.1 | Apache-2.0 OR MIT |
| `sha3` | 0.10.9 | Apache-2.0 OR MIT |
| `sharded-slab` | 0.1.7 | MIT |
| `shell-words` | 1.1.1 | Apache-2.0 OR MIT |
| `shlex` | 1.3.0 | Apache-2.0 OR MIT |
| `signal-hook-registry` | 1.4.8 | Apache-2.0 OR MIT |
| `signature` | 2.2.0 | Apache-2.0 OR MIT |
| `simd-adler32` | 0.3.10 | MIT |
| `simdutf8` | 0.1.5 | Apache-2.0 OR MIT |
| `similar` | 2.7.0 | Apache-2.0 |
| `simple_asn1` | 0.6.4 | ISC |
| `siphasher` | 1.0.5 | Apache-2.0 OR MIT |
| `slab` | 0.4.12 | MIT |
| `smallvec` | 1.16.3 | Apache-2.0 OR MIT |
| `smol_str` | 0.3.7 | Apache-2.0 OR MIT |
| `socket2` | 0.6.5 | Apache-2.0 OR MIT |
| `spiffe` | 0.18.0 | Apache-2.0 |
| `spin` | 0.9.9 | MIT |
| `spki` | 0.7.3 | Apache-2.0 OR MIT |
| `sqlx` | 0.9.0 | Apache-2.0 OR MIT |
| `sqlx-core` | 0.9.0 | Apache-2.0 OR MIT |
| `sqlx-sqlite` | 0.9.0 | Apache-2.0 OR MIT |
| `stable_deref_trait` | 1.2.1 | Apache-2.0 OR MIT |
| `string_cache` | 0.11.0 | Apache-2.0 OR MIT |
| `strsim` | 0.11.1 | MIT |
| `strum` | 0.27.2 | MIT |
| `subtle` | 2.6.1 | BSD-3-Clause |
| `supports-color` | 3.0.2 | Apache-2.0 |
| `sync_wrapper` | 1.0.2 | Apache-2.0 |
| `sys-locale` | 0.3.2 | Apache-2.0 OR MIT |
| `system-configuration` | 0.7.0 | Apache-2.0 OR MIT |
| `system-configuration-sys` | 0.6.0 | Apache-2.0 OR MIT |
| `tagptr` | 0.2.0 | Apache-2.0 OR MIT |
| `tar` | 0.4.45 | Apache-2.0 OR MIT |
| `tempfile` | 3.27.0 | Apache-2.0 OR MIT |
| `thiserror` | 1.0.69 | Apache-2.0 OR MIT |
| `thiserror` | 2.0.21 | Apache-2.0 OR MIT |
| `thread_local` | 1.1.10 | Apache-2.0 OR MIT |
| `time` | 0.3.55 | Apache-2.0 OR MIT |
| `time-core` | 0.1.9 | Apache-2.0 OR MIT |
| `tiny_http` | 0.12.0 | Apache-2.0 OR MIT |
| `tinystr` | 0.8.5 | Unicode-3.0 |
| `tinyvec` | 1.13.3 | Apache-2.0 OR MIT OR Zlib |
| `tokio` | 1.54.1 | MIT |
| `tokio-graceful` | 0.2.2 | Apache-2.0 OR MIT |
| `tokio-native-tls` | 0.3.1 | MIT |
| `tokio-rustls` | 0.26.6 | Apache-2.0 OR MIT |
| `tokio-stream` | 0.1.19 | MIT |
| `tokio-test` | 0.4.6 | MIT |
| `tokio-tungstenite` | 0.28.0 | MIT |
| `tokio-util` | 0.7.20 | MIT |
| `toml` | 0.9.12+spec-1.1.0 | Apache-2.0 OR MIT |
| `toml_datetime` | 0.7.5+spec-1.1.0 | Apache-2.0 OR MIT |
| `toml_edit` | 0.24.1+spec-1.1.0 | Apache-2.0 OR MIT |
| `toml_parser` | 1.1.5+spec-1.1.0 | Apache-2.0 OR MIT |
| `toml_writer` | 1.1.3+spec-1.1.0 | Apache-2.0 OR MIT |
| `tonic` | 0.14.6 | MIT |
| `tonic-prost` | 0.14.6 | MIT |
| `tower` | 0.5.3 | MIT |
| `tower-http` | 0.6.11 | MIT |
| `tower-layer` | 0.3.3 | MIT |
| `tower-service` | 0.3.3 | MIT |
| `tracing` | 0.1.44 | MIT |
| `tracing-core` | 0.1.36 | MIT |
| `tracing-log` | 0.2.0 | MIT |
| `tracing-opentelemetry` | 0.32.1 | MIT |
| `tracing-subscriber` | 0.3.23 | MIT |
| `try-lock` | 0.2.5 | MIT |
| `ts-rs` | 11.1.0 | MIT |
| `tungstenite` | 0.27.0 | Apache-2.0 OR MIT |
| `type-map` | 0.5.1 | Apache-2.0 OR MIT |
| `typed-path` | 0.13.0 | Apache-2.0 OR MIT |
| `typenum` | 1.20.1 | Apache-2.0 OR MIT |
| `unic-langid` | 0.9.6 | Apache-2.0 OR MIT |
| `unic-langid-impl` | 0.9.6 | Apache-2.0 OR MIT |
| `unicase` | 2.10.0 | Apache-2.0 OR MIT |
| `unicode-bom` | 2.0.3 | Apache-2.0 |
| `unicode-general-category` | 1.1.0 | Apache-2.0 |
| `unicode-normalization` | 0.1.26 | (MIT OR Apache-2.0) AND Unicode-3.0 |
| `unicode-segmentation` | 1.13.3 | Apache-2.0 OR MIT |
| `universal-hash` | 0.5.1 | Apache-2.0 OR MIT |
| `untrusted` | 0.7.1 | ISC |
| `untrusted` | 0.9.0 | ISC |
| `url` | 2.5.8 | Apache-2.0 OR MIT |
| `urlencoding` | 2.1.3 | MIT |
| `utf-8` | 0.7.6 | Apache-2.0 OR MIT |
| `utf8_iter` | 1.0.4 | Apache-2.0 OR MIT |
| `utf8parse` | 0.2.2 | Apache-2.0 OR MIT |
| `uuid` | 1.28.0 | Apache-2.0 OR MIT |
| `vsimd` | 0.8.0 | MIT |
| `walkdir` | 2.5.0 | MIT OR Unlicense |
| `want` | 0.3.2 | MIT |
| `webbrowser` | 1.2.5 | Apache-2.0 OR MIT |
| `webpki-roots` | 1.0.10 | CDLA-Permissive-2.0 |
| `weezl` | 0.1.12 | Apache-2.0 OR MIT |
| `whoami` | 1.6.1 | Apache-2.0 OR BSL-1.0 OR MIT |
| `wildcard` | 0.3.0 | Apache-2.0 |
| `wildmatch` | 2.7.0 | MIT |
| `winnow` | 0.7.15 | MIT |
| `winnow` | 1.0.4 | MIT |
| `writeable` | 0.6.4 | Unicode-3.0 |
| `x25519-dalek` | 2.0.1 | BSD-3-Clause |
| `x509-parser` | 0.18.1 | Apache-2.0 OR MIT |
| `xmlparser` | 0.13.6 | Apache-2.0 OR MIT |
| `yasna` | 0.6.0 | Apache-2.0 OR MIT |
| `yoke` | 0.8.4 | Unicode-3.0 |
| `zerocopy` | 0.8.63 | Apache-2.0 OR BSD-2-Clause OR MIT |
| `zerofrom` | 0.1.8 | Unicode-3.0 |
| `zeroize` | 1.9.1 | Apache-2.0 OR MIT |
| `zerotrie` | 0.2.5 | Unicode-3.0 |
| `zerovec` | 0.11.9 | Unicode-3.0 |
| `zip` | 9.9.0 | MIT |
| `zlib-rs` | 0.6.8 | Zlib |
| `zmij` | 1.0.23 | MIT |
| `zopfli` | 0.8.4 | Apache-2.0 |
| `zstd` | 0.13.3 | MIT |
| `zstd` | 0.14.5 | BSD-3-Clause |
| `zstd-safe` | 7.3.0 | BSD-3-Clause |
| `zstd-safe` | 8.4.0 | BSD-3-Clause |
| `zstd-sys` | 2.2.0+zstd.1.6.0 | BSD-3-Clause AND BSD-2-Clause |
| `zune-core` | 0.5.3 | Apache-2.0 OR MIT OR Zlib |
| `zune-jpeg` | 0.5.15 | Apache-2.0 OR MIT OR Zlib |

### Rust standard library

The helper also links the Rust standard library of the toolchain used to build it. The
standard library is licensed under Apache-2.0 OR MIT, with the exceptions listed in the
toolchain's `COPYRIGHT-library.html` (for example, `library/core/src/unicode` is under
Unicode-3.0).

## Keeping this page current

Regenerate the helper inventory whenever `Helper/CodexexHelper/Cargo.lock` changes, and
check any new licence or `NOTICE` file before the next release. This page reflects
`Cargo.lock` as changed for 2026.12.0 (OpenAI Codex crates at rust-v0.178.0).
