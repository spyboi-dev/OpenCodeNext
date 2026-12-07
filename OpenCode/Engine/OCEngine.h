// OCEngine - the in-app engine host.
//
// ONE app, real OpenCode inside it. On launch the engine boots,
// starts the OpenCode server on 127.0.0.1:4096 (password in the
// Keychain, Basic auth user `opencode`), and shows the OpenCode
// CLI terminal. The chat UI is a native t3code-style chat (see
// OCChatViewController) that talks directly to that same OpenCode
// server on 4096: no t3 server, no pairing, no extra download.
// The desktop was removed
// 2026-11-26 (the CLI is lite): the terminal is the in-app UI.
//
// Engine interface: the engine provides an executor (a block
// that types a command at the system console; see KernGlue).
// The executor is registered on the first Start: the engine
// framework is loaded there, never at app launch, so a framework
// that dies while loading cannot kill the launch. In a build
// where the engine framework did not load, the engine reports
// that state and never pretends to be running. Everything else
// in this class works today: first-launch download (SHA-256
// verified), password handling, health checks and auto-restart.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, OCEngineState) {
    OCEngineStateNotInstalled, // first launch setup not done
    OCEngineStateInstalling,   // downloading/verifying the image
    OCEngineStateInstalled,    // image ready, not started
    OCEngineStateStarting,     // booting / server launching
    OCEngineStateRunning,      // server answering on 4096 (terminal view available as a tab)
    OCEngineStateStopped,      // stopped (app killed, iOS suspend)
    OCEngineStateCorePending,  // engine not linked in this build
    OCEngineStateError
};

typedef void (^OCGuestExecutor)(NSString *command, NSString *workingDirectory,
                                void (^completion)(NSString * _Nullable output, NSInteger exitCode));

@interface OCEngine : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly) OCEngineState state;
@property (nonatomic, readonly) NSString *stateDescription;
// Why the last install or boot failed, in the failure site's own
// words (free space with numbers, the part that couldn't
// download, the swap that rolled back). The startup window shows
// this instead of a generic "Engine error"; nil when nothing
// has failed. lastFailureWasInstall distinguishes an install
// failure (Try Again resumes the install) from a boot failure.
@property (nonatomic, readonly, nullable) NSString *lastFailureReason;
@property (nonatomic, readonly) BOOL lastFailureWasInstall;
// YES when the failure was delivering the tools (the host
// download of boot.sh / tools.tar.xz, or the guest never
// receiving them): the startup window titles it "Couldn't
// download the tools" and Try Again re-enters delivery.
@property (nonatomic, readonly) BOOL lastFailureWasTools;
// Which stage produced the failure on screen. The startup
// headline names this stage ("Couldn't download the
// tools" only for a download failure; a bridge failure
// headlines the server connection), so headline and
// detail always agree (2026-12-08: a socat failure
// headlined as a download failure).
typedef NS_ENUM(NSInteger, OCFailureStage) {
    OCFailureStageNone = 0,
    OCFailureStageInstall,
    OCFailureStageDownload,
    OCFailureStageTools,
    OCFailureStageBridge,
    OCFailureStageServer,
    OCFailureStageEngine,
};
@property (nonatomic, readonly) OCFailureStage lastFailureStage;
// Real byte counts while the tools download host-side;
// zero outside that stage. The startup window shows them
// as MB progress beside the stage text.
@property (nonatomic, readonly) long long toolsDownloadBytesReceived;
@property (nonatomic, readonly) long long toolsDownloadBytesTotal;
@property (nonatomic, readonly) BOOL guestCoreLinked; // NO when the engine framework did not load
// The engine has not been loaded yet, so the executor is not
// installed — but it CAN load on the first Start (see
// ensureRuntimeLoaded in KernGlue). NO in builds without the
// engine, where Start can never work.
@property (nonatomic, readonly) BOOL guestCoreLoadable;
// YES when a Start can be attempted: the engine is linked, or it
// can still be loaded on demand (not loaded yet).
@property (nonatomic, readonly) BOOL engineCanStart;
@property (nonatomic, copy, nullable) OCGuestExecutor guestExecutor; // set by the linked core
@property (nonatomic, copy, nullable) void (^stateDidChange)(OCEngineState state);
// Multicast state observers. stateDidChange above is a single
// callback, so whichever screen loaded last used to steal it and the
// other screen's engine row went stale. Observers all get every
// change; -addStateChangeObserver returns a token to pass to
// -removeStateChangeObserver (do it in dealloc). The legacy
// stateDidChange block, if set, is still called as well.
- (id)addStateChangeObserver:(void (^)(OCEngineState state))observer;
- (void)removeStateChangeObserver:(nullable id)token;
// Start the engine automatically, once per launch, when it can
// start: core linked and setup already done. Does nothing when the
// engine is already running or starting, when the core is not
// linked, or when setup has not finished. A failed automatic
// start retries by itself (2026-11-22: there is no manual Start
// any more): the next foreground return tries again, and one
// retry timer fires 60 s later. Safe to call in the unlinked
// build: it just leaves the honest "cannot start" state alone.
// It also waits for the launch update check to settle, and never
// auto-starts past a pending update (see updateAvailable).
- (void)maybeAutoStartEngine;
// YES when the installed image is an older release than
// this build's. A version difference is an update, never a
// failure: the image boots as-is, and the startup screen offers
// Update (plus Start to boot as-is) instead of auto-starting
// into the old image. Set by the launch update check.
@property (nonatomic, readonly) BOOL updateAvailable;
// Bytes the pending update will download (the base image
// archive). Set by the launch update check; the startup
// window names the size.
@property (nonatomic, readonly) long long updateDownloadBytes;
// YES while the launch update check (background, at cold launch)
// is still running. Auto-start waits for it to settle.
@property (nonatomic, readonly) BOOL launchUpdateCheckInFlight;
// Boot the installed image as-is, update or no update. Only from
// the stopped-with-update state (the startup screen's secondary
// Start button). The update stays available afterwards.
- (void)bootInstalledImageAsIs;
// In-app engine log + serve progress (for the Logs view and the Engine tab).
// serveProgress is 0..1 while the engine is starting; serveStatus is the
// current start stage ("Checking Node...", "Starting terminal...", ...).
@property (nonatomic, readonly) double serveProgress;
@property (nonatomic, readonly, nullable) NSString *serveStatus;
@property (nonatomic, copy, nullable) void (^serveProgressDidChange)(double progress, NSString * _Nullable status);
// Append a timestamped line to the in-app engine log (also persisted to
// Documents/Engine/engine.log). Never includes the server password.
- (void)appendEngineLog:(NSString *)line;
// Synchronous twin: the line is on disk when this returns. Used only
// for launch and boot milestones, where a crash a moment later must
// not lose the line that explains it. Safe from any thread.
- (void)appendEngineLogSync:(NSString *)line;
// Path of the persisted engine log, Documents/Engine/engine.log.
- (NSString *)engineLogPath;
// Full diagnostic text: engine log + console log. Missing files
// are noted instead of failing.
- (NSString *)fullLogText;
// Feed one chunk of console output (from KernGlue). Parses
// PROGRESS / ERROR / `CLI READY` lines and appends the text to
// the console log.
- (void)handleGuestConsoleText:(NSString *)text;

