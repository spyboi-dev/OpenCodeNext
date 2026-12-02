#!/usr/bin/env python3
"""Independent host verification for a LOCALLY built OpenCode Kernarium IPA.
Reads the IPA zip directly (no extraction to /tmp, no otool — otool on
this Linux VM cannot parse these Mach-O binaries). Checks the binary
header, load commands, code-signature page hashes, embedded
frameworks, icons, and the marker strings the workflow + the build
require. Exits non-zero on any FAIL.
Usage: verify-local.py <ipa-path> [build-id] [expected-sdk, default 26.5.0]
"""
import hashlib
import plistlib
import re
import struct
import sys
import zipfile

IPA = sys.argv[1]
BUILD_ID = sys.argv[2] if len(sys.argv) > 2 else "dev"
EXPECTED_SDK = sys.argv[3] if len(sys.argv) > 3 else "26.5.0"
fails = []


def check(name, ok, detail=""):
    print(f"{'PASS' if ok else 'FAIL'}  {name}  {detail}")
    if not ok:
        fails.append(name)


z = zipfile.ZipFile(IPA)
names = z.namelist()
app_dir = next(n for n in names if n.startswith("Payload/") and ".app/" in n)
app_dir = app_dir[: app_dir.index(".app/") + 5]
print(f"app dir: {app_dir}")
binary = z.read(app_dir + "OpenCode")
print(f"binary bytes: {len(binary)}")

# --- Mach-O 64-bit header ---
(magic, cputype, _sub, filetype, ncmds, _sizeofcmds, _flags,
 _res) = struct.unpack("<8I", binary[:32])
check("magic 0xfeedfacf", magic == 0xFEEDFACF, f"{magic:#x}")
check("cputype arm64", cputype == 0x0100000C, f"{cputype:#x}")
check("filetype MH_EXECUTE", filetype == 2, f"{filetype}")
print(f"ncmds: {ncmds}")

segments = []
entryoff = None
minos = sdk = None
sig_off = sig_size = None
dylib_names = []
off = 32
for _ in range(ncmds):
    cmd, cmdsize = struct.unpack("<2I", binary[off:off + 8])
    if cmd == 0x19:  # LC_SEGMENT_64
        segname = binary[off + 8:off + 24].rstrip(b"\0").decode()
        segments.append(segname)
    elif cmd == 0x80000028:  # LC_MAIN
        entryoff, _stack = struct.unpack("<2Q", binary[off + 8:off + 24])
    elif cmd == 0x32:  # LC_BUILD_VERSION
        _plat, minos, sdk, _nt = struct.unpack("<4I", binary[off + 8:off + 24])
    elif cmd == 0x1D:  # LC_CODE_SIGNATURE
        sig_off, sig_size = struct.unpack("<2I", binary[off + 8:off + 16])
    elif cmd in (0x0C, 0x18, 0x1F, 0x80000022, 0x80000023):  # dylib loads
        nameoff = struct.unpack("<I", binary[off + 8:off + 12])[0]
        end = binary.index(b"\0", off + nameoff)
        dylib_names.append(binary[off + nameoff:end].decode(errors="replace"))
    off += cmdsize
print(f"segments ({len(segments)}): {segments}")
print(f"dylib load names: {dylib_names}")
check("5 segments", len(segments) == 5, str(len(segments)))
check("LC_MAIN entryoff 0x4000", entryoff == 0x4000, f"{entryoff:#x}" if entryoff is not None else "missing")


def ver(v):
    return f"{v >> 16}.{(v >> 8) & 0xFF}.{v & 0xFF}"


check("MinOS 15.0.0", minos is not None and ver(minos) == "15.0.0",
      ver(minos) if minos is not None else "missing")
check(f"SDK {EXPECTED_SDK}", sdk is not None and ver(sdk) == EXPECTED_SDK,
      ver(sdk) if sdk is not None else "missing")

# --- zero Kernarium load commands ---
fws = ["KRuntime_6_18_4K", "KosmicKrisp", "MesaEGL", "MesaGallium"]
bad = [n for n in dylib_names if any(f in n for f in fws)]
check("zero Kernarium load commands", not bad, str(bad))

# --- code signature: verify every SHA-256 page hash ---
assert sig_off is not None and sig_size is not None, "no LC_CODE_SIGNATURE"
sig = binary[sig_off:sig_off + sig_size]
smagic, slen, count = struct.unpack(">3I", sig[:12])
check("superblob magic", smagic == 0xFADE0CC0, f"{smagic:#x}")
cd_off = None
for i in range(count):
    typ, o = struct.unpack(">2I", sig[12 + i * 8:20 + i * 8])
    if typ == 0:
        cd_off = o
assert cd_off is not None, "no CodeDirectory (slot 0)"
cd = sig[cd_off:]
cmagic, clen, _ver, _flags, hash_off, _ident, n_special, n_code, code_limit = \
    struct.unpack(">9I", cd[:36])
hash_size, hash_type, _plat, page_bits = struct.unpack(">4B", cd[36:40])
check("CodeDirectory magic", cmagic == 0xFADE0C02, f"{cmagic:#x}")
check("hash type SHA-256", hash_type == 2 and hash_size == 32,
      f"type={hash_type} size={hash_size}")
