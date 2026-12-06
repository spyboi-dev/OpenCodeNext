# `OpenCode/Engine`: On-Phone Engine & Background Running

Spec: [OFFICIAL-SHELL.md](../../OFFICIAL-SHELL.md).

## What lives here

- **Host & startup:** `EngineHost.swift` (owns the engine for the app session, drives the startup gate, seeds the local server), `EngineStartupView.swift` (the startup window).
- **Engine & guest:** `OCEngine.h` / `OCEngine.m` (install, boot, serve, bootstrap payloads), `KernGlue.h` / `KernGlue.m` (runtime bridge, guest view, localhost proxy control), `KernariumRuntime.h` (runtime C API), `OCGuestInstall.h` / `.m`, `OCVsockBridge.h` / `.m`, `OCLocalhostProxy.h` / `.m`, `OCServerClient.h` / `.m`, `OCSettings.h` / `.m`, `OCKeychain.h` / `.m`, `OCUtil.h` / `.m`, `OCCrashLog.h` / `.m`.
- **Background running:** `BackgroundKeepAlive.swift` (background-location keep-alive: opt-in state, permission flow, reconcile), `BackgroundSettingsView.swift` (Settings › Running in Background).
- **Localhost:** `LocalhostSettingsView.swift` (Settings › Localhost: forwarded ports).
- **Does not belong here:** Settings pages that only read app state (`Settings/`), server HTTP client (`Server/`), or notification posting (`System/Notifications/`).

## Invariants & traps

- **Keep-alive gate:** background location updates run only while Running in Background is on, the engine is starting or running, and Always location is granted. Fixes are discarded; nothing reads, stores, or sends a position.
- **Permission timing:** the location permission flow starts when the engine reaches Running in the foreground, after the startup gate. Denied or downgraded permission turns Running in Background off.
- **Backgrounding:** while keep-alive is active, backgrounding holds guest GPU requests (`setGpuHold`) and never quiesces the guest or stops serve. With keep-alive off, the guest quiesces (`quiesce_resident`) and the quiesced flag is set only when the settle report confirms suspension.
- **Lifecycle order:** every guest lifecycle call (boot, quiesce, resume, stop) runs on one serial queue in `KernGlue`. Stop waits (bounded, logged) for the `run()` thread to exit before the guest counts as bootable; a boot requested during a stop queues behind it. Foreground resumes a quiesced guest first, then re-probes the server and rebinds bridges once if the probe fails; the engine restarts only when the guest is truly dead. A `run()` runtime-error failure (-1..-4) before the login prompt retries once after teardown, never in a loop. Each boot logs the previous session's end state from `session.json`.
- **Guest identity:** the guest user is `termx` (home `/home/termx`) on host `iphone`; the shell prompt the bootstrap waits for is `termx@iphone`. Phase 1 migrates a pre-rename overlay's old home into `/home/termx` once and leaves a symlink at the old path; migration failure logs by name and never blocks serve.
- **Serve as root:** phase 1 launches serve via `sudo env HOME=/root …` from cwd `/home/termx` (sudo strips env, so every tuning variable is explicit), and the post-serve bootstrap logs `Serve user: root`. Before serve starts, the config migration moves `.config/opencode`, `.local/share/opencode`, and `.local/state/opencode` from `/home/termx` to `/root` (merging when the root target is non-empty) and symlinks the termx paths back, so the agent config lives at `/root/.config/opencode` and a termx-shell `opencode` CLI sees the same files; `/root` is mode 711 so termx can traverse the symlinks. Pty shells run as root (`root@iphone:/home/termx#`); the diagnostics copy stays at `/home/termx/cli-diag.txt`. The agent running as root can break guest system files with a bad command; Reset guest data or an image update recovers. This risk line lives in the build record only, never as app UI text.
- **Files visibility:** every engine-owned file lives under `Documents/Engine/` (guest image, overlay, `session.json`, logs, `localhost-ports.json`, download staging in `guest/downloads`), visible in the Files app via `UIFileSharingEnabled`. The server password stays in the Keychain only. A deleted rootfs re-derives to the install state (overlay kept); a deleted overlay is recreated fresh and logged.
- **Projects folder:** `EngineHost.start()` creates `Documents/Projects/` (Files › OpenCode › Projects). Import Project copies picker → phone Projects → guest `/home/termx/Projects`; Export Project copies guest → temporary sibling → phone Projects, swapping only after the file count verifies. Manual snapshots only; no background sync, no watchers. Export times live in `Documents/Engine/project-exports.json`.
- **Pinned engine:** the guest image, server version, and framework assets change only through the build record in `OFFICIAL-SHELL.md`.

## Verification

- CI: `.github/workflows/build-official-shell.yml` (bootstrap payloads, Settings restore greps, linkage, framework hashes).
- Device: startup gate to the connected UI, background running with Always location, localhost ports from Safari, local notifications on finish.
