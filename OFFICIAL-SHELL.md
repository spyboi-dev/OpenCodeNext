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

Device test (2026-12-06 13:37 IST, ec06304): the startup gate
reached Settings with the server "This iPhone · 127.0.0.1:4096 ·
Loopback" connected — the server-start fix is proven on device.
The same screenshot showed Voice, Notifications and Send
Feedback missing against the official 1.0.2 Settings, which
prompted the restore build below.

## Restore build (d27a4d9)

Settings restores, each with its honest limit:

- Voice: the row is back at the official position and
  EngineHost no longer forces voice mode off. The client calls
  `/api/experimental/voice/models` and
  `/api/experimental/voice/session`; both route strings exist in
  the pinned 2.3.0 server binary (grep on the guest image). The
  user enters their own provider key in Voice settings.
  End-to-end voice is device-unproven.
- Notifications: local-only. Permission status/request plus
  session finished / needs-input alerts delivered on this
  iPhone while the app process lives. Push is impossible and
  stays out: the server has no `/api/rpc/mobile-notifications/pair`
  route (count 0 in the guest image), ad-hoc/LiveContainer
  signing has no APNs entitlement, and the upstream relay is
  AnomalyCo's. Always Notify, the notify-plugin flow, and the
  relay callback plumbing are removed; events handled while
  permission is off never retro-post after a later grant.
- Send Feedback: always visible; the form opens a prefilled
  GitHub new-issue page for spyboi-dev/opencode-ios (typed
  text, category, app version/build, friendly server label
  only — no logs, tokens, or addresses). Nothing is sent until
  the user submits on GitHub. The Bellhop sender, report key,
  and capture pipeline are deleted.
- Running in Background: its own Settings row, on by default.
  TermX-style keep-alive: CLLocationManager at 3 km accuracy,
  maximum distance filter, no auto-pause, background updates
  only while active, every fix discarded (nothing read, stored,
  or sent). Active only with the toggle on, the engine
  starting/running, and Always authorization; denial or a
  downgrade turns it off with the reason on its page.
  UIBackgroundModes gains `location` beside `audio`.

Restart-after-background fix: the 2026-12-06 14:37 IST device
log showed a healthy 13:31 run backgrounded at 13:35, a
foreground probe failing at 14:10:59, and an in-process restart
at 14:35:05 failing instantly with "Guest run failed (-4)".
Root cause: no quiesce/resume lifecycle handling, and stopGuest
never waited for the run() thread to return, so run() hit a
runtime still holding the previous session (only a clean
power-off releases resources for another in-process run); cold
launches after jetsam boot fine. The fix adapts TermX's
lifecycle discipline to KernGlue: a serial lifecycle queue
orders boot/quiesce/resume/stop; background quiesces via
quiesce_resident (skipped while keep-alive is active) and sets
the quiesced flag only when the settle report confirms
suspension; foreground resumes, verifies with a 2 s
console-answer wait, re-probes the server, rebinds bridges and
re-probes once, and restarts only when the guest shows no
activity; stop waits for run-thread exit (bounded, logged);
a boot failure in -4..-1 before login retries once after
teardown; boot logs the previous session end state from
session.json by name.

