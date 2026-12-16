# Codexex native iOS 27 / macOS 27 design pass

Branch `design-ios27`, 16 December 2026. UI only: no feature, behaviour or version changes.
This ships later with every app as 2027.1.0; the 2026.12.0 version release is separate.

Guidance followed: Apple Human Interface Guidelines (materials, buttons, toolbars, lists and
tables, settings) as published for iOS 27 / macOS 27, and the Xcode 27.3 SDK interfaces
(iOS/macOS 27.3). Key rule applied throughout: Liquid Glass belongs to the control and
navigation layer; content uses system lists, forms, group boxes and standard fills.

## What changed

iPhone and iPad

- Custom button styles (`CodexiOSTopButtonStyle`, `CodexiOSPrimaryButtonStyle`,
  `CodexiOSSecondaryButtonStyle`) are gone. Primary actions use `.borderedProminent` at the
  large control size; other actions are system list-row buttons or `.bordered`.
- The signed-out / API-only home is a grouped `List` with a large navigation title and a
  toolbar Settings item, replacing the hand-drawn cards, custom 38 pt header and multi-column
  card layout.
- The signed-in dashboard keeps its hero layout but loses the custom page colour; toolbar
  items use `Label`s and system sizing; progress uses `ProgressView`.
- Usage history: segmented `Picker` instead of hand-made tabs, `Form` section instead of a
  drawn card, `LabeledContent` rows instead of chips.
- Matrix theme: close and settings are glass circle buttons (`Button(role: .close)`), the
  control layer over full-bleed art.
- Widgets and Live Activity: system background, semantic text colours, `ProgressView`; the
  brand accents adapt to light and dark.

Mac

- Settings: `NavigationSplitView` with a sidebar, grouped `Form` panes, `Toggle`, `Picker`,
  `LabeledContent`, native back navigation for account details, and the window title driven
  by the navigation title. Seven unused custom settings card/row files were deleted.
- Onboarding: `NavigationStack` with grouped forms and navigation links instead of a
  hand-drawn step switcher.
- Menu-bar popover: no forced opaque background, so `NSPopover` shows its system material.
  Content groups are `GroupBox`es, bars are `ProgressView`s, badges are `Label`s, the local
  usage section is a `DisclosureGroup`, fonts are text styles and colours are semantic.
- Popover footer buttons are real `NSButton`s (push bezel, system focus ring).

## Custom pieces kept, and why

- Canvas history charts (iOS `CodexiOSHistoryGraph`, Mac `MiniUsageHistoryGraph`): data charts
  with no direct system control.
- Mac `ForecastUsageBar`: a `ProgressView` plus a projected-reset tick; no system control draws
  a second marker.
- Hero numerals (iOS rounded metric style; Mac reset dashboard at 62–64 pt and 32 pt): no
  system text style is that large.
- Brand tints: action/prominent blues, the dashboard and Live Activity green.
- Matrix rain, glow and wave: intentional art.
- Mac `PopupAppKitButtonControl`: kept as an `NSButton` subclass because the popover needs
  key-view traversal and Space/Return activation, which tests cover.
- Mac `PopupHistoryModeSelector`: a system `Menu` with check marks; a pop-up `Picker` would
  drop the compact tinted label its tests require.
- Mac menu-bar `StatusBarLabel`: fixed small sizes to fit the menu bar.
- Mac `GlassCard(.inset)`: a standard tertiary fill for nested detail wells.

## Evidence

App Store screenshots for 2027.1.0 (framed and raw) are in
`AppStore/Screenshots/2027-01-ios27/`.


Before and after captures of the main screens are in `before/` and `after/` (downscaled). Full
sets (about 250 iOS and 25 Mac captures per phase, iPhone, narrow iPhone, iPad landscape,
accessibility text size 3, light and dark) are in `~/dev/work/design-ios27/codexex/`.

Checks on the final tree:

- iOS: `CodexMeteriOSDesignReview` scheme, all `CodexMeteriOSTests` on an iPhone 17 Pro
  simulator (iOS 27.2 runtime), including the design and widget render captures.
- Mac: `CodexMeterApp` scheme, all `CodexMeterCoreTests`, `CodexMeterAppTests` and
  `CodexexXPCServiceTests`.
- `swift test` for the package.

Test updates: the popover token test now expects 12 pt group corners; the popover render
helpers paint the window background in place of the popover material; a signed-out
dashboard capture was added.

Not covered: physical devices, VoiceOver and accessibility pass (out of scope), live provider
accounts, the Mac window chrome itself (render tests host views without a window toolbar).
