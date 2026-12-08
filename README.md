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

- OpenCode 2.3.0 server on-device, Debian 13 guest
- Root shell access to the guest
- Guest filesystem access (read/write), including /root/.config/opencode
- Project import/export via Files
- Port forwarding: 3000, 5000, 8080, 8888 reachable from Safari
- apt package management; git, jq, ripgrep, python3 on first boot,
  Chromium on first browser task

## Install

Download the IPA from
[Releases](https://github.com/spyboi-dev/opencode-ios/releases). Sideload
with LiveContainer, SideStore, or AltStore. iOS 26+.

First launch downloads a 148 MB system image and a 121 MB tool bundle.
Subsequent launches run offline; model requests require a connection.

## How it works

The app boots Debian 13 (Linux 6.18) on the Kernarium runtime and runs
`opencode serve` in it. The app talks to 127.0.0.1:4096 over a vsock
bridge. Guest RAM is sized from the memory iOS grants the app (~3.2 GB on
iPhone 15 Plus). Projects and config persist on an overlay disk across
updates.

Settings > Running in Background keeps the engine running while the app
is backgrounded.

## Build

GitHub Actions builds the IPA on every push to `main`.

## Credits

- [OpenCode](https://opencode.ai), official iOS source by
  [anomalyco](https://github.com/anomalyco/opencode-mobile)
- [Kernarium](https://github.com/imxieyi/Kernarium)
- [ShipSwift](https://github.com/signerlabs/ShipSwift),
  [SwiftMotion](https://github.com/ajagatobby/SwiftMotion) (MIT)