page_size = 1 << page_bits
print(f"code slots: {n_code} special: {n_special} codeLimit: {code_limit} "
      f"pageSize: {page_size}")
ok_pages = 0
for i in range(n_code):
    start = i * page_size
    end = min(start + page_size, code_limit)
    # Hash array: code-slot hashes come first (page i at index i);
    # the special-slot hashes follow them. (The "special first"
    # reading fails 0/130 on this binary; page 0's hash sits at
    # array offset 0, verified directly.)
    want = cd[hash_off + i * hash_size:
              hash_off + (i + 1) * hash_size]
    got = hashlib.sha256(binary[start:end]).digest()
    if got == want:
        ok_pages += 1
check("code signature page hashes", ok_pages == n_code,
      f"{ok_pages}/{n_code}")

# --- embedded frameworks + icons ---
fw_dirs = sorted({n.split("/")[3] for n in names
                  if n.startswith(app_dir + "Frameworks/")
                  and ".framework/" in n})
print(f"embedded frameworks: {fw_dirs}")
for f in fws:
    check(f"framework embedded: {f}", f"{f}.framework" in fw_dirs)
icons = sorted(n.split("/")[-1] for n in names
               if n.startswith(app_dir) and n.endswith(".png"))
print(f"app PNGs: {icons}")
check("AppIcon1024.png present", "AppIcon1024.png" in icons)
check("OpenCodeLogo.png present", "OpenCodeLogo.png" in icons)
check("4+ icon PNGs", len([i for i in icons if i.startswith("AppIcon")]) >= 4,
      str(len([i for i in icons if i.startswith("AppIcon")])))

# --- Info.plist ---
info = plistlib.loads(z.read(app_dir + "Info.plist"))
print(f"bundle: {info.get('CFBundleIdentifier')} "
      f"version {info.get('CFBundleShortVersionString')}")

# --- strings (substring search, like grep -q: a marker is usually
# inside a longer literal, e.g. 'Launch step 1/7: ...') ---
runs = [m.group(0).decode() for m in re.finditer(rb"[ -~]{4,}", binary)]
# NSString literals containing a non-ASCII char (e.g. the em dash)
# are emitted as UTF-16 in __TEXT,__ustring: also pull those runs.
runs += [m.group(0).decode("utf-16-le")
         for m in re.finditer(rb"(?:[\x20-\x7e]\x00){4,}", binary)]
blob = "\n".join(runs)
strings = set(runs)
markers = ["DYLD OK", "BOOT.txt", "Calling UIApplicationMain",
           "AppDelegate +initialize", "AppDelegate -init done",
           "Scene config requested", "Window attached to scene",
           "Window attached to scene (poll)", "App became active",
           "Continue to app", BUILD_ID,
           "68dfee689d778c4628a5b91d4afc274b7b0910dddc41234a20904ef1a1cd434e",
           "70d25c189d42b62ee39e0e2366eff854bb925c17ed4491ee653b15092f045358",
           "opencode-debian-trixie-arm64.ext4.gz.part00",
           "opencode-debian-trixie-arm64.ext4.gz.part04"]
for m in markers:
    check(f"string present: {m[:40]}", m in blob)
for i in range(1, 8):
    check(f"string present: Launch step {i}/7", f"Launch step {i}/7" in blob)
