# Codexex App Store screenshots for 2027.1.0 (iOS 27 / macOS 27 design)

Captured on 16 December 2026 from branch `design-ios27`, sample data only: preview snapshots,
canned API responses and the macOS preview model. No account, key, endpoint or personal data
appears. Nothing here has been uploaded; the 2027.1.0 release step uploads `framed/`.

| Folder | Contents |
| --- | --- |
| `raw/iphone/` | 7 native renders, 1320x2868 (iPhone 6.9"), dark appearance |
| `raw/ipad/` | 7 native renders, 2064x2752 (iPad 13"), dark appearance |
| `raw/mac/` | 5 native renders: the menu-bar window (Plus and Pro) and the setup screens |
| `copy/` | Per-family captions (en-US), reused from the October 2026 set without third-party product names |
| `framed/` | Final opaque PNGs: iPhone 1320x2868, iPad 2064x2752, Mac 2880x1800 |
| `capture.zsh` | Re-runs the capture (`capture`) and the framing and check (`frame`) |

The iPhone and iPad renders come from `CodexiOSStoreRenderTests` (scheme
`CodexMeteriOSStoreScreens`). The Mac renders come from `SettingsDesignRenderTests` and
`PopupReferenceRenderTests.testResetDashboardRendersPlusAndPro`. Framing uses `asc-screens`
with Apple Frames CLI 2.0.4 and asset pack 4.3.3; the Mac set is placed on the MacBook
desktop layout, which draws no captions. The October 2026 set's separate "Sample data"
line is not drawn, because `asc-screens` renders a title and subtitle only.

`asc-screens --check` passes for `framed/iphone` (7), `framed/ipad` (7) and `framed/mac` (5).
