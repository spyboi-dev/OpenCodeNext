# OpenCode official shell — build record

The official OpenCode iOS app as the shell, our on-phone engine
inside it. One app: it installs its system image on first launch,
boots it, starts the OpenCode server on 127.0.0.1:4096, and opens
the official UI already connected. No pairing, no second app.

## Sources

- Official app: anomalyco/opencode-mobile, branch dev, commit
  246428c2d11069ddac184e84a2802cf412f9e89d (2026-12-03), ios/
  vendored at the repo root. Upstream ships no LICENSE file.
- Engine: spyboi-dev/opencode-ios kernarium-engine 761a293
  (OCEngine, KernGlue, OCGuestInstall, OCVsockBridge,
  OCLocalhostProxy, OCServerClient, OCSettings, OCCrashLog),
  vendored under OpenCode/Engine/.
- Runtime framework: KRuntime_6_18_4K fork e1358dd90, binary
  SHA-256 5d02e367ecc004631cd912d2354c7322312d9ab11a774afd1ca5df6816c728de,
  delivered to CI as release asset framework-e1358dd90 and
  embedded dlopen-only (no load command). Its @rpath GPU
  dependencies MesaEGL, MesaGallium and KosmicKrisp ship beside
  it (gpu-frameworks.zip on the same release; binary SHA-256
  e139bfdf…, 2e978b03…, d4829a38…, verified in CI).
- Guest image: rootfs-20261126-slim (unchanged), OpenCode 2.3.0.

## Integration decisions

- Startup gate (EngineHost + EngineStartupView): install, update,
  boot, and server health run behind the gate; the official UI
  appears only when the server answers. A version difference is
  "Update available" with Update and Start, never a failure.
- Local server: saved server http://127.0.0.1:4096, user opencode,
  password from our Keychain item, seeded at launch. Pairing and
  onboarding are skipped; the loopback refusal in
  AppFeature+Pairing.swift and the ConnectionDoctor loopback
  verdict are removed. ATS already allowed local networking.
- Bundle dev.spyboy.opencode, display name OpenCode, official
  icon, iOS 26 floor, ad-hoc signed in CI.
- Extensions dropped in v1 (Share, Notifications, Widgets/Live
  Activities targets removed from the project; code paths that
  need them fail soft: Live Activity clients check
  areActivitiesEnabled, push registration failure is handled,
  AppGroup falls back to the app container, notify relay URL and
  feedback key blanked). Entitlements are empty.
- Voice calls off in v1: the Voice settings row is removed and
  voiceModeEnabled is forced off at launch. Dictation stays.
  WebRTC still links (voice code compiles; entry points hidden).
- Localhost: Settings gains a Localhost page (configured ports,
  add/remove, live listening list). Proxy runs while the engine
  runs; 4096/8000 stay owned by the vsock bridge.
- Engine speed work carried over unchanged: lazy TUI, 4 guest
  vCPUs, tuning env/config, warm-up, bridge tuning, diagnostics
  cadence, PERF/Net:/Chat: log lines.

## Localhost sync (TermX, 2026-11-29)

Diffed TXLocalhostProxy (8c3d67a) against our OCLocalhostProxy
(adapted 2026-11-26/27). Ported into the vendored engine:

- Auto-mirror poll no longer gives up after 5 failed polls; it
  retries next tick (the bridge ships in the image now).
- Shuttle half-close fix: guest-side EOF now clears bOpen (ours
  cleared aOpen, which could spin the poll loop).
- Saved empty port list means "no ports"; defaults apply only
  when nothing was ever saved.
- sendWinsizeRows:cols (port-1 control request, coalesced).

Kept ours: 4096/8000 exclusion (OCVsockBridge owns them), default
ports 3000/5000/8080/8888, OCEngine logging, defaults key.

Guest bridge: the tx-vsock-bridge binary in our slim image
predates the winsize (port-1) handling in TermX's current bridge
source; the core proxy protocol is identical, so localhost
forwarding is unaffected. Winsize has no caller in v1 (no TUI
terminal view); an image rebuild can pick it up later.