check("no TODO-FILL", "TODO-FILL" not in blob)
check("no BUILD-NOTE", "BUILD-NOTE" not in blob)
# The `systemctl stop opencode-desktop` line is gone: on 977334d
# the shell never got past it (systemctl can block on D-Bus for
# up to 90 s), so X never started. Only the source comment may
# mention it; the binary must not contain the command.
check("no 'systemctl stop opencode-desktop' command", "systemctl stop opencode-desktop" not in blob)
# New behaviour in this build
new_strings = ["Retrying in 60s", "Automatic retry: starting engine",
               "duplicate install ignored",
               "Auto-start: retrying after a failed start",
               "it tries again by itself",
               "Not installed yet",
               "Show terminal",
               # TermX auto-start/update port (2026-11-23)
               "Update available",
               "Image update check",
               "Booting installed image as-is",
               "Auto-start held",
               "the download is damaged",
               "guest image is damaged",
               # Background-session download (2026-11-24)
               "Background URL session",
               "Download part",
               "footprint",
               "not enough free space",
               "Resuming part",
               "MEMORY WARNING during download",
               "Download verified",
               # Extraction crash fix (2026-11-25)
               "Archive already downloaded and verified",
               "Extraction:",
               "Extraction finished",
               "Background time expired during install",
               "Install paused",
               "Install complete",
               # Guest boot -1 fix (2026-11-25)
               "Canonicalized boot paths",
               "Boot paths:",
               "Boot pre-flight:",
               # Server-first bootstrap (2026-11-25)
               "server listening",
               "Server listening",
               "Server probe:",
               "Server probe failed:",
               "Starting server...",
               "Starting terminal...",
               "Server on 4096 confirmed",
               "CLI READY",
               "cli diagnostics",
               "Active VT:",
               "Could not load chats",
               # Chat opens the terminal (2026-11-26): the desktop
               # is gone, the CLI TUI is the in-app UI; tapping a
               # chat opens the Terminal view.
               "Terminal view shown:",
               # Diagnostics via server (2026-11-25): the console
               # drops output once the TUI takes over, so the
               # diagnostics come over HTTP instead. The snapshot
               # names the server and the TUI, not Xorg.
               "DIAG ",
               "UML_GPU_DISPLAY_ACTIVITY_LOG",
               "display-activity.log",
               "Display log (runtime)",
               "cli-diag.txt",
               "Guest diagnostics (via server)",
               "fetchGuestDiagnosticsIfNeeded",
               # Two-phase bootstrap (2026-11-25): the 977334d logs
               # prove the whole 5 KB bootstrap typed at once
               # overflows the tty input buffer while the shell is
               # blocked in the curl loop, so the middle is dropped
               # (the shell never got past `systemctl stop`, the
               # desktop never started, no diagnostics file).
               # Phase 2 goes only after the server probe first
               # succeeds, and the diagnostics are a script
               # refreshed every 10 s.
               "diagnosticsBootstrap",
               "terminalBootstrap",
               "Diagnostics bootstrap started",
               "Terminal launch started",
               "diag-snapshot.sh",
               "diag-loop.sh",
               "Guest diagnostics not available via server yet (attempt ",
               # Server-file delivery of the CLI bootstrap
               # (df597d2 logs: typing the 4.5 KB script dropped
               # bytes even into an idle shell — the diag-snapshot
               # heredoc opener was lost, the fbdev.conf heredoc
               # was mangled, and the ai.opencode line split
               # mid-flag so `gpu` exited 127). The script is
               # written through the server's file API and only
               # the one-line `sh` is typed; console typing is
               # the fallback if the write fails.
               "diag-bootstrap.sh",
               "terminal-bootstrap.sh",
               "experimental/fs/write",
               "Diagnostics bootstrap write failed",
               "Terminal bootstrap write failed",
               "sh /tmp/diag-bootstrap.sh",
               "sh /tmp/terminal-bootstrap.sh",
               # Repeated diagnostics fetching (25bb172 logs: the
               # only fetched block was the first snapshot, taken
               # before the TUI started, and the later snapshots
               # naming the TUI's fate were never read). The fetch
               # now repeats every 10 s and logs a block only
               # when its content changed.
               "lastGuestDiagnosticsText",
               "Guest diagnostics (via server) [fetch ",
               "DIAG loop:",
               "DIAG tui:",
               "DIAG server:",
               "/home/termux/cli-diag.txt",
               # CLI TUI (2026-11-26): the desktop is gone. The
               # TUI runs on tty1 (the framebuffer VT the Terminal
               # view shows), sized from `stty size` on tty1
               # (161x174 on the 1290x2796 framebuffer, fallback
               # if narrow), and adopts the already-running serve
               # through the service registration, same as the
               # desktop did. Phase 1 is typed only after the
               # autologin shell prompt ("termux@termx") is seen
               # on the serial console (ttyS0) — typing it into
               # getty eats it as login attempts (dceea4c).
               "Shell prompt seen on the guest console",
               "Phase 1 sent (shell prompt seen)",
               "no shell prompt on the guest console after 30 s",
               "setsid",
               "getty@tty1",
               # tty1 permission fix (2026-11-26): /dev/tty1 is
               # root-owned and the termux script cannot open it,
               # so the bootstrap makes it writable with sudo
               # chmod 666 before the stty size check and the TUI
               # launch, and exits instead of launching a TUI
               # that cannot work when the chmod fails.
               "tty1 ready (writable for termux)",
               "ERROR cannot make /dev/tty1 writable",
               "chmod 666 /dev/tty1",
               "Terminal size:",
               "CLI ready (from guest console)",
               "ERROR CLI did not start",
               "CLI exited",
               "Terminal ready",
               # Termx-Kernel fork adoption (2026-11-26): the app
               # runs the fork framework (API 46) and starts the
               # general localhost proxy next to the two vsock
               # bridges. The guest bridge is not in the image
               # yet, so the proxy is dormant: it listens, the
               # auto-mirror gives up after a few failed polls
               # with one log line, and nothing crashes or spams.
               "Localhost proxy: listening on 127.0.0.1 for ports",
               "Localhost proxy: stopped",
               "Localhost proxy: guest bridge not answering",
               "Localhost ports",
               "restartLocalhostProxy",
               # Fetch fix (2026-11-25): the e001c27
               # "Failed to fetch" error page is a client
               # fetching its OWN sidecar. A plain serve
               # writes no service registration, so a client
               # spawns its own sidecar on 49374 and the fetch
               # fails. Serve now runs in --service mode with
               # the config pre-written with the Keychain
               # password, so the TUI adopts our already-up
               # server on 4096 instead. The V8 JIT
               # check that 77b9a2f added is removed (2026-11-26):
               # it answered the question (JIT works, see
               # KERNARIUM-BUILD.md) and cost ~2-3 s before
               # serve on every boot.
               # Boot regression fix (2026-11-26): the health
               # timer now starts on the guest's "server
               # listening" marker and probes at once, with a
               # 20 s fallback if the marker never arrives; the
               # health probe has a 5 s timeout (a pre-ready
               # probe hung the full 30 s through the vsock
               # bridge in 77b9a2f, healthy at 41 s).
               "serve --service",
               "opencode/service.json",
               "--hostname 127.0.0.1",
               "Health probe starting (server listening in guest)",
               "Health timer fallback",
               # Persistent overlay (2026-11-26): the overlay is
               # created once in Documents/Engine/guest and reused
               # on every boot instead of being deleted and
               # recreated, so sessions, logins and /root/Projects
               # survive a guest reboot. First boot after the move
               # migrates the old tmp overlay. Settings has a
               # "Reset guest data" action that deletes the overlay
               # file only.
               "Overlay reused (persistent guest data)",
               "Overlay moved from tmp",
               "Overlay created (4 GiB, first boot)",
               "Guest data deleted",
               "Reset guest data",
               "resetGuestDataWithError"]
