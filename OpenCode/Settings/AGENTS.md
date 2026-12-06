# `OpenCode/Settings`: Settings, Connection Scope, Pairing, Onboarding & What’s New

Specs: [docs/drawer-and-settings.md](../../docs/drawer-and-settings.md), [docs/experiments.md](../../docs/experiments.md).

## What lives here

- **Settings & server management:** `SettingsView.swift`, `SettingsRows.swift` (`SettingsRow`, `SettingsIcon`, and `SettingsMenuRow` for every choice in a Settings list), `NotificationSettingsView.swift`, `ModelVisibilitySettings.swift` (Settings › Models, Hide Unused Models), `SettingsPresentation.swift`, `SettingsServers.swift`, `PairingScanner.swift`, `Experimental/` (`ExperimentalFeature`, one file per feature in `Features/`, listed at build time), `ExperimentalFeatures.swift` (groups, the dependency and `@Shared` keys), `VoiceKeySource.swift` (where a call's key lives, the key row's status, and the footer that says who pays), `VoiceServerPicker.swift` (which saved servers can broker a call, the provider catalog, and whether the broker's OpenCode Console connection pays for it), `VoiceProviderPage.swift` (the Voice Provider row, provider page and Your OpenAI Account), `VoiceDelegatorSettings.swift` (Settings › Voice › Delegator picker for the OpenCode Session Delegator experiment), `VoiceKeyEditor.swift` (the phone's key editor: Grok's xAI Key row and Your OpenAI Account).
- **Controls & Shortcuts (both builds):** `ControlsAndShortcutsView.swift` (the page and its root row), `ControlsAndShortcutsFeature.swift` (the sample Live Activity and Notification Settings). `PlaygroundsSettingsView.swift` holds Developer › Playgrounds.
- **About (App Store build):** `AboutView.swift` (Settings › About in place of Developer when `APP_STORE` is set; `AppLinks` holds the privacy policy and support links).
- **Connection card & health:** `ConnectionCard.swift`, `ConnectionHealth.swift`, `ConnectionMonitor.swift`, `ConnectionScope.swift`, `ConnectionScopeShaders.metal`.
- **Onboarding (`Onboarding/`):** `OnboardingPlaygroundFeature.swift`, `OnboardingPlaygroundView.swift`, `OnboardingPlaygroundControls.swift`, `OnboardingCamera.swift`, `SignalField.swift`, `SignalFieldShaders.metal`; the Welcome Preview (`WelcomeFeature.swift`, `WelcomeView.swift`, `WelcomeScene.swift`, `WelcomeStory.swift`, `WelcomeDesktop.swift`, `WelcomePhone.swift`, `WelcomeBrowser.swift`, `WelcomeCarriers.swift`, `WelcomeMockParts.swift`).
- **Send Feedback (`Feedback/`):** `FeedbackFeature.swift` (the form's reducer, on Home), `FeedbackView.swift` (the sheet), `FeedbackPayload.swift` (the GitHub issue prefill: title, body, and URL). Send Feedback opens a prefilled GitHub issue; the app sends nothing. Spec: [docs/drawer-and-settings.md#send-feedback](../../docs/drawer-and-settings.md#send-feedback).
- **System Files (`SystemFiles/`):** `SystemFilesFeature.swift` (whole-disk browsing landing in `/root/.config/opencode`, path-bar segments, shortcut chips, `..` parent row, listing, editor) and `SystemFilesView.swift` (folder/file rows with type badges, viewer/editor with find, QuickLook, import). The reducer is a thin shell over the file manager layers in `OpenCode/Files/` (`GuestPath`, `FileEntry`, `FileBackend`, `DirectoryCache`, `FileOperations`, `TextBuffer`); routes and shell quoting live only in `FileBackend`. Binary database files never open in the editor (the buffer's binary sniff is the final word).
- **Appearance:** `AppearanceSettingsView.swift` (themes, `Core/Theme/`).
- **What’s New (`WhatsNew/`):** `WhatsNewEntries.swift` (types), `Entries/` (one file per entry) and the build-time `WhatsNewList.generated.swift` (`scripts/registries.py`, gitignored; all three also compiled into `OpenCodeUITests`), `WhatsNewFeature.swift`, `WhatsNewView.swift`.
- **Does not belong here:** Keychain/AppGroup primitives (`Core/`), server HTTP client (`Server/`), or Diagnostics timeline views (`Diagnostics/`).

## Canonical primitives (reuse, don't duplicate)

- **Shared Metal device:** `ConnectionScope` uses `DotScopeMetalShared` (`Session/AgentActivity/AgentActivityGlyph.swift`) for `MTKView` setup.

## Invariants & traps

- **Experimental features off by default:** Every unfinished or experimental feature is a case of `ExperimentalFeature` (`Experimental/ExperimentalFeature.swift`), defaulting to `false` (`docs/experiments.md`).
- **Pairing scanner simulator support:** `PairingScanner.swift` uses `AVFoundation` (not `DataScannerViewController`) so `isCameraAvailable` is honest on Simulator and falls back cleanly to pasting a pairing link (`{"code","urls"}` JSON or single `https` URL).
- **Typography:** Onboarding brand marks in `Onboarding/` are the only place in the app permitted to use `BerkeleyMono`; everything else uses SF.
- **What’s New entries:** Every user-facing change adds one file in `WhatsNew/Entries/` and nothing else; the build generates the list (`docs/drawer-and-settings.md#whats-new`).

## Verification

- Unit: `ControlsAndShortcutsTests`, `ConnectionHealthTests`, `ConnectionErrorReportTests`, `WhatsNewTests`, `OnboardingPlaygroundFeatureTests`, `VoiceProviderTests`, `VoiceServerPickerTests`.
- UI: `~/bin/mac-sim-lease -- scripts/test-tier.sh area settings`.
