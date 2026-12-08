# OpenCode for iOS

OpenCode running entirely on your iPhone. The app pairs the official
OpenCode interface with the real OpenCode engine, executed locally inside a
Debian guest. There is no remote server: sessions, code, and configuration
never leave the device. Only model requests go out to your provider.

## Features

- **Local engine** — OpenCode 2.3.0 server running in a Debian 13 (Linux
  6.18) guest, reachable at `127.0.0.1:4096` through a vsock bridge
- **Full sessions** — streaming replies, tool calls, diffs, permission
  prompts, and question forms, matching desktop OpenCode
- **Terminal** — root shell in the guest, working directory `/home/termx`
- **File access** — browse and edit the full guest filesystem, including
  `/root/.config/opencode`
- **Projects** — import and export project folders through the Files app
- **Voice** — OpenAI Realtime, xAI, and Gemini Live, using the server's
  provider key or your own
- **Notifications** — local alerts when a session finishes or needs input
- **Port forwarding** — guest ports 3000, 5000, 8080, and 8888 are exposed
  on the phone, so dev servers open in Safari at `localhost:<port>`
- **Package management** — apt works in the guest. git, jq, ripgrep, and
  python3 install on first boot; Chromium and playwright-core install on
  the first browser task and persist afterwards

## Requirements

- iOS 26 or later
- A sideloading method: LiveContainer, SideStore, or AltStore
- About 400 MB of free space for the system image, tools, and guest disk
- An API key or subscription for your model provider

## Install

1. Download the latest IPA from
   [Releases](https://github.com/spyboi-dev/opencode-ios/releases).
2. Sideload it with LiveContainer, SideStore, or AltStore.
3. Launch the app. First launch downloads the system image (148 MB) and
   tool bundle (121 MB), installs the tools into the guest, and starts the
   server. This takes a few minutes on a normal connection.
4. Add your provider key in Settings, or sign in with your provider.

Later launches work offline. Only model requests need a connection.

## How it works

The app boots a Debian 13 guest on the
[Kernarium](https://github.com/imxieyi/Kernarium) runtime and runs
`opencode serve` inside it. A vsock bridge maps the guest's port 4096 to
the phone's loopback interface, so the app talks to the local server
exactly as the official app talks to a remote one.

Guest RAM is sized from the memory iOS grants the app at boot (about
3.2 GB on an iPhone 15 Plus). Projects, configuration, and installed
packages live on a persistent overlay disk, so app and image updates do
not delete them. Tool updates ship as small bundles; the system image
changes rarely.

## Running in the background

Enable **Running in Background** in Settings to keep the engine working
while you use other apps. iOS may still stop the app under memory
pressure; sessions resume when you return.

## Build

CI builds the IPA on GitHub Actions (macOS 26). Pushes to `main` run
`.github/workflows/build-official-shell.yml`, which generates the Xcode
project, embeds the runtime frameworks, ad-hoc signs the app, and
publishes a release. Local builds use the same workflow; there is no
separate build script to maintain.

## Credits

- [OpenCode](https://opencode.ai) and the official iOS app source by
  [anomalyco](https://github.com/anomalyco/opencode-mobile)
- [Kernarium](https://github.com/imxieyi/Kernarium) runtime and kernel
- [ShipSwift](https://github.com/signerlabs/ShipSwift) and
  [SwiftMotion](https://github.com/ajagatobby/SwiftMotion) (MIT) for
  startup screen effects