for m in new_strings:
    check(f"new string present: {m}", m in blob)
# The native t3code-style chat (2026-11-27, user direction: "use
# our opencode cli server and native t3code ui"): Threads taps open
# OCChatViewController, a native UIKit chat built to t3code's
# mobile design (user bubbles, plain assistant text, compact tool
# rows, Thinking rows, inline Approval cards, floating glass
# composer pill with model chip + send/stop button). It talks
# directly to our OpenCode server on 4096 through OCServerClient
# (Basic auth, same 2.3.0 API as before). The t3 server is gone:
# no t3 bootstrap, no install, no 3773, no pairing URL, no
# t3Failed/t3ServerReady state, no "Starting the t3 server" wait.
for m in ["OCChatViewController",
          "How can I help?",
          "APPROVAL NEEDED",
          "Allow once",
          "Always allow",
          "Working",  # footer is "Working…" — the ellipsis splits the UTF-16 run, so check the ASCII head
          "Ask anything",
          "Could not load this chat",
          "tap here to retry",
          "Choose a model"]:
    check(f"new string present: {m}", m in blob)
# The OpenCode Mobile UI adapt (2026-12-01): Porcelain theme,
# Todos sheet, Changes review, model picker, Terminal,
# session menu (Fork/Revert) and the pills above the composer.
# The reference's screens were rebuilt natively; no OpenCode
# Mobile code is in the binary.
for m in ["OCTheme",
          "OCTodosViewController",
          "OCChangesViewController",
          "OCModelPickerViewController",
          "OCTerminalViewController",
          "Review changes",
          "Fork session",
          "Needs you",
          "of %ld completed",
          "No todos yet",
          "No changes yet",
          "Run a command",
          "Revert changes?",
          "Unrevert"]:
    check(f"new string present: {m}", m in blob)
# The Model picker's Agent section is gone (2026-12-01, user
# direction: the real OpenCode app's Model picker has no Agent
# section — models by provider only, selected one checkmarked).
# The picker no longer calls GET /api/agent or POST
# /api/session/:id/agent; the agent stays the server default.
for m in ["/api/agent",
          "/api/session/%@/agent",
          "listAgentsWithCompletion",
          "setAgent:forSession:"]:
    check(f"no picker agent leftover: {m}", m not in blob)
# The Grok glass build (2026-12-01), corrected to real Liquid Glass
# (2026-12-01, user direction: "use glass", Apple Liquid Glass
# docs): the composer pill and the + button's attach menu are
# UIGlassEffect (Liquid Glass, iOS 26+), not a UIVisualEffectView
# blur and not TermX's custom blur. The Model picker is a compact
# glass card above the composer, like the + card (the sheet
# covered the whole screen and read empty while loading); the
# chip shows the model name only, no bolt icon. The send button
# shows the regular up arrow, no waveform/voice state, and there
# is no microphone button. The thread's bottom inset keeps the
# latest row above the composer.
for m in ["OCGlassCardViewController",
          "OCAttachCardViewController",
          "UIGlassEffect",
          "liquidGlassEffectView",
          "Camera",
          "Photo or Video",
          "Project file",
          "Paste",
          "updateChatInsets",
          "UIVisualEffectView",
          "Loading models",
          "/tmp/attachments",
          "sendPrompt:files:toSession:completion:"]:
    check(f"new string present: {m}", m in blob)
for m in ["UIBlurEffect",
          "bolt.fill",
          "waveform"]:
    check(f"no blur/bolt/waveform leftover: {m}", m not in blob)
# Attach needs camera + photo usage descriptions in Info.plist.
check("NSCameraUsageDescription present", bool(info.get('NSCameraUsageDescription')))
check("NSPhotoLibraryUsageDescription present", bool(info.get('NSPhotoLibraryUsageDescription')))
for m in ["OCT3WebViewController",
          "Could not load the t3 UI",
          "t3-pairing-url",
          "127.0.0.1:3773",
          "T3 Code server is ready",
          "T3 pairing URL captured",
          "providerInstances",
          "t3 serve",
          "Starting the t3 server",
          "t3 UI: waiting for pairing URL",
          "t3 UI: pairing URL loaded",
          "t3 UI: t3 failed",
          "t3 UI: timed out waiting for pairing URL",
          "t3Failed",
          "t3FailureMessage",
          "t3ServerReady",
          "t3PairingURLLoaded",
          "t3Bootstrap",
          "deliverT3Bootstrap",
          "T3 BOOTSTRAP DONE"]:
    check(f"no t3 server leftover: {m}", m not in blob)
