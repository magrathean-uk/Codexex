# Codexex App Store screenshots for 2027.1.0 (iOS 27 / macOS 27 design)

Captured on 16 December 2026 from branch `design-ios27`; the iPhone and iPad sets were retaken on 18 December 2026 from `main` with the compact navigation titles. Sample data only: preview snapshots,
canned API responses and the macOS preview model. No account, key, endpoint or personal data
appears. Nothing here has been uploaded; the 2027.1.0 release step uploads `framed/`.

| Folder | Contents |
| --- | --- |
| `raw/iphone/` | 7 native renders, 1320x2868 (iPhone 6.9"), dark appearance |
| `raw/ipad/` | 7 native renders, 2064x2752 (iPad 13"), dark appearance |
| `raw/mac/` | 5 captures of real, frontmost windows: the menu-bar popover (Plus and Pro), Settings (General, Appearance) and setup |
| `copy/` | Per-family captions (en-US), reused from the October 2026 set without third-party product names |
| `framed/` | Final opaque PNGs: iPhone 1320x2868, iPad 2064x2752, Mac 2880x1800 |
| `capture.zsh` | Re-runs the captures (`ios`, `mac`) and the framing and check (`frame`); replaces a set only when the new one is complete |

The iPhone and iPad renders come from `CodexiOSStoreRenderTests` (scheme
`CodexMeteriOSStoreScreens`). The Mac captures come from `MacStoreCaptureTests`, run through
SwiftPM: it opens each scene as a real window on the built-in display, frontmost and active with
the default blue accent, and `capture.zsh` takes it with `screencapture` (Screen Recording
permission for the terminal). The popover is captured as its screen region over a plain backdrop,
because popover windows refuse window capture, and enlarged 1.4x so it reads at store size. All
quota figures match the iPhone and iPad set: 76% of the 5-hour and 32% of the weekly allowance
left on Plus, 60% weekly left on Pro, 12.50 credits.

Framing uses `asc-screens` with Apple Frames CLI 2.0.4 and asset pack 4.3.3. The Mac set uses
the desktop layout without the MacBook bezel, so the app fills more of the frame; that layout
draws no captions, and its menu-bar clock is set to the capture time. The October 2026 set's
separate "Sample data" line is not drawn, because `asc-screens` renders a title and subtitle only.

`asc-screens --check` passes for `framed/iphone` (7), `framed/ipad` (7) and `framed/mac` (5).