- (void)refreshState;
- (void)startEngineWithCompletion:(void (^)(BOOL started, NSError * _Nullable error))completion;
- (void)stopEngine;
// Foreground return, after the guest resume (KernGlue): re-probe
// the server; if the probe fails, rebind the bridges and probe
// once more; only when the guest is truly dead (probe failing
// and no console/display activity) restart the engine. Every
// step is logged by name. No-op unless the engine is starting or
// running (the restart path owns recovery otherwise).
- (void)handleForegroundReturn;
- (void)checkHealthWithCompletion:(void (^)(BOOL healthy, NSDictionary * _Nullable info))completion;
// Guest diagnostics through the server's file API (the console
// drops post-TUI output): reads ~/cli-diag.txt via /api/fs/read
// and appends it to the engine log. A miss retries on a 30 s
// timer, up to 8 attempts, and every miss is logged with its
// attempt number. Fetches defer while the user loads chats or
// models or a turn runs.
- (void)fetchGuestDiagnosticsIfNeeded;
// One diagnostics read right now, outside the boot-time retry
// cadence: the chat calls this when a turn fails, so the serve
// log tail from that moment lands in the engine log.
- (void)fetchGuestDiagnosticsNow;
// YES once the terminal TUI reported ready. The TUI starts
// lazily on first Terminal open (startTerminalIfNeeded), not at
// boot, so it never competes with the server for guest CPU
// while chat loads. Engine-running state stays based on server
// health either way.
@property (nonatomic, readonly) BOOL terminalReady;
// Starts the TUI on tty1 if it is not already starting or up.
// Safe to call on every Terminal open; resets when the TUI
// exits so the next open starts it again.
- (void)startTerminalIfNeeded;
// First-launch setup: downloads the prebuilt system image
// (Node + OpenCode baked in) and verifies the SHA-256 of the
// archive and of the extracted image. Safe to call again; a verified
// image on disk skips the download.
- (BOOL)guestImageInstalled;
- (void)runFirstLaunchSetupWithProgress:(void (^)(double fraction, NSString *message, long long bytesReceived, long long bytesTotal, NSInteger part, NSInteger partTotal))progress
                             completion:(void (^)(BOOL done, NSError * _Nullable error))completion;
- (NSString *)engineDirectory;    // Documents/Engine
@end

NS_ASSUME_NONNULL_END