# The WKWebView shell was rejected on device (it opened the web UI's
# "Connect to a server" pairing screen) and is deleted: its class,
# its load-error string and its session deep link must be gone.
for m in ["OCWebUIViewController",
          "Could not load the mobile UI",
          "/server/%@/session/%@"]:
    check(f"no WebView shell leftover: {m}", m not in blob)
# The old plain serve on 0.0.0.0 is gone: it wrote no service
# registration, so a client would spawn its own sidecar.
check("no plain serve on 0.0.0.0", "serve --port 4096 --hostname 0.0.0.0" not in blob)
# The V8 JIT check is removed from the boot path (2026-11-26):
# it answered the question (JIT works) and cost ~2-3 s before serve.
check("no JIT probe node command", "node --jitless" not in blob)
check("no JIT probe output marker", "JIT probe default:" not in blob)
# The proxy is an adaptation of TermX's, not a copy: no TermX
# identifiers may leak into this binary (wrong defaults key,
# wrong log prefix, wrong queue label).
for m in ["termx.localhostPorts", "TXLocalhostProxy",
          "app.termx.ios.localhost-proxy"]:
    check(f"no TermX proxy leftover: {m}", m not in blob)
# Removed controls must be gone as button titles
check("no 'Stop engine' string", "Stop engine" not in blob)
# Slop removal (2026-11-25): the removed UI strings must be gone
for m in ["JITless", "LinuxRunner", "inbuilt",
          "Real OpenCode 2.3.0, inside this app",
          "Guest image not installed yet",
          "Downloading guest image part",
          "Guest core linked",
          "Debian 13 guest",
          "The engine cannot start in this build",
          "Not ready in this build",
          "inside the guest",
          "guest workspace",
          "Guest ready",
          "Verifying the image",
          "Booting guest",
          # 1bf4c3a Settings card restyle, reverted 2026-11-25: Settings
          # must match the Integrations page (plain inset grouped
          # table), no glyph tiles, no header card.
          "Server connection, agent, providers and app info.",
          "server.rack",
          "plug"]:
    check(f"slop gone: {m}", m not in blob)
# Non-ASCII UI strings live in the binary as UTF-16LE (the blob runs
# break at the ellipsis), so check the raw bytes directly.
for m in ["Extracting…", "Verifying…", "Starting…"]:
    check(f"utf16 string present: {m}", m.encode("utf-16-le") in binary)
check("slop gone: Extracting the image…",
      "Extracting the image…".encode("utf-16-le") not in binary)
# Location prompts (Info.plist, not the binary): no implementation names
usage = (info.get('NSLocationWhenInUseUsageDescription') or '') + \
        (info.get('NSLocationAlwaysAndWhenInUseUsageDescription') or '')
check("no 'Linux engine' in location prompts", "Linux engine" not in usage)
print(f"'Start engine' present: {'Start engine' in blob} "
      f"(expected absent; stateDescription uses other wording)")

# Source checks (this script lives in the repo root): the Model
# picker rows carry no letter-avatar circle and the picker is a
# compact glass card (preferredContentSize sizing, a loading
# state, no navigation sheet, no provider heading, no scroll
# line); the composer chip carries no bolt icon; the send
# button shows the up arrow with no waveform state and there is
# no microphone button; the +, model chip, and send controls are
# Liquid Glass surfaces, not solid fills; both glass cards
# anchor to the composer instead of a precomputed offset; the
# working indicator is the pulsing app mark, not a spinner; the
# glass surfaces use UIGlassEffect.
import os
_root = os.path.dirname(os.path.abspath(__file__))


def _src(name):
    with open(os.path.join(_root, name)) as _f:
        return _f.read()


_picker_src = _src("src/OCModelPickerViewController.m")
_chat_src = _src("src/OCChatViewController.m")
_card_src = _src("src/OCGlassCardViewController.m")
_theme_src = _src("src/OCTheme.m")
_client_src = _src("src/OCServerClient.m")
check("picker: no avatar circle", "iconCircle" not in _picker_src)
check("picker: card sizing", "preferredContentSize" in _picker_src)
check("picker: loading state", "Loading models" in _picker_src)
check("picker: no nav sheet", "navigationItem" not in _picker_src)
check("chat: no bolt icon", "bolt.fill" not in _chat_src)
check("chat: no waveform icon", "waveform" not in _chat_src)
check("chat: send shows arrow.up", "arrow.up" in _chat_src)
check("chat: no mic button", "micButton" not in _chat_src and '"mic"' not in _chat_src)
check("chat: glass attach button", "attachContainer = [self wrapButtonInGlassContainer:self.attachButton" in _chat_src)
check("chat: glass model chip", "modelChipContainer = [self wrapButtonInGlassContainer:self.modelChipButton" in _chat_src)
check("chat: glass send button", "sendContainer = [self wrapButtonInGlassContainer:self.sendButton" in _chat_src)
check("chat: glass behind button, not in it", "addGlassBackgroundToButton" not in _chat_src
      and "sendSubviewToBack:glass" not in _chat_src
      and "[container addSubview:glass]" in _chat_src
      and "[container addSubview:button]" in _chat_src)
check("chat: short model chip label", "shortModelLabel" in _chat_src and "currentModelName" in _chat_src)
check("chat: chip strips variant words", all(f'@"{word}"' in _chat_src for word in
      ("free", "alpha", "flash", "beta", "preview", "super", "vl", "instruct", "chat", "turbo", "mini", "pro"))
      and "while (words.count > 1)" in _chat_src
      and 'hasSuffix:@" free"' not in _chat_src)
