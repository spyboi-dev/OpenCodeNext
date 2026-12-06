// OCKernGlue - minimal ObjC boot glue for the embedded engine
// runtime (KRuntime_6_18_4K), replacing CoreGlue.
//
// This file is compiled into the app by every build on this branch,
// but the runtime itself is loaded at run time with dlopen, on the
// FIRST Start — never at app launch (a framework whose static
// initializers die under LiveContainer would otherwise kill the
// launch before any screen appears). The framework only exists in
// the Mac-built IPA (build-kernarium.sh), never on this Linux VM.
// When the framework is absent the glue reports that honestly and
// OCEngine.guestCoreLinked stays NO.
//
// What it does, with no Swift and no Kernarium UI:
//
//   1. Loads exactly one runtime framework and resolves only
//      kernarium_runtime_get_api_v28() (public C API v46).
//   2. Boots the Debian guest the way TermX does: plan_gpu_budget(),
//      set_console_output_callback(), fill kernarium_runtime_boot
//      (rootfs + persistent 4 GiB overlay, use_jit = 0), then run() on a
//      background thread (it blocks until the guest stops). The
//      guest is "up" when the console shows `login: `; there is no
//      other boot-completed signal. A hidden full-screen MTKView is
//      mandatory (run() refuses a null view); AppDelegate puts it
//      behind the tab bar, never shown.
//   3. Starts the host half of the vsock bridge (OCVsockBridge)
//      before boot: 127.0.0.1:4096 -> guest vsock 4096 (the OpenCode
//      server) and 127.0.0.1:8000 -> guest vsock 8000 (app.py), plus
//      the general localhost proxy (OCLocalhostProxy) for any other
//      guest localhost port. The proxy is dormant until the guest
//      image carries tx-vsock-bridge.
//   4. Provides the guest executor OCEngine expects, redefined for a
//      runtime that has no executor: the block types a command at the
//      autologin shell over the serial console and acks once it was
//      sent. The ack is NOT an exit code and NOT a spawn
//      acknowledgement: there is no per-command exit code over the
//      console, and OCEngine.startServe does not depend on it — it
//      waits for the guest's own `server listening` line instead.
//   5. Feeds every console line to OCEngine (PROGRESS / ERROR /
//      `server listening` parsing lives there). The server password
//      is never left in that transcript: the bootstrap types it with
//      echo off, and the glue redacts it from console output as well.
//
// Deliberately NOT carried over: the LinuxRunner fakefs root, the
// .deb first-launch setup, the exchange bind mount (no shared folder
// exists in the public Kernarium API), and any guest executor with
// exit codes. Guest writes persist across reboots: the overlay is
// created once and reused (the boot formats it only on first use);
// Settings has a "Reset guest data" action that deletes the overlay
// file only, for a corrupt disk.
// SPDX-License-Identifier: GPL-2.0-or-later
#import <Foundation/Foundation.h>
#import <MetalKit/MetalKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCKernGlue : NSObject

+ (instancetype)shared;

// YES once the runtime framework loaded and the API getter resolved.
@property (nonatomic, readonly) BOOL runtimeLoaded;

// YES once the guest reached the `login: ` prompt. NO before boot,
// and NO again after a stop or a failed run.
@property (nonatomic, readonly) BOOL booted;

// The guest framebuffer view run() needs. Created lazily, full
// screen; AppDelegate inserts it behind the tab bar. Never shown.
@property (nonatomic, readonly, nullable) MTKView *guestView;

// Load the runtime framework on demand (first Start) and install
// the guest executor once it is up. Returns YES when the runtime is
// loaded (or was already). A failed load logs the exact reason and
// returns NO. Never call at app launch: that is what this exists
// to avoid.
- (BOOL)ensureRuntimeLoaded;

// Registers the guest executor on [OCEngine shared], which makes
// OCEngine.guestCoreLinked become YES. Called by
// ensureRuntimeLoaded on the first Start, not at app launch.
// No-op (with a log line) when the runtime framework did not load.
- (void)installGuestExecutor;

// Boots the guest. Safe to call again: a second call while booting
// queues its completion behind the first, and a call after boot
// completes immediately with YES. Runs off the main thread;
// completion is always called on the main queue.
- (void)bootWithCompletion:(void (^)(BOOL ok, NSError * _Nullable error))completion;

// Types text at the guest console (autologin shell). A trailing
// newline is added when missing. Sent in small chunks so a long
// bootstrap cannot overflow the tty input buffer. No-op when the
// guest is not running.
- (void)sendConsoleText:(NSString *)text;

// The exact string to redact from console output before it is
// logged or parsed (the server password while the bootstrap types
// it). Set by OCEngine before sending the bootstrap.
@property (nonatomic, copy, nullable) NSString *consoleRedactString;

