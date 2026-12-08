# OpenCode for iOS

OpenCode running on your iPhone. The official OpenCode app interface with the
real OpenCode engine inside it, so your code, files, and sessions stay on the
phone.

## Features

- OpenCode 2.3.0 server running in a Debian 13 guest on the phone. The app
  connects to 127.0.0.1:4096; there is no remote server to pair with
- Sessions with streaming replies, tool calls, diffs, permission prompts,
  and question forms, same as desktop OpenCode
- Terminal into the guest. Shells run as root in /home/termx
- File browser over the whole guest filesystem. Edit
  /root/.config/opencode/opencode.json in the app, no SSH needed
- Import a project folder from Files, export it back out the same way
- Voice mode over OpenAI Realtime, xAI, or Gemini Live, using the server's
  provider key or your own
- Local notifications when a session finishes or waits for input
- Ports 3000, 5000, 8080, and 8888 forwarded to the phone. Run a dev
  server in the guest, open localhost:5000 in Safari
- apt works. git, jq, ripgrep, and python3 install on first boot.
  Chromium and playwright-core install the first time a task needs a
  browser, then stay installed

## Install

Download the IPA from [Releases](https://github.com/spyboi-dev/opencode-ios/releases)
and sideload it with LiveContainer, SideStore, or AltStore. Requires iOS 26
or later.

On first launch the app downloads a 148 MB system image and a 121 MB tool
bundle, then starts the engine. Later launches work offline. Model replies
need an internet connection to your provider.

## How it works

The app boots a Debian 13 guest (Linux 6.18, Kernarium runtime) and runs
`opencode serve` inside it. A vsock bridge maps the guest's port 4096 to
the phone's loopback, so the interface talks to the local server exactly
like the official app talks to a remote one. Guest RAM is sized from what
iOS gives the app at boot (about 3.2 GB on an iPhone 15 Plus). Projects,
config, and installed packages live in a persistent overlay disk that
survives app and image updates.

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