check("chat: top bar hamburger back button", "line.3.horizontal" in _chat_src
      and "hidesBackButton = YES" in _chat_src
      and "popViewControllerAnimated:YES" in _chat_src)
check("chat: top bar 3-dot glass circle, no pill, no call", '@"ellipsis"' in _chat_src
      and "ellipsis.circle" not in _chat_src
      and "showsMenuAsPrimaryAction = YES" in _chat_src
      and "glassCircleButtonWithSymbolName" in _chat_src
      and "hidesSharedBackground" in _chat_src
      and 'systemImageNamed:@"phone' not in _chat_src)
check("chat: top bar icons above glass with tint", "[container addSubview:iconView]" in _chat_src
      and "[container bringSubviewToFront:button]" in _chat_src
      and "iconView.tintColor = [OCTheme textStrong]" in _chat_src
      and "UIImageRenderingModeAlwaysTemplate" in _chat_src
      and _chat_src.find("[container addSubview:glass]") < _chat_src.find("[container addSubview:iconView]"))
check("chat: wrapped buttons use constraints", _chat_src.count("button.translatesAutoresizingMaskIntoConstraints = NO") >= 3)
check("chat: glass pills", "wrapButtonInGlassContainer:self.needsYouPill" in _chat_src
      and "needsYouPillContainer.hidden" in _chat_src)
check("picker: passes display name", "selectionChanged(modelID, providerID," in _picker_src)
check("chat: no solid button fill", "attachButton.backgroundColor = [OCTheme buttonPrimary]" not in _chat_src
      and "sendButton.backgroundColor = [OCTheme buttonPrimary]" not in _chat_src)
check("chat: chip pill insets", "contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12)" in _chat_src)
check("chat: glass composer", "liquidGlassEffectView" in _chat_src)
check("chat: no blur", "UIBlurEffect" not in _chat_src)
check("chat: picker as card", "initWithContentViewController:picker" in _chat_src)
check("chat: cards anchor to composer", _chat_src.count("anchorView:self.composerPill") == 2
      and "bottomOffset" not in _chat_src)
check("card: glass, not blur", "liquidGlassEffectView" in _card_src and "UIBlurEffect" not in _card_src)
check("card: dynamic anchor conversion", "convertRect:self.anchorView.bounds fromView:self.anchorView" in _card_src
      and "bottomOffset" not in _card_src)
check("card: keyboard relayout", "UIKeyboardWillChangeFrameNotification" in _card_src)
check("card: frame held through transition", "transitionInFlight" in _card_src
      and "finalFrameForViewController" in _card_src)
check("card: animated relayout on size change", "relayoutCardAnimated" in _card_src)
check("picker: no scroll line", "showsVerticalScrollIndicator = NO" in _picker_src)
check("picker: no provider heading", "uppercaseString" not in _picker_src
      and "heightForHeaderInSection" in _picker_src)
check("chat: working mark indicator", "ocMarkBreathe" in _chat_src and "pulsingDotsViewWithDotSize" in _chat_src)
check("chat: no asterisk spinner", "UIActivityIndicatorView" not in _chat_src)
check("chat: tool titles from part data", "friendlyTitleForTool" in _chat_src and "detailFromToolInput" in _chat_src)
check("chat: running shell output streams", 'metadata[@"output"]' in _chat_src and "tailLinesOfText" in _chat_src)
check("chat: thinking rows show state", "Thought for" in _chat_src and '"streaming"' in _chat_src)
check("chat: question forms render", "formItemsFromForms" in _chat_src and "configureFormCell" in _chat_src)
check("client: form endpoints", "fetchFormsForSession" in _client_src and "/form/" in _client_src and "replyForm" in _client_src)
# Silent no-reply fix (2026-12-02): a provider failure used to
# render as blank space. Assistant/idle/compaction errors now
# render as error rows with the server's message, Working
# follows the polled busy clock until a terminal idle plus a
# final fetch, a contentless turn gets a No reply row with
# Retry, and the prompt lifecycle is logged to the engine log.
_engine_src = _src("src/OCEngine.m")
check("chat: assistant errors render", "errorTextFromErrorValue" in _chat_src
      and "errorItemWithText" in _chat_src and "configureErrorCell" in _chat_src
      and '@"error"' in _chat_src)
check("chat: session error events handled", "session.execution.failed" in _chat_src
      and "session.step.failed" in _chat_src and "session.retry.scheduled" in _chat_src
      and '"session.error"' in _chat_src and "bannerErrorText" in _chat_src)
check("chat: working follows server busy state", "pollSessionStatus" in _chat_src
      and "sawBusyForTurn" in _chat_src and "finishTurnWithReason" in _chat_src
      and "turnStartedAtMs" in _chat_src and "waiting for execution start" in _chat_src)
check("chat: no-reply row with retry", "No reply from the model" in _chat_src
      and "retryLastPrompt" in _chat_src and '@"noreply"' in _chat_src
      and "appendTurnOutcomeItemIfNeeded" in _chat_src)
