# OpenCodeNext

OpenCode for iPhone and Android, with the OpenCode server running
on the phone. Code, sessions, and tools stay on the device. Models
connect over the internet.

Releases carry both builds: `OpenCode-<version>.ipa` and
`OpenCode-<version>.apk`.

## Features

From the official app:

- Sessions with streaming replies, tool calls, diffs, permissions, questions
- Session drawer: pinned, recents, search
- Voice (OpenAI, xAI, Gemini Live)
- Notifications when a session finishes or needs input

Added by these builds:

- OpenCode server on-device, no pairing, no desktop host
- iOS: root shell in a Debian guest, read/write access to the guest
  filesystem, project import/export via Files, port forwarding
  (3000, 5000, 8080, 8888), apt package management
- Android: bundled ARM64 engine in a foreground service, native
  WebView bridge for `tools.browser.*`

## Install

Download from
[Releases](https://github.com/spyboi-dev/OpenCodeNext/releases).

iOS: sideload the IPA with SideStore, AltStore, or LiveContainer.
Requires iOS 26.0 or later. First launch downloads the Debian
guest image and the tool bundle.

Android: install the APK by sideloading. Requires Android 13 or
later on ARM64. First launch extracts the bundled engine.

## How it works

iOS: Debian 13 (Linux 6.18) boots on the Kernarium runtime and
runs `opencode serve`. The app connects to 127.0.0.1:4096 over
vsock. Projects and config persist on an overlay disk across
updates. Running in Background (Settings, on by default) keeps
the guest running when the app is not in the foreground.

Android: the app extracts the bundled `opencode` binary and runs
`opencode serve` on 127.0.0.1:41298 in a foreground service.
Detail: [android/README.md](android/README.md).

## Build

GitHub Actions builds both platforms on every push to `main` and
publishes one release with the IPA and the APK.

iOS source is at the repo root; the workflow builds it on an
Xcode 27 runner.

Android source is in `android/`. Local build needs JDK 17 and
Android SDK platform 37:

```sh
cd android
bash scripts/fetch-engine.sh
./gradlew :app:assembleRelease
```

## Credits

- [OpenCode](https://opencode.ai), official iOS and Android source
  by [anomalyco](https://github.com/anomalyco/opencode-mobile)
- [Kernarium](https://github.com/imxieyi/Kernarium) runtime (GPL-2.0)
- [ShipSwift](https://github.com/signerlabs/ShipSwift),
  [SwiftMotion](https://github.com/ajagatobby/SwiftMotion) (MIT)
