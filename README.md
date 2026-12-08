# OpenCode for iOS

OpenCode running on your iPhone. The official OpenCode interface with the
real OpenCode engine inside it. No computer, no remote server.

## Features

From the official app:

- Sessions with streaming replies, tool calls, diffs, permissions, questions
- Session drawer: pinned, recents, search
- Voice (OpenAI, xAI, Gemini Live)
- Notifications when a session finishes or needs input

Added by this build:

- OpenCode 2.3.0 server on the phone, in a Debian 13 guest
- Terminal with root shell
- Guest file browser with editing
- Project import/export via Files
- localhost ports 3000, 5000, 8080, 8888 in Safari
- apt works: git, jq, ripgrep, python3 preinstalled on first boot;
  Chromium installs on the first browser task

## Install

Download the IPA from
[Releases](https://github.com/spyboi-dev/opencode-ios/releases). Sideload
with LiveContainer, SideStore, or AltStore. iOS 26+.

First launch downloads 148 MB system image + 121 MB tools. After that,
offline works. Models need internet.

## How it works

The app boots Debian 13 (Linux 6.18) on the Kernarium runtime and runs
`opencode serve` in it. The app talks to 127.0.0.1:4096 over a vsock
bridge. Guest RAM depends on the phone (~3.2 GB on iPhone 15 Plus).
Projects and config live on a persistent disk; updates don't wipe them.

Settings > Running in Background keeps the engine alive in other apps.

## Build

GitHub Actions builds the IPA on every push to `main`.

## Credits

- [OpenCode](https://opencode.ai), official iOS source by
  [anomalyco](https://github.com/anomalyco/opencode-mobile)
- [Kernarium](https://github.com/imxieyi/Kernarium)
- [ShipSwift](https://github.com/signerlabs/ShipSwift),
  [SwiftMotion](https://github.com/ajagatobby/SwiftMotion) (MIT)