check("chat: prompt lifecycle logged", "prompt sent session=" in _chat_src
      and "prompt accepted http=" in _chat_src and "poll stopped reason=" in _chat_src
      and "session busy busy=" in _chat_src and "turn ended reason=" in _chat_src
      and "appendEngineLogSync" in _chat_src)
check("client: prompt status surfaced", "statusCompletion" in _client_src)
check("engine: serve log tail in diagnostics", "tail -30 /tmp/opencode-serve.log" in _engine_src
      and "DIAG serve log tail:" in _engine_src and "fetchGuestDiagnosticsNow" in _engine_src)
check("chat: premium type scale", "scaledFontOfSize:17" in _chat_src and "scaledFontOfSize" in _theme_src)
check("chat: press feedback", "addPressFeedbackToButton" in _chat_src and "OCHitButton" in _chat_src)
check("card: origin-aware transition", "anchorPoint" in _card_src)
check("theme: glass helper", "UIGlassEffect" in _theme_src)
# Flexible card sizing (2026-12-02, user direction "make it
# flexible"): no fixed width fraction or height. The card takes
# its width from the content's measured preferred width, capped
# by the side margins, and its height from the content, capped
# at 60% of the screen. The attach card is a stack of rows (the
# plain table's section padding created the blank gap and
# pushed the last row out), sized from its labels and row
# count. The Model card measures its longest name and uses
# compact 44 pt rows.
_attach_src = _src("src/OCAttachCardViewController.m")
check("card: width from content, capped by margins", "contentSize.width" in _card_src
      and ".preferredContentSize" in _card_src
      and "OCGlassCardSideMargin" in _card_src
      and "widthFraction" not in _card_src
      and "widthFraction" not in _chat_src)
check("card: height from content, capped", "contentSize.height" in _card_src
      and "OCGlassCardMaxHeightFraction" in _card_src)
check("attach: stack rows, no table sections", "UIStackView" in _attach_src
      and "UITableView" not in _attach_src
      and "heightForHeaderInSection" not in _attach_src)
check("attach: compact hug-content sizing", "OCAttachRowHeight = 52" in _attach_src
      and "4 * OCAttachRowHeight" in _attach_src
      and "OCAttachDividerHeight = 11" in _attach_src
      and "sizeWithAttributes" in _attach_src)
check("picker: compact flexible sizing", "OCModelPickerRowHeight = 44" in _picker_src
      and "* OCModelPickerRowHeight + 24" in _picker_src
      and "sizeWithAttributes" in _picker_src
      and "OCModelPickerMaxWidthFraction = 0.78" in _picker_src)
# Speed fix (2026-12-02, device test of 890ae96: "chat not
# deleting new chat taking too much time and also module
# loading too much time" + "u need to make the server
# faster"): cache-first Threads/Model picker, optimistic
# delete with retry, instant new chat with queued prompt,
# request coalescing/backoff, prompt POST reconciliation,
# lazy TUI, warm-up, verified server tuning, guest PERF
# probes, bridge tuning, dynamic vCPUs, Net: timing logs,
# and a build marker that stamps the code commit.
_sessions_src = _src("src/OCSessionsViewController.m")
_desktop_src = _src("src/OCDesktopViewController.m")
_bridge_src = _src("src/OCVsockBridge.m")
_glue_src = _src("src/KernGlue.m")
_build_local = _src("build-local-kernarium.sh")
check("client: disk cache sessions/models", "cachedSessions" in _client_src
      and "cachedModels" in _client_src and "sessions.json" in _client_src
      and "models.json" in _client_src and "cache hit" in _client_src
      and "cache miss" in _client_src)
check("client: GET coalescing", "OCInFlightRequest" in _client_src
      and "coalesceKeyForRequest" in _client_src and "coalesced" in _client_src)
check("client: 60s timeouts for list/create/delete/models",
      _client_src.count("timeout:60") >= 3 and "req.timeoutInterval = 60" in _client_src)
check("client: prompt 90s timeout", "req.timeoutInterval = 90" in _client_src)
check("client: Net timing logs", "session-list" in _client_src
      and "session-create" in _client_src and "session-delete attempt=" in _client_src
      and "model-list" in _client_src and "prompt-post" in _client_src
      and "http=%ld ms=%lld" in _client_src)
check("client: diagnostics deferral state", "diagnosticsShouldDefer" in _client_src
      and "setTurnActive" in _client_src and "hasInteractiveRequestInFlight" in _client_src)
check("client: delete endpoint + 404 handling", "DELETE" in _client_src
      and "status == 404" in _client_src and "removeCachedSessionWithID" in _client_src)
check("threads: cache renders first", "cachedSessions" in _sessions_src
      and "sessionsFetchInFlight" in _sessions_src and "scheduleSessionsRetry" in _sessions_src)
check("threads: refresh keeps rows on failure", "Could not refresh chats" in _sessions_src
      and "self.sessions = @[]" not in _sessions_src)
check("threads: optimistic delete with retry", "pendingDeleteIDs" in _sessions_src
      and "deleteSession:session originalIndex" in _sessions_src
      and "Deleting chat" in _sessions_src and "attempt < 4" in _sessions_src
      and "status == 404" in _sessions_src)
check("threads: instant new chat placeholder", "pendingCreate" in _sessions_src
      and "Starting a new chat" not in _sessions_src
      and "createSessionWithTitle" not in _sessions_src)
