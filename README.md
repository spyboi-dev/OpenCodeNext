# OpenCode for iOS

OpenCode for iPhone, with the OpenCode server running on the phone
in a Debian 13 guest.

## Features

From the official app:

- Sessions with streaming replies, tool calls, diffs, permissions, questions
- Session drawer: pinned, recents, search
- Voice (OpenAI, xAI, Gemini Live)
- Notifications when a session finishes or needs input

Added by this build:

- OpenCode 2.3.0 server on-device
- Root shell in the guest, read/write access to the guest filesystem
- Project import/export via Files
- Port forwarding: 3000, 5000, 8080, 8888
- apt package management; git, jq, ripgrep, python3 on first boot,
  Chromium on first browser task

## Install

Download the IPA from
[Releases](https://github.com/spyboi-dev/opencode-ios/releases).
Sideload with SideStore, AltStore, or LiveContainer. iOS 26+.

First launch downloads a 148 MB Debian guest image and a 122 MB
tool bundle.

## How it works

Debian 13 (Linux 6.18) boots on the Kernarium runtime and runs
`opencode serve`. The app connects to 127.0.0.1:4096 over vsock.
Guest RAM comes from the memory budget iOS grants the app (1 GiB
floor). Projects and config persist on an overlay disk across
updates.

Running in Background (Settings, on by default) keeps the guest
running when the app is not in the foreground.

## Build

GitHub Actions builds the IPA on every push to `main`.

## Credits

- [OpenCode](https://opencode.ai), official iOS source by
  [anomalyco](https://github.com/anomalyco/opencode-mobile)
- [Kernarium](https://github.com/imxieyi/Kernarium) runtime (GPL-2.0)
- [ShipSwift](https://github.com/signerlabs/ShipSwift),
  [SwiftMotion](https://github.com/ajagatobby/SwiftMotion) (MIT)
