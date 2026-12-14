# Codexex

Keep the reported usage window, time source and account provenance visible throughout parsing, storage and display. An unavailable reading is different from zero usage. Test stale data, a reset boundary and a switch between synthetic accounts. Never use real account history for a fixture.

- `Sources/CodexMeterCore/` owns shared representations and formatting. Run `swift test` from the root for package changes.
- `Sources/CodexMeterApp/` and `Sources/CodexMeteriOS/` own different platform surfaces. Verify the affected surface and note which device types were exercised.
- `Helper/CodexexHelper/` and the XPC service form the Mac helper boundary. The Rust suite is `cargo test --manifest-path Helper/CodexexHelper/Cargo.toml`. Keep the check isolated from live providers.

Use `project.yml` as the source for generated targets. Keep prior signed archives, submission receipts and store material intact. Consult `docs/development/runbook.md` on a release task. Never publish or replace a build as part of a routine check.