check("picker: cache renders first", "cachedModels" in _picker_src
      and "applyModels" in _picker_src and "reloadInFlight" in _picker_src
      and "preferredSizeForScreenWidth" in _picker_src)
check("picker: pending-session pick is local", "!self.sessionID.length" in _picker_src)
check("chat: pending session creation", "startSessionCreationIfNeeded" in _chat_src
      and "sessionCreationPending" in _chat_src and "session created id=" in _chat_src)
check("chat: queued prompt", "queuedPromptText" in _chat_src
      and "prompt queued (session creating)" in _chat_src
      and "flushQueuedPrompt" in _chat_src and "queued:prompt" in _chat_src)
check("chat: desired model applied after create", "desiredModelPending" in _chat_src
      and "applyDesiredModelThenFlushQueue" in _chat_src)
check("chat: fetch guards + poll backoff", "messagesFetchInFlight" in _chat_src
      and "statusFetchInFlight" in _chat_src and "permissionsFetchInFlight" in _chat_src
      and "formsFetchInFlight" in _chat_src and "pillsFetchInFlight" in _chat_src
      and "notePollFailure" in _chat_src and "poll backoff interval=" in _chat_src
      and "scheduleEventReload" in _chat_src)
check("chat: prompt timeout reconciled", "prompt transport uncertain" in _chat_src
      and "reconcilePromptTransportWithText" in _chat_src
      and "prompt reconciled as accepted" in _chat_src
      and "prompt not admitted after reconciliation" in _chat_src
      and "prompt-http-error" not in _chat_src)
check("chat: no duplicate first load", _chat_src.count("[self reloadMessages];") >= 1
      and "initialLoadDone" in _chat_src)
check("engine: warm-up before diagnostics", "runWarmUpIfNeeded" in _engine_src
      and "Warm-up: start" in _engine_src and "Warm-up: done ms=" in _engine_src
      and _engine_src.find("- (void)runWarmUpIfNeeded {") < _engine_src.find("- (void)deliverDiagnosticsBootstrap {")
      and "deliverCliBootstrapIfNeeded" in _engine_src.split("- (void)runWarmUpIfNeeded {")[1].split("- (void)deliverDiagnosticsBootstrap {")[0])
check("engine: lazy TUI split", "diagnosticsBootstrap" in _engine_src
      and "terminalBootstrap" in _engine_src and "startTerminalIfNeeded" in _engine_src
      and "terminalReady" in _engine_src and "- (NSString *)cliBootstrap" not in _engine_src
      and "/tmp/cli-bootstrap.sh" not in _engine_src)
check("engine: diagnostics deferred + slowed", "diagnosticsShouldDefer" in _engine_src
      and "Guest diagnostics deferred" in _engine_src and "sleep 30" in _engine_src
      and "background:YES" in _engine_src)
check("engine: verified server tuning", "OPENCODE_DISABLE_AUTOUPDATE=1" in _engine_src
      and "OPENCODE_DISABLE_MODELS_FETCH=1" in _engine_src
      and "OPENCODE_CONFIG_CONTENT" in _engine_src
      and '\\"formatter\\":false' in _engine_src and '\\"lsp\\":false' in _engine_src
      and '\\"share\\":\\"disabled\\"' in _engine_src and '\\"warming\\":false' in _engine_src
      and "snapshots" not in _engine_src.split("OPENCODE_CONFIG_CONTENT")[1].split("\n")[0])
check("engine: guest PERF probes", "PERF guest /api/$ep" in _engine_src
      and "time_total" in _engine_src and "DIAG perf" not in _engine_src
      and "grep 'PERF guest'" in _engine_src)
check("engine: tuned socat with fallback", "backlog=64" in _engine_src
      and "nodelay,sndbuf=262144,rcvbuf=262144" in _engine_src
      and "WARN tuned vsock proxy failed" in _engine_src)
check("desktop: lazy TUI starting state", "startTerminalIfNeeded" in _desktop_src
      and "Starting terminal" in _desktop_src and "terminalReady" in _desktop_src)
check("bridge: TCP_NODELAY + buffers + 64K pump", "TCP_NODELAY" in _bridge_src
      and "262144" in _bridge_src and "buffer[65536]" in _bridge_src
      and "listen(fd, 64)" in _bridge_src)
check("glue: dynamic vCPUs 2..4", "OCGuestCPUCount" in _glue_src
      and "processorCount" in _glue_src and "Guest resources:" in _glue_src
      and "kGuestCPUs = 2" not in _glue_src)
check("build marker stamps code commit", "OC_BUILD_ID" in _build_local
      and "OC_ALLOW_DIRTY" in _build_local and "commit the code first" in _build_local)
for m in ["Net: ", "cache hit", "cache miss", "cache write", "session-list",
          "session-delete attempt=", "prompt-post", "Warm-up: done ms=",
          "PERF guest", "OPENCODE_DISABLE_MODELS_FETCH",
          "prompt queued (session creating)", "session created id=",
          "Starting terminal", "Deleting chat", "Guest resources:",
          "Terminal start requested (lazy TUI)", "prompt reconciled as accepted"]:
    check(f"speed string present: {m}", m in blob)

print()
print("RESULT:", "ALL PASS" if not fails else f"FAILURES: {fails}")
sys.exit(1 if fails else 0)