## Server API fit (pinned OpenCode 2.3.0)

Route strings verified in the 2.3.0 binary: /api/session + /inbox,
/api/form, /api/permission/request, /api/model + /model/default,
/api/session/active, /api/experimental/session (wait/export),
/api/experimental/job, /api/integration, /api/skill, /api/shell,
/api/fs/find, /api/agent, /api/command, /api/project, /api/mcp,
/api/plugin, /api/config, /api/location, /api/event, /api/info.

Gaps: /api/rpc/mobile-notifications/pair is absent in 2.3.0, so
push-notification pairing cannot work (relay is blanked; local
notifications still work). Voice server support is unproven and
voice is off. Everything else is device-test territory: string
presence is not a round trip.

## Not carried over in v1

- Share extension, notification service extension, widgets and
  Live Activities (targets dropped; see above).
- Voice calls (entry points hidden, mode forced off).
- In-app TUI terminal view (the official shells UI covers shell
  work; the guest TUI still exists but nothing opens it).
- Push notifications via the notify relay.
- Feedback form (key blanked), ScrawlKit (APP_STORE build).

## Build

GitHub Actions (build-official-shell.yml) on the xcode-27 image:
Keel generates OpenCode.xcodeproj from Project.swift (APP_STORE=1),
xcodebuild Release iphoneos unsigned (incremental Swift, capped
compile concurrency for the 7 GB runner), fixed framework and its
GPU dependencies embedded into Frameworks/, ad-hoc sign, IPA
zipped, linkage verified in CI (defined engine symbols, zero
runtime load commands, bundle id, MinimumOSVersion 26.0, loopback
gate absent, every @rpath dependency of the embedded frameworks
present in the app), release official-shell-<sha> published.

First green build: commit 79509d3, run 47576024442 (2026-12-05).
Release official-shell-79509d3: OpenCode-Official-79509d3.ipa,
52,826,112 bytes, SHA-256
8d70fb099526d32fff130e8043eea06d3ff89b019e273993705be9a90e05c19d.
Embedded framework binary SHA-256 verified locally after download:
5d02e367ecc004631cd912d2354c7322312d9ab11a774afd1ca5df6816c728de.
CI linkage step: OK _OBJC_CLASS_$_OCEngine, _OCKernGlue,
_OCLocalhostProxy, _OCVsockBridge; no KRuntime load command;
bundle dev.spyboy.opencode; MinimumOSVersion 26.0.

First device test (2026-12-06): the guest image downloaded,
extracted and installed, then the runtime did not load:
"Library not loaded: @rpath/MesaEGL.framework/MesaEGL". The
build embedded only KRuntime_6_18_4K.framework; its three
@rpath GPU dependencies were missing, and CI never asserted
that they resolve. Fix: embed MesaEGL, MesaGallium and
KosmicKrisp (SHA-256 verified in CI) and assert in the
verification step that every @rpath dependency of KRuntime,
MesaEGL, MesaGallium and KosmicKrisp exists in the app
Frameworks dir, with the four embedded binary hashes checked
again after signing. A first fix attempt (a7d4c1c) signed each
framework explicitly, which rewrote the KRuntime binary away
from the verified asset; f114063 keeps the framework bytes
identical under the existing deep app sign.

Fixed build: commit f114063, run 47611058616 green.
Release official-shell-f114063: OpenCode-Official-f114063.ipa,
59,694,805 bytes, SHA-256
1d237a53d3f042b0a6cd95a67f150d57293edc4c2839827945c1a09bb560998b.
Verified locally after download: Frameworks contains
KRuntime_6_18_4K, MesaEGL, MesaGallium, KosmicKrisp and
WebRTC; the four engine/GPU binary hashes match the assets
above; no app extensions. Boot and chat remain device-test
territory.

