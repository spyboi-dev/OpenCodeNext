# OpenCode for iOS

OpenCode running on your iPhone. The official OpenCode app interface with the
real OpenCode engine inside it, so your code, files, and sessions stay on the
phone.

## Features

- Full OpenCode sessions: chat, tool calls, diffs, permissions, questions
- Real terminal and shell access to the on-phone Linux system
- File browser for the whole system, with editing
- Import and export projects through the Files app
- Voice conversations (OpenAI, xAI, Gemini Live)
- Local notifications when a session finishes or needs input
- Localhost ports forwarded to the phone, so dev servers open in Safari
- apt works in the guest. git, jq, ripgrep, and python3 install on first
  boot; Chromium installs the first time a task needs a real browser

## Install

Download the IPA from [Releases](https://github.com/spyboi-dev/opencode-ios/releases)
and sideload it with LiveContainer, SideStore, or AltStore. Requires iOS 26
or later.

On first launch the app downloads a 148 MB system image and a 121 MB tool
bundle, then starts the engine. Later launches work offline. Model replies
need an internet connection to your provider.

## How it works

The app embeds a Linux system that runs the OpenCode server (2.3.0) on the
phone. The interface talks to that local server, the same way the official
app talks to a remote one. Guest RAM is sized from what iOS gives the app at
boot. Your projects and configuration live in persistent storage that
survives updates.

## Running in the background

Turn on **Running in Background** in Settings and the engine keeps working
while you use other apps. iOS can still stop the app under memory pressure.

## Build

CI builds the IPA on GitHub Actions (macOS). Pushes to `main` run
`.github/workflows/build-official-shell.yml`, which generates the project,
embeds the runtime frameworks, signs the app, and publishes a release.

## Credits

- [OpenCode](https://opencode.ai) and the official iOS app source by
  [anomalyco](https://github.com/anomalyco/opencode-mobile)
- [Kernarium](https://github.com/imxieyi/Kernarium) runtime and kernel
- [ShipSwift](https://github.com/signerlabs/ShipSwift) and
  [SwiftMotion](https://github.com/ajagatobby/SwiftMotion) (MIT) for startup
  screen effects