// Stops the guest: request_stop, then waits (bounded, logged) for
// the run() thread to actually return before the guest counts as
// stopped and bootable again. A host stop returns an error from
// run(), not 0: that is treated as a clean stop, not a failure.
// Every lifecycle call (boot, quiesce, resume, stop) is serialized
// on one queue, so a boot requested during a stop queues behind the
// stop's completion and run() is never called while a previous run
// thread is alive. A boot whose run() fails with a runtime error
// (-1..-4) before the login prompt retries once after full
// teardown; a second failure reports the error.
- (void)stopGuest;

// Background/foreground lifecycle (the restart-after-background
// fix). On background: with Running in Background keep-alive
// active the guest keeps running (GPU requests hold only);
// otherwise the guest quiesces via quiesce_resident and the
// quiesced flag is set only when the settle report confirms the
// guest suspended. On foreground: a quiesced guest resumes first
// (verified by console activity), the GPU hold releases, and the
// completion runs on the main queue so the caller can re-probe
// the server and rebind bridges if the probe fails.
- (void)guestEnterBackground:(BOOL)keepAliveActive;
- (void)guestEnterForeground:(void (^)(BOOL guestRunning))completion;

// Stop and restart the vsock bridges (4096/8000) and the localhost
// proxy: sockets can die across an iOS suspension even when the
// process lived. Completion runs on the main queue.
- (void)rebindBridges:(void (^)(void))completion;

// YES while a run() thread is alive.
@property (nonatomic, readonly) BOOL guestRunning;

// YES when the guest shows signs of life: console output or
// display activity within the last three minutes.
@property (nonatomic, readonly) BOOL guestShowsActivity;

// Push a host file to a guest TCP listener through
// tx-vsock-bridge (vsock 5999 -> guest 127.0.0.1:port).
// This is how boot.sh and the tool bundle reach the guest:
// the app downloads them itself, and the guest's receiver
// (a perl one-liner phase 1 starts, or the boot script's
// bundle receiver) accepts one stream and writes it to
// disk. The guest cannot pull from the host instead:
// SLiRP host isolation refuses host addresses, and the
// runtime API has no guest-initiated vsock listen.
// Delivery is verified end to end: the receiver accepts
// in a loop, hash-checks each received file, and replies
// OK (verified) or BAD (retry) on the same stream; the
// host retries until OK, bounded by attempts and a total
// deadline. A stream that merely closes proves nothing —
// the 1c345aa push could write into a refused bridge
// stream, report success, and leave the guest waiting.
// progress (sent, total, attempt) runs on a background
// queue, completion on the main queue.
- (void)pushFileAtPath:(NSString *)path
     toGuestTCPPort:(uint16_t)port
           progress:(void (^ _Nullable)(long long sent, long long total, long attempt))progress
         completion:(void (^ _Nullable)(BOOL ok, NSString * _Nullable error))completion;

// Restart the localhost proxy with the current configured ports
// (after the user edits them in Settings). No-op when the guest is
// not running.
- (void)restartLocalhostProxy;

// Localhost proxy status for Settings: whether it is listening, and
// the ports the guest is currently listening on (auto-mirror).
- (BOOL)localhostProxyRunning;
- (NSArray<NSNumber *> *)localhostAutoPorts;

// Best-effort guest storage settle (runtime sync()): asks the guest
// to write its filesystems back and flushes the host files. The
// completion says whether the guest confirmed. This settles the
// overlay file; the overlay is persistent now, so settled writes
// survive the next boot.
// Delete the overlay file only (the guest's saved data: sessions,
// logins, /root/Projects). The rootfs and session.json are never
// touched. The caller stops the engine first; safe while the guest
// is shutting down. The next boot creates a fresh overlay.
- (BOOL)resetGuestDataWithError:(NSString * _Nullable * _Nullable)error;
- (void)syncGuestWithCompletion:(void (^)(BOOL confirmed))completion;

// Hold (background) / release (foreground) the guest's GPU requests.
- (void)setGpuHold:(BOOL)held;

// Guest input, for the terminal: the guest display is a
// touchscreen (slots 0..<10, coordinates 0..32767 on both axes) plus
// a keyboard. No-ops when the guest is not running.
- (void)sendTouchSlot:(uint32_t)slot x:(uint32_t)x y:(uint32_t)y pressed:(BOOL)pressed;
- (void)sendKeyCode:(uint16_t)code pressed:(BOOL)pressed;
- (void)sendKeyboardUsage:(uint32_t)usage pressed:(BOOL)pressed;

// Park the guest framebuffer view behind the app's window (where it
// lives while the terminal is not on screen). The terminal screen
// moves it into its own view while visible and parks it again on
// leaving, so run() always has the same view.
- (void)parkGuestView;

// Host directories the guest uses.
- (NSString *)guestDirectory; // Documents/Engine/guest
- (NSString *)guestImagePath; // Documents/Engine/guest/opencode-debian-trixie-arm64.ext4

@end

NS_ASSUME_NONNULL_END
