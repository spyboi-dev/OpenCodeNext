# OpenCode for iOS

OpenCode on your iPhone. The real engine runs inside the app. No computer,
no server to pair with. Your code stays on your phone.

## What it does

- OpenCode 2.3.0 running in a Debian 13 guest on the phone
- Chat, tool calls, diffs, permissions, questions. Same as desktop
- Terminal, root shell
- Browse and edit guest files, config included
- Import/export projects from Files
- Voice: OpenAI, xAI, Gemini Live
- Notification when a session finishes or needs input
- localhost:3000, 5000, 8080, 8888 work in Safari
- apt works. git, jq, ripgrep, python3 on first boot. Chromium installs
  when a task needs a browser

## Install

Grab the IPA from
[Releases](https://github.com/spyboi-dev/opencode-ios/releases). Sideload
with LiveContainer, SideStore, or AltStore. iOS 26+.

First launch downloads 148 MB system image + 121 MB tools. After that,
offline works. Models need internet, obviously.

## How it works

The app boots Debian 13 (Linux 6.18) on the Kernarium runtime and runs
`opencode serve` in it. The app talks to 127.0.0.1:4096 over a vsock
bridge. Guest RAM depends on the phone, ~3.2 GB on iPhone 15 Plus. Your
projects and config are on a persistent disk. Updates don't wipe them.

## Background

Settings > Running in Background. iOS can still kill it if memory gets
tight.

## Build

GitHub Actions. Push to `main`, IPA comes out.

## Credits

- [OpenCode](https://opencode.ai), official iOS source by
  [anomalyco](https://github.com/anomalyco/opencode-mobile)
- [Kernarium](https://github.com/imxieyi/Kernarium)
- [ShipSwift](https://github.com/signerlabs/ShipSwift),
  [SwiftMotion](https://github.com/ajagatobby/SwiftMotion) (MIT)
