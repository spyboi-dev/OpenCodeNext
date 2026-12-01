# OpenCode

OpenCode for iOS. The OpenCode CLI, running on your phone.

Tapping a thread opens the native chat, which talks directly to the OpenCode 2.3.0 server on this device. The chat UI follows OpenCode Mobile (opencode-mobile/opencode-mobile, GPL-3.0) — its Porcelain theme, session chat, todos, changes review, model/agent picker, terminal and files screens, rebuilt natively; no OpenCode Mobile code runs in the app. The terminal stays under Engine → Show terminal.

## Build

```sh
./build-local-kernarium.sh
```

Produces `build-local/OpenCode-iOS.ipa`.