Guest rename: the New Session project folder showed "termux"
because the image build renamed the TermX base's user termx to
termux (and hostname iphone to termx). The image is rebuilt on
the TermX slim fix10 base (gz SHA-256
58a52f4d6a88ea4ae7ce9d9e6aab44f97870f9b0d6c164768694590ca74d3990,
ext4 SHA-256
1d90a9d5cd5194925c495643de2732fa33544f8cd82bd589b1bb2ab3d17d0089,
both verified against TermX's GuestInstall.m) with the rename
block deleted: user termx, /home/termx, hostname iphone,
prompt termx@iphone. The baked-in tool failing the on-device
tools check was bun (npm lands it root-only 0770); the image
now chmods bun 755 and verifies every tool as termx at build
time. Phase 1 migrates existing overlays: /home/termux contents
move to /home/termx and the old path becomes a symlink, so old
sessions keep resolving (their project label may still read
termux; that is history). New image release rootfs-20261206-slim:
ext4 1,795,162,112 bytes SHA-256
3b5087d25d8a1ce727170adbbc6117634031aa136796d45395700f68355e5905;
gz 474,994,797 bytes SHA-256
5beaf03374af03fe51d1cb83816ea1974182c62524a88f16906898e07526fc59;
5 parts (104,857,600 x4 + 55,564,397) with per-part SHA-256 in
the app manifest; parts reassemble to the gz hash. Verified by
debugfs on the packed ext4: passwd termx with /home/termx, no
/home/termux, autologin termx, sudoers termx, hostname iphone,
vsock units enabled, opencode binary present. Installed apps
offer Update (rootfs only; the overlay is kept). The previous
release rootfs-20261126-slim is untouched.

Files visibility (TermX parity): UIFileSharingEnabled and
LSSupportsOpeningDocumentsInPlace, so Documents appears as the
app folder in Files. Every engine-owned path resolves under
Documents (guest rootfs/overlay/session.json, logs,
localhost-ports.json, download staging under guest/downloads —
the last two moved there with one-time migrations); the server
password stays in the Keychain. The Settings Files row opens
shareddocuments://. A rootfs deleted in Files returns the app
to the install state with guest data kept; a missing overlay is
recreated fresh and logged.

System Files: a full guest-disk browser from `/`, opening in
the agent folder /root/.config/opencode (agents and skills
visible at once), with a tappable path bar, a ".." parent row
at the top of every listing (dimmed at `/`), back walking
parents to `/`, shortcut chips (Skills, Agents, Config, Data,
Home, Projects, Root), Name/Date sort, refresh, and
type-badge rows ("MD · 56 KB") with per-file menus (Open, Edit,
Share, Copy Path, Rename, Delete). It is built on layered
OpenCode/Files code (GuestPath, FileEntry, FileBackend,
DirectoryCache, FileOperations, TextBuffer) — the backend is
the only layer that knows routes or shell quoting. Route
findings for 2.3.0: /api/fs/list, /api/fs/read (Range),
/api/experimental/fs/write, /api/fs/find, and /api/shell exist;
there is no fs/delete, fs/move, or fs/mkdir route, so stat,
mkdir, rename, delete, copy, symlink listing, and file counts
run as validated shell commands built only from GuestPath
values. Recursive search stays out of v1 (the folder filter is
local). Top-level system folders (/, /etc, /usr, /bin, /sbin,
/lib, /home, /root, /proc, /sys, /dev) refuse rename/delete;
Data deletes warn about sessions and sign-ins.

Serve as root: phase 1 launches serve via `sudo env HOME=/root
...` from cwd /home/termx, so fs/write and the shell have full
read/write natively (no sudo prompts in System Files;
 /etc/shadow opens directly). Config, data, and state migrate
to /root/.config/opencode, /root/.local/share/opencode, and
/root/.local/state/opencode on first boot, with the termx paths
symlinked to them; provider auth and sessions move with the
data dir. The log line "Serve user: root" confirms the launch;
terminal shells run as root (prompt root@iphone:/home/termx#);
cli-diag stays at /home/termx/cli-diag.txt. Risk, plainly: the
agent now runs as root in the guest, so a bad agent command can
break guest system files; Reset guest data / image update
recovers.

Import/Export Project: Import Project in the Project sheet
copies a picked folder straight into guest
/home/termx/Projects, verifies the guest file count, and opens
the project (Replace/Keep Both on collision, 500 MB warning,
iCloud download state, progress + cancel; a cancel keeps the
partial folder and says where). Export Project fetches the
guest project into a temporary staging folder, verifies the
count, and presents the share sheet (Save to Files picks the
destination); cancel or failure cleans staging. Nothing syncs,
and the project list shows guest projects only. Scope reversal
(user, 2026-12-06 18:12 IST, "just keep Import or Export. no
need to app folder code its not have real rw access"): an
earlier cut of this build (aea9b9f, run 47649163307) also
merged Documents/Projects folders into the project list with
mirror folders and export timestamps; that app-folder project
code was removed before delivery (d27a4d9) — no merged list,
no mirror creation, no project-exports.json, no phone copy.
Existing Documents/Projects content on device is untouched;
the app simply stops reading it. Files exposure (guest data
and logs) stays.

Build: commit d27a4d9 on main (93dff33 the feature commit,
four compile-fix commits to aea9b9f, docs da86a9c, then the
app-folder removal d27a4d9), run 47651218875 green (bootstrap
payload check, Settings restores, lifecycle/identity/Files,
System Files/import-export checks including absence assertions
for the removed app-folder symbols, linkage, @rpath closure,
framework hashes). Release official-shell-d27a4d9:
OpenCode-Official-d27a4d9.ipa, 60,020,728 bytes, SHA-256
a4b74891e67a9e7ab251789cb8f91c7d09735f1a39f026ee54933dfb57a1bf74.
Verified locally after download: Payload/OpenCode.app present;
Frameworks contains KRuntime_6_18_4K, MesaEGL, MesaGallium,
KosmicKrisp and WebRTC with the four engine/GPU binary hashes
matching the verified assets; no app extensions. The
rootfs-20261206-slim release carries the gz, the 5 parts, and
SHA256SUMS (the app's download path, same shape as
rootfs-20261126-slim); the standalone ext4 asset upload failed
repeatedly on this uplink (stream resets) and is not required
by the app. CI proves compilation and linkage, not device
behavior: voice, background longevity, the lifecycle fix, both
migrations, System Files operations, import/export, and root
serve are device-test territory.

## d27a4d9 device result and the install-finalization fix

Device test 2026-12-06 18:52–18:56 IST on d27a4d9: the image
download ran (part 3 of 5 on screen), then the startup window
showed "Couldn't start" with Engine/Server Failed and the
generic detail "Engine error". Relaunch showed "Update
available" again. Marker analysis (verified in code): the
new-image fingerprint is recorded only at the end of a
successful install, after verify + swap, so "Update available"
again proves the install never reached the swap or the swap
failed; the failure screen came from the install-failure site
in OCEngine. The user's engine.log was requested; the fix
below addresses the proven defects without waiting for it and
makes the next failure name itself on screen.

Defects found and fixed:

- **Swap ordering (real bug):** the swap deleted the live
  image, then moved .new in; a failed move left no image while
  its error claimed the old image was still in place. New
  order: live -> .old, .new -> live, record fingerprint,
  delete .old. A failure after live -> .old rolls .old back
  and says so; the verified .new is kept so the next attempt
  resumes at the swap. Launch recovery
  (recoverInterruptedSwapAt:, run from guestInstalledAt and at
  install start): live missing + .old present restores .old
  ("Install recovery: restored previous image"); live + .old
  present deletes the stale .old.
- **Free-space gate double-counted the live image:** the gate
  added the installed image's size to the needed space even
  though freeSpace already excludes it and the swap renames
  rather than copies, refusing installs with several GB
  actually free (needed ≈ 4.6 GB against a true peak of
  ≈ 2.8 GB). The gate now counts archive (when not yet
  downloaded) + extracted image + margin, and is skipped at
  the swap stage. Its reason names both numbers: "Not enough
  free space: X GB needed, Y GB free".
- **Old-image size gate:** guestInstalledAt compared the live
  file's size to this build's image size before the
  fingerprint check, so every older release's image (different
  size) read as damaged on the boot path. The fingerprint is
  now checked first; ext4 magic decides the rest.
- **Error surfacing:** OCEngine records lastFailureReason +
  lastFailureWasInstall at the install and boot failure sites.
  The startup window shows "Couldn't install the system
  image" (or "Couldn't start" for boot failures) with the
  failure's own reason as the detail line — free space with GB
  numbers, the part that couldn't download, damaged download,
  verification failure, background pause, swap rollback —
  instead of the generic "Engine error". Installer error
  strings are sentence case throughout.
- **Resume:** the pipeline logs "Install resume: stage=
  download|extract|verify|swap" and resumes from the furthest
  verified stage: verified parts kept, verified archive kept,
  a size-correct .new goes straight to verification (or the
  swap when its fingerprint already proves it) and only falls
  back to re-extraction when verification fails. Background
  expiration already stopped extraction cleanly with the
  archive kept; that state now resumes at extraction.
  Try Again after an install failure re-enters the install
  (previously it booted into the same failure path).

Startup window motion (same build): buttons at standard size
with a spring press (scale 0.97, spring back; adapted from
SwiftMotion by ajagatobby, MIT), progress percent/MB digits
roll via numericText with a spring bar fill, stage symbols
morph via symbol-replace with a spring, status line crossfades
via the existing swap transition. Outcome effects from
ShipSwift source (signerlabs/ShipSwift, MIT; adapted in
StartupChangeEffects.swift): swPing one accent ring + success
haptic when a stage lands on Done, swShake one decaying 6pt
shake + error haptic per failure, SWShimmer band on the
progress fill only while bytes move. Background: SWGrainGradient
Metal stitchable shader (StartupGrainGradient.metal +
StartupBackground.swift) — a slow tri-color grain field in
canvas-derived colors with a subtle accent drift behind the
approved layout, 30 fps cap, paused off-scene; light mode
derives a light field from the same tokens. One soft accent
glow sweep behind the mark on appear. Progress keeps the
shimmer only (no second shader sheen). Reduce Motion freezes
the shader and collapses every effect (haptics follow system
settings); Reduce Transparency removes the shader. The stage
card keeps its solid surface and the top style is unchanged.
Project.swift needs no change: the OpenCode folder glob
already compiles .metal sources (six existing shader files).

CI proves compilation, linkage, and grep-level invariants
only. It cannot prove the install finalizes on the user's
phone, the swap rollback under a real kill, resume after
background expiration, or how the motion reads on device —
those are the device checks below.

Build record: fix commit 43e9394, ShipSwift/Metal commit
6181da8, compile fixes a5e7d60 + c8fa75d. CI run 47658720598
green (bootstrap payloads, Settings restores, lifecycle/
identity/Files, System Files/import-export, build, linkage,
release). IPA OpenCode-Official-c8fa75d.ipa, 60,066,029
bytes, SHA-256
8aca91c093a5ff60270af87caecd7048bba2597ff17f4dd164dde11363711fb1,
release official-shell-c8fa75d. Verified locally: bundle
dev.spyboy.opencode, MinimumOSVersion 26.0, four engine/GPU
framework hashes match the verified assets, no appex, and
default.metallib contains the compiled startupGrainGradient
shader.

## c8fa75d device result and the boot/design fix

Device test 2026-12-06 19:56–20:01 IST on c8fa75d. The
install fix worked: resume at stage=extract (19:56:05),
install complete 19:56:10, boot on the new image ("Guest up"
19:56:16), keep-alive held the guest 19:59–20:00. Three
defects then chained, all proven from engine-db7bbf94.log +
guest-eb4dc6d9.log:

- **Server never started (typed phase-1 group loss, again).**
  Phase 1 sent 5 groups / 2037 bytes. The home-migration line
  typed; the mkdir/config-migration group produced no output
  (`tee: /root/.config/opencode/service.json: No such file or
  directory` proves the mkdir never executed) and the nohup
  serve line never executed (`cat: /tmp/opencode-serve.log:
  No such file or directory` on recovery). Whole typed groups
  are swallowed while the shell is busy with a slow line;
  prompt-awaited grouping is not sufficient. Fix (structural):
  all boot logic moved into the guest image as
  /usr/local/bin/opencode-boot.sh (home migration, config
  migration, service.json, serve launch, listening check;
  markers identical, output teed to /tmp/opencode-boot.log).
  Phase 1 is now one invocation: 224 typed bytes, 1 group
  (CI asserts under 256 bytes + the invocation present). The
  script is fixture-tested at image build
  (test-opencode-boot.sh: migrations, symlinks, service.json,
  assembled serve command, markers, idempotent second run).
  New image release rootfs-20261206-slim-r2 (rootfs-20261206-slim
  untouched). A pre-r2 image names the cause on screen
  ("ERROR boot script missing (update the system image)").
- **Foreground re-probe killed a boot in flight.** 20:00:48
  relaunch auto-start boot; 20:00:51 the foreground path
  logged "probe still failing but the guest shows activity —
  server unresponsive, restarting engine" and stopped the
  boot ("Guest boot failed: Guest powered off"). Fix: the
  foreground probe/restart never runs while the engine is
  Starting; it logs "Foreground: boot in flight — deferring
  probe/restart", records the intent, and runs the probe +
  bridge rebind once the boot reaches Running.
- **In-process reboot after a host stop is unsupported.**
  20:01:02 retry boot returned -3 forever. Runtime semantics:
  a process runs one guest; only a clean guest power-off
  releases resources for another in-process run, and run()
  returns -UML_EMULATOR_UNSUPPORTED once the process is spent.
  Our stop used request_stop (host stop), and the log's
  "guest is bootable again" after run-thread exit was false
  in that case. Fix: stop asks the guest to power off over
  the console (`sudo poweroff`, resuming first if quiesced)
  and waits bounded 15 s; request_stop is the fallback only.
  The run thread records the end kind (power-off / host stop
  / memory refused / failure) before signalling exit. Only a
  clean power-off marks the guest bootable; after a host stop
  or failure the process is spent and boots short-circuit
  with "The engine needs the app relaunched to start again"
  (startup detail + log) instead of a -3 loop. Run failures
  never retry; the one retryable end is a memory refusal
  (nothing started), retried once at 768 MiB. Boot config is
  logged before run() (memory, vCPUs, display, rootfs bytes +
  fingerprint SHA-256, overlay bytes) and run results log by
  name (-3 UNSUPPORTED), so the next failure names itself.
  Quiesce/keep-alive paths are unchanged (quiesce_resident is
  not a stop).

Also recorded from the same logs: d27a4d9's original install
failure cause was background expiration (18:53:02 "Background
time expired during install"), after which the old size gate
looped "guest image is damaged (wrong size)" at 18:54 — both
already fixed by c8fa75d's resume + fingerprint-first gate.

Startup window (same build): full Apple setup-screen redesign
(user: "this is not looking apple design"; c8fa75d's shader
read as flat black and its buttons as oversized). Background
is Apple's MeshGradient — 3×3, accent/blue/violet blooms
drifting on a ~20 s cycle, 30 fps, paused off-scene; static
mesh under Reduce Motion, plain grouped canvas under Reduce
Transparency; the grain .metal is removed. Layout: 72 pt
app-icon tile (continuous 16 pt corners, Liquid Glass,
inner highlight, one accent glow sweep) in the upper third,
title1 bold wordmark, subheadline status, 5 pt progress with
footnote percent/MB digits and the shimmer while downloading,
stage card as an inset grouped list on .regularMaterial
(radius 20, 52 pt rows, 28 pt symbol column, separators
inset to title; solid grouped card under Reduce
Transparency), footnote detail under the card. Buttons:
glassProminent primary 50 pt (34 pt label at regular control
size, set inside the shared style so the size wins), glass
secondaries 44 pt side by side (stacked at accessibility
text sizes), Log alone centred at hug width; spring press
retained. Entrance: tile swap pose (0.96 → 1) + staggered
fade-up. Symbol-replace flips, ping, and shake retained.

Image record: rootfs-20261206-slim-r2 — ext4 1,795,162,112
bytes, SHA-256
5577fbda1db2755d5166d54c97cde32d97e3525027f2c51294c585e1d32f0073;
gz 474,995,340 bytes, SHA-256
754bbed4daadf1ea6c101c0b0ee2c70ccfd0c15693ecb5825aa684637043383f;
5 parts (100 MiB × 4 + 55,564,940) + SHA256SUMS +
CHUNKS-SHA256SUMS. Base: TermX slim fix10 (gz SHA-256
58a52f4d6a88ea4ae7ce9d9e6aab44f97870f9b0d6c164768694590ca74d3990,
verified against TermX's GuestInstall.m pin; ext4
1d90a9d5cd5194925c495643de2732fa33544f8cd82bd589b1bb2ab3d17d0089).
Parts reassemble to the gz hash; release asset digests match
the app constants, and the release gz was downloaded back
and hash-verified. The image carries
/usr/local/bin/opencode-boot.sh (0755, 6,130 bytes, debugfs
stat verified; fixture test green in the build log).

Build record: fix commit fe70a09, CI grep fix f87cc4e. CI
run 47666932993 green (bootstrap payloads, Settings
restores, lifecycle/identity/Files, System Files/import-
export, build, linkage, release). IPA
OpenCode-Official-f87cc4e.ipa, 60,071,015 bytes, SHA-256
9362babcc29e7777d798bf1a59dc8f4c1f60fbc27674cf47dde9174f5a280ef7,
release official-shell-f87cc4e. Verified locally: bundle
dev.spyboy.opencode, MinimumOSVersion 26.0, four engine/GPU
framework hashes match the verified assets, no appex, the
r2 image URL + ext4 hash and the relaunch reason present in
the binary, the removed grain shader absent. CI proves
compilation and linkage only; boot, power-off stop, and the
setup-screen look are device checks below.

## Light base build (96e29b7)

f87cc4e booted on device and reached Settings, which proved the
r2 image and its in-image boot script. The same test produced
four complaints, all fixed in this build: the 475 MB image
download, a startup background that read as static, a server
header stuck on Reconnecting while the server answered, and a
chat status line ("Connection to the model dropped · retry…")
running off the right edge of the screen. The session subtitle
also showed "root" as the project.

The 475 MB was never the base. The r2 tree measured: TermX slim
base 148 MB gz, plus /usr/local/bin 352 MB and /usr/local/lib
119 MB of baked-in additions (Node tarball install, the
OpenCode 2.3.0 binary, bun via npm -g) and apt packages (git,
gh, jq, ripgrep, socat). The additions were the bloat, so the
image split the TermX way:

- Base image: plain TermX slim fix10, mirrored byte-identical
  as release rootfs-termx-fix10 (gz 148,018,654 bytes, SHA-256
  58a52f4d…; ext4 1,073,741,824 bytes, SHA-256 1d90a9d5…; two
  parts, reassembly hash verified). App constants carry the
  TermX pin.
- Tool bundle: release t1 carries tools.tar.xz (121,046,012
  bytes, SHA-256 06ba24c2…: OpenCode 2.3.0, Node 22.23.5, the
  two vsock proxy units) and boot.sh (SHA-256 3b268245…). Phase
  1 fetches boot.sh into the overlay when the pinned hash
  differs (hash-verified before it replaces the live script;
  a current script needs no network). First boot downloads and
  verifies the bundle, extracts it to /opt/opencode-tools,
  links the tools, apt-installs git/jq/ripgrep/socat/python3,
  enables the vsock units, and writes the bundle marker last.
  PROGRESS lines drive the startup window and extend the
  health grace, so a minutes-long install never reads as a
  failed boot. Tool links are re-made every boot: Node ships
  npm/npx/corepack as relative symlinks, and linking the
  symlink instead of its target broke npm (found in the
  chroot proof, fixed, fixture-tested). bun and gh are not in
  the bundle; the agent installs them on demand.
- First download total: 148 MB base + 121 MB bundle. Updates
  after this: base 148 MB (rare), tools = bundle only, script
  fixes = kilobytes. The update row names the download size.
- Migration: r1/r2 phones see a fingerprint mismatch, download
  the 148 MB base, and install the bundle on first boot; the
  overlay (config, data, projects) is kept. r2 stays
  published.

Guest RAM is device-decided now, mirroring TermX
(TXComputeGuestMemoryMiB): physical RAM minus a 1 GiB reserve,
rounded to the runtime's 64 MiB steps, capped by the
address-space measurement (widest free run above 48 GiB) and
the runtime ceiling min(9152 MiB, physical), floored at
1024 MiB. A memory refusal steps down 512 MiB, at most three
times, never below 768. The log line is auditable:
"Guest resources: memoryMiB=… budgetAvailable=… reserve=…
ceiling=…". Expected on the iPhone 15 Plus: well above 2048
(TermX measures ~4608 MiB in LiveContainer). Boot config now
records the verified image hash instead of "unrecorded"
(fingerprint paths are compared canonicalized).

Reconnect loop root cause, from code and the device log: the
header state settles only on snapshot success, and the
stream-drop handler cancelled the in-flight snapshot, so each
drop restarted the REST read from zero — a stream dropping
faster than the snapshot lands pins the header at Reconnecting
while requests succeed. The watchdog's 4.5 s connect / 45 s
idle deadlines, tuned for LAN servers, are also tight for a
busy emulated guest (server heartbeats every 15 s, measured).
Fixes: the snapshot is no longer cancelled on stream drop;
loopback streams get 20 s / 90 s deadlines; the vsock bridge
half-closes (shutdown SHUT_WR) on every pump exit and logs
connection lifetimes; reconnect attempts are counted in the
stream log. Chroot measurements: /api/event first byte 0.38 s,
heartbeat every 15 s.

Model drop: "Connection to the model dropped" is the server's
provider.transport session error, not a client stream artifact.
The serve config now sets provider timeouts (2.3.0
Provider.Settings: chunkTimeout 300 s, headerTimeout 120 s,
timeout 600 s for the built-in provider route) and the boot
script sets guest TCP keepalives (60/15/4) so NAT idle cannot
kill a long provider stream between chunks. A run error or
retry landing in the transcript now triggers a diagnostics
fetch, and the snapshot carries the last 100 serve-log lines,
so the next failure names itself in engine.log. The
diagnostics fetch itself was broken (FileNotFoundError): the
read resolves relative to the server's default location,
which is /root, while copies went to /home/termx and
/root/Projects. The snapshot now copies to all three. The
status line wraps inside the message column (3 lines, then
tail-truncate); the Working line no longer sizes itself in an
overlay.

New sessions open in /home/termx: the guest server reports
/root as its default location (HOME=/root; verified in the
chroot: /api/location returns /root, and a session created
with location /home/termx lands in the termx project). The
app maps the loopback server's /root default to /home/termx;
serve keeps running as root.

Browser on demand: the boot script installs a global
instructions file (/root/.config/opencode/AGENTS.md, marker
v2, never clobbering a user file without our marker) with the
exact recipe: apt-install chromium if missing, npm install -g
playwright-core, launch with executablePath /usr/bin/chromium
and --no-sandbox/--disable-gpu/--disable-dev-shm-usage, run
scripts with NODE_PATH=$(npm root -g), screenshot into the
project, close the browser. Chroot proof: chromium
156.0.8078.129 installs and runs (--version), npm 10.9.9 runs,
playwright-core installs. The screenshot itself is
device-pending: Chromium's renderer traps under qemu-user
(SIGTRAP), which is an emulator limit, not a guest defect.

Startup background: 4×4 MeshGradient, 10 s cycle, interior
points drift ±0.12–0.15 (edges anchored), each bloom's mix
breathes ±0.08 on its own phase (0.0 / 2.1 / 4.2). 30 fps cap,
paused off-scene, Reduce Motion static-textured, Reduce
Transparency plain — unchanged.

Build: commit 96e29b7, CI run 47690821917 green. Release
official-shell-96e29b7: OpenCode-Official-96e29b7.ipa,
60,076,390 bytes, SHA-256
76ef76fb0e2c9371e2350e4a6d2cadf4fb7d47e813bc2c5096064457b2abb439.
Verified locally after download: hash matches the release
digest, five frameworks present, bundle dev.spyboy.opencode,
MinimumOSVersion 26.0, boot-script pin and rootfs-termx-fix10
strings in the binary. Tooling on kernarium-engine:
build-tools-bundle.sh, opencode-boot-v2.sh,
test-opencode-boot-v2.sh (commits 7d5dfb9-era bundle commit
and 3bc2b0e). CI-and-local verification only; device proof
pending.

## Device test

Install over c8fa75d and tap Update. The boot must reach
"server listening" on the first try: engine.log shows one
phase-1 group (224 bytes), guest.log shows the boot script's
migration lines, "PROGRESS 90 Starting server", and "server
listening". Background and foreground during boot: the boot
keeps going, log shows "Foreground: boot in flight —
deferring probe/restart", then the deferred probe after
Running. Stop the engine (Settings or a health restart) and
start it again in the same process: log shows "Stop: asked
the guest to power off" then "guest powered off cleanly —
bootable again", and the restart boots. Swipe-close and
relaunch: clean boot. Startup look: mesh background visibly
drifting but calm in light and dark, glass tile and material
card read as a setup screen, Update ~50 pt and Start/Log
~44 pt, large Dynamic Type holds, Reduce Motion static but
textured, Reduce Transparency plain. If anything fails,
return engine.log + guest.log (boot failures now name the
boot config and the run result by name).

Install over ec06304 and accept the image Update. Boot: the log
shows the home and config migration lines, "Serve user: root",
and the prompt termx@iphone; New Session shows folder "termx";
old sessions still open and "hey" works without re-entering
provider keys. A fresh install (no overlay) boots with no
migration needed.
Settings shows Voice, Notifications, Localhost, Running in
Background, Files, System Files, Send Feedback.
Voice: turn voice on, pick a provider, add a key, start a call
and speak; report what happens plus engine.log.
Notifications: allow notifications, start a session, background
the app, confirm a local notification on finish/needs-input.
Send Feedback: write a test note, send, confirm the prefilled
GitHub issue page opens with the text.
Running in Background: fresh install shows On and asks for
location once the engine runs; grant Always; start a session,
background 2+ minutes — session keeps working, local
notification arrives, Safari still opens 127.0.0.1:5000 with
the test server running (location arrow may show); turn it off
and confirm the old background behavior returns.
Lifecycle: background 2+ minutes, foreground — engine resumes,
chat works, log shows quiesce/resume/probe lines; swipe-close
fully and relaunch — clean boot, log names the previous session
end; repeat background/foreground 3 times quickly — no Engine
error, no "Guest run failed (-4)". Any failed restart: return
engine.log (it now names the failed step).
Files: Files app > On My iPhone > OpenCode shows Engine (guest
data and logs) and Projects; Settings > Files lands there;
delete nothing; engine still boots, hey works.
System Files: opens in /root/.config/opencode showing agents +
skills; path bar segments navigate; ".." and back walk to `/`
(etc/usr/var visible, ".." dimmed at `/`, back at `/` exits);
import a SKILL.md, edit/save/reopen; find-in-file jumps; Data
sizes show; share a file out; create a folder and agent.md;
edit /etc/hostname and save with no prompt; create and delete
/etc/test-opencode.txt; /etc/shadow opens directly; deleting
/etc itself is refused. Report which operations the 2.3.0
routes actually support (delete/rename especially).
Import/Export: import a folder from the Files picker — the
project opens and hey works; import again for the Replace/Keep
Both prompt; cancel a large import midway for the partial-keep
message. Edit a file via the agent, Export Project — the share
sheet presents; Save to Files to a chosen place and confirm
the folder there carries the agent's edits. The project list
shows guest projects only (no In Files rows, no Last exported).
Return engine.log Import/Export lines.
Serve as root: terminal `whoami` prints root, prompt
root@iphone:/home/termx#.
Still owed from before: "hey" on DeepSeek and Big Pickle;
session drawer, delete a chat, model picker, one tool call;
localhost check (`python3 -m http.server 5000`, then
127.0.0.1:5000 in Safari); startup window look judgment;
screenshots/recording + OpenCode engine.log.

96e29b7 device test: install over f87cc4e; the update row
names 148 MB. First boot: startup shows Installing tools with
progress, then the server starts; engine.log shows the
Guest resources line with a device-decided memoryMiB (expected
well above 2048) and rootfsSHA256 recorded. Second boot works
with Wi-Fi off. Sessions, provider keys and projects survive
the update. Settings header shows Connected within seconds of
boot and stays; background 1 minute, foreground, Connected
again without touching anything; engine.log shows at most one
resubscribe per foreground return and long-lived bridge
connections. "hi" on Big Pickle streams a reply to completion;
kill the network mid-reply: a named error with Retry, text
inside the screen. New session subtitle shows termx. Terminal:
git/node/opencode versions answer, npm --version answers.
Ask the agent to open example.com in a browser and screenshot
it: first run installs (minutes), the screenshot appears in
the project; second run reuses the install. Startup
background visibly moves in a 5-second look, light and dark.
Return engine.log + guest.log either way.

96e29b7 device result (2026-12-07 01:54 IST): fresh install
failed, startup stuck at 5%. The base image download, extract
and install were clean (2 parts verified); the guest booted
(EVA uncapped). Root cause in the guest console:
`curl: (6) Could not resolve host: github.com` — phase 1's
boot-script fetch ran about a second after the login prompt,
before guest networking and DNS settled; one attempt, no
retry, the boot script never landed and serve never started.
The startup window showed no named error: guest ERROR lines
only set status text, and nothing bounded a boot that had
stopped making progress. The same log showed the RAM sizing
bug: memoryMiB=4608 chosen with budgetAvailable=4206491688
and reserve=1073741824, shortOfFloor=1 — sizing came from
physical RAM and ignored the process budget.

## Fix build 1c345aa (2026-12-07)

Host-side tool delivery. The app downloads boot.sh and
tools.tar.xz itself (OCToolsInstall: background session,
resume, SHA-256 against pins, MB progress) into
Documents/Engine/tools during setup or before a start that
finds them stale. At boot the guest asks with an OC-RECV
console line — phase 1 starts a one-connection perl receiver
on guest TCP 4097 for the boot script, the boot script
receives the bundle on 4098 — and the host pushes the bytes
through tx-vsock-bridge (vsock 5999). The guest cannot pull
instead: SLiRP host isolation refuses host addresses, and
the runtime API has no guest-initiated vsock listen. First
boot needs no guest DNS; guest internet is only for apt
extras and provider calls. Release t2 carries the new
boot.sh (18,463 bytes, SHA-256
bf911688b4f0fd6801166a43cb1f2fcd9a578cd2fa48c162820236a5ef6c58b1)
and the unchanged bundle (06ba24c2…); t1 stays published
untouched because 96e29b7 pins its script. Phase 1 is 963
typed bytes in 2 prompt-awaited groups (475, 488), every
line under 256; the bootstrap check now asserts no URL or
curl in phase 1 and the overlay hash check before the
receiver starts.

Boot script t2: receives the bundle from the host (size +
SHA-256 proof; a push that dies mid-file is named by its
stopped size), waits for network before apt (default route
+ DNS, 60 s bound, PROGRESS "Waiting for network"), apt
retries twice, and a network that never comes is the named
error "Couldn't download packages". The receiver is killed
on failure and its output goes to a file: a receiver blocked
in accept() held the boot log pipe open, the script never
exited, and the shell prompt Try Again waits for never
returned — the fixture test caught it.

Error surfacing: a guest ERROR line during boot, or 180 s
without boot activity (console line, PROGRESS, push chunk),
fails the boot by name instead of freezing the percent.
Tools failures title "Couldn't download the tools" with the
reason under the stages; Try Again re-enters delivery
(setup re-entry after an install-stage failure, start
re-entry after a boot-stage one). Download stages show MB
progress in both phases.

RAM sizing: guest + engine bytes (runtime GPU budget plan)
+ 512 MiB reserve ≤ os_proc_available_memory() +
phys_footprint, rounded down to 64 MiB steps, capped by
the address-space measurement and the runtime ceiling,
floored at 1024 MiB; a plan short_of_floor verdict steps
the size down 256 MiB at a time before boot. The log prints
the arithmetic ("Guest RAM: budget … + footprint … -
engine … - reserve … = … available -> N MiB") and the
Guest resources line now carries footprint= and
addressCap=. On the test phone's numbers (budget
4,206,491,688, engine 286,261,248) the choice lands near
3264 MiB, not 4608.

Build: commit 1c345aa, CI run 47700638399 green (all
source checks, linkage incl. _OBJC_CLASS_$_OCToolsInstall).
Release official-shell-1c345aa: OpenCode-Official-1c345aa.ipa,
60,092,085 bytes, SHA-256
124fc05b6f80ef442def8293323b9f28566226f099e133a1557b69f91ef7efad.
Verified locally after download: hash matches the release
digest, bundle dev.spyboy.opencode, MinimumOSVersion 26.0,
four framework hashes match the e1358dd90 pins, no .appex,
t2 URL / OC-RECV / boot pin / "Guest RAM: budget" strings
present, no t1 URL. Guest tooling on kernarium-engine
d0eeb3c: fixture test passes (push receive, hash verify,
network wait, failure names, idempotent), and the qemu
fix10-userland test passes (phase-1 receiver with a 5 s
late push and guest sha256sum hash wait; recv_bundle +
wait_for_network under the real base userland). CI-and-local
verification only; device proof pending.

1c345aa device test: fresh install — base image downloads,
then "Downloading tools" with MB progress, first boot
reaches "server listening" (engine.log: Tools push lines,
OC-RECV, "Tools bundle received", Guest RAM arithmetic
line near 3264 MiB). Airplane mode before first start:
startup names "Couldn't download the tools" with a reason;
turn airplane mode off, tap Try Again, boot completes
without relaunching the app. Second boot with Wi-Fi off
works. Update over 96e29b7/f87cc4e keeps sessions, keys
and projects. "hey" on Big Pickle and DeepSeek streams to
completion; header Connected within seconds and after a
1-minute background. Still owed from before: browser
screenshot task, drawer/delete/model picker/tool call,
localhost 5000 in Safari, stop→start same process after
clean power-off, startup look (light/dark, Dynamic Type,
Reduce Motion/Transparency), Voice row state, background
motion 5-second look. Return engine.log + guest.log either
way.

1c345aa device result (2026-12-07 04:24 IST): startup stuck
at 10% — the boot.sh tools-push stage began and never
completed, and no named failure appeared. Code analysis
(no device log yet) found the wedge class: the push was
unverified end to end. The host treated 300 ms of bridge
silence as "receiver accepted", wrote the file, and
reported success after a drain; the guest receiver
accepted exactly one connection. A bridge connect refused
a moment after the probe window (receiver still starting:
OC-RECV is echoed before perl binds) therefore burned the
push — host success, guest waiting — and the only bound
left was the guest's 180 s hash wait. The boot watchdog
could not name it either: it reset on ANY console line,
so its own recovery-line echoes stood it down in a loop.
A local end-to-end reproduction through the real bridge
(TX_TEST_TCP_LISTEN build) into the fix10 userland found
a second wedge of the same class: the receiver died on
SIGPIPE replying BAD to a probe connection the peer had
already closed.

## Verified-push fix build (2026-12-07)

Delivery is now verified by the guest. Both receivers
(phase 1's /tmp/recv.pl for boot.sh, the boot script's
for the bundle) accept in a loop with SIGPIPE ignored,
hash-check every received copy, and reply OK only on a
match — BAD otherwise, then accept again; stale receivers
from an earlier attempt in the same guest boot are
killed first. The phase-1 receiver installs the script
itself on OK (install -m 0755 + /tmp/boot.ready), so no
shell line after the long wait carries the install; the
wait prints PROGRESS heartbeats. The host push
(KernGlue pushAttemptAtPath) drops the silence probe:
connect, stream, half-close, read the verdict; OK is
success, anything else retries (10 attempts, 150 s
bound, 15 s byte-stall abort per attempt). A push that
exhausts its attempts fails the boot by name at once
instead of setting status text.

The watchdog measures progress, not console noise:
bootProgressAt moves only on PROGRESS lines, OC-RECV,
push bytes, stage advances, and the server listening.
A push with 20 s of no bytes shows Retrying, 60 s fails
by name; 120 s without progress types the recovery
lines and fails 15 s later, and recovery echoes cannot
stand it down. Stage text carries live detail (KB/MB
and attempt number).

Boot script t3 (release t3: boot.sh 19,780 bytes,
SHA-256 e84b426d…; bundle bytes unchanged 06ba24c2…;
t1/t2 stay published for their pins): bundle receiver
on the same verified protocol, readiness file before
OC-RECV, PROGRESS heartbeat with received MB during the
wait, receiver-death naming. Phase 1 is 1,416 typed
bytes in 4 prompt-awaited groups (bootstrap cap raised
to 1536 with the reason recorded in the check).

Verification: fixture test passes (probe survival,
BAD-then-good, verified push, failure names,
idempotence); end-to-end through the real bridge into
the fix10 userland passes for the phase-1 receiver
(probe + damaged BAD + trickle good → OK, script
installed hash-verified) and the bundle receiver, and
the watchdog bounds simulation (constants grepped from
OCEngine.m) shows noise never resets progress. The
final receiver install-line change (mv → install) was
verified by the bootstrap check and CI only; a local
test rerun after that change was not performed (see
the build record note in the delivery report). Device
proof pending.

Build: commit 9e3521d, CI run 47714710211 green.
Release official-shell-9e3521d:
OpenCode-Official-9e3521d.ipa, 60,092,259 bytes, SHA-256
2c3de009aede39b3e1d2843387024b84f02a492464bb8eb48947e5deee346249.
Verified locally after download: hash matches the release
digest, bundle dev.spyboy.opencode, MinimumOSVersion
26.0, five frameworks, no .appex, verified-push and
progress-watchdog strings and the t3 pins present, no t2
URL. Guest tooling on kernarium-engine a0dc6fe. Device
test: fresh install reaches "server listening" (engine.log
shows "Tools push: boot.sh verified by the guest", then
the bundle likewise); airplane-mode first start names
"Couldn't download the tools" and Try Again completes in
place after reconnecting; a stalled push shows Retrying
then a named failure inside ~60 s, never a frozen
percent; second boot offline; hey on Big Pickle and
DeepSeek; header Connected. Return engine.log +
guest.log either way.

## Liveness fix build (2026-12-07)

Device test of 9e3521d (2026-12-07 13:55 IST, Copy log
forwarded 13:59): the push worked — attempt 2 verified
boot.sh in 1128 ms — then the t3 boot script exited
within ~1 s with zero console output and no
/tmp/opencode-boot.log, twice (initial run and the
watchdog recovery retype). The Log sheet rendered blank
(Copy pasted the full log fine). Local reproduction
(qemu user-mode, chroot pty with and without job
control, overlayfs upperdir on ext4) never reproduced
the silent exit; the device-only deltas left are the
UML kernel, ubd block devices, and the serial console.
Bash exits 0 without running the script body only at a
command-boundary EOF before the final invocation, so
the fix is structural and mechanism-agnostic rather
than aimed at one unproven cause.

Boot script t4 (release t4: boot.sh 21,762 bytes,
SHA-256 88031ffe…; bundle bytes unchanged 06ba24c2…;
t1/t2/t3 stay published for their pins): the first
action writes OC-BOOTSTRAP-START to the console and
creates /tmp/opencode-boot.log before anything that
can fail; an EXIT trap prints "ERROR boot script
failed (exit N)" for any failure the explicit checks
miss, and every early-exit path names itself (link,
unit install, browser recipe, config and service.json
writes). The bundle receiver reads exactly the
expected byte count, hash-checks, replies, and closes
— the verdict never waits for EOF. Phase 1: the
receiver writes /tmp/recv.ready after listen() and
OC-RECV goes out only once the port accepts (attempt 1
no longer burns on the bind race); the receiver reads
exactly the pinned size; the script runs from a /tmp
copy (tmpfs) bracketed by OC-BOOT-LAUNCH and
OC-BOOT-EXIT <rc>. Phase 1 is 1,844 typed bytes in 4
prompt-awaited groups (bootstrap cap 2048).

Host: the push stage deadline (150 s) is wall-clock
from the first attempt and no retry resets it — byte
movement on a fresh attempt satisfied the stall bound
while the stage wedged. Boot-script liveness: no
OC-BOOTSTRAP-START within 20 s of OC-BOOT-LAUNCH, or
OC-BOOT-EXIT without the server listening, types one
diagnostic round (script sizes + boot log tail), then
fails by name ("The boot script exited without
starting the server (exit N)") with Try Again. Every
push attempt logs its transitions (connecting, bytes
sent, verdict wait, outcome reason); a refused connect
retries after 500 ms. The Log sheet renders a bounded
64 KB tail (ANSI stripped, line-boundary cut),
auto-scrolls, refreshes every second while open, and
shows "No log yet" when empty; Copy still carries the
full log. Unit tests cover the tail logic (2 MB
synthetic log: bound, line-boundary cut, ANSI strip).

Verification: fixture test passes (verified push,
probe/BAD survival, size-known verdict without EOF,
hash verify, network wait, failure names, never-silent
cases: broken link and broken tee both print the
marker + ERROR and leave a boot log; idempotent);
bootstrap check passes (1,844 bytes, 4 groups); t4
release digests match the pins by download-back. The
silent-exit mechanism itself remains unproven — the
device log from this build discriminates: OC-BOOT-LAUNCH
→ OC-BOOTSTRAP-START → bundle OC-RECV → verified →
server listening is the healthy chain, and any break
now names itself in engine.log. Device proof pending.

Build: commit 3e2b261, CI run 47785390392 green.
Release opencode-3e2b261 (title "OpenCode 3e2b261"):
OpenCode-Official-3e2b261.ipa, 60,098,841 bytes, SHA-256
0deb9a88a99f85e2b807b2f99fe10f47281f0cf227279be2ff8e17fc20f678f3.
Verified locally after download: bundle
dev.spyboy.opencode, MinimumOSVersion 26.0, five
frameworks, liveness/stage-deadline/attempt-logging
strings and the t4 pins present, no t3 URL ("No log
yet" is a Swift small-string literal, absent from the
string table by encoding, not by omission). Guest
tooling on kernarium-engine 71e9820. Device test:
fresh install → tools stage attempt 1 succeeds (one
attempt in engine.log, verified) → OC-BOOT-LAUNCH →
OC-BOOTSTRAP-START → bundle OC-RECV → bundle verified
→ server listening; Log sheet shows live text
immediately, scrolls, Copy pastes the full log;
airplane-mode first start names the failure and Try
Again completes in place; second boot offline; hey on
Big Pickle and DeepSeek; header Connected. Return
engine.log + guest.log either way.

## DNS root-cause fix build (2026-12-07)

Device test of 3e2b261 (2026-12-07 21:14 IST, log
Pasted_text-5f24dbc4.txt): every previously failing
stage worked — RAM arithmetic 3264 MiB shortOfFloor=0,
boot.sh verified attempt 1 in 59 ms, bundle verified
attempt 1 in 502 ms, OC-BOOT-LAUNCH →
OC-BOOTSTRAP-START → tools installed — then the boot
script's network wait (default route + getent
deb.debian.org, 60 s) never passed and the script
stopped before serve with the named error "Couldn't
download packages — the guest has no network
connection" (exit 1).

Root cause: guest DNS never worked in any build. The
base image ships a static /etc/resolv.conf naming
198.19.0.1 — the image-build cell's resolver — while
the runtime user network serves DNS at 10.0.2.3
(guest 10.0.2.15; provider.hpp in the runtime
source). Evidence: /etc/resolv.conf, nsswitch.conf
(hosts: files dns), and 10-eth0.network (DHCP=yes)
are byte-identical in the r2 and fix10 images;
ec06304's in-image boot script has no apt, getent, or
network wait (loopback curl only), so it booted clean
without ever needing guest DNS; no recorded boot ever
completed a provider HTTPS call (f87cc4e's Big Pickle
attempt died with provider.transport "Connection to
the model dropped"). Neither TermX nor our glue sets
any network serial/MAC/notice field, and those fields
are Android-only or bug-report-only in the runtime
header. The 3e2b261 apt gate was the first hard
dependency on guest DNS and exposed the defect. A
longer wait would not have fixed it: the resolver
address was wrong, not slow.

Boot script t5 (release t5: boot.sh 26,848 bytes,
SHA-256 9218621487…; tools.tar.xz 122,944,168 bytes,
SHA-256 7a595178…; t1–t4 stay published for their
pins; guest tooling on kernarium-engine ef53c19):
fix_dns() points /etc/resolv.conf at the
systemd-resolved stub every boot (idempotent,
overlay-persistent), so DNS follows the DHCP lease
deterministically. Serve starts from the bundle
alone: bundle v2 carries socat 1.8.0.3 + libwrap
behind a symlink-resolving wrapper and the vsock
units call /opt/opencode-tools/socat/socat, so the
proxies never wait for apt. Apt extras (git, jq,
ripgrep, python3) install in the background after
serve is listening, behind the
/opt/opencode-tools/.apt-ready marker; they never
fail the boot and retry on the next boot. The
background network wait checks lease + route + DNS
with heartbeats naming the missing leg, restarts
networkd/resolved once at 45 s without a lease, and
captures a NETDIAG block (ip addr/route, resolv.conf,
networkctl and resolved status) on success and
failure. Browser recipe v3 notes extras may still be
installing.

Host: the health fallback arms only at PROGRESS 90
(serveLaunchReported + armHealthFallback:) — no
server probes during the tools stage, ending the
bridge-failure log spam. OCVsockBridge refusal logs
are throttled (first + 30 s summary with suppressed
count). The post-serve tools check reports honest
states (core missing = ERROR; extras pending =
"Tools ready · extras installing"); the app.py
localhost guard waits on python3 presence. Required
downloads auto-resume: OCGuestInstall classifies
network failures and waitForNetworkReturn blocks on
reachability until a usable path returns; image
parts and tools retry network failures without limit
("Waiting for connection…"), surfacing only fatal
failures or repeated hash mismatches. Try Again
remains the backup path. What's New entry
2026-12-07-03-first-start-network.

Verification: fixture test passes, including five
consecutive fresh boots reaching listening with
extras ready, the blackholed-network serve-first
case, extras deferral + next-boot retry, the DNS
stub fix, failure names, and never-silent cases.
Bootstrap check passes (phase1 1,844 bytes, 4 groups
[485, 488, 411, 460]). t5 release digests match the
pins. Qemu guest-network test on the real fix10
userland: blackholed DNS fails getent and curl as
expected; with the stub fix, guest getent resolves
deb.debian.org. The HTTPS + apt-update cells hit a
local approval timeout (curl 56 reset), so they are
approval-pending, not guest-failed. Device-pending:
the DHCP lease itself on device (qemu-user has no
slirp lease; the base networkd config is
byte-identical to TermX's device-proven base, and
NETDIAG discriminates on device), the first real
provider HTTPS call, second-boot-offline,
kill-mid-download resume, and update-keeps-data.

Build: commit c87a777, CI run 47886621978 green
(attempt 5; attempts 1–4 were cancelled at 15 min
with "The job was not acquired by Runner of type
hosted" — xcode-27 capacity, no step ran).
Release opencode-c87a777 (title "OpenCode c87a777"):
OpenCode-Official-c87a777.ipa, 60,103,381 bytes,
SHA-256
a4e41cd028c335846881855d44781d9f4097f7d08193e82d6f58b0fafb8b1ec6.
Verified locally after download: hash matches the
release digest, bundle dev.spyboy.opencode,
MinimumOSVersion 26.0, five frameworks, no .appex,
t5 pins present (boot.sh and bundle SHA-256, t5
URL), no t4 URL. Device test: fresh install → server
listening + Connected within ~1 min with no error
screen; "hey" streams to completion (first real
provider-HTTPS proof); terminal git --version
answers after extras finish; second boot offline;
airplane-mode first start resumes by itself after
reconnecting; update keeps sessions/keys/projects.
Return engine.log either way (expect the DNS stub
line, APT extras ready, NETDIAG block, no bridge
spam).

## a5116ef — socat tar modes, stage-named failures

Device test of c87a777 (2026-12-08 03:09 IST, log
Pasted_text-7c2d89bc.txt): the DNS fix applied on
device ("DNS: resolv.conf now points at the resolved
stub"), the bundle received and verified, then the
boot died at "ERROR socat has no VSOCK-LISTEN
support". The user's screenshot showed a second
defect: the failure headline read "Couldn't download
the tools" while the detail correctly named socat —
the headline named the wrong stage.

Root cause: the bundled socat was never the problem.
Debian trixie socat 1.8.0.3-1+deb13u1 (the same build
the r2 image proved on device) executes under
qemu-aarch64 against the fix10 libraries with
WITH_VSOCK 1 and VSOCK-LISTEN in -hh. Bundle v2's tar
carried 2770 directories and a 0770 wrapper (the
build machine's umask 007 + setgid workspace):
extracted as root in the guest, the termx user could
not traverse /opt/opencode-tools/socat, the wrapper
never ran, the -hh output file held the exec error,
and the feature grep failed naming the wrong cause.
The headline bug: the host classified any ERROR
containing "socat" as a tools-download failure.

Fixes (boot script t6, bundle v3, guest tooling
f6ec73c on kernarium-engine):
- Bundle modes normalized at pack time (directories
  755, files 644, executables 755) with a tar-level
  assertion in build-tools-bundle.sh; the boot script
  re-normalizes after extraction (chmod -R a+rX), so
  no bundle can lock the guest user out of its tools.
- The socat check executes the exact binary the units
  exec and separates the failure modes: a binary that
  does not run fails as "socat in the tools bundle
  does not run: <first stderr line>"; a binary missing
  VSOCK fails as before. Pass logs the version line
  with WITH_VSOCK 1 and VSOCK-LISTEN present.
- Every fatal boot-script ERROR carries a stage tag
  ([download], [tools], [bridge], [server], [engine]).
  The host parses the tag into OCFailureStage
  (keyword fallback for phase-1 lines) and the startup
  headline names the stage: download → "Couldn't
  download the tools", tools → "Couldn't install the
  tools", bridge → "Couldn't start the server
  connection", server → "Couldn't start the server",
  install → "Couldn't install the system image".
  Try Again routing keeps its meaning (download
  failures re-enter delivery; the auto-retry gate is
  unchanged). CI greps assert the stage mapping.
- t6 published and digest-verified: boot.sh 28,282
  bytes SHA-256 66d1eb51…, tools.tar.xz (bundle v3)
  121,922,160 bytes SHA-256 7a0514eb…. Pins updated
  in the boot script and OCToolsInstall; t1–t5 stay
  published untouched. NETDIAG still captures on the
  post-serve network step (unreached on c87a777
  because socat gated earlier).

Verification: fixture test passes, including five
consecutive fresh boots, the socat VSOCK log line,
stage-tagged failure names, and an untagged-ERROR
assertion. New qemu test (test-socat-qemu.sh)
executes the packed bundle's socat against the real
fix10 libraries: tar modes traversable, -V shows
WITH_VSOCK 1, -hh shows VSOCK-LISTEN, and socat
holds a VSOCK-LISTEN socket under qemu. Bootstrap
check passes. Device-pending: the full first-boot
chain on device (DNS stub line → socat VSOCK line →
server listening → Connected → first provider HTTPS
→ extras), second-boot-offline, update-keeps-data.

Build: commit a5116ef, CI run 47929218418 green
(attempt 14; attempts 1–13 were cancelled at 15 min
with the job not acquired by a hosted runner —
xcode-27 capacity, no step ran). Release
opencode-a5116ef (title "OpenCode a5116ef"):
OpenCode-Official-a5116ef.ipa, 60,101,254 bytes,
SHA-256
da6e51191961abb0dc9b87c776f98cece1b657150aace232a23f2509963c119d.
Verified locally after download: hash matches the
release digest, bundle dev.spyboy.opencode,
MinimumOSVersion 26.0, five frameworks, no .appex,
t6 pins present (boot.sh SHA-256, t6 URL), no t5
boot hash. Device test: fresh install → DNS stub
line → socat VSOCK line → server listening →
Connected within ~1 min, no error screen; "hey"
streams to completion (first real provider-HTTPS
proof); terminal git --version answers after
extras; second boot offline; update keeps
sessions/keys/projects. Return engine.log either
way (expect the socat VSOCK line, APT extras ready,
NETDIAG block).

## 10adb62 — faster start, warm-boot fast path

Device test of a5116ef (2026-12-08): the build boots and
reaches Connected, but startup regressed from under 5 s to
10–15 s. The guest is up in about 4 s; the extra time sits
in the roughly 122 MB tools-bundle receive, verify,
extract, permission and tool-check stages that ran again
after the bundle version changed.

Fix (cf8ac18, boot script t7): warm boots take a fast path.
Phase 1 hashes the overlay boot script and launches a
current one in two prompt-awaited groups, typing the
receiver lines only after the guest answers
OC-SCRIPT-STALE. The script verifies an installed bundle
cheaply (marker version + bundle SHA-256, serve-critical
binaries executable, socat verdict cached per bundle
version + hash) and signals OC-TOOLS-CURRENT instead of
requesting a push: no receive, no extract, no chmod -R
(the mode walk runs only right after an extract). The
server starts once its binary exists and non-critical
checks defer. Both sides log TIMING (guest per-stage
elapsed/delta, host boot-to-Connected legs including
login-to-listening), and the health timer ticks at 1 s
while starting so a ready server is never waited on by a
5 s tick. Target: about 5 s to Connected on warm boots;
the first boot after an update pays one extraction. t7
pins: boot.sh SHA-256 ac69d564…, tools.tar.xz SHA-256
7a0514eb… (bundle v3, unchanged).

Build: head 10adb62 (cf8ac18 the fix, then README commits
to 10adb62), CI run 48150370040 green (attempt 15;
attempts 1–14 were cancelled with no runner acquired —
xcode-27 capacity, no step ran). Release
opencode-10adb62 (title "OpenCode 10adb62"):
OpenCode-Official-10adb62.ipa, 60,103,148 bytes, SHA-256
4c3d74516307e4094029a95744be4aa86155b05294683f7ffef85ab2d3c3fb9a.
Verified locally after download: hash matches the release
digest, bundle dev.spyboy.opencode, MinimumOSVersion
26.0, five frameworks (KRuntime_6_18_4K, MesaEGL,
MesaGallium, KosmicKrisp, WebRTC), no .appex, t7 pins
present (boot.sh SHA-256, t7 URL, OC-SCRIPT-STALE,
OC-TOOLS-CURRENT, TIMING host), no t6 URL. CI-and-local
verification only; the warm-boot timing is device-pending.

Device test: update install over a5116ef. First boot pays
one bundle extract (script and bundle version changed).
Close and reopen twice: warm boots should reach Connected
in about 5 s. Return engine.log with the TIMING lines
either way.

## Fix round after 10adb62 — start time and screen-off/on (build pending)

Device test of 10adb62 (2026-12-09, log 12:38–12:45):
warm boot script fast (tools 315 ms, script total 5.6 s,
login-to-listening 6.5 s) but perceived start still ~15 s,
and screen off/on after start restarted the engine,
sometimes crashing into "refusing to start".

Root causes, verified in code:

- Perceived start: guest boot ~4 s + script 5.6 s + host
  model warm-up 14.3 s. Serve-launch→listening 5038 ms;
  the first model list ran provider init at 167% serve
  CPU, and the post-serve and diagnostics bootstraps ran
  inside that window and competed for the same CPU.
- Screen off/on: `KernGlue.stopGuest` cleared `_booted`
  synchronously, then the stop block checked `_booted` to
  choose the clean power-off path — always false, so
  every stop issued `request_stop` and spent the
  process; the next run returned -3. `request_stop` can
  also make `run()` return 0 while the runtime is spent,
  and the run-end classification read that 0 as a clean
  power-off. Boot could also read the previous run's
  teardown state before its classification ran on the
  lifecycle queue. Three failed health probes (serve busy,
  not guest dead) triggered a full guest restart into the
  same spent-process path.
- Jetsam: guest RAM 3264 MiB against serve RSS ~277 MB;
  kills landed 13 s after a successful listening.
- Host TIMING printed total=-1ms guest-boot=-1ms:
  `startServeWithCompletion` cleared the boot marks the
  TIMING line reads.
- Bridge "connection closed" lines were unthrottled.

Fixes:

- Model catalogue cached per server
  (`modelCatalogByServer`) and seeded into the session
  state instantly; the live read refreshes behind it and
  never gates the composer. Post-serve and diagnostics
  bootstraps fire at warm-up completion, never inside
  the first 15 s after listening, no later than 60 s.
  Serve launches through an enabled systemd unit (boot
  script t8) so serve init overlaps guest boot;
  `Restart=on-failure` relaunches a dead serve in-guest.
  Watcher ignores widen to .local/.config/tmp/.npm/.bun.
- Stop keeps `_booted` until the run thread clears it,
  so the clean power-off path is reachable;
  `_stopUsedRequestStop` keeps a request_stop 0 from
  reading as a clean power-off. Boot waits for the
  previous run's classification
  (`_classifiedGeneration`). Foreground and health
  recovery probe the guest console with a computed-nonce
  echo (`OC-ALIVE`, 10 s grace): a live console
  relaunches serve in-guest; only a silent console
  restarts the guest. The -3 path is unreachable from
  the screen-off/on flow.
- Guest RAM capped at 2048 MiB over the budget formula
  (cap logs its decision). Verified against the real
  serve binary under qemu: serve RSS 383–410 MB after
  model-list work (device-native ~277 MB), node ~114 MB;
  serve + tool calls + headless Chromium fit inside
  2 GiB with headroom.
- Host TIMING marks survive the serve launch and fall
  back to the script start; -1 is never emitted.
- Bridge close lines throttle to one per 30 s with a
  suppressed count, like refusals.

Fixture: five consecutive fresh boots green; warm-boot
script TIMING total under 6 s with a measured listening
delta; serve-killed-in-guest boot relaunches serve via
the unit and reaches listening; unit + env file (600)
asserted. t8 pins: boot.sh SHA-256 967491d4… (36,166
bytes), tools.tar.xz SHA-256 7a0514eb… (bundle v3,
unchanged). Release t8 published 2026-12-09.

Device test owed on the fix build: update install over
10adb62; warm boot launch→usable UI ≤8 s with the model
list instant from cache; screen off/on after start
recovers without a guest restart (log shows probe OK or
"Recovery: guest console alive — relaunching serve
in-guest", never -3); TIMING host line has no -1; guest
RAM log shows the 2048 MiB cap; bridge close lines
throttled. Return engine.log either way.

## Repo rename + Android integration (2026-12-09)

User direction: the repo is now **OpenCodeNext**
(`spyboi-dev/OpenCodeNext`, renamed from `opencode-ios`)
because it carries both platforms. Android source lives in
`android/` (Kotlin/Compose Gradle project, structure
untouched, its `.github/` dropped); iOS stays at the repo
root. Sources are separate, not mixed.

- Engine asset moved: `opencode-engine-aarch64.tar.gz`
  (93,211,918 bytes, SHA-256 a30ed786…) republished under
  tag `android-engine-v0.1.0` on OpenCodeNext;
  `android/scripts/fetch-engine.sh` defaults point there.
- Unified workflow (`.github/workflows/build-official-shell.yml`,
  name "Build OpenCodeNext"): `ios` job (xcode-27, all prior
  assertion steps intact), `android` job (ubuntu-latest,
  JDK 17 temurin, platform 37, fetch-engine,
  `:app:assembleRelease`), `release` job needs both and
  publishes tag `opencode-<sha>` with `OpenCode-<sha>.ipa`
  + `OpenCode-<sha>.apk`. Every main push builds and
  releases both platforms.
- Upstream sync (2026-12-09, user direction "every release
  update the code so we are updated"): standing rule in
  AGENTS.md Shipping. The workflow runs an `upstream-sync` job
  before builds (push, dispatch, and weekly Monday 06:00 UTC):
  it compares `UPSTREAM.md` with anomalyco/opencode-mobile dev,
  applies the upstream diff (ios/ to root, android/ to
  android/) with our files protected, verifies with the
  bootstrap check, and commits the sync; conflicts outside our
  files file an "Upstream sync conflict" issue and the release
  proceeds on current code. Scheduled runs build only when the
  sync changed something. Engine pin is checked against
  anomalyco/opencode releases; a newer engine files an issue
  with the bundle-rebuild steps (no CI bundle rebuild). First
  sync 2026-12-09: upstream dev still at the adoption commit
  246428c2, so no shell changes to merge; engine 2.5.0 is
  newer than the 2.3.0 pin, issue #1 filed.
- Release naming changed 2026-12-09 (user direction): version
  names, not SHAs. A `version` job derives the next patch from
  the latest `v*` tag (first release 1.0.0); tag `v<version>`,
  title "OpenCode <version>", assets `OpenCode-<version>.ipa`
  + `OpenCode-<version>.apk`. iOS MARKETING_VERSION and Android
  versionName carry the same version; build numbers use the
  workflow run number.
- iOS pins moved to the new repo name for future builds:
  OCToolsInstall t8 base URL, OCGuestInstall
  rootfs-termx-fix10 base URL, Send Feedback issue URL,
  CI grep updated. Shipped builds keep working through
  GitHub's rename redirect.
- Root README rewritten for OpenCodeNext (anti-slop checker
  clean, 0 banned hits); repo description and topics set
  for both platforms.
- The iOS-only run 48255835450 (b332435) was superseded by
  the unified run at the integration head, which includes
  b332435.

Device test owed: the b332435 list above (iOS), plus
Android: install the APK on an Android 13+ ARM64 device,
first launch extracts the engine and opens a session,
send one message, exercise one browser tool call.

## OpenCodeNext 1.0.0 (2026-12-09)

First unified release. CI run 48260749043 (head 0ed5eab,
includes b332435): ios + android jobs green on attempt 1;
release job 403'd on create (GitHub-side, token showed
Contents: write; same 403 hit the old workflow's run
48255835450). Release v1.0.0 was created manually from the
run's artifacts, then `gh run rerun --failed` (attempt 2)
re-uploaded both assets and edited the release green, so
the CI publish path is proven working. Repo default
workflow permissions set to write; release job also
declares job-level `contents: write`.

Assets: OpenCode-1.0.0.ipa 60,118,648 bytes SHA-256
a5a687ce…; OpenCode-1.0.0.apk 166,089,692 bytes SHA-256
a3655c93…. Release:
https://github.com/spyboi-dev/OpenCodeNext/releases/tag/v1.0.0

Device test owed: iOS list from the b332435 record
(warm launch ≤8 s usable UI, instant cached models,
screen off/on without -3, TIMING no -1, 2048 MiB cap
line, throttled bridge closes, engine.log back).
Android: install on Android 13+ ARM64, first launch
extracts the engine and opens a session, one message,
one browser tool call.

## Android upstream remap + engine 2.5.0 (2026-12-09)

- Android sync source corrected: the real upstream is
  `anomalyco/opencode-android` (dev), not the `android/` tree
  of opencode-mobile. `UPSTREAM.md` and
  `scripts/upstream-sync.sh` now track three sources: iOS
  shell from opencode-mobile, Android shell from
  opencode-android, engine from opencode releases.
- First Android sync: our fork base identified as upstream
  `1ad20d72d` (17 local files differ outside protected
  paths). Upstream moved 29 commits / 565 files since the
  base. The 3-way merge applied cleanly except 2 conflicts,
  both resolved by hand: `OpenCodeApplication.kt` (kept the
  WebView whole-document draw call, took upstream's
  isolated-process and unlock guards) and
  `scripts/generate-themes-android.py` (took upstream's
  header, pointed the default input at this repo's iOS
  tree). Protected files (engine package, AgentBrowser
  bridge, fetch-engine.sh, build.gradle.kts) untouched.
  Synced to `15101d93a`.
- Engine 2.3.0 → 2.5.0, adopted after verification
  (standing authorization: updates auto-adopt once
  verified). Serve smoke against the real 2.5.0 binary
  under qemu: listening with our launch env and
  `service.json` auth; `/api/info`, `/api/model`,
  `/api/session` create + get, `/api/session/:id/form`,
  `/api/fs/list`, `/api/experimental/fs/write` (query path
  + octet-stream, as the app sends it), `/api/event`,
  `/api/experimental/voice/models`, `/api/shell`, `/api/agent`,
  `/api/command`, `/api/config`, `/api/project`,
  `/api/provider`, `/api/skill`, `/api/mcp`, `/api/location`,
  `/api/integration` all 200; `OPENCODE_CONFIG_CONTENT`
  accepted. No route or config incompatibility found.
- iOS: tool bundle v4 (OpenCode 2.5.0, Node 22.23.5,
  socat 1.8.0.3): `tools.tar.xz` 130,014,216 bytes,
  SHA-256 `8a899dc3…`. Boot script t9 (t8 + v4 pins):
  36,166 bytes, SHA-256 `d6e0e1ce…`. Fixture green: five
  consecutive fresh boots, warm-boot 102 ms fixture time,
  socat VSOCK proof on the packed bundle, packed binary
  reports `opencode v2.5.0`. Release `t9` published,
  digests verified. `OCToolsInstall` pins and CI greps
  moved to t9.
- Android: engine archive rebuilt from the 2.5.0 binary
  in the existing layout (glibc libs, patched loader,
  libsigsys_trap, rg, CA bundle unchanged; the old asset
  carried 2.0.20). Qemu smoke: `--version` 2.5.0, serve
  listening on 41298, `/api/info` and `/api/model` 200.
  Published as `android-engine-v2.5.0`
  (`opencode-engine-aarch64.tar.gz`, 135,894,564 bytes,
  SHA-256 `b1a74115…`); `fetch-engine.sh` defaults moved.
- Standing authorization recorded in AGENTS.md Shipping
  and UPSTREAM.md: shell syncs and engine updates proceed
  without approval prompts; only unverifiable updates or
  conflicts file issues. Issue #1 closed by this adoption.

Device test owed: iOS warm launch (engine 2.5.0 line in
the log, TIMING total <6 s), one chat reply, screen
off/on recovery; Android first launch on 2.5.0 engine,
one message, one browser tool call.

## OpenCodeNext 1.0.1 (2026-12-09)

Unified iOS+Android release with engine 2.5.0. CI run
48267179447 (head 3837b58): success on attempt 7 after
repeated ios zero-step cancellations (xcode-27 runner not
acquired); no code failure. Head carries the Android
upstream remap to anomalyco/opencode-android, engine
2.5.0 adoption, iOS bundle v4/t9, Android engine v2.5.0.

Assets: OpenCode-1.0.1.ipa 60,118,679 bytes SHA-256
0df9d399212601f1a6b2a5014d22c9503144543e6c52c9436b9724e78ab0d873;
OpenCode-1.0.1.apk 208,878,344 bytes SHA-256
7ccbf2bd268d90e9a80a71b49c218a2191518c61507b0362a67f449aa70e623b.
Release:
https://github.com/spyboi-dev/OpenCodeNext/releases/tag/v1.0.1

Device test owed: iOS warm launch (engine 2.5.0 in log,
TIMING total <6 s, no -1), one chat reply on Big Pickle
and DeepSeek, screen off/on recovery without -3, 2048 MiB
cap line, return engine.log. Android: install on Android
13+ ARM64, first launch extracts the 2.5.0 engine and
opens a session, one message, one browser tool call.

## OpenCodeNext 1.0.1 signed release (2026-12-10)

Supersedes the 1.0.1 asset record above: the earlier APK
shipped unsigned (release buildType had no signingConfig).
Head 1c5375a adds the stable release keystore from CI
secrets and verifies the signature in CI. Unified run
48381051394: success on attempt 5 after repeated ios
zero-step cancellations (xcode-27 runner not acquired);
no code failure. Engine 2.5.0 on both platforms.

Assets (re-downloaded from the release, digests match):
OpenCode-1.0.1.ipa 60,118,703 bytes SHA-256
80b5a6b0d31a793a95868a29cc93e5d5f315f790c05896d37d44cc58d6157850;
OpenCode-1.0.1.apk 208,894,728 bytes SHA-256
f7aba2458ce0f2ac45cc6fbc2864609bf4471709a39f1c4f5668b178fab9b82b.
APK signature verified locally with apksigner: v2 scheme,
signer CN=OpenCodeNext, OU=Spyboy, O=Spyboy, C=IN,
certificate SHA-256
8be8d3e5feabad89716fe7e2983d412e36ea174e613e3b59451c49be8cc88787.
Release:
https://github.com/spyboi-dev/OpenCodeNext/releases/tag/v1.0.1

Device test owed: iOS warm launch (engine 2.5.0 in log,
TIMING total <6 s, no -1), one chat reply on Big Pickle
and DeepSeek, screen off/on recovery without -3, 2048 MiB
cap line, return engine.log. Android: install the signed
APK on Android 13+ ARM64, first launch extracts the 2.5.0
engine and opens a session, one message, one browser tool
call.

## Android engine exec fix (2026-12-11)

Field failure on some Android devices: "Couldn't connect to
This Device", ConnectException to 127.0.0.1:41298 after 29
attempts; the bundled engine never listened. Root cause:
the engine payload was extracted to filesDir and exec'd
from there; with targetSdk 37, W^X/SELinux denies execve
and PROT_EXEC mmap from app_data_file on stricter
devices/OEMs, so the engine died instantly while other
devices allowed it. ELF PT_LOAD alignment is already
64 KB, so 16 KB-page devices were not the cause.

Fix (commit 7d439ef): the executable payload (engine
binary, glibc loader and libraries, libsigsys_trap, rg)
ships as jniLibs lib*.so files and executes from
nativeLibraryDir (extractNativeLibs, legacy packaging);
versioned SONAMEs the loader searches for are symlinks in
filesDir/engine/lib. Data files (certificates, library
manifest) stay in filesDir, versioned by engine version
so updates re-extract. Startup retries once after
re-extracting data, then falls back to a filesDir copy of
the payload. The connection error report now carries the
engine exit code, launch route, last 40 output lines,
device model, Android version/SDK, and page size.

Verified: qemu-aarch64 smoke of the new layout (read-only
native dir, SONAME symlinks, serve on 41298, /api/info
200, version 2.5.0). CI run 48742652612 builds v1.0.2.

## Engine 2.5.1 (2026-12-11)

Adopted OpenCode engine 2.5.1 (issue #2, user-confirmed).
Upstream 2.5.1 is a patch release: desktop tab-strip and
model-picker fixes plus core bug fixes; no serve CLI,
config, auth, or route changes. Verified against the
pinned binary before shipping: every route the shells
call is present in the 2.5.1 OpenAPI surface, and a live
qemu serve smoke answered /api/info (version 2.5.1),
/api/model, session create, /api/form, /api/fs/list,
/api/experimental/fs/write, and /api/config with 200,
401 without credentials.

iOS: tool bundle v5 (tools.tar.xz 131,389,424 bytes,
SHA-256 7c562f38...) on boot script release t10 (boot.sh
36,166 bytes, SHA-256 d5aa847d...); pins updated in
OCToolsInstall.m and the CI greps. Guest fixture green:
five fresh boots, warm boot 1693 ms, serve-killed
recovery through the unit. Guest commit 8c58180.

Android: engine archive rebuilt with the 2.5.1 binary
(release android-engine-v2.5.1, 136,335,812 bytes,
SHA-256 cd340feb...); fetch-engine.sh pins updated. ELF
PT_LOAD alignment stays 64 KB.

CI run 48776174826 (head 8d34dd7) succeeded on attempt
1 and published v1.0.3: OpenCode-1.0.3.ipa (60,118,679
bytes, SHA-256 40ed7865...) and OpenCode-1.0.3.apk
(183,372,681 bytes, SHA-256 29bbb0a6...). Digests match
the release; the APK signature verifies (v2 scheme) and
its engine manifest reads version 2.5.1; the IPA binary
carries the t10 pins.