Second device test (2026-12-06, f114063): the runtime loaded
and the guest booted to the login prompt — the GPU framework
fix is proven on device — but the server never started (PERF
guest all 000). The guest console shows the phase 1 bootstrap
corrupting mid-block: lines after the blocking `systemctl
stop` arrive without prompts, then a continuation prompt and
"-bash: syntax error near unexpected token (". Phase 1 had
grown from the last device-proven ~1.7 KB typed block (890ae96)
to 3,020 bytes in 761a293 (socat tuning swap, config JSON, PERF
probes added; 761a293 itself was never device-tested), and the
console input path dropped bytes while the shell blocked, so
the serve launch was lost. Fix (6fedd50): phase 1 is 1,326
bytes (env tuning, Node/OpenCode checks, service.json, serve
launch, wait loop), typed in prompt-awaited groups of at most
512 bytes with per-group timeout and generation guards; the
tools check, socat swap, app.py start and PERF probes moved to
a post-serve script delivered as a file after the first
healthy probe, echo markers unchanged; if the server-listening
marker never arrives, two recovery lines (serve log, ss) are
typed once per serve generation. CI now extracts every
bootstrap payload, runs bash -n on each, and fails if phase 1
exceeds 2048 bytes (scripts/check-engine-bootstrap.py; local
and CI runs: phase1 1,326 bytes in 3 groups 457/452/417,
postServe 1,694, diagnostics 1,227, terminal 1,325, all
bash -n clean).

Startup window redesign (ec06304, user direction 2026-12-06):
the Continue button and the elapsed clock are removed; the
gate leaves only when the server runs, or stays with Try Again
on failure. The window is rebuilt on the app's ThemePalette
tokens and Motion roles: app mark and wordmark, one status
line, a thin progress bar from real progress (indeterminate
until a fraction exists), the three stages (System image,
Engine, Server) with done/working/waiting/failed states, and
actions only when actionable (Update + Start, Try Again, Log
always). Reduce Motion and Reduce Transparency collapse the
entrance; the gate crossfades out on the frame the app enters.

Fixed build: commits 6fedd50 + ec06304, run 47616145027 green
(bootstrap payload check, linkage, @rpath closure and framework
hashes all pass). Release official-shell-ec06304:
OpenCode-Official-ec06304.ipa, 59,721,203 bytes, SHA-256
964bf72209a218d41db28794d864f30dfa0789f3a205e500da777c92081200cf.
Verified locally after download: Payload/OpenCode.app present;
Frameworks contains KRuntime_6_18_4K, MesaEGL, MesaGallium,
KosmicKrisp and WebRTC with the four engine/GPU binary hashes
matching the assets above; no app extensions. CI proves shell
syntax and linkage, not boot: server start, chat and the new
startup look remain device-test territory.

Build fixes on the way (each its own commit): -skipMacroValidation
for SPM macro trust; runner-limit survival (disk, incremental,
concurrency cap, error capture); explicit DeferredRetries init
(memberwise init is private under Xcode 26.6); EngineHost Swift
names for OCEngine (importer strips the Engine base name);
ShareSender capture rename; xcode-27 image (upstream targets
Swift 6.3; Xcode 26.6 rejects macro CasePathable conformances
under default MainActor isolation); Xcode symlink-safe disk
cleanup; OC_KERNARIUM_LINKED defined for the engine glue.

## Device test

Install over f114063; the guest image is already on the
device, so no re-download is expected. Do not delete the old
fallback app yet. Confirm the startup gate reaches the
official UI connected, and judge the new startup window (no
Continue button, no clock).
Send "hey" on DeepSeek and on Big Pickle. Check the session
drawer, delete a chat, open the model picker, run a tool call.
Localhost: in a session run `python3 -m http.server 5000`, then
open 127.0.0.1:5000 in Safari. Send back screenshots or a
recording plus the OpenCode engine.log — it should show
"server listening", PERF lines with real status codes, and
Net:/Chat: lines.
