// OCEngine - the in-app engine host.
#import "OCEngine.h"
#import "OCServerClient.h"
#import "OCSettings.h"
#import "OCGuestInstall.h"
#import "OCToolsInstall.h"

#ifdef OC_KERNARIUM_LINKED
#import "KernGlue.h"
#endif

static NSString *const kGuestImageInstalled = @"oc.guestImageInstalled";

@interface OCEngine ()
@property (nonatomic, assign) OCEngineState state;
@property (nonatomic, strong, nullable) NSTimer *healthTimer;
@property (nonatomic, assign) NSInteger healthFailures;
// First start can take a while (guest boot); health failures before
// this date are ignored so the engine is not restarted while the
// guest is still coming up.
@property (nonatomic, strong, nullable) NSDate *healthGraceUntil;
// Last PROGRESS line from the guest boot script. The first
// boot installs the tool bundle and can run for minutes;
// each PROGRESS line extends the health grace, and the serve
// recovery check waits while progress is recent.
@property (nonatomic, strong, nullable) NSDate *lastProgressAt;
@property (nonatomic, assign) double serveProgressValue;
@property (nonatomic, strong, nullable) NSString *serveStatusValue;
@property (nonatomic, assign) BOOL serveProgressDone;
// Guest diagnostics fetched through the server's file API
// (fetchGuestDiagnosticsIfNeeded): the console drops output
// once the TUI takes over, so the diagnostics file is read
// over HTTP instead. The file is rewritten every 10 s by the
// guest's diag-loop, so fetching is repeated on the same 10 s
// cadence (not once per boot): the first fetch is always too
// early — it lands before the CLI starts — and only the later
// ones name the TUI's state. Blocks are logged only when their
// content changed since the last fetch, so the engine log gets
// the state transitions, not twelve copies of the same block.
@property (nonatomic, assign) BOOL guestDiagnosticsFetched;
@property (nonatomic, strong, nullable) NSString *lastGuestDiagnosticsText;
// Misses are retried on a timer (fetchGuestDiagnosticsIfNeeded):
// the diagnostics file is written ~20 s after serve starts, so
// the first fetch usually misses. Attempts cap the retries.
@property (nonatomic, assign) NSUInteger guestDiagnosticsFetchAttempts;
@property (nonatomic, assign) BOOL guestDiagnosticsRetryPending;
// YES once the CLI bootstrap (phase 2) has been sent to the
// guest console. Phase 2 goes only after the server probe first
// succeeds, so the shell is idle and the tty buffer cannot drop
// the middle of a paste (977334d).
@property (nonatomic, assign) BOOL cliBootstrapSent;
// YES once the warm-up pass (sessions, then models) ran for this
// serve attempt. Warm-up runs before the diagnostics bootstrap
// so the first user tap never pays cold provider init.
@property (nonatomic, assign) BOOL warmUpDone;
// YES once the terminal bootstrap (TUI on tty1) was sent for
// this serve attempt. The TUI starts lazily on first Terminal
// open; terminalStarting covers the gap until CLI READY.
@property (nonatomic, assign) BOOL terminalBootstrapSent;
@property (nonatomic, assign) BOOL terminalStarting;
// YES once the CLI TUI reported ready.
@property (nonatomic, assign) BOOL cliReady;
// YES once the guest console has shown the autologin shell prompt
// ("termx@iphone"). Phase 1 is typed only after this: the boot
// gate fires on the getty "login: " prompt, which is not a shell,
// and typing a script into getty eats it as login attempts
// (dceea4c: dozens of "iphone login:" prompts, ending at
// "Password:"). The prompt has no trailing newline, so it is
// detected on the raw console text, not on complete lines.
@property (nonatomic, assign) BOOL shellPromptSeen;
// YES while phase 1 is waiting to be sent; NO once it has been
// sent (or the watchdog gave up). phase1Generation is the serve
// attempt it belongs to, so a late trigger cannot send a stale
// bootstrap into a restarted engine.
@property (nonatomic, assign) BOOL phase1Pending;
@property (nonatomic, assign) BOOL phase1Sent;
@property (nonatomic, assign) NSUInteger phase1Generation;
// Phase 1 goes in prompt-awaited groups of at most 512 bytes:
// one typed block overflowed the console input path while the
// shell blocked (f114063: lines after `systemctl stop` arrived
// corrupted, the serve launch was lost). phase1Groups holds the
// groups for the current attempt; phase1GroupIndex is the next
// group to send; phase1AwaitingPrompt is YES while a sent group
// waits for the shell to print a fresh prompt (or the per-group
// timeout). phase1PromptSerial counts "termx@iphone" prompt
// occurrences in the raw console stream; a group is done when
// the serial passes the value recorded at its send. The serial
// survives prompt bytes split across console chunks via the
// 11-char tail in phase1PromptTail.
@property (nonatomic, strong, nullable) NSArray<NSString *> *phase1Groups;
@property (nonatomic, assign) NSUInteger phase1GroupIndex;
@property (nonatomic, assign) BOOL phase1AwaitingPrompt;
@property (nonatomic, assign) NSUInteger phase1PromptSerial;
@property (nonatomic, assign) NSUInteger phase1PromptSerialAtSend;
@property (nonatomic, strong, nullable) NSString *phase1PromptTail;
@property (nonatomic, assign) BOOL phase1Complete;
// YES once the serve recovery lines (serve log + ss) were typed
// for this serve attempt; reset every startServe so recovery
// runs at most once per generation.
@property (nonatomic, assign) BOOL serveRecoverySent;
// YES once the post-serve tuning script (socat swap, app.py,
// PERF probes) was delivered for this serve attempt.
@property (nonatomic, assign) BOOL postServeBootstrapSent;
@property (nonatomic, assign) BOOL diagnosticsBootstrapSent;
// YES once the guest console printed "server listening" (the
// bootstrap's curl probe to /api/info succeeded in the guest).
@property (nonatomic, assign) BOOL serverListening;
// YES once the boot script reports PROGRESS 90 (serve
// launch). Health probes stay silent until then: probing
// during the tools stage only fills engine.log with
// bridge refusals for a server that was never asked to
// exist yet (2026-12-07: 75 s of failure spam before the
// named boot failure).
@property (nonatomic, assign) BOOL serveLaunchReported;
// /api/info probe through the vsock bridge (the path the native UI
// uses): at most one in flight, last result remembered so a slow
// probe cannot pile up on the 5 s health timer. serverProbeEverOK
// is YES once a probe has ever succeeded; lastProbeLoggedError is
// the failure text already written to the log, so a dead server
// logs on transition only instead of every 5 s.
@property (nonatomic, assign) BOOL healthProbeInFlight;
// YES while the foreground-return recovery (probe, bridge
// rebind, re-probe, verdict) is running, so a fast
// background/foreground cycle cannot stack two recoveries.
@property (nonatomic, assign) BOOL foregroundRecoveryInFlight;
// YES when a foreground return landed mid-boot: the probe
// and bridge rebind wait until the boot reaches Running (or
// fails on its own) instead of stopping a boot in flight.
@property (nonatomic, assign) BOOL foregroundProbeDeferred;
// Console liveness probe (foreground/health recovery): the
// nonce typed into the guest console and whether its echo
// came back. A live console means serve can be relaunched
// in-guest; only a silent console justifies a guest restart.
@property (nonatomic, strong, nullable) NSString *consoleProbeNonce;
@property (nonatomic, assign) BOOL consoleProbeSeen;
@property (nonatomic, assign) BOOL lastProbeOK;
@property (nonatomic, assign) BOOL serverProbeEverOK;
@property (nonatomic, strong, nullable) NSString *lastProbeError;
@property (nonatomic, strong, nullable) NSString *lastProbeLoggedError;
@property (nonatomic, strong, nullable) NSMutableArray<NSDictionary *> *stateObserverEntries;
@property (nonatomic, assign) BOOL autoStartAttempted;
// First-launch setup in flight (2026-11-22 09:54 race): the guard
// is a flag, not the state variable — refreshState used to clobber
// Installing back to NotInstalled mid-download, so a state check
// let a second Install through to installGuestTo, which failed
// with "install already in progress" and flipped the state to
// Error, killing the first download's state.
@property (nonatomic, assign) BOOL setupInFlight;
// One automatic retry after a failed auto-start, 60 s later, once
// per launch (reset when the server is next confirmed healthy).
// A foreground return retries too; the timer is only so a failure
// while the app sits open heals itself.
@property (nonatomic, strong, nullable) NSTimer *autoStartRetryTimer;
@property (nonatomic, assign) BOOL autoStartRetryUsed;
@property (nonatomic, assign) NSUInteger serveGeneration;
// Launch update check (TermX c2f4ed5 + 28f2191): YES while the
// background check is still settling whether the installed image
// is this build's release; YES once it has settled on an older
// release. Readwrite here so the check can set them; the header
// exposes them readonly.
@property (nonatomic, assign) BOOL updateAvailable;
@property (nonatomic, assign) long long updateDownloadBytes;
@property (nonatomic, copy, nullable) NSString *lastFailureReason;
@property (nonatomic, assign) BOOL lastFailureWasInstall;
@property (nonatomic, assign) BOOL lastFailureWasTools;
@property (nonatomic, assign) OCFailureStage lastFailureStage;
// Real byte counts while the tools download host-side
// (OCToolsInstall progress); zero outside that stage.
@property (nonatomic, assign) long long toolsDownloadBytesReceived;
@property (nonatomic, assign) long long toolsDownloadBytesTotal;
// Boot watchdog: the last sign of boot PROGRESS — a
// PROGRESS line, an OC-RECV line, tools-push bytes, a
// stage advance, the server listening. Raw console
// noise (typed echoes, prompts, recovery output) never
// counts: the 1c345aa watchdog reset on any console
// line, so its own recovery echoes stood it down and a
// wedged boot looked alive forever (2026-12-07: stuck
// at 10%). Progress silence is a named failure, never a
// frozen percent.
@property (nonatomic, strong, nullable) NSDate *bootProgressAt;
@property (nonatomic, strong, nullable) NSTimer *bootWatchdogTimer;
@property (nonatomic, strong, nullable) NSDate *bootWatchdogFailAt;
// The tools push in flight, for the stall bound: bytes
// must keep moving or the boot fails by name (20 s of
// no bytes shows Retrying, 60 s fails).
@property (nonatomic, copy, nullable) NSString *pushActiveName;
@property (nonatomic, strong, nullable) NSDate *pushLastByteAt;
@property (nonatomic, assign) long long pushSentBytes;
@property (nonatomic, assign) BOOL pushStallNoted;
// Wall-clock start of the current tools push stage. The
// stage deadline (150 s) runs from here and no retry
// resets it: per-attempt byte movement kept the stall
// bound satisfied while attempts cycled, so a wedged
// stage could outlive every bound (2026-12-07).
@property (nonatomic, strong, nullable) NSDate *pushStageStartedAt;
// Boot script liveness: phase 1 echoes OC-BOOT-LAUNCH
// before running the script and OC-BOOT-EXIT <rc> after
// it; the script's first action echoes
// OC-BOOTSTRAP-START. A script that exits without the
// server listening — the 2026-12-07 silent exit: prompt
// back, no output, no boot log — gets one diagnostic
// round typed into the guest, then a named failure.
@property (nonatomic, strong, nullable) NSDate *bootLaunchAt;
// Boot timing marks for the TIMING host line: boot start,
// shell prompt, phase 1 sent, script start, listening.
// The guest script logs its own per-stage TIMING lines;
// together they prove where every second of a start went
// (2026-12-08: warm boots read 10-15 s against the ~4 s
// ec06304 reference, with no stage breakdown).
@property (nonatomic, strong, nullable) NSDate *bootStartedAt;
@property (nonatomic, strong, nullable) NSDate *guestUpAt;
@property (nonatomic, strong, nullable) NSDate *phase1SentAt;
@property (nonatomic, strong, nullable) NSDate *scriptStartAt;
@property (nonatomic, strong, nullable) NSDate *listeningAt;
// YES once the OC-SCRIPT-STALE marker started the
// receiver lines for this serve generation (the warm
// phase 1 never types them; only a stale overlay script
// asks for them).
@property (nonatomic, assign) BOOL scriptStaleHandled;
// Last health probe start: the health timer ticks at
// 1 s while starting (a 5 s tick added up to 5 s after
// the server was already answering) and probes at most
// every 5 s once running.
@property (nonatomic, strong, nullable) NSDate *lastHealthProbeAt;
@property (nonatomic, assign) BOOL bootScriptAlive;
@property (nonatomic, assign) BOOL bootDiagSent;
@property (nonatomic, strong, nullable) NSDate *bootDiagFailAt;
@property (nonatomic, assign) long bootExitRc;
// Tools pushes already started for this serve generation,
// by file name, so a repeated OC-RECV line cannot start
// a second push into the same receiver.
@property (nonatomic, strong, nullable) NSMutableSet<NSString *> *toolsPushStarted;
@property (nonatomic, assign) BOOL launchUpdateCheckInFlight;
@property (nonatomic, assign) BOOL launchUpdateCheckStarted;
- (void)startServeWithCompletion:(void (^)(BOOL, NSError * _Nullable))completion;
// The autologin shell prompt ("termx@iphone") was seen on the
// guest console; phase 1 can go now (see startServeWithCompletion).
- (void)noteShellPromptSeen;
// Sends phase 1 once, if it is still pending for this serve
// attempt. Idempotent; safe to call from any trigger.
- (void)sendPhase1IfPending;
// Phase 1 as individual shell lines (phase1Lines), grouped to
// at most 512 typed bytes each (buildPhase1Groups). Groups go one
// at a time: the next group waits for a fresh shell prompt in
// the console stream or a short timeout, and every group send
// re-checks the serve generation.
- (NSArray<NSString *> *)phase1Lines;
// The stale-script receive lines, typed only after the
// guest answers OC-SCRIPT-STALE (warm boots never see them).
- (NSArray<NSString *> *)phase1ReceiverLines;
- (NSArray<NSString *> *)buildPhase1Groups;
- (NSArray<NSString *> *)buildGroupsForLines:(NSArray<NSString *> *)lines;
- (void)sendNextPhase1Group;
// A fresh shell prompt reached the console stream: advance the
// phase 1 group send if one is waiting on it.
- (void)notePhase1PromptActivity;
// If "server listening" never arrives, type two short recovery
// lines (serve log, ss) so the next device log names the serve
// failure directly. Once per serve generation.
- (void)scheduleServeRecoveryCheck:(NSUInteger)generation;
// CLI bootstrap (phase 2): sent only after the /api/info
// probe first succeeds, so the guest shell is idle. See
// phase1Lines (phase 1) for why the split exists.
// The post-serve tuning script (tools check, socat swap,
// app.py, PERF probes) moved out of phase 1: it runs after
// the server is healthy, delivered as a file.
- (NSString *)postServeBootstrap;
- (void)deliverPostServeBootstrap;
// The diagnostics half of phase 2 (snapshot + loop), split from
// the TUI half so the TUI can start lazily on first Terminal
// open instead of competing with serve at boot.
- (NSString *)diagnosticsBootstrap;
- (NSString *)terminalBootstrap;
- (void)deliverDiagnosticsBootstrap;
- (void)deliverTerminalBootstrap;
// Sequential warm-up after first healthy probe: session list,
// then model list, each timed by the client's Net: log lines.
// Runs once per serve attempt, before diagnostics delivery.
- (void)runWarmUpIfNeeded;
// Both phase 2 scripts go to the guest as files through the
// server's file API; only one-line `sh` commands are typed.
// Typing a multi-KB script dropped bytes even into an idle
// shell (df597d2), so the file is the delivery now.
- (void)checkForImageUpdateForLaunch;
- (void)noteAutoStartFailed:(NSString *)reason;
// The start flow after the tools gate: runtime load, boot,
// serve. startEngineWithCompletion ensures the host tools
// copies first, then calls this.
- (void)startEngineAfterToolsWithCompletion:(void (^)(BOOL, NSError * _Nullable))completion;
// Fail a boot in flight with a named reason: Error state,
// timers stopped, generation bumped so stale callbacks
// stand down. Tools failures wait for Try Again; other
// boot failures keep the automatic retry.
- (void)failBootWithReason:(NSString *)reason stage:(OCFailureStage)stage;
// Push one tools file to the guest receiver that asked
// for it (an OC-RECV console line).
- (void)pushToolsFileNamed:(NSString *)name toGuestPort:(uint16_t)port;
// Boot watchdog tick (15 s while Starting): a tools push
// with 60 s of no bytes fails by name; 120 s without boot
// progress types the recovery lines, then fails the boot
// by name 15 s later.
- (void)startBootWatchdogIfNeeded;
- (void)bootWatchdogTick;
@end

@implementation OCEngine

+ (instancetype)shared {
    static OCEngine *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[OCEngine alloc] init]; [s refreshState]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _stateObserverEntries = [NSMutableArray array];
        // The launch update check starts here, at first access:
        // AppDelegate calls refreshState then maybeAutoStartEngine
        // right after, so the in-flight flag must already be set
        // for the auto-start to wait on it.
        [self startLaunchUpdateCheckIfNeeded];
    }
    return self;
}

// The guest image path, computed directly (engineDirectory/guest
// + name) instead of through OCKernGlue: the glue's guestImagePath
// calls [OCEngine shared], and this runs from init inside
// shared's dispatch_once — going through the glue would deadlock.
// Identical path either way (KernGlue guestDirectory is
// engineDirectory/guest).
- (NSString *)guestImagePath {
    return [[[self engineDirectory] stringByAppendingPathComponent:@"guest"]
        stringByAppendingPathComponent:kOCGuestImageName];
}

// Launch update check (TermX c2f4ed5 + 28f2191): settles whether
// the installed image is this build's release, on a background
// queue — never the main thread, it can hash 1.78 GB. It sets
// updateAvailable, and when a newer image is available it holds
// the guest stopped (Installed -> Stopped) so the startup screen
// offers a tappable Update button (and a Start button to boot
// as-is) instead of racing the auto-boot. Runs once per launch,
// only when an image is installed. The in-flight flag is set
// synchronously here so the auto-start call right after this in
// didFinishLaunching waits instead of racing.
- (void)startLaunchUpdateCheckIfNeeded {
    if (self.launchUpdateCheckStarted) return;
    self.launchUpdateCheckStarted = YES;
    if (!self.guestImageInstalled) return;
    _launchUpdateCheckInFlight = YES;
    [self checkForImageUpdateForLaunch];
}

- (void)checkForImageUpdateForLaunch {
    NSString *imagePath = [self guestImagePath];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __strong typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        // Cheap first: the fingerprint recorded by the install
        // pipeline carries the hash it verified. A recorded hash
        // answers with no 1.78 GB hash at all — equal means
        // current, different means an older release.
        NSString *recordedHash = [OCGuestInstall installedImageVerifiedHashAt:imagePath];
        BOOL answered = recordedHash != nil;
        BOOL current = answered && [recordedHash isEqualToString:kOCGuestImageSHA256];
        NSString *installedHash = recordedHash;
        if (!answered) {
            // No fingerprint hash to answer from (image installed
            // by an older build, or the fingerprint predates the
            // hash field): one full hash settles it, and the hash
            // is recorded in the fingerprint either way, so the
            // next launch answers cheaply — a mismatch is an older
            // release, not a reason to hash 1.78 GB every launch.
            // (TermX records only on success; with a 1.78 GB
            // image the repeated hash costs too much to copy.)
            NSString *hash = [OCGuestInstall SHA256OfImageAt:imagePath];
            if (hash) {
                installedHash = hash;
                current = [hash isEqualToString:kOCGuestImageSHA256];
                NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:imagePath error:nil];
                if (attrs) [OCGuestInstall recordVerifiedFingerprintForPath:imagePath attrs:attrs hash:hash];
            } else {
                // Unreadable file: not current; the Update button
                // reinstalls it, and boot refuses it as damaged.
                current = NO;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(self) strongSelf2 = weakSelf;
            if (!strongSelf2 || !strongSelf2->_launchUpdateCheckInFlight) return;
            strongSelf2->_launchUpdateCheckInFlight = NO;
            // If the user tapped Install meanwhile, the install
            // owns the flag now and this completion stands down.
            if (strongSelf2.setupInFlight || strongSelf2.state == OCEngineStateInstalling) return;
            // An update holds the boot: the guest stays stopped so
            // the startup screen shows a tappable Update button
            // (and a Start button to boot as-is) instead of racing
            // the auto-boot into "Starting...". Only while the
            // guest is still Installed — if it already booted, the
            // Update button is offered from Running instead. The
            // state moves first, so no refresh in between can
            // schedule the auto-boot.
            if (!current && strongSelf2.state == OCEngineStateInstalled) {
                [strongSelf2 appendEngineLogSync:@"Update available — tap Update to install it, or Start to boot the image you have"];
                [strongSelf2 setState:OCEngineStateStopped];
            }
            strongSelf2.updateAvailable = !current;
            if (!current) {
                // Name the download honestly: the base image
                // archive plus whichever tools files are
                // stale. The startup window shows this size.
                long long toolsBytes = [OCToolsInstall toolsDownloadBytes];
                strongSelf2.updateDownloadBytes = [OCGuestInstall fullDownloadSize] + toolsBytes;
                [strongSelf2 appendEngineLogSync:[NSString stringWithFormat:@"Update download: base image (%lld bytes) + tools (%lld bytes)",
                    [OCGuestInstall fullDownloadSize], toolsBytes]];
            } else {
                // Tools-only staleness needs no Update gate:
                // the start flow downloads the stale files
                // host-side and pushes them at boot.
                long long toolsBytes = [OCToolsInstall toolsDownloadBytes];
                if (toolsBytes > 0) {
                    [strongSelf2 appendEngineLogSync:[NSString stringWithFormat:@"Tools update pending: %lld bytes download at start", toolsBytes]];
                }
            }
            [strongSelf2 appendEngineLogSync:[NSString stringWithFormat:@"Image update check: installed image is %@", current ? @"the current release" : @"an older release — update available"]];
            if (current) {
                // Current release: the auto-start that waited for
                // this check can go now, without waiting for a
                // foreground return.
                [strongSelf2 maybeAutoStartEngine];
            }
        });
    });
}

// Boot the installed image as-is, update or no update. Only from
// the stopped-with-update state (the startup screen's secondary
// Start button). The update stays available: updateAvailable is
// untouched, so the next launch (and the startup screen after
// this guest stops) still offers it. A failure here goes through
// the normal auto-start retry: the state leaves Stopped, so the
// hold no longer applies.
- (void)bootInstalledImageAsIs {
    if (self.state != OCEngineStateStopped || !self.updateAvailable) return;
    if (!self.guestImageInstalled) return;
    self.autoStartAttempted = YES;
    [self appendEngineLogSync:@"Booting installed image as-is (update still available)"];
    __weak typeof(self) weakSelf = self;
    [self startEngineWithCompletion:^(BOOL started, NSError * _Nullable error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (!started) {
            [strongSelf noteAutoStartFailed:error.localizedDescription ?: @"unknown"];
        }
    }];
}

- (id)addStateChangeObserver:(void (^)(OCEngineState))observer {
    if (!observer) return nil;
    NSString *token = [[NSUUID UUID] UUIDString];
    @synchronized (self) {
        [self.stateObserverEntries addObject:@{@"token": token, @"block": [observer copy]}];
    }
    return token;
}

- (void)removeStateChangeObserver:(nullable id)token {
    if (!token) return;
    @synchronized (self) {
        NSUInteger idx = [self.stateObserverEntries indexOfObjectPassingTest:^BOOL(NSDictionary *entry, NSUInteger i, BOOL *stop) {
            (void)i; (void)stop;
            return [entry[@"token"] isEqual:token];
        }];
        if (idx != NSNotFound) [self.stateObserverEntries removeObjectAtIndex:idx];
    }
}

- (void)notifyStateObservers:(OCEngineState)state {
    NSArray *entries = nil;
    @synchronized (self) { entries = [self.stateObserverEntries copy]; }
    for (NSDictionary *entry in entries) {
        void (^block)(OCEngineState) = entry[@"block"];
        if (block) block(state);
    }
}

// Start the engine on app launch when it can start. Once per
// launch; every guard is checked again here so a second call (or a
// foreground return) cannot start a second engine behind this one.
//
// Two skips deliberately do NOT consume the one attempt: setup not
// done yet (the startup screen's Install finishes it, and the
// state observer calls this again when it does), and a failed
// setup (the startup screen's Install retries that one — a
// 451 MB download does not restart on its own). A skip that
// consumed the attempt would leave a fresh install unable to
// auto-start after its own Install.
//
// A failed START is different (2026-11-22: there is no manual
// Start any more, so a dead end in Error would strand the engine):
// when the image is installed, Error falls through and the start
// is tried again, and a failure releases the one attempt (see
// noteAutoStartFailed) so the next foreground return retries.

// A failed automatic start must not strand the engine in Error
// with no way back. The next foreground return retries (the one
// attempt is released here), and one retry timer fires 60 s
// later, once per launch, so a failure while the app sits open
// heals itself without churning a broken boot forever. The log
// says plainly what happens next.
- (void)noteAutoStartFailed:(NSString *)reason {
    [self appendEngineLogSync:[NSString stringWithFormat:@"Auto-start failed: %@. Retrying in 60s; bringing the app to the foreground tries again.", reason ?: @"unknown"]];
    self.autoStartAttempted = NO;
    if (self.autoStartRetryUsed) return;
    self.autoStartRetryUsed = YES;
    [self.autoStartRetryTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.autoStartRetryTimer = [NSTimer scheduledTimerWithTimeInterval:60.0 repeats:NO block:^(NSTimer * _Nonnull timer) {
        (void)timer;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf appendEngineLogSync:@"Automatic retry: starting engine"];
        [strongSelf maybeAutoStartEngine];
    }];
}

- (void)failBootWithReason:(NSString *)reason stage:(OCFailureStage)stage {
    if (self.state != OCEngineStateStarting) return;
    [self appendEngineLogSync:[NSString stringWithFormat:@"Boot failed: %@", reason]];
    self.lastFailureReason = reason;
    self.lastFailureWasInstall = NO;
    // wasTools keeps its Try Again meaning: a download
    // failure re-enters delivery. The headline reads the
    // stage, not this flag.
    self.lastFailureWasTools = (stage == OCFailureStageDownload);
    self.lastFailureStage = stage;
    [self.healthTimer invalidate];
    self.healthTimer = nil;
    [self.bootWatchdogTimer invalidate];
    self.bootWatchdogTimer = nil;
    self.bootWatchdogFailAt = nil;
    // Bump the generation so phase-1 group sends and
    // recovery timers from this boot stand down; Try Again
    // starts a fresh generation.
    self.serveGeneration++;
    [self setState:OCEngineStateError];
    // Tools failures wait for Try Again: re-running the
    // same delivery automatically would loop against the
    // same dead network. Other boot failures keep the
    // 60 s automatic retry.
    if (stage != OCFailureStageDownload) [self noteAutoStartFailed:reason];
}

// One diagnostic round for a boot script that launched
// but never proved it ran (no OC-BOOTSTRAP-START), or
// exited without the server listening: ask the guest
// for the script sizes and the boot log tail so the
// device log names the failure, then fail by name when
// the round answers (OC-DIAG-DONE) or 10 s pass. Once
// per boot; Try Again starts a fresh generation.
- (void)typeBootDiagnosticsWithExitRc:(long)rc {
    if (self.bootDiagSent || self.state != OCEngineStateStarting || self.serverListening) return;
    self.bootDiagSent = YES;
    self.bootExitRc = rc;
    self.bootDiagFailAt = [NSDate dateWithTimeIntervalSinceNow:10];
    [self appendEngineLogSync:[NSString stringWithFormat:@"Boot diagnostic: asking the guest why the boot script stopped (exit %ld)", rc]];
    [[OCKernGlue shared] sendConsoleText:@"wc -c /usr/local/bin/opencode-boot.sh /tmp/opencode-boot.sh;tail -n 30 /tmp/opencode-boot.log;echo OC-DIAG-DONE\n"];
}

- (void)pushToolsFileNamed:(NSString *)name toGuestPort:(uint16_t)port {
    NSString *path = nil;
    if ([name isEqualToString:@"boot.sh"]) path = [OCToolsInstall bootScriptPath];
    else if ([name isEqualToString:@"tools.tar.xz"]) path = [OCToolsInstall bundlePath];
    if (!path || port == 0) {
        [self appendEngineLogSync:[NSString stringWithFormat:@"Tools push: ignoring OC-RECV for %@ port %u", name, port]];
        return;
    }
    if (!self.toolsPushStarted) self.toolsPushStarted = [NSMutableSet set];
    if ([self.toolsPushStarted containsObject:name]) return;
    [self.toolsPushStarted addObject:name];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        // The tools gate verified this file before boot;
        // missing now means storage trouble. Fail by name
        // instead of leaving the guest waiting.
        [self failBootWithReason:@"The tools are missing on this iPhone" stage:OCFailureStageDownload];
        return;
    }
    BOOL isBundle = [name isEqualToString:@"tools.tar.xz"];
    [self setServeProgress:isBundle ? 0.15 : 0.10
                    status:isBundle ? @"Receiving tools" : @"Installing tools"];
    self.bootProgressAt = [NSDate date];
    self.pushActiveName = name;
    self.pushLastByteAt = [NSDate date];
    self.pushStageStartedAt = [NSDate date];
    self.pushSentBytes = 0;
    self.pushStallNoted = NO;
    __weak typeof(self) weakSelf = self;
    [[OCKernGlue shared] pushFileAtPath:path toGuestTCPPort:port progress:^(long long sent, long long total, long attempt) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.state != OCEngineStateStarting) return;
            if (sent > strongSelf.pushSentBytes) {
                strongSelf.pushSentBytes = sent;
                strongSelf.pushLastByteAt = [NSDate date];
                strongSelf.bootProgressAt = [NSDate date];
                strongSelf.pushStallNoted = NO;
            }
            NSString *attemptSuffix = attempt > 1
                ? [NSString stringWithFormat:@" · attempt %ld", attempt] : @"";
            if (isBundle && total > 0) {
                double fraction = (double)sent / (double)total;
                [strongSelf setServeProgress:0.15 + 0.20 * fraction
                                      status:[NSString stringWithFormat:@"Receiving tools · %lld MB of %lld MB%@",
                                              sent / 1000000, total / 1000000, attemptSuffix]];
            } else if (total > 0) {
                [strongSelf setServeProgress:strongSelf.serveProgressValue
                                      status:[NSString stringWithFormat:@"Installing tools · %lld KB of %lld KB%@",
                                              sent / 1000, total / 1000, attemptSuffix]];
            }
        });
    } completion:^(BOOL ok, NSString *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if ([strongSelf.pushActiveName isEqualToString:name]) {
            strongSelf.pushActiveName = nil;
        }
        if (ok) {
            // The guest hash-verified the file (receiver
            // OK verdict): real progress.
            strongSelf.bootProgressAt = [NSDate date];
            return;
        }
        // The push exhausted its verified attempts: fail
        // by name now instead of waiting for the guest's
        // own timeout (1c345aa set only status text here
        // and the window sat at 10%).
        [strongSelf appendEngineLogSync:[NSString stringWithFormat:@"Tools push failed for %@: %@", name, error ?: @"unknown"]];
        if (strongSelf.state == OCEngineStateStarting) {
            NSString *reason = error.length
                ? [[[error substringToIndex:1] uppercaseString] stringByAppendingString:[error substringFromIndex:1]]
                : @"The guest didn't receive the tools";
            [strongSelf failBootWithReason:reason stage:OCFailureStageDownload];
        }
    }];
}

- (void)startBootWatchdogIfNeeded {
    if (self.bootWatchdogTimer) return;
    self.bootProgressAt = [NSDate date];
    self.bootWatchdogFailAt = nil;
    __weak typeof(self) weakSelf = self;
    self.bootWatchdogTimer = [NSTimer scheduledTimerWithTimeInterval:15.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
        (void)timer;
        typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf) [strongSelf bootWatchdogTick];
    }];
}

// The watchdog measures progress, not console noise:
// bootProgressAt moves only on PROGRESS lines, OC-RECV,
// push bytes, stage advances, and the server listening.
// A tools push that stops moving bytes fails on its own
// bound (20 s shows Retrying, 60 s fails by name) long
// before the general progress bound (120 s, then the
// recovery lines and a named failure 15 s later). The
// recovery echoes cannot stand the watchdog down: only
// real progress after the recovery lines does.
- (void)bootWatchdogTick {
    if (self.state != OCEngineStateStarting || self.serverListening) {
        [self.bootWatchdogTimer invalidate];
        self.bootWatchdogTimer = nil;
        return;
    }
    NSDate *now = [NSDate date];
    if (self.pushActiveName && self.pushStageStartedAt &&
        [now timeIntervalSinceDate:self.pushStageStartedAt] > 150) {
        // The stage deadline is wall-clock from the first
        // attempt and no retry resets it: byte movement on
        // a fresh attempt satisfies the stall bound while
        // the stage as a whole wedges.
        [self appendEngineLogSync:[NSString stringWithFormat:@"Boot watchdog: tools push %@ exceeded the 150 s stage deadline", self.pushActiveName]];
        [self failBootWithReason:@"The guest didn't finish receiving the tools" stage:OCFailureStageDownload];
        return;
    }
    if (self.pushActiveName && self.pushLastByteAt) {
        NSTimeInterval stall = [now timeIntervalSinceDate:self.pushLastByteAt];
        if (stall > 60) {
            [self appendEngineLogSync:[NSString stringWithFormat:@"Boot watchdog: tools push %@ moved no bytes for 60 s", self.pushActiveName]];
            [self failBootWithReason:@"The guest didn't finish receiving the tools" stage:OCFailureStageDownload];
            return;
        }
        if (stall > 20 && !self.pushStallNoted) {
            self.pushStallNoted = YES;
            [self appendEngineLogSync:[NSString stringWithFormat:@"Boot watchdog: tools push %@ stalled — retrying", self.pushActiveName]];
            [self setServeProgress:self.serveProgressValue status:@"Retrying…"];
        }
    }
    if (self.bootDiagFailAt && [now compare:self.bootDiagFailAt] != NSOrderedAscending) {
        [self failBootWithReason:[NSString stringWithFormat:@"The boot script exited without starting the server (exit %ld)", self.bootExitRc]
                        stage:OCFailureStageServer];
        return;
    }
    if (self.bootLaunchAt && !self.bootScriptAlive && !self.bootDiagSent &&
        [now timeIntervalSinceDate:self.bootLaunchAt] > 20) {
        // Phase 1 launched the boot script 20 s ago and
        // its first marker never arrived: the script died
        // before its first echo (2026-12-07 silent exit).
        // One diagnostic round, then a named failure.
        [self appendEngineLogSync:@"Boot watchdog: boot script launched but its start marker never arrived — typing diagnostics"];
        [self typeBootDiagnosticsWithExitRc:-1];
        return;
    }
    if (self.bootWatchdogFailAt) {
        // Real progress after the recovery lines means
        // the boot came back to life: stand down.
        NSDate *typedAt = [self.bootWatchdogFailAt dateByAddingTimeInterval:-15];
        if (self.bootProgressAt && [self.bootProgressAt compare:typedAt] == NSOrderedDescending) {
            self.bootWatchdogFailAt = nil;
            return;
        }
        if ([now compare:self.bootWatchdogFailAt] != NSOrderedAscending) {
            BOOL toolsStage = self.serveProgressValue >= 0.10 && self.serveProgressValue < 0.90;
            [self failBootWithReason:toolsStage ? @"The guest didn't finish installing the tools"
                                                : @"The server didn't come up in the guest"
                            stage:toolsStage ? OCFailureStageTools : OCFailureStageServer];
        }
        return;
    }
    NSDate *progress = self.bootProgressAt ?: now;
    if ([now timeIntervalSinceDate:progress] > 120) {
        [self appendEngineLogSync:@"Boot watchdog: no boot progress for 120 s — typing recovery lines"];
        [self scheduleServeRecoveryCheck:self.serveGeneration];
        self.bootWatchdogFailAt = [NSDate dateWithTimeIntervalSinceNow:15];
    }
}

- (void)maybeAutoStartEngine {
    // Wait for the launch update check to settle before
    // auto-starting: if a newer image is available the engine
    // holds the guest stopped and the Update button is the choice,
    // not a race with the auto-boot. The poll tick / the check's
    // own completion re-enters here once it has settled, so
    // nothing is lost by waiting — and the attempt is NOT
    // consumed, so a current-release image still boots.
    if (self.launchUpdateCheckInFlight) return;
    if (self.autoStartAttempted) return;
    if (self.state == OCEngineStateRunning || self.state == OCEngineStateStarting) {
        self.autoStartAttempted = YES;
        return;
    }
    if (self.state == OCEngineStateNotInstalled || self.state == OCEngineStateInstalling) {
        [self appendEngineLogSync:@"Auto-start skipped: first-launch setup not done yet"];
        return;
    }
    // An update holds the boot: the guest stays stopped so the
    // startup screen offers a tappable Update button (and a Start
    // button to boot as-is). The Start button goes through
    // bootInstalledImageAsIs, not this method, so it is never
    // blocked here.
    if (self.updateAvailable && self.state == OCEngineStateStopped) {
        [self appendEngineLogSync:@"Auto-start held: update available — Update or Start on the startup screen"];
        return;
    }
    if (self.state == OCEngineStateError) {
        // The setup itself failed (image not on disk): the retry
        // is the startup screen's Install, not this. A start
        // failure (image installed) falls through and is tried
        // again below — there is no manual Start to fall back on.
        if (!self.guestImageInstalled) {
            [self appendEngineLogSync:@"Auto-start skipped: setup failed — Install on the startup screen tries again"];
            return;
        }
        [self appendEngineLogSync:@"Auto-start: retrying after a failed start"];
    }
    // This is a real attempt now: consume the flag before any async
    // work, so a second call (observer, foreground return) cannot
    // start a second engine behind this one.
    self.autoStartAttempted = YES;
    __weak typeof(self) weakSelf = self;
    if (!self.guestCoreLinked) {
        if (!self.guestCoreLoadable) {
            [self appendEngineLogSync:@"Auto-start skipped: runtime cannot load in this build"];
            return;
        }
        // Load the runtime on a background thread (dlopen of the
        // 52 MB framework), then start on the main thread: boot
        // and serve both expect the main thread, and the UI must
        // show Starting while the load is in flight. The state
        // flips to Starting FIRST so the startup screen (and the
        // Engine tab) show the attempt and disable their Start
        // buttons — otherwise a manual Start during the load
        // would race this one into a second boot.
        [self setState:OCEngineStateStarting];
        [self appendEngineLogSync:@"Auto-start: loading Kernarium runtime..."];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
#ifdef OC_KERNARIUM_LINKED
            BOOL loaded = [[OCKernGlue shared] ensureRuntimeLoaded];
#else
            BOOL loaded = NO;
#endif
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf) return;
                if (!loaded) {
                    [strongSelf setState:OCEngineStateCorePending];
                    [strongSelf noteAutoStartFailed:@"the Kernarium runtime did not load"];
                    return;
                }
                [strongSelf startEngineWithCompletion:^(BOOL started, NSError * _Nullable error) {
                    typeof(self) strongSelf2 = weakSelf;
                    if (!strongSelf2) return;
                    if (!started) {
                        [strongSelf2 noteAutoStartFailed:error.localizedDescription ?: @"unknown"];
                    }
                }];
            });
        });
        return;
    }
    [self appendEngineLogSync:@"Auto-start: starting engine"];
    [self startEngineWithCompletion:^(BOOL started, NSError * _Nullable error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (!started) {
            [strongSelf noteAutoStartFailed:error.localizedDescription ?: @"unknown"];
        }
    }];
}

- (BOOL)guestCoreLinked { return self.guestExecutor != nil; }

- (BOOL)guestCoreLoadable {
#ifdef OC_KERNARIUM_LINKED
    // Kernarium build: the runtime has not been loaded yet (it
    // loads on the first Start), so the executor is not installed
    // — but a Start can still load it. A build without the runtime
    // never reaches this branch.
    return self.guestExecutor == nil;
#else
    return NO;
#endif
}

- (BOOL)engineCanStart { return self.guestCoreLinked || self.guestCoreLoadable; }

- (NSString *)engineDirectory {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"Engine"];
}

- (NSString *)stateDescription {
    switch (self.state) {
        case OCEngineStateNotInstalled: return @"Not installed";
        case OCEngineStateInstalling: return @"Installing";
        case OCEngineStateInstalled: return @"Installed, stopped";
        case OCEngineStateStarting: return @"Starting engine";
        case OCEngineStateRunning: return @"Engine running";
        case OCEngineStateStopped: return @"Engine stopped";
        case OCEngineStateCorePending: return @"Not ready yet";
        case OCEngineStateError: return @"Engine error";
    }
}

- (void)setState:(OCEngineState)state {
    if (_state == state) return;
    _state = state;
    // Synchronous: a state change is a milestone, and a crash a
    // moment later must not lose the line that says where the
    // engine got to.
    [self appendEngineLogSync:[NSString stringWithFormat:@"State: %@", self.stateDescription]];
    if (self.stateDidChange) self.stateDidChange(state);
    [self notifyStateObservers:state];
}

- (void)refreshState {
    // Do not clobber a live engine: viewWillAppear calls this every
    // time the Engine tab is shown, and it was resetting a Running
    // engine back to "Installed, guest stopped" while the server
    // was up. The flag on disk only describes install state.
    // Do not clobber an install in flight either: while a download
    // is running the flag still says "not installed", and resetting
    // to NotInstalled mid-download re-enabled Install — the next
    // tap then failed with "install already in progress" and
    // flipped the state to Error (2026-11-22 09:54). Error is NOT
    // skipped: a failed setup re-derives to NotInstalled so
    // Install can be retried, and a failed start re-derives to
    // Installed so auto-start can retry it.
    if (self.state == OCEngineStateRunning || self.state == OCEngineStateStarting ||
        self.state == OCEngineStateInstalling) return;
    // Do not undo the update hold: while the guest is stopped
    // with an update available, the state must stay Stopped so
    // the startup screen keeps offering Update / Start. Without
    // this, re-deriving from the install flag would flip it back
    // to Installed and the next auto-start would race the choice.
    if (self.updateAvailable && self.state == OCEngineStateStopped) return;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (![d boolForKey:kGuestImageInstalled]) { [self setState:OCEngineStateNotInstalled]; return; }
    // The image file itself can be gone while the flag survives:
    // Documents is visible in the Files app, so the user can
    // delete the rootfs. That is an install state, not an error:
    // setup re-downloads the image and the overlay (guest data)
    // is kept.
    if (![[NSFileManager defaultManager] fileExistsAtPath:[self guestImagePath]]) {
        [self appendEngineLog:@"Guest image missing from Documents/Engine/guest — setup will reinstall it (guest data kept)"];
        [self setState:OCEngineStateNotInstalled];
        return;
    }
    [self setState:OCEngineStateInstalled];
}

#pragma mark - Engine log + console feed (in-app diagnostics)

// Serial queue so log appends from any thread (main, console
// callback, timers) cannot interleave in the file.
static const void *kOCEngineLogQueueKey = &kOCEngineLogQueueKey;
static dispatch_queue_t OCEngineLogQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = dispatch_queue_create("com.spyboy.opencode.engineLog", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(q, kOCEngineLogQueueKey, (void *)1, NULL);
    });
    return q;
}

// Incomplete console line held between chunks, on the log queue only.
static NSMutableString *OCEngineConsolePartial(void) {
    static NSMutableString *partial;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ partial = [NSMutableString string]; });
    return partial;
}

- (NSString *)engineLogPath {
    return [[self engineDirectory] stringByAppendingPathComponent:@"engine.log"];
}

- (NSString *)guestConsoleLogPath {
    return [[self engineDirectory] stringByAppendingPathComponent:@"guest.log"];
}

// Keep a log file from growing forever: once it passes 512 KB,
// keep only the last 256 KB, starting at a line boundary.
// Byte-based, so a chunk of non-UTF-8 console output cannot defeat
// it. Runs on OCEngineLogQueue only.
static void OCEngineCapLogFileToTail(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data || data.length <= 256 * 1024) return;
    NSUInteger keepFrom = data.length - 256 * 1024;
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    while (keepFrom < data.length && bytes[keepFrom] != '\n') keepFrom++;
    if (keepFrom < data.length) keepFrom++; // skip the newline itself
    NSData *tail = [data subdataWithRange:NSMakeRange(keepFrom, data.length - keepFrom)];
    [tail writeToFile:path atomically:YES];
}

// The file write itself: queue-confined (see OCEngineLogQueue).
// Creates the directory, appends one timestamped line, and keeps
// the file from growing forever by keeping only the last 256 KB
// once it passes 512 KB. Failure-tolerant: a logging failure must
// never break the engine.
static void OCEngineWriteLogLineToFile(NSString *path, NSString *line) {
    if (!path.length || !line.length) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:[path stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"HH:mm:ss";
    NSString *entry = [NSString stringWithFormat:@"[%@] %@\n", [fmt stringFromDate:[NSDate date]], line];
    NSData *data = [entry dataUsingEncoding:NSUTF8StringEncoding];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) {
        [data writeToFile:path atomically:NO];
        return;
    }
    [fh seekToEndOfFile];
    [fh writeData:data];
    unsigned long long size = [fh offsetInFile];
    // fsync before close: a SIGKILL a millisecond later cannot
    // lose the line. (write() alone survives process death, but
    // the download milestones must survive anything short of the
    // phone losing power, so the next log names the exact part,
    // percent and footprint where it died.)
    [fh synchronizeFile];
    [fh closeFile];
    if (size > 512 * 1024) OCEngineCapLogFileToTail(path);
}

- (void)appendEngineLog:(NSString *)line {
    if (!line.length) return;
    NSString *copy = [line copy];
    dispatch_async(OCEngineLogQueue(), ^{
        OCEngineWriteLogLineToFile([self engineLogPath], copy);
    });
}

- (void)appendEngineLogSync:(NSString *)line {
    if (!line.length) return;
    NSString *copy = [line copy];
    if (dispatch_get_specific(kOCEngineLogQueueKey)) {
        // Already on the log queue: write directly instead of
        // deadlocking on dispatch_sync.
        OCEngineWriteLogLineToFile([self engineLogPath], copy);
        return;
    }
    dispatch_sync(OCEngineLogQueue(), ^{
        OCEngineWriteLogLineToFile([self engineLogPath], copy);
    });
}

+ (nullable NSString *)contentsOfFileOrNote:(NSString *)path label:(NSString *)label {
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (!text) return [NSString stringWithFormat:@"(%@ not present yet)\n", label];
    if (!text.length) return [NSString stringWithFormat:@"(%@ is empty)\n", label];
    return text;
}

// Last N lines of a file, or the whole file when it is short. The
// display activity log can hold a line a second while the terminal
// runs, so the pasted log carries its tail, not its whole history.
+ (nullable NSString *)tailOfFile:(NSString *)path maxLines:(NSUInteger)maxLines label:(NSString *)label {
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (!text) return [NSString stringWithFormat:@"(%@ not present yet)\n", label];
    if (!text.length) return [NSString stringWithFormat:@"(%@ is empty)\n", label];
    NSArray *lines = [text componentsSeparatedByString:@"\n"];
    if (lines.count <= (NSInteger)maxLines + 1) return text;
    NSArray *tail = [lines subarrayWithRange:NSMakeRange(lines.count - maxLines, maxLines)];
    return [[NSString stringWithFormat:@"(... %lu earlier lines omitted)\n", (unsigned long)(lines.count - maxLines)] stringByAppendingString:[tail componentsJoinedByString:@"\n"]];
}

- (NSString *)fullLogText {
    NSMutableString *out = [NSMutableString string];
    [out appendString:@"=== Engine log ===\n"];
    NSString *engine = [OCEngine contentsOfFileOrNote:[self engineLogPath] label:@"engine.log"];
    [out appendString:engine];
    if (![engine hasSuffix:@"\n"]) [out appendString:@"\n"];
    [out appendString:@"\n=== Guest log (console) ===\n"];
    [out appendString:@"(Guest boot and serve output arrive over the console now; there is no separate serve.log file.)\n"];
    NSString *guest = [OCEngine contentsOfFileOrNote:[self guestConsoleLogPath] label:@"guest.log"];
    // A guest.log that says "server listening" while the engine is
    // stopped is from a previous run (the guest dies when the app
    // is closed, the log file survives). Say so, or the screen
    // contradicts itself: state "stopped" above a log that claims
    // the server is up.
    if (self.state != OCEngineStateRunning && self.state != OCEngineStateStarting &&
        ([guest containsString:@"server listening"] || [guest containsString:@"CLI READY"])) {
        [out appendString:@"(Log from a previous run: the engine is stopped now, so this is not live.)\n"];
    }
    [out appendString:guest];
    [out appendString:@"\n=== Display log (runtime) ===\n"];
    [out appendString:@"(The runtime's own record of guest scanouts: presented, dropped, or refused and why. Written only when the runtime logs it; absent means no scanout was recorded.)\n"];
    NSString *displayLog = [[self engineDirectory] stringByAppendingPathComponent:@"display-activity.log"];
    [out appendString:[OCEngine tailOfFile:displayLog maxLines:100 label:@"display-activity.log"]];
    return out;
}

- (double)serveProgress { return self.serveProgressValue; }
- (nullable NSString *)serveStatus { return self.serveStatusValue; }

- (void)setServeProgress:(double)progress status:(nullable NSString *)status {
    if (progress > self.serveProgressValue && self.state == OCEngineStateStarting) {
        self.bootProgressAt = [NSDate date];
    }
    self.serveProgressValue = progress;
    self.serveStatusValue = status;
    void (^cb)(double, NSString * _Nullable) = self.serveProgressDidChange;
    if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(progress, status); });
}

// One complete guest console line, on the main queue. Applies
// PROGRESS / ERROR lines and the definitive start signals.
// Strip ANSI escape sequences (CSI, OSC, and single-char escapes)
// from a console line. The guest console wraps output in bracketed
// paste markers (ESC[?2004l / ESC[?2004h) and the shell prompt adds
// color codes, so a bare marker line like "CLI READY" arrives
// with a prefix that defeats hasPrefix/isEqualToString. Stripping
// lets the marker match on the bare output line only.
static NSString *OCEngineStripANSI(NSString *line) {
    NSMutableString *out = [NSMutableString stringWithCapacity:line.length];
    NSUInteger i = 0, n = line.length;
    while (i < n) {
        unichar c = [line characterAtIndex:i];
        if (c == 0x1B) {
            // ESC [ ... final byte: CSI sequence.
            if (i + 1 < n && [line characterAtIndex:i + 1] == '[') {
                i += 2;
                while (i < n) {
                    unichar d = [line characterAtIndex:i];
                    i++;
                    if (d >= 0x40 && d <= 0x7E) break;
                }
                continue;
            }
            // ESC ] ... BEL or ESC \: OSC sequence.
            if (i + 1 < n && [line characterAtIndex:i + 1] == ']') {
                i += 2;
                while (i < n) {
                    unichar d = [line characterAtIndex:i];
                    if (d == 0x07) { i++; break; }
                    if (d == 0x1B && i + 1 < n && [line characterAtIndex:i + 1] == '\\') { i += 2; break; }
                    i++;
                }
                continue;
            }
            // Any other ESC sequence: drop ESC and the next char.
            i += (i + 1 < n) ? 2 : 1;
            continue;
        }
        [out appendFormat:@"%C", c];
        i++;
    }
    return out;
}

- (void)handleGuestConsoleLine:(NSString *)line {
    if (!line.length) return;
    // Console noise never counts as boot progress: typed
    // echoes, prompts, and recovery output reset the
    // 1c345aa watchdog and hid a wedged boot. Only the
    // progress events below (PROGRESS, OC-RECV, server
    // listening) move bootProgressAt.
    // Clean the line first: strip ANSI escapes, then trim. The
    // bare marker lines arrive with a bracketed-paste prefix
    // (ESC[?2004l), so the prefix checks below must run on the
    // cleaned line or they never match.
    NSString *clean = [OCEngineStripANSI(line) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!clean.length) return;
    if (self.consoleProbeNonce && [clean containsString:self.consoleProbeNonce]) {
        self.consoleProbeSeen = YES;
    }
    if ([clean containsString:@"termx@iphone"]) {
        // The shell prompt prefixes every echoed command line,
        // and the bare prompt itself is caught on the raw text
        // (see handleGuestConsoleText). Either way, the shell
        // is up, so phase 1 can go.
        [self noteShellPromptSeen];
    }
    if ([clean hasPrefix:@"PERF guest "]) {
        // Guest-side endpoint timings from the post-serve probes:
        // they belong in the engine log next to the app's Net:
        // lines so one log shows both sides of the bridge.
        [self appendEngineLogSync:clean];
        return;
    }
    if ([clean hasPrefix:@"DIAG "]) {
        // The bootstrap's compact CLI summary: it belongs in
        // the engine log too, so the pasted log names the VT, the
        // server and the TUI state without needing the whole
        // guest console. The full block stays in guest.log.
        [self appendEngineLogSync:clean];
        return;
    }
    if ([clean isEqualToString:@"server listening"]) {
        // The bootstrap's curl probe to /api/info succeeded in the
        // guest. Record it and log it. This must be an exact match:
        // the typed curl loop line itself contains the words
        // `echo "server listening"`, so containsString fired on the
        // echo of the script ~1 s after serve launch, before the
        // server existed. The bare output line is the only true
        // signal. (The server is also proven independently by the
        // health probe through the vsock bridge.)
        if (!self.serverListening) {
            self.serverListening = YES;
            self.listeningAt = [NSDate date];
            self.bootProgressAt = [NSDate date];
            [self appendEngineLogSync:@"Server listening (from guest console)"];
            // The guest's curl probe already proved /api/info
            // answers, so start the health timer now and probe
            // at once — a fixed 5 s tick fired before the server
            // was ready and hung the full 30 s timeout (77b9a2f:
            // healthy at 41 s). startHealthTimer is idempotent
            // and fires the first probe immediately.
            if (self.state == OCEngineStateStarting) {
                [self startHealthTimer];
                [self appendEngineLogSync:@"Health probe starting (server listening in guest)"];
            }
        }
        return;
    }
    if ([clean isEqualToString:@"CLI READY"]) {
        // Exact match only. The script prints this once, when the
        // TUI process is confirmed alive (pgrep) — it is not the
        // echo of a loop line, and only the one-line `sh` command
        // is ever typed, so no typed line contains the marker.
        // Record a real one even if the server probe already
        // marked the engine running, so the log names a genuine
        // running TUI.
        if (!self.cliReady) {
            self.cliReady = YES;
            self.terminalStarting = NO;
            [self appendEngineLogSync:@"CLI ready (from guest console)"];
            // The diagnostics run right after the READY loop, so
            // fetch them through the server in 10 s: the console
            // drops them, the file API does not.
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [weakSelf fetchGuestDiagnosticsIfNeeded];
            });
        }
        if (!self.serveProgressDone) {
            self.serveProgressDone = YES;
            [self setServeProgress:1.0 status:@"Engine running"];
            if (self.state != OCEngineStateRunning) [self setState:OCEngineStateRunning];
        }
        return;
    }
    if ([clean hasPrefix:@"PROGRESS "]) {
        // The guest is working (first boot installs the tool
        // bundle): push the health grace out so a long install
        // is never read as a failed boot.
        self.lastProgressAt = [NSDate date];
        self.bootProgressAt = [NSDate date];
        if (self.bootLaunchAt) self.bootScriptAlive = YES;
        NSDate *extended = [NSDate dateWithTimeIntervalSinceNow:180];
        if (!self.healthGraceUntil || [extended compare:self.healthGraceUntil] == NSOrderedDescending) {
            self.healthGraceUntil = extended;
        }
        NSArray<NSString *> *parts = [clean componentsSeparatedByString:@" "];
        if (parts.count >= 3) {
            double pct = [parts[1] doubleValue] / 100.0;
            if (pct >= 0.90 && !self.serveLaunchReported) {
                // The boot script is launching serve: health
                // probes may start now (the listening marker
                // starts them at once; the fallback covers a
                // dropped marker).
                self.serveLaunchReported = YES;
                [self armHealthFallback:self.serveGeneration];
            }
            // Progress only moves forward: a stale PROGRESS 90 line
            // must not pull the bar back down.
            if (pct > self.serveProgressValue) {
                NSString *msg = [[parts subarrayWithRange:NSMakeRange(2, parts.count - 2)] componentsJoinedByString:@" "];
                [self setServeProgress:pct status:msg];
            }
        }
        return;
    }
    if ([clean isEqualToString:@"CLI exited"] || [clean hasPrefix:@"ERROR CLI did not start"]) {
        // The lazy TUI is down: clear its state so the next
        // Terminal open starts it again instead of waiting on
        // a ready flag that will never come.
        self.cliReady = NO;
        self.terminalBootstrapSent = NO;
        self.terminalStarting = NO;
        [self appendEngineLogSync:clean];
        return;
    }
    if ([clean isEqualToString:@"OC-SCRIPT-STALE"]) {
        // The overlay boot script is missing or stale:
        // type the receiver lines now (phase1ReceiverLines)
        // through the same prompt-awaited group sender.
        // A current script never reaches here, so warm
        // boots skip the receiver lines entirely.
        if (!self.scriptStaleHandled && self.state == OCEngineStateStarting) {
            self.scriptStaleHandled = YES;
            self.bootProgressAt = [NSDate date];
            [self appendEngineLogSync:@"Boot script stale in guest — sending receiver lines"];
            self.phase1Groups = [self buildGroupsForLines:[self phase1ReceiverLines]];
            self.phase1GroupIndex = 0;
            self.phase1Complete = NO;
            [self sendNextPhase1Group];
        }
        return;
    }
    if ([clean hasPrefix:@"OC-TOOLS-CURRENT "]) {
        // The guest verified its installed bundle (marker
        // version + hash, binaries present): the tools
        // stage is complete with no push. First-class
        // outcome, logged so the boot record shows the
        // fast path was taken.
        self.bootProgressAt = [NSDate date];
        [self appendEngineLogSync:[NSString stringWithFormat:@"Tools already current in guest (%@) — no push needed", [clean substringFromIndex:17]]];
        return;
    }
    if ([clean hasPrefix:@"TIMING "]) {
        // Guest per-stage boot timing: belongs in the
        // engine log beside the host TIMING line.
        [self appendEngineLogSync:clean];
        return;
    }
    if ([clean isEqualToString:@"OC-BOOT-LAUNCH"]) {
        // Phase 1 is about to run the boot script: the
        // liveness clock starts here. The script's first
        // action echoes OC-BOOTSTRAP-START; if that never
        // arrives, the watchdog types diagnostics.
        self.bootLaunchAt = [NSDate date];
        self.bootProgressAt = [NSDate date];
        return;
    }
    if ([clean isEqualToString:@"OC-BOOTSTRAP-START"]) {
        self.bootScriptAlive = YES;
        self.scriptStartAt = [NSDate date];
        self.bootProgressAt = [NSDate date];
        return;
    }
    if ([clean hasPrefix:@"OC-BOOT-EXIT "]) {
        // The boot script returned. With the server
        // listening this is the normal end of phase 1;
        // without it, the script stopped early — its own
        // ERROR line fails the boot by name when it
        // printed one, and this handler covers the exit
        // that printed nothing.
        long rc = (long)[[clean substringFromIndex:13] integerValue];
        [self appendEngineLogSync:[NSString stringWithFormat:@"Boot script exited with code %ld", rc]];
        if (self.state == OCEngineStateStarting && !self.serverListening) {
            [self typeBootDiagnosticsWithExitRc:rc];
        }
        return;
    }
    if ([clean isEqualToString:@"OC-DIAG-DONE"]) {
        if (self.bootDiagSent && self.state == OCEngineStateStarting && !self.serverListening) {
            [self failBootWithReason:[NSString stringWithFormat:@"The boot script exited without starting the server (exit %ld)", self.bootExitRc]
                            stage:OCFailureStageServer];
        }
        return;
    }
    if ([clean hasPrefix:@"OC-RECV "]) {
        // A guest receiver is listening for a tools file:
        // phase 1's perl one-liner (boot.sh) or the boot
        // script's bundle receiver. Push the host copy.
        self.bootProgressAt = [NSDate date];
        NSArray<NSString *> *parts = [clean componentsSeparatedByString:@" "];
        if (parts.count >= 3) {
            [self pushToolsFileNamed:parts[1] toGuestPort:(uint16_t)[parts[2] intValue]];
        }
        return;
    }
    if ([clean hasPrefix:@"ERROR "]) {
        // A guest ERROR line during boot is fatal: the boot
        // script prints it and exits, so waiting longer
        // only freezes the startup percent (2026-12-07:
        // the fetch failed in the guest, the window sat at
        // 5% with no named error). Name the failure and
        // stop. After the server is listening, ERROR lines
        // stay status text (a TUI or tool complaint is not
        // a boot failure).
        if (self.state == OCEngineStateStarting && !self.serverListening) {
            NSString *body = [clean substringFromIndex:6];
            // The boot script tags fatal errors with their
            // stage ("ERROR [bridge] ...") so the headline
            // names the stage that failed. Untagged lines
            // (phase 1's typed errors) fall back to keyword
            // mapping. The old mapping lumped socat/vsock
            // into "tools", headlining a bridge failure as
            // a download failure (2026-12-08).
            OCFailureStage stage = OCFailureStageEngine;
            static NSDictionary<NSString *, NSNumber *> *stageTags;
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                stageTags = @{@"[download] ": @(OCFailureStageDownload),
                              @"[tools] ": @(OCFailureStageTools),
                              @"[bridge] ": @(OCFailureStageBridge),
                              @"[server] ": @(OCFailureStageServer),
                              @"[engine] ": @(OCFailureStageEngine)};
            });
            for (NSString *tag in stageTags) {
                if ([body hasPrefix:tag]) {
                    stage = (OCFailureStage)stageTags[tag].integerValue;
                    body = [body substringFromIndex:tag.length];
                    break;
                }
            }
            if (stage == OCFailureStageEngine) {
                if ([body containsString:@"socat"] || [body containsString:@"vsock"]) stage = OCFailureStageBridge;
                else if ([body containsString:@"download"] || [body containsString:@"receive"] ||
                         [body containsString:@"receiver"] || [body containsString:@"damaged"]) stage = OCFailureStageDownload;
                else if ([body containsString:@"Server"] || [body containsString:@"server config"]) stage = OCFailureStageServer;
                else if ([body containsString:@"tools"] || [body containsString:@"packages"]) stage = OCFailureStageTools;
            }
            // "Couldn't download the tools — the guest
            // didn't receive them. Tap Try Again": the
            // detail after the dash is the reason; the
            // Try Again tail is the button's job, not
            // text. "The tools download is damaged — tap
            // Try Again" has no detail after the dash, so
            // the head is the reason.
            NSString *reason = body;
            NSRange dash = [body rangeOfString:@" — "];
            if (dash.location != NSNotFound) {
                NSString *tail = [body substringFromIndex:dash.location + dash.length];
                reason = [tail.lowercaseString hasPrefix:@"tap try again"]
                    ? [body substringToIndex:dash.location] : tail;
            }
            for (NSString *suffix in @[@" and tap Try Again", @" — tap Try Again", @" Tap Try Again", @". Tap Try Again", @" tap Try Again"]) {
                if ([reason hasSuffix:suffix]) reason = [reason substringToIndex:reason.length - suffix.length];
            }
            if (reason.length) {
                reason = [[[reason substringToIndex:1] uppercaseString] stringByAppendingString:[reason substringFromIndex:1]];
            }
            if ([body isEqualToString:@"boot script missing"]) {
                reason = @"The boot script didn't reach the guest";
                stage = OCFailureStageDownload;
            }
            if ([body isEqualToString:@"Server did not start"]) {
                reason = @"The server didn't start in the guest";
            }
            [self failBootWithReason:reason.length ? reason : body stage:stage];
        } else {
            [self setServeProgress:self.serveProgressValue status:clean];
        }
        return;
    }
}

// Guest console output arrives here from KernGlue (runtime thread).
// The text is appended to the guest console log, and complete lines
// are parsed for progress. The password never reaches this method:
// the bootstrap types it with echo off, and KernGlue redacts it.
- (void)handleGuestConsoleText:(NSString *)text {
    if (!text.length) return;
    NSString *copy = [text copy];
    __weak typeof(self) weakSelf = self;
    dispatch_async(OCEngineLogQueue(), ^{
        NSString *path = [[weakSelf engineDirectory] stringByAppendingPathComponent:@"guest.log"];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:[path stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
        NSData *data = [copy dataUsingEncoding:NSUTF8StringEncoding];
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!fh) {
            [data writeToFile:path atomically:NO];
        } else {
            [fh seekToEndOfFile];
            [fh writeData:data];
            unsigned long long size = [fh offsetInFile];
            [fh closeFile];
            // Same 512 KB cap as the engine log: a chatty guest
            // console must not grow this file forever.
            if (size > 512 * 1024) OCEngineCapLogFileToTail(path);
        }
        NSMutableString *partial = OCEngineConsolePartial();
        [partial appendString:copy];
        // The shell prompt has no trailing newline, so it sits in
        // the partial buffer until the next line arrives — it
        // never reaches handleGuestConsoleLine on its own. Count
        // fresh prompt occurrences in the raw stream instead:
        // the prompt string survives ANSI codes (it appears
        // literally in the raw prompt bytes). The 11-char tail
        // carries a prompt split across chunks without counting
        // a completed one twice. The serial paces the phase 1
        // group send (notePhase1PromptActivity) and keeps the
        // shell-prompt gate (noteShellPromptSeen).
        __weak typeof(self) weakPrompt = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) promptSelf = weakPrompt;
            if (!promptSelf) return;
            NSString *window = [(promptSelf.phase1PromptTail ?: @"") stringByAppendingString:copy];
            NSUInteger found = 0;
            NSRange search = NSMakeRange(0, window.length);
            while (search.length > 0) {
                NSRange hit = [window rangeOfString:@"termx@iphone" options:0 range:search];
                if (hit.location == NSNotFound) break;
                found++;
                search.location = hit.location + hit.length;
                search.length = window.length - search.location;
            }
            promptSelf.phase1PromptTail = window.length > 11 ? [window substringFromIndex:window.length - 11] : window;
            if (found > 0) {
                promptSelf.phase1PromptSerial += found;
                [promptSelf noteShellPromptSeen];
                [promptSelf notePhase1PromptActivity];
            }
        });
        while (YES) {
            NSRange nl = [partial rangeOfString:@"\n"];
            if (nl.location == NSNotFound) break;
            NSString *line = [[partial substringToIndex:nl.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            [partial deleteCharactersInRange:NSMakeRange(0, nl.location + 1)];
            if (!line.length) continue;
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            dispatch_async(dispatch_get_main_queue(), ^{ [strongSelf handleGuestConsoleLine:line]; });
        }
    });
}

#pragma mark - First-launch setup (guest image download)

+ (NSError *)setupErrorWithCode:(NSInteger)code message:(NSString *)message {
    return [NSError errorWithDomain:@"OCEngine" code:code
                         userInfo:@{NSLocalizedDescriptionKey: message ?: @"Setup failed"}];
}

- (BOOL)guestImageInstalled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kGuestImageInstalled];
}

- (void)runFirstLaunchSetupWithProgress:(void (^)(double, NSString *, long long, long long, NSInteger, NSInteger))progress
                             completion:(void (^)(BOOL, NSError * _Nullable))completion {
    // Coalesce concurrent setups: a second call while one is in
    // flight is a silent no-op — no error, no log failure, no
    // state change. The in-flight attempt owns the outcome, and
    // its own completion updates the state. (Before this, the
    // second call reached installGuestTo and its "install already
    // in progress" error flipped the state to Error, killing the
    // first download's state.)
    @synchronized (self) {
        if (self.setupInFlight) return;
        self.setupInFlight = YES;
    }
    // Setup is only the prebuilt guest image. It never touches the
    // guest core: guestExecutor is nil in a build without the runtime
    // framework, and is never called here.
    [self appendEngineLogSync:@"First-launch setup started (guest image download)"];
    [self setState:OCEngineStateInstalling];
    NSString *imagePath =
#ifdef OC_KERNARIUM_LINKED
        [[OCKernGlue shared] guestImagePath];
#else
        [[[self engineDirectory] stringByAppendingPathComponent:@"guest"]
            stringByAppendingPathComponent:kOCGuestImageName];
#endif
    __weak typeof(self) weakSelf = self;
    // The image is 85% of setup; the host-side tools download
    // (boot.sh + tools.tar.xz) is the rest, so the startup
    // percent keeps moving through both downloads.
    void (^imageProgress)(double, NSString *, long long, long long, NSInteger, NSInteger) =
        ^(double fraction, NSString *step, long long received, long long total, NSInteger part, NSInteger partTotal) {
            if (progress) progress(fraction * 0.85, step, received, total, part, partTotal);
        };
    [OCGuestInstall installGuestTo:imagePath progress:imageProgress completion:^(BOOL ok, NSString *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (ok) {
            // Image in place: download the tools host-side
            // before setup completes, so the first boot
            // never needs the guest's network for them.
            [OCToolsInstall ensureToolsWithProgress:^(double fraction, NSString *step, long long received, long long total) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    strongSelf.toolsDownloadBytesReceived = received;
                    strongSelf.toolsDownloadBytesTotal = total;
                    if (progress) progress(0.85 + 0.15 * fraction, step, received, total, 0, 0);
                });
            } completion:^(BOOL toolsOk, NSString *toolsError) {
                @synchronized (strongSelf) { strongSelf.setupInFlight = NO; }
                strongSelf.toolsDownloadBytesReceived = 0;
                strongSelf.toolsDownloadBytesTotal = 0;
                if (toolsOk) {
                    strongSelf.lastFailureReason = nil;
                    strongSelf.lastFailureWasInstall = NO;
                    strongSelf.lastFailureWasTools = NO;
                    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kGuestImageInstalled];
                    // The new image is the current release: the update is
                    // done, so clear the flag BEFORE the state flips to
                    // Installed — the observer auto-starts from there, and
                    // a still-set flag would hold the fresh install.
                    strongSelf.updateAvailable = NO;
                    strongSelf.updateDownloadBytes = 0;
                    [strongSelf appendEngineLogSync:@"First-launch setup done: guest image and tools downloaded and verified"];
                    [strongSelf setState:OCEngineStateInstalled];
                    dispatch_async(dispatch_get_main_queue(), ^{ completion(YES, nil); });
                } else {
                    [strongSelf appendEngineLogSync:[NSString stringWithFormat:@"First-launch setup failed at tools: %@", toolsError ?: @"unknown"]];
                    strongSelf.lastFailureReason = toolsError ?: @"The tools couldn't be downloaded. Try again";
                    // Try Again re-enters setup (the image
                    // stage fast-paths) and retries delivery.
                    strongSelf.lastFailureWasInstall = YES;
                    strongSelf.lastFailureWasTools = YES;
                    strongSelf.lastFailureStage = OCFailureStageDownload;
                    [strongSelf setState:OCEngineStateError];
                    NSError *e = [OCEngine setupErrorWithCode:7 message:toolsError ?: @"Tools download failed"];
                    dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, e); });
                }
            }];
        } else {
            @synchronized (strongSelf) { strongSelf.setupInFlight = NO; }
            // Backstop: the installer's own in-flight guard can
            // still answer "install already in progress" if a
            // second install was started out of band. That is not
            // a failure of this attempt — the in-flight install
            // owns the state — so ignore it instead of flipping
            // to Error.
            if ([error isEqualToString:@"install already in progress"]) {
                [strongSelf appendEngineLogSync:@"First-launch setup: duplicate install ignored, the in-flight install continues"];
                return;
            }
            [strongSelf appendEngineLogSync:[NSString stringWithFormat:@"First-launch setup failed: %@", error ?: @"unknown"]];
            strongSelf.lastFailureReason = error ?: @"The system image couldn’t be installed. Try again";
            strongSelf.lastFailureWasInstall = YES;
            strongSelf.lastFailureStage = OCFailureStageInstall;
            [strongSelf setState:OCEngineStateError];
            NSError *e = [OCEngine setupErrorWithCode:6 message:error ?: @"Setup failed"];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, e); });
        }
    }];
}

#pragma mark - Start / stop / health

- (void)startEngineWithCompletion:(void (^)(BOOL, NSError * _Nullable))completion {
    // A start is always automatic now (auto-start, the health
    // timer restarting a dead guest, or a mode switch): there is
    // no manual Start and no stop flag to clear any more.
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (![d boolForKey:kGuestImageInstalled] ||
        ![[NSFileManager defaultManager] fileExistsAtPath:[self guestImagePath]]) {
        // No image (never installed, or deleted from the Files
        // app): the install state owns recovery, so this is not
        // a boot error.
        [self setState:OCEngineStateNotInstalled];
        NSError *e = [NSError errorWithDomain:@"OCEngine" code:3
                                     userInfo:@{NSLocalizedDescriptionKey: @"First launch setup has not finished yet"}];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, e); });
        return;
    }
    // Tools gate: the host copies of boot.sh + tools.tar.xz
    // must be current before any boot, because the guest
    // receives them from the host at boot and never fetches
    // them over its own network (2026-12-07: the guest-side
    // fetch died on DNS seconds after the login prompt).
    // Current tools make this a fingerprint check; stale
    // tools download here, with MB progress on the startup
    // window, before the guest boots.
    if ([OCToolsInstall toolsCurrent]) {
        [self startEngineAfterToolsWithCompletion:completion];
        return;
    }
    [self appendEngineLogSync:@"Tools download needed before start"];
    self.lastFailureReason = nil;
    self.lastFailureWasTools = NO;
    [self setState:OCEngineStateStarting];
    [self setServeProgress:0.02 status:@"Downloading tools"];
    __weak typeof(self) weakSelf = self;
    [OCToolsInstall ensureToolsWithProgress:^(double fraction, NSString *step, long long received, long long total) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.toolsDownloadBytesReceived = received;
            strongSelf.toolsDownloadBytesTotal = total;
            [strongSelf setServeProgress:0.02 + 0.10 * fraction status:step];
        });
    } completion:^(BOOL toolsOk, NSString *toolsError) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.toolsDownloadBytesReceived = 0;
        strongSelf.toolsDownloadBytesTotal = 0;
        if (toolsOk) {
            [strongSelf startEngineAfterToolsWithCompletion:completion];
        } else {
            [strongSelf failBootWithReason:toolsError ?: @"The tools couldn't be downloaded" stage:OCFailureStageDownload];
            NSError *e = [NSError errorWithDomain:@"OCEngine" code:8
                                         userInfo:@{NSLocalizedDescriptionKey: toolsError ?: @"Tools download failed"}];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, e); });
        }
    }];
}

- (void)startEngineAfterToolsWithCompletion:(void (^)(BOOL, NSError * _Nullable))completion {
#ifdef OC_KERNARIUM_LINKED
    // Lazy runtime load: the framework is dlopen'd here, on the
    // first real start — never at app launch, so a framework that
    // dies while loading kills a Start tap, not the launch. The
    // crash recorder is already installed (main), and the result
    // is logged synchronously either way.
    if (!self.guestCoreLinked) {
        [self appendEngineLogSync:@"Loading Kernarium runtime..."];
        if (![[OCKernGlue shared] ensureRuntimeLoaded]) {
            [self setState:OCEngineStateCorePending];
            NSError *e = [NSError errorWithDomain:@"OCEngine" code:4
                                         userInfo:@{NSLocalizedDescriptionKey: @"The Kernarium runtime did not load. See the engine log for the exact reason."}];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, e); });
            return;
        }
    }
#endif
    if (!self.guestCoreLinked) {
        // The guest core library is not linked in this build. The engine
        // cannot boot without it, and this method says so instead of
        // pretending the server is running.
        [self setState:OCEngineStateCorePending];
        NSError *e = [NSError errorWithDomain:@"OCEngine" code:4
                                     userInfo:@{NSLocalizedDescriptionKey: @"The engine is not ready yet in this build, so it cannot start."}];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, e); });
        return;
    }
#ifdef OC_KERNARIUM_LINKED
    // Core linked but the guest is not booted yet (first Start after a
    // relaunch): boot it first, then launch the server (and the terminal).
    // When the define is absent this block does not exist and
    // behaviour is unchanged.
    if (![OCKernGlue shared].booted) {
        [self setState:OCEngineStateStarting];
        [self setServeProgress:0.05 status:@"Starting…"];
        [self startBootWatchdogIfNeeded];
        self.bootStartedAt = [NSDate date];
        [self appendEngineLogSync:@"Guest boot started"];
        // A fresh boot means a fresh console: the shell prompt
        // sighting from any earlier boot is stale, so phase 1
        // waits for a new one (see startServeWithCompletion).
        self.shellPromptSeen = NO;
        __weak typeof(self) weakSelf = self;
        [[OCKernGlue shared] bootWithCompletion:^(BOOL ok, NSError * _Nullable error) {
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (!ok) {
                [strongSelf appendEngineLogSync:[NSString stringWithFormat:@"Guest boot failed: %@", error.localizedDescription ?: @"unknown"]];
                strongSelf.lastFailureReason = error.localizedDescription ?: @"The engine couldn’t start. Try again";
                strongSelf.lastFailureWasInstall = NO;
                [strongSelf setState:OCEngineStateError];
                dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, error); });
                return;
            }
            [strongSelf appendEngineLogSync:@"Guest boot finished"];
            [strongSelf startServeWithCompletion:completion];
        }];
        return;
    }
#endif
    [self startServeWithCompletion:completion];
}

// The serve launch itself, factored out of startEngineWithCompletion
// so the boot-on-demand path above can reuse it.
- (void)startServeWithCompletion:(void (^)(BOOL, NSError * _Nullable))completion {
#ifdef OC_KERNARIUM_LINKED
    // Generation guard: if stopEngine runs while a start is in
    // flight (health-timer restart, mode-switch restart), a late
    // console line must not mark the engine Running again or
    // restart the health timer. stopEngine bumps the generation;
    // the console feed checks state, and a start from an older
    // generation is ignored.
    self.serveGeneration++;
    NSUInteger generation = self.serveGeneration;
    self.serveProgressDone = NO;
    self.cliReady = NO;
    self.serverListening = NO;
    self.serveLaunchReported = NO;
    self.scriptStaleHandled = NO;
    // bootStartedAt/guestUpAt survive into the serve launch:
    // the boot path set them, and the host TIMING line reads
    // them at first healthy probe. Clearing them here emitted
    // total=-1ms guest-boot=-1ms on every auto-start (device
    // log 2026-12-09). A serve relaunch on a live guest keeps
    // the original boot marks; startEngine stamps a fresh
    // bootStartedAt for a fresh boot.
    self.phase1SentAt = nil;
    self.scriptStartAt = nil;
    self.listeningAt = nil;
    self.lastHealthProbeAt = nil;
    self.guestDiagnosticsFetched = NO;
    self.lastGuestDiagnosticsText = nil;
    self.guestDiagnosticsFetchAttempts = 0;
    self.guestDiagnosticsRetryPending = NO;
    self.cliBootstrapSent = NO;
    self.warmUpDone = NO;
    self.terminalBootstrapSent = NO;
    self.terminalStarting = NO;
    self.healthProbeInFlight = NO;
    self.foregroundProbeDeferred = NO;
    self.lastProbeOK = NO;
    self.serverProbeEverOK = NO;
    self.lastProbeError = nil;
    self.lastProbeLoggedError = nil;
    self.phase1Groups = nil;
    self.phase1GroupIndex = 0;
    self.phase1AwaitingPrompt = NO;
    self.phase1Complete = NO;
    self.serveRecoverySent = NO;
    self.postServeBootstrapSent = NO;
    self.diagnosticsBootstrapSent = NO;
    self.toolsPushStarted = [NSMutableSet set];
    self.pushActiveName = nil;
    self.pushLastByteAt = nil;
    self.pushSentBytes = 0;
    self.pushStallNoted = NO;
    self.pushStageStartedAt = nil;
    self.bootLaunchAt = nil;
    self.bootScriptAlive = NO;
    self.bootDiagSent = NO;
    self.bootDiagFailAt = nil;
    self.bootExitRc = 0;
    self.lastFailureWasTools = NO;
    [self setState:OCEngineStateStarting];
    [self startBootWatchdogIfNeeded];
    [self setServeProgress:0.05 status:@"Starting terminal..."];
    [self appendEngineLogSync:@"Serve launch started"];
    // The phase 1 lines are built fresh in sendPhase1IfPending
    // (phase1Lines is deterministic: same password, same
    // commands), so there is no local to hold here.
    // The password is typed with echo off (see the bootstrap) and is
    // also the glue's redact string, so it never lands in a log.
    NSString *pw = [[OCSettings shared] ensureServerPassword];
    [OCKernGlue shared].consoleRedactString = pw;
    // Phase 1 goes only into a real shell, never into getty.
    // The boot gate fires on the getty "login: " prompt
    // (KernGlue), which is not a shell: the serial getty
    // auto-logs in as termx, and the shell prompt
    // ("termx@iphone") follows ~1 s later. Typing the script
    // before that prompt eats it as login attempts (dceea4c:
    // dozens of "iphone login:" prompts on the tty1 display,
    // ending at "Password:"). So the send waits for the shell
    // prompt (see noteShellPromptSeen); if the prompt was
    // already seen (a restart on a live guest), it goes after
    // 1 s as before. A 30 s watchdog gives up with a clear
    // error instead of typing into a login prompt or waiting
    // forever.
    [self setState:OCEngineStateStarting];
    [self setServeProgress:0.05 status:@"Starting terminal..."];
    // The guest still has to boot its userland and print the
    // ready marker; give the first start 5 minutes before health
    // failures can restart the engine.
    self.healthGraceUntil = [NSDate dateWithTimeIntervalSinceNow:300];
    // The health timer starts when the guest console reports
    // "server listening" (see handleGuestConsoleLine), NOT on
    // a fixed tick: a probe fired before the server is ready
    // hangs the full request timeout through the vsock bridge
    // instead of failing fast (77b9a2f: first probe at ~6 s,
    // server ready at ~8 s, healthy at 41 s). The fallback
    // arms when the boot script reports PROGRESS 90 (serve
    // launch) — see armHealthFallback: — never during the
    // tools stage, where probes only spam bridge refusals
    // for a server that does not exist yet. A boot that
    // never reaches serve launch is owned by the progress
    // watchdog and the boot-script liveness check.
    self.phase1Pending = YES;
    self.phase1Sent = NO;
    self.phase1Generation = generation;
    if (self.shellPromptSeen) {
        // Restart on a live guest: the shell is already there.
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            [strongSelf sendPhase1IfPending];
        });
    }
    // Fresh boot: the prompt has not been seen yet, so the send
    // waits for noteShellPromptSeen. The watchdog bounds the wait.
    __weak typeof(self) weakWatchdog = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) watchdogSelf = weakWatchdog;
        if (!watchdogSelf) return;
        if (generation != watchdogSelf.serveGeneration) return;
        if (!watchdogSelf.phase1Pending || watchdogSelf.phase1Sent) return;
        watchdogSelf.phase1Pending = NO;
        [watchdogSelf appendEngineLog:@"ERROR: no shell prompt on the guest console after 30 s — the guest is at a login prompt, so the bootstrap was not sent"];
        // The guest never reached a shell: a named failure,
        // not a frozen percent.
        [watchdogSelf failBootWithReason:@"The guest didn't reach a shell prompt" stage:OCFailureStageEngine];
    });
    dispatch_async(dispatch_get_main_queue(), ^{ completion(YES, nil); });
#else
    (void)completion;
    [self setState:OCEngineStateCorePending];
    NSError *e = [NSError errorWithDomain:@"OCEngine" code:4
                                 userInfo:@{NSLocalizedDescriptionKey: @"The engine is not ready yet in this build, so it cannot start."}];
    dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, e); });
#endif
}

// The guest console showed the autologin shell prompt
// ("termx@iphone"). Called on the main queue, from the console
// text (the prompt has no trailing newline, so it is detected
// on the raw text, not on complete lines) and from complete
// console lines (the prompt prefixes every echoed command).
- (void)noteShellPromptSeen {
    if (!self.shellPromptSeen) {
        self.shellPromptSeen = YES;
        self.guestUpAt = [NSDate date];
        [self appendEngineLogSync:@"Shell prompt seen on the guest console"];
    }
    [self sendPhase1IfPending];
}

// Send phase 1 if it is still pending for this serve attempt.
// Idempotent: the 1 s timer, the prompt detection, and the
// watchdog can all reach it, but the script goes once. The
// lines go in prompt-awaited groups (sendNextPhase1Group), not
// as one typed block: the block form overflowed the console
// input path while the shell blocked in `systemctl stop`, and
// the dropped bytes corrupted the serve launch (f114063).
- (void)sendPhase1IfPending {
    if (!self.phase1Pending || self.phase1Sent) return;
    if (self.phase1Generation != self.serveGeneration) return;
    self.phase1Sent = YES;
    self.phase1Pending = NO;
    self.phase1Groups = [self buildPhase1Groups];
    self.phase1GroupIndex = 0;
    NSUInteger totalBytes = 0;
    for (NSString *group in self.phase1Groups) totalBytes += [group lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    self.phase1SentAt = [NSDate date];
    [self appendEngineLogSync:@"Phase 1 sent (shell prompt seen)"];
    [self appendEngineLogSync:[NSString stringWithFormat:@"Phase 1: %lu groups, %lu bytes", (unsigned long)self.phase1Groups.count, (unsigned long)totalBytes]];
    [self sendNextPhase1Group];
}

// Send the next phase 1 group, then wait for the shell to
// print a fresh prompt before sending the one after it. The
// prompt serial at send time is the baseline: any later
// prompt means the shell consumed input and is ready again.
// A 3 s timeout advances anyway, so a dropped console chunk
// cannot stall the boot. Phase 1 is a single group now (the
// boot-script invocation); the grouping stays as the guard
// that keeps any future line from outgrowing the console.
- (void)sendNextPhase1Group {
    if (self.phase1Generation != self.serveGeneration) return;
    if (self.state == OCEngineStateStopped) return;
    if (self.phase1GroupIndex >= self.phase1Groups.count) {
        self.phase1AwaitingPrompt = NO;
        self.phase1Complete = YES;
        [self appendEngineLogSync:@"Phase 1 fully sent"];
        return;
    }
    NSString *group = self.phase1Groups[self.phase1GroupIndex];
    NSUInteger sentIndex = self.phase1GroupIndex;
    NSUInteger generation = self.serveGeneration;
    self.phase1GroupIndex++;
    self.phase1PromptSerialAtSend = self.phase1PromptSerial;
    self.phase1AwaitingPrompt = self.phase1GroupIndex < self.phase1Groups.count;
    self.bootProgressAt = [NSDate date];
    [[OCKernGlue shared] sendConsoleText:group];
    if (!self.phase1AwaitingPrompt) {
        self.phase1Complete = YES;
        [self appendEngineLogSync:@"Phase 1 fully sent"];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (generation != strongSelf.serveGeneration) return;
        if (!strongSelf.phase1AwaitingPrompt) return;
        if (strongSelf.phase1GroupIndex != sentIndex + 1) return;
        [strongSelf appendEngineLogSync:[NSString stringWithFormat:@"Phase 1 group %lu prompt timeout, continuing", (unsigned long)(sentIndex + 1)]];
        [strongSelf sendNextPhase1Group];
    });
}

// A fresh shell prompt reached the console stream. If a phase
// 1 group is waiting on it, send the next group now.
- (void)notePhase1PromptActivity {
    if (!self.phase1AwaitingPrompt) return;
    if (self.phase1Generation != self.serveGeneration) return;
    if (self.phase1PromptSerial <= self.phase1PromptSerialAtSend) return;
    [self sendNextPhase1Group];
}

// Health-probe fallback, armed by PROGRESS 90 (serve
// launch reported): if the "server listening" console
// marker never arrives (the console has dropped output
// before), start the health timer anyway 20 s after serve
// launch so the engine cannot stall forever. Probes never
// run during the tools stage.
- (void)armHealthFallback:(NSUInteger)generation {
    __weak typeof(self) weakFallback = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) fallbackSelf = weakFallback;
        if (!fallbackSelf) return;
        if (generation != fallbackSelf.serveGeneration) return;
        if (fallbackSelf.state == OCEngineStateStopped) return;
        if (fallbackSelf.healthTimer) return;
        [fallbackSelf appendEngineLog:@"Health timer fallback: no server listening marker in 20 s"];
        [fallbackSelf startHealthTimer];
        // The marker never arrived inside the health-probe
        // window: give the guest curl loop a little longer,
        // then type the recovery lines so the log names the
        // serve failure (scheduleServeRecoveryCheck).
        [fallbackSelf scheduleServeRecoveryCheck:generation];
    });
}

// Recovery diagnostics: the "server listening" marker never
// arrived inside the health-probe window. Type two short
// lines so the guest console (and the next device log) names
// the serve failure directly: the serve log tail and the
// listening sockets. The lines queue behind the guest curl
// loop if it is still running and execute when it ends. At
// most once per serve generation; if phase 1 is still
// sending, the check reschedules once instead of interleaving
// with the group send.
- (void)scheduleServeRecoveryCheck:(NSUInteger)generation {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (generation != strongSelf.serveGeneration) return;
        if (strongSelf.state == OCEngineStateStopped) return;
        if (strongSelf.serverListening || strongSelf.serveRecoverySent) return;
        if (!strongSelf.phase1Complete) {
            [strongSelf scheduleServeRecoveryCheck:generation];
            return;
        }
        // The boot script is still reporting progress (the
        // first-boot tool install): recovery diagnostics would
        // queue behind it and name nothing. Wait for quiet.
        if (strongSelf.lastProgressAt && [[NSDate date] timeIntervalSinceDate:strongSelf.lastProgressAt] < 90) {
            [strongSelf scheduleServeRecoveryCheck:generation];
            return;
        }
        strongSelf.serveRecoverySent = YES;
        [strongSelf appendEngineLog:@"Serve recovery: no server listening marker, asking the guest for the boot and serve logs"];
        [[OCKernGlue shared] sendConsoleText:@"tail -n 50 /tmp/opencode-boot.log\n"];
        [[OCKernGlue shared] sendConsoleText:@"cat /tmp/opencode-serve.log\n"];
        [[OCKernGlue shared] sendConsoleText:@"ss -ltn\n"];
    });
}

// Phase 1 lines grouped to at most 512 typed bytes each. The
// password group keeps stty -echo before the export and stty
// echo after it: grouping is greedy over the line list, and
// the first four lines total ~120 bytes, so they always land
// in one group.
- (NSArray<NSString *> *)buildPhase1Groups {
    return [self buildGroupsForLines:[self phase1Lines]];
}

- (NSArray<NSString *> *)buildGroupsForLines:(NSArray<NSString *> *)lines {
    NSMutableArray<NSString *> *groups = [NSMutableArray array];
    NSMutableString *current = [NSMutableString string];
    NSUInteger currentBytes = 0;
    for (NSString *line in lines) {
        NSUInteger lineBytes = [line lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (currentBytes > 0 && currentBytes + lineBytes > 512) {
            [groups addObject:[current copy]];
            [current setString:@""];
            currentBytes = 0;
        }
        [current appendString:line];
        currentBytes += lineBytes;
    }
    if (currentBytes > 0) [groups addObject:[current copy]];
    return groups;
}

// Phase 1: short typed lines that receive (when stale) and
// invoke the boot script. All boot logic — the first-boot
// tool install, home migration, config migration, the
// service config, the serve launch and its listening check
// — lives in /usr/local/bin/opencode-boot.sh in the overlay
// (fixture-tested in rootfs-build). Typed multi-line scripts
// lose whole groups on the serial console while the shell
// is busy with a slow line: device logs 2026-12-06 show
// the mkdir/config group and the serve launch swallowed, so
// the server never started. Each line here stays under 256
// bytes and groups are prompt-awaited, so a slow receive
// cannot swallow the invocation behind it. Typed at the
// autologin shell (serial console ttyS0) after the shell
// prompt ("termx@iphone"); typing before the prompt eats
// the script as login attempts (dceea4c). Everything that
// can wait until the server is healthy — the tools check,
// the socat tuning swap, app.py, the PERF probes — lives in
// postServeBootstrap, delivered as a file. CI asserts each
// line stays under 256 bytes, groups under 512, and the
// payload parses with bash -n
// (scripts/check-engine-bootstrap.py).
//
// Password: typed with echo off (`stty -echo` first), so the
// tty never echoes it back into the console transcript the
// app logs. The password is 32 hex chars, so it cannot break
// the quoting. The boot script reads it from the exported
// variable; the literal never lands in the transcript again.
- (NSArray<NSString *> *)phase1Lines {
    NSString *pw = [[OCSettings shared] ensureServerPassword];
    NSString *quotedPw = [pw stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
    // The base image is the plain TermX slim image and carries
    // no boot script; the script lives in the overlay at
    // /usr/local/bin/opencode-boot.sh. The app downloads it
    // host-side (OCToolsInstall, pinned hash below) and pushes
    // it to the guest over the vsock bridge when the overlay
    // copy is missing or stale: phase 1 starts an
    // accept-loop perl receiver on guest port 4097, echoes
    // OC-RECV, and the host pushes the bytes until the
    // receiver's hash check replies OK (see
    // pushToolsFileNamed). The
    // guest never fetches the script over its own network —
    // 2026-12-07 the guest-side GitHub fetch ran ~1 s after
    // the login prompt, before DNS settled, and the boot died
    // silently. The hash compare doubles as the version and
    // integrity check: a current script needs no transfer, so
    // later boots work offline, and the received copy replaces
    // the live script only after its hash verifies. Script
    // fixes ship as a new release tag and a new pin in
    // OCToolsInstall.
    return @[
        @"stty -echo\n",
        [NSString stringWithFormat:@"export OPENCODE_SERVER_PASSWORD='%@'\n", quotedPw],
        @"stty echo\n",
        [NSString stringWithFormat:@"cd /usr/local/bin;H=%@;S=%lld;R=0\n", kOCBootScriptSHA256, kOCBootScriptSize],
        @"[ \"$(sha256sum opencode-boot.sh 2>/dev/null|cut -d' ' -f1)\" = $H ]||R=1\n",
        // Warm-first split: when the overlay script is
        // current, launch it at once — the whole warm
        // phase 1 is two prompt-awaited groups. The
        // receiver lines are typed only when the guest
        // answers OC-SCRIPT-STALE (phase1ReceiverLines),
        // so a warm boot never pays their prompt round
        // trips (2026-12-08: every typed line costs a
        // console round trip, and the old single list
        // typed ~14 lines before the script could start).
        // Run the script from /tmp (tmpfs), not from the
        // overlay: 2026-12-07 the t3 script exited on
        // device with no output and no boot log when run
        // from /usr/local/bin seconds after install. A
        // plain copy is a sequential read (proven by the
        // hash checks), and bash then reads the script
        // from tmpfs. OC-BOOT-LAUNCH / OC-BOOT-EXIT bracket
        // the run so the host can tell "never started"
        // from "started, then stopped" and name either.
        @"[ $R = 0 ]&&{ cp opencode-boot.sh /tmp/opencode-boot.sh&&chmod +x /tmp/opencode-boot.sh||R=2; }\n",
        @"[ $R = 0 ]&&echo OC-BOOT-LAUNCH\n",
        @"[ $R = 0 ]&&{ /tmp/opencode-boot.sh;echo \"OC-BOOT-EXIT $?\"; }\n",
        @"[ $R = 1 ]&&echo OC-SCRIPT-STALE\n",
        @"[ $R = 2 ]&&echo \"ERROR boot script missing\"\n",
    ];
}

// The stale-script receive lines, typed only after the
// guest answers OC-SCRIPT-STALE to the warm phase 1.
// Same receiver contract as before: accept-loop perl,
// readiness file before OC-RECV, exact byte count,
// hash-verified install, /tmp run copy bracketed by
// OC-BOOT-LAUNCH / OC-BOOT-EXIT. The boot.ready wait
// polls at 0.5 s (the old 2 s granularity added up to
// 2 s after the push had already landed).
- (NSArray<NSString *> *)phase1ReceiverLines {
    return @[
        // The receiver is an accept-loop perl program written
        // to /tmp/recv.pl by four short printf lines (each
        // typed while the shell is idle at its prompt). It
        // signals readiness with a file after listen() —
        // OC-RECV goes out only once the port accepts, so
        // the host never pushes at a socket that is not
        // bound yet — reads exactly the expected byte count
        // (the verdict never waits for EOF to cross the
        // bridge), hash-checks every received copy, replies
        // OK only on a match (BAD otherwise, then accepts
        // again), and on OK installs the script itself
        // (install + /tmp/boot.ready), so no shell line
        // after the long wait carries the install. The
        // 1c345aa one-connection receiver could be burned
        // by a refused bridge stream and never accept
        // again; the 9e3521d receiver echoed OC-RECV before
        // perl bound the port, burning attempt 1.
        @"[ $R = 1 ]&&printf '%s' 'use IO::Socket::INET;$SIG{PIPE}='IGNORE';$SIG{ALRM}=sub{exit 2};alarm 240;$s=IO::Socket::INET->new(LocalPort=>$ARGV[0],Listen=>5,ReuseAddr=>1)or die;open(R,\">\",\"/tmp/recv.ready\");close R;' >/tmp/recv.pl\n",
        @"[ $R = 1 ]&&printf '%s' 'while($c=$s->accept){open(F,\">\",$ARGV[1]);$g=0;while($g<$ARGV[3]){$n=sysread($c,$b,65536);last if !$n;syswrite(F,$b);$g+=$n}close F;' >>/tmp/recv.pl\n",
        @"[ $R = 1 ]&&printf '%s' '$h=`sha256sum $ARGV[1]`;if($g==$ARGV[3]&&$h=~/^$ARGV[2]/&&system(\"sudo install -m 0755 $ARGV[1] /usr/local/bin/opencode-boot.sh\")==0){print $c \"OK\\n\";close $c;' >>/tmp/recv.pl\n",
        @"[ $R = 1 ]&&printf '%s' 'open(R,\">\",\"/tmp/boot.ready\");close R;exit 0}print $c \"BAD\\n\";close $c}' >>/tmp/recv.pl\n",
        @"[ $R = 1 ]&&pkill -f /tmp/recv.pl 2>/dev/null;rm -f /tmp/boot.ready /tmp/recv.ready /tmp/boot.sh.new;setsid perl /tmp/recv.pl 4097 /tmp/boot.sh.new $H $S >/tmp/recv.log 2>&1 </dev/null &\n",
        @"[ $R = 1 ]&&for i in $(seq 25);do [ -f /tmp/recv.ready ]&&break;sleep 0.2;done\n",
        @"[ $R = 1 ]&&{ [ -f /tmp/recv.ready ]&&echo OC-RECV boot.sh 4097||echo \"ERROR Couldn't download the tools — the guest receiver didn't start\"; }\n",
        // The wait prints PROGRESS so the startup window
        // and the progress watchdog see real life; the
        // ERROR echo rides in the line right after the
        // wait, and the host push fails the boot by name
        // on its own bound long before this expires.
        @"[ $R = 1 ]&&for i in $(seq 240);do [ -f /tmp/boot.ready ]&&break;[ $((i%4)) = 0 ]&&echo \"PROGRESS 12 Waiting for tools\";sleep 0.5;done\n",
        @"[ $R = 1 ]&&{ [ -f /tmp/boot.ready ]&&R=0||echo \"ERROR Couldn't download the tools — the guest didn't receive the boot script\"; }\n",
        // Run the script from /tmp (tmpfs), not from the
        // overlay: 2026-12-07 the t3 script exited on
        // device with no output and no boot log when run
        // from /usr/local/bin seconds after install. A
        // plain copy is a sequential read (proven by the
        // hash checks), and bash then reads the script
        // from tmpfs. OC-BOOT-LAUNCH / OC-BOOT-EXIT bracket
        // the run so the host can tell "never started"
        // from "started, then stopped" and name either.
        @"[ $R = 0 ]&&{ cp opencode-boot.sh /tmp/opencode-boot.sh&&chmod +x /tmp/opencode-boot.sh||R=2; }\n",
        @"[ $R = 0 ]&&echo OC-BOOT-LAUNCH\n",
        @"[ $R = 0 ]&&{ /tmp/opencode-boot.sh;echo \"OC-BOOT-EXIT $?\"; }\n",
        @"[ $R = 2 ]&&echo \"ERROR boot script missing\"\n",
    ];
}

// Post-serve tuning: everything phase 1 used to carry that
// can wait until the server answers. Delivered as a file
// through the server's file API after the first healthy
// probe; only `sh /tmp/post-serve-bootstrap.sh` is typed.
// The socat swap briefly restarts the guest-side proxies
// after the server is already healthy; host bridge
// connections are per-connection, so the restart is safe.
// Echo markers match the old phase 1 strings exactly, so
// device logs stay comparable across builds.
- (NSString *)postServeBootstrap {
    NSMutableString *b = [NSMutableString string];
    // Serve runs as root (phase 1 launches it with sudo), so
    // the file routes and shells have full read/write. Prove
    // it in the log from the serve process itself.
    [b appendString:@"sp=$(pgrep -f 'opencode serve' | head -n1); echo \"Serve user: $(ps -o user= -p $sp 2>/dev/null || echo unknown)\"\n"];
    // The boot script installed the bundle tools on first
    // boot; the apt extras (git, python3, jq, rg) install
    // in the background after serve is up, so their
    // absence here is a state, not an error: report core
    // ready / extras installing / extras ready honestly.
    // A missing core tool (node, opencode, socat) is a
    // real defect and keeps its ERROR. gh and bun are not
    // in the bundle: the agent installs them on demand.
    [b appendString:@"for t in git python3 jq rg socat node opencode; do command -v $t >/dev/null 2>&1 || echo \"WARN tool missing: $t\"; done; if command -v node >/dev/null 2>&1 && command -v opencode >/dev/null 2>&1 && command -v socat >/dev/null 2>&1; then if [ -f /opt/opencode-tools/.apt-ready ]; then echo \"PROGRESS 89 Tools ready\"; else echo \"PROGRESS 89 Tools ready · extras installing\"; fi; else echo \"ERROR A core tool is missing (see above)\"; fi\n"];
    // The vsock proxies: replace the image's plain socat units
    // with tuned listeners (backlog 64, TCP_NODELAY, 256 KB
    // buffers) so small HTTP requests are not delayed by Nagle
    // or a shallow accept queue while the server is busy. If
    // the tuned listener does not come up, fall back to the
    // plain socat line so the bridge is never left down. The
    // fork-per-connection cost is paid once per connection;
    // NSURLSession keep-alive reuse survives the bridge, so
    // requests do not re-fork.
    [b appendString:@"timeout 10 sudo systemctl stop opencode-vsock-proxy.service opencode-vsock-proxy-8000.service 2>/dev/null || true\n"];
    [b appendString:@"sudo pkill -f 'socat VSOCK-LISTEN:4096' 2>/dev/null; sudo pkill -f 'socat VSOCK-LISTEN:8000' 2>/dev/null; true\n"];
    [b appendString:@"command -v socat >/dev/null 2>&1 && (nohup socat VSOCK-LISTEN:4096,fork,backlog=64 TCP:127.0.0.1:4096,nodelay,sndbuf=262144,rcvbuf=262144 >/tmp/vsock-4096.log 2>&1 &)\n"];
    [b appendString:@"command -v socat >/dev/null 2>&1 && (nohup socat VSOCK-LISTEN:8000,fork,backlog=64 TCP:127.0.0.1:8000,nodelay,sndbuf=262144,rcvbuf=262144 >/tmp/vsock-8000.log 2>&1 &)\n"];
    [b appendString:@"sleep 1; pgrep -f 'socat VSOCK-LISTEN:4096' >/dev/null 2>&1 && echo \"vsock proxy 4096 tuned\" || (echo \"WARN tuned vsock proxy failed, starting plain\"; nohup socat VSOCK-LISTEN:4096,fork TCP:127.0.0.1:4096 >>/tmp/vsock-4096.log 2>&1 &)\n"];
    [b appendString:@"pgrep -f 'socat VSOCK-LISTEN:8000' >/dev/null 2>&1 && echo \"vsock proxy 8000 tuned\" || (nohup socat VSOCK-LISTEN:8000,fork TCP:127.0.0.1:8000 >>/tmp/vsock-8000.log 2>&1 &)\n"];
    // The user's own app in /root/Projects: start it detached
    // whenever the engine starts, so it is up without anyone
    // typing a command. Guarded on the file existing, so a
    // missing app.py changes nothing. Run detached with nohup
    // so it survives the bootstrap shell exiting, logging to
    // /root/Projects/server.log. A failure here never blocks
    // the engine start.
    [b appendString:@"if [ -f /root/Projects/app.py ]; then if command -v python3 >/dev/null 2>&1; then (cd /root/Projects && nohup python3 app.py > server.log 2>&1 &); echo \"app.py started\"; else echo \"app.py present, python3 still installing\"; fi; else echo \"no app.py in guest\"; fi\n"];
    // Guest-side timing probes: one curl per hot endpoint,
    // written to the serve log and echoed to the console, so
    // the device log shows the server's own numbers next to
    // the app's Net: lines. These also pay the first
    // provider/model init cost inside the guest before the
    // user's first tap. The password rides the environment
    // variable only, never the transcript.
    [b appendString:@"for ep in info session model; do r=$(curl -sS --max-time 20 -o /dev/null -w '%{http_code} %{time_total}' -u \"opencode:$OPENCODE_SERVER_PASSWORD\" \"http://127.0.0.1:4096/api/$ep\" 2>/dev/null || echo '000 0'); echo \"PERF guest /api/$ep $r\" | tee -a /tmp/opencode-serve.log; done\n"];
    return b;
}

// Phase 2: everything after the server is up, split in three.
// The post-serve tuning script goes first (tools check, socat
// swap, app.py, PERF probes — moved out of phase 1 so the
// typed boot script stays small); the diagnostics half goes
// after it, so its first snapshot already carries the PERF
// lines; the TUI half (terminalBootstrap) goes only on first
// Terminal open, so the TUI never competes with serve at
// boot. All are sent after the /api/info probe first
// succeeds, so the guest shell is idle at its prompt and
// consumes each line as it arrives. The TUI script's poll
// loop keeps the console shell in the foreground until the
// TUI exits.
// Phase 2b delivery: the CLI script goes to the guest as a
// file, not as typed console input. Typing a multi-KB script
// into the tty dropped bytes even into an idle shell (df597d2
// logs: the diag-snapshot heredoc opener was lost so the script
// was never written, the fbdev.conf heredoc was mangled, and the
// ai.opencode line was split mid-flag — `--disable-gpu` became
// `--disable-` plus a `gpu` command that exited 127, so the
// desktop never started). The server is already proven up by
// the /api/info probe, and its POST /api/experimental/fs/write
// endpoint writes raw bytes to an absolute path (the desktop
// app uploads attachments through it; the 2.3.0 server in the
// guest has it). Only one short line is ever typed:
// `sh /tmp/diag-bootstrap.sh`. The script's heredocs are
// read from the file by sh, not from the tty, so they cannot
// be split. If the write fails the old console typing is the
// fallback, so a surprise in the experimental endpoint leaves
// the CLI delayed rather than unlaunched.
// Send the CLI bootstrap (phase 2) once, if it has not been
// sent yet for this serve attempt. Called from the health timer
// on the first healthy probe: whichever fires first sends it,
// the others are no-ops. Main queue only, so the check-and-set
// cannot race.
//
// Deferral: the post-serve and diagnostics bootstraps write
// files through the server and run guest work while serve is
// still burning its first-minute CPU on provider init
// (167% in the 2026-12-09 log, model-list 14.3 s). They fire
// when warm-up completes, never inside the first 15 s after
// listening, and no later than 60 s after listening even if
// warm-up is still running.
- (void)deliverCliBootstrapIfNeeded {
    if (self.cliBootstrapSent) return;
    if (self.state == OCEngineStateStopped) return;
    self.cliBootstrapSent = YES;
    NSDate *listening = self.listeningAt ?: [NSDate date];
    NSTimeInterval sinceListening = [[NSDate date] timeIntervalSinceDate:listening];
    NSTimeInterval delay = sinceListening < 15.0 ? 15.0 - sinceListening : 0;
    if (delay > 0) {
        [self appendEngineLog:[NSString stringWithFormat:@"Post-serve bootstrap deferred %.0f s (serve warm-up window)", delay]];
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.state == OCEngineStateStopped) return;
        [strongSelf deliverPostServeBootstrap];
    });
    // 60 s backstop for diagnostics: if warm-up outlasts it,
    // diagnostics still land (they are how a wedged serve
    // gets named), just never inside the first 15 s.
    NSTimeInterval diagDelay = 60.0 - sinceListening;
    if (diagDelay < 15.0) diagDelay = 15.0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(diagDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.state == OCEngineStateStopped) return;
        if (strongSelf.diagnosticsBootstrapSent) return;
        [strongSelf appendEngineLog:@"Diagnostics bootstrap backstop (60 s after listening)"];
        [strongSelf deliverDiagnosticsBootstrap];
    });
}

// Post-serve tuning delivery: file through the server API,
// one typed `sh` line, console typing only as the fallback.
// Diagnostics follow 5 s later so the PERF probes land in
// the serve log before the first diagnostics snapshot reads
// them.
- (void)deliverPostServeBootstrap {
    if (self.postServeBootstrapSent) return;
    self.postServeBootstrapSent = YES;
    OCSettings *settings = [OCSettings shared];
    OCServerClient *client = [[OCServerClient alloc] initWithServerURL:settings.serverURL password:[settings serverPassword]];
    NSData *data = [[self postServeBootstrap] dataUsingEncoding:NSUTF8StringEncoding];
    __weak typeof(self) weakSelf = self;
    [client writeFileAtPath:@"/tmp/post-serve-bootstrap.sh" content:data completion:^(NSString * _Nullable resolvedPath, NSError * _Nullable error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.state == OCEngineStateStopped) return;
        if (!error && resolvedPath.length) {
            [strongSelf appendEngineLog:@"Post-serve bootstrap started"];
            [[OCKernGlue shared] sendConsoleText:@"sh /tmp/post-serve-bootstrap.sh"];
        } else {
            [strongSelf appendEngineLog:[NSString stringWithFormat:@"Post-serve bootstrap write failed (%@), falling back to console", error ? error.localizedDescription : @"no path"]];
            [[OCKernGlue shared] sendConsoleText:[strongSelf postServeBootstrap]];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            typeof(self) innerSelf = weakSelf;
            if (!innerSelf) return;
            if (innerSelf.state == OCEngineStateStopped) return;
            [innerSelf deliverDiagnosticsBootstrap];
        });
    }];
}

- (BOOL)terminalReady { return self.cliReady; }

- (void)startTerminalIfNeeded {
    // Lazy TUI: the TUI process burned 50-63% guest CPU from
    // boot while serve sat at 119-136%, and simple chat
    // requests timed out behind it. The TUI now starts only
    // when the user opens the Terminal view. Engine-running
    // state is server health, so nothing else waits on this.
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self startTerminalIfNeeded]; });
        return;
    }
    if (self.state == OCEngineStateStopped) return;
    if (self.cliReady || self.terminalStarting || self.terminalBootstrapSent) return;
    self.terminalBootstrapSent = YES;
    self.terminalStarting = YES;
    [self appendEngineLog:@"Terminal start requested (lazy TUI)"];
    [self deliverTerminalBootstrap];
}

- (void)runWarmUpIfNeeded {
    if (self.warmUpDone) return;
    self.warmUpDone = YES;
    NSDate *startedAt = [NSDate date];
    [self appendEngineLog:@"Warm-up: start (sessions, then models)"];
    OCSettings *settings = [OCSettings shared];
    OCServerClient *client = [[OCServerClient alloc] initWithServerURL:settings.serverURL password:[settings serverPassword]];
    __weak typeof(self) weakSelf = self;
    [client listSessionsWithCompletion:^(NSArray * _Nullable sessions, NSError * _Nullable error) {
        (void)sessions;
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.state == OCEngineStateStopped) return;
        if (error) [strongSelf appendEngineLog:[NSString stringWithFormat:@"Warm-up: sessions failed (%@)", error.localizedDescription ?: @"unknown"]];
        [client listModelsWithCompletion:^(NSArray * _Nullable models, NSError * _Nullable modelError) {
            (void)models;
            typeof(self) innerSelf = weakSelf;
            if (!innerSelf) return;
            if (innerSelf.state == OCEngineStateStopped) return;
            long long ms = (long long)llround(-[startedAt timeIntervalSinceNow] * 1000.0);
            if (modelError) [innerSelf appendEngineLog:[NSString stringWithFormat:@"Warm-up: models failed (%@)", modelError.localizedDescription ?: @"unknown"]];
            [innerSelf appendEngineLog:[NSString stringWithFormat:@"Warm-up: done ms=%lld", ms]];
            // Diagnostics go after warm-up so the snapshot loop
            // never competes with the first user-visible fetches.
            [innerSelf deliverCliBootstrapIfNeeded];
        }];
    }];
}

- (void)deliverDiagnosticsBootstrap {
    if (self.diagnosticsBootstrapSent) return;
    self.diagnosticsBootstrapSent = YES;
    OCSettings *settings = [OCSettings shared];
    OCServerClient *client = [[OCServerClient alloc] initWithServerURL:settings.serverURL password:[settings serverPassword]];
    NSData *data = [[self diagnosticsBootstrap] dataUsingEncoding:NSUTF8StringEncoding];
    __weak typeof(self) weakSelf = self;
    [client writeFileAtPath:@"/tmp/diag-bootstrap.sh" content:data completion:^(NSString * _Nullable resolvedPath, NSError * _Nullable error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.state == OCEngineStateStopped) return;
        if (!error && resolvedPath.length) {
            [strongSelf appendEngineLog:@"Diagnostics bootstrap started"];
            [[OCKernGlue shared] sendConsoleText:@"sh /tmp/diag-bootstrap.sh"];
            [strongSelf fetchGuestDiagnosticsIfNeeded];
            return;
        }
        [strongSelf appendEngineLog:[NSString stringWithFormat:@"Diagnostics bootstrap write failed (%@), falling back to console", error ? error.localizedDescription : @"no path"]];
        [[OCKernGlue shared] sendConsoleText:[strongSelf diagnosticsBootstrap]];
        [strongSelf fetchGuestDiagnosticsIfNeeded];
    }];
}

- (void)deliverTerminalBootstrap {
    OCSettings *settings = [OCSettings shared];
    OCServerClient *client = [[OCServerClient alloc] initWithServerURL:settings.serverURL password:[settings serverPassword]];
    NSData *data = [[self terminalBootstrap] dataUsingEncoding:NSUTF8StringEncoding];
    __weak typeof(self) weakSelf = self;
    [client writeFileAtPath:@"/tmp/terminal-bootstrap.sh" content:data completion:^(NSString * _Nullable resolvedPath, NSError * _Nullable error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.state == OCEngineStateStopped) return;
        if (!error && resolvedPath.length) {
            [strongSelf appendEngineLog:@"Terminal launch started"];
            [[OCKernGlue shared] sendConsoleText:@"sh /tmp/terminal-bootstrap.sh"];
            return;
        }
        [strongSelf appendEngineLog:[NSString stringWithFormat:@"Terminal bootstrap write failed (%@), falling back to console", error ? error.localizedDescription : @"no path"]];
        [[OCKernGlue shared] sendConsoleText:[strongSelf terminalBootstrap]];
    }];
}

- (NSString *)diagnosticsBootstrap {
    NSMutableString *b = [NSMutableString string];
    // The CLI session, started here instead of through the
    // opencode-desktop systemd service: the service is disabled
    // at boot (rootfs-build) and the desktop is gone (2026-11-26:
    // the user replaced it with the CLI TUI, which is lite). The
    // TUI runs on tty1 (see below), not on this script's tty:
    // this script runs in the autologin termx shell on the
    // serial console (ttyS0), which the user never sees, while
    // the Terminal view shows the framebuffer (tty1). No Xorg,
    // no openbox, no Electron: the whole desktop stack is
    // deleted from the bootstrap (it stays in git history and
    // in the image; the image slimming is a separate follow-up).
    // Leftovers are killed first so a restart is clean: a stale
    // diagnostics loop from a previous boot would keep writing
    // the previous boot's state over the new one.
    // No `systemctl stop opencode-desktop` here: the service is
    // disabled at boot (rootfs-build), so there is nothing to
    // stop — and on 977334d the shell never got past that line
    // (systemctl can block on D-Bus/systemd for up to 90 s),
    // so X never started and no diagnostics file was written.
    // The pkill line below already kills any stray processes.
    [b appendString:@"sudo pkill -f diag-loop.sh 2>/dev/null; true\n"];
    // Diagnostics that survive: the console drops output once
    // the TUI takes over (alternate screen), so the diagnostics
    // must not wait for the TUI. Write them as a script
    // (/tmp/diag-snapshot.sh), run it once now — the file exists
    // within ~20 s of serve start, so the server fetch finds
    // it — and re-run it every 10 s in the background so it
    // stays fresh. The file is the durable copy; the console
    // cannot carry it after the TUI starts.
    // The snapshot reports the server and the TUI, not Xorg:
    // pgrep names both processes, and the loop heartbeat names
    // whether the loop itself is alive. The serve log tail is
    // the server's own record: the last 30 lines, cut to 200
    // chars each, so a provider error the server logged (a
    // rate limit, a failed model call) reaches the engine log
    // instead of only the one "server listening" line.
    [b appendString:@"cat > /tmp/diag-snapshot.sh <<'EOF'\n"];
    [b appendString:@"#!/bin/sh\n"];
    [b appendString:@"{ echo \"--- cli diagnostics ---\"\n"];
    [b appendString:@"echo \"Active VT: $(cat /sys/class/tty/tty0/active 2>/dev/null || echo unknown)\"\n"];
    [b appendString:@"ps aux | grep -E \"opencode\" | grep -v grep\n"];
    [b appendString:@"echo \"DIAG server: $(pgrep -f 'opencode serve' >/dev/null 2>&1 && echo running || echo down)\"\n"];
    [b appendString:@"echo \"DIAG tui: $(pgrep -f '^opencode$' >/dev/null 2>&1 && echo running || echo down)\"\n"];
    [b appendString:@"echo \"DIAG serve log tail:\"\n"];
    // tr keeps \12 (newline) here: without it the tail would
    // collapse into one line. Each line is cut to 200 chars
    // and prefixed, so the block stays bounded in the log.
    [b appendString:@"tail -100 /tmp/opencode-serve.log 2>/dev/null | tr -cd '\\11\\12\\40-\\176' | cut -c1-200 | sed 's/^/DIAG serve: /'\n"];
    // The phase 1 PERF probes, carried into every snapshot so
    // a diagnostics fetch shows the guest-side endpoint
    // timings even when the console line was dropped.
    [b appendString:@"grep 'PERF guest' /tmp/opencode-serve.log 2>/dev/null | tail -3 | sed 's/^/DIAG /'\n"];
    // Loop heartbeat: the 16f1cc2 fetches all returned the first
    // snapshot, so whether diag-loop.sh is alive or dead was
    // never visible. The next run's snapshot names it.
    [b appendString:@"echo \"DIAG loop: $(pgrep -f diag-loop.sh >/dev/null 2>&1 && echo running || echo DEAD)\"\n"];
    [b appendString:@"echo \"--- end cli diagnostics ---\"; } > /tmp/cli-diag.txt 2>&1\n"];
    // Absolute paths, not `~`: the fetch reads cli-diag.txt
    // relative to the server's default location, which has been
    // both /home/termx and /root (serve runs as root with
    // HOME=/root from cwd /home/termx; device log 2026-12-06
    // 22:54 fetch 1 missed with FileNotFoundError). Copy to
    // every location the read can resolve to. chmod so any
    // reader can open the root-written copies.
    [b appendString:@"cp /tmp/cli-diag.txt /home/termx/cli-diag.txt 2>/dev/null; cp /tmp/cli-diag.txt /root/cli-diag.txt 2>/dev/null; cp /tmp/cli-diag.txt /root/Projects/cli-diag.txt 2>/dev/null; chmod 644 /home/termx/cli-diag.txt /root/cli-diag.txt 2>/dev/null; true\n"];
    [b appendString:@"EOF\n"];
    [b appendString:@"chmod +x /tmp/diag-snapshot.sh\n"];
    [b appendString:@"sh /tmp/diag-snapshot.sh\n"];
    [b appendString:@"cat > /tmp/diag-loop.sh <<'EOF'\n"];
    [b appendString:@"#!/bin/sh\n"];
    [b appendString:@"while true; do\n"];
    [b appendString:@"  sh /tmp/diag-snapshot.sh\n"];
    [b appendString:@"  sleep 30\n"];
    [b appendString:@"done\n"];
    [b appendString:@"EOF\n"];
    [b appendString:@"chmod +x /tmp/diag-loop.sh\n"];
    [b appendString:@"sudo nohup sh /tmp/diag-loop.sh >/tmp/diag-loop.log 2>&1 &\n"];
    return b;
}

- (NSString *)terminalBootstrap {
    NSMutableString *b = [NSMutableString string];
    // Lazy TUI: this script runs only on first Terminal open.
    // The TUI runs on tty1, the framebuffer VT the Terminal view
    // shows — NOT on this script's tty (the serial console ttyS0).
    // Two terminals, and dceea4c confused them: the autologin
    // shell (and this script) run on ttyS0, which the user never
    // sees, while the Terminal view shows tty1, whose getty has
    // no autologin and sits at "iphone login:". A TUI started here
    // draws on ttyS0 (invisible) and reads the serial console,
    // not the user's keyboard (which feeds tty1). So the TUI is
    // moved to tty1: stop its getty, size it from the
    // framebuffer, and run the TUI as a session leader with tty1
    // as its controlling terminal, so the Terminal view shows it
    // and the keyboard reaches it. TERM is linux on the virtual
    // console (not the xterm-256color the serial autologin sets).
    // Stop getty first: it owns tty1, and a TUI that shares the
    // VT with a live getty fights it for input. Bounded with
    // timeout — a systemctl that hangs on D-Bus (977334d) must
    // not stall the script. Restart it when the TUI exits, so
    // the user gets a login prompt back instead of a blank VT.
    [b appendString:@"timeout 15 sudo systemctl stop getty@tty1 2>/dev/null || echo \"WARN getty@tty1 did not stop\"\n"];
    // A stale TUI from a restart would fight the new one for
    // tty1. The serve ("opencode serve ...") does not match
    // the exact-name pattern, so it is left alone.
    [b appendString:@"sudo pkill -f '^opencode$' 2>/dev/null; true\n"];
    // /dev/tty1 is root-owned (getty runs as root) and this
    // script runs as termx, so termx cannot open it: the stty
    // size check and both TUI launches fail with "cannot open
    // /dev/tty1: Permission denied" (6c09869 device test,
    // 2026-11-26 14:38 IST). Make it writable before anything
    // touches it. /dev is a devtmpfs whose permissions reset on
    // reboot, so this runs every boot — and the bootstrap runs
    // every boot. chmod 666, not chown: it leaves ownership
    // alone, so getty's later reopen is unaffected, and it is
    // idempotent. If it fails, the TUI cannot start, so the
    // script restarts getty, prints the terminal marker, and
    // exits instead of running a launch that cannot work.
    [b appendString:@"if sudo chmod 666 /dev/tty1 2>/dev/null; then echo \"tty1 ready (writable for termx)\"; else echo \"ERROR cannot make /dev/tty1 writable, TUI cannot start\"; echo \"CLI exited\"; sudo systemctl start getty@tty1 2>/dev/null || true; exit 1; fi\n"];
    // Terminal size: tty1 is the 1290x2796 framebuffer with the
    // kernel's 8x16 font, so it reports 161 cols x 174 rows.
    // Make the size explicit and export it so the TUI lays out
    // for the full screen. If the kernel ever reports something
    // narrow, fall back to the framebuffer-derived size instead
    // of handing the TUI a narrow terminal.
    [b appendString:@"SZ=$(stty size < /dev/tty1 2>/dev/null || echo \"174 161\"); set -- $SZ; TR=$1; TC=$2; [ \"$TC\" -lt 100 ] && { TR=174; TC=161; }; stty rows $TR cols $TC < /dev/tty1 2>/dev/null; export COLUMNS=$TC LINES=$TR; echo \"Terminal size: ${TR} rows x ${TC} cols (tty1)\"\n"];
    [b appendString:@"export TERM=linux\n"];
    // The TUI's project directory: the autologin shell starts in
    // /home/termx, and the server's default project is there
    // too, so the TUI opens on the same sessions the native UI
    // and the mobile app see. cd explicitly so a stray cwd from
    // a restart cannot change it.
    [b appendString:@"cd /home/termx\n"];
    // The CLI TUI, on tty1 (see above): `opencode` with no args
    // runs the default command, which resolves its server
    // through Service.discover — it finds our serve's
    // registration (URL http://127.0.0.1:4096 + password from
    // service.json, written by phase 1) and connects to it, and
    // only spawns its own server when no healthy registration
    // exists (packages/cli/src/commands/handlers/default.ts:35,
    // packages/cli/src/services/server-connection.ts:51-60).
    // Same mechanism as the desktop's ensure (77b9a2f), same
    // registration — the TUI adopts our server, no second
    // server. It runs in the background of this script so the
    // script can confirm the process is alive and print the
    // CLI READY marker the app watches for. The poll loop below
    // keeps the script — and the console shell — in the
    // foreground until the TUI exits.
    // setsid makes the TUI a session leader with tty1 as its
    // controlling terminal (the --ctty terminal is stdin,
    // redirected from /dev/tty1), so the Terminal view's
    // keyboard — which feeds tty1 — reaches it and Ctrl-C works.
    // Fall back to a plain redirect if setsid fails (the TUI
    // still reads and draws on tty1 through stdio; only job
    // control is weaker). The first pgrep loop waits the full
    // 10 s before the fallback, so a slow-starting TUI is not
    // doubled.
    [b appendString:@"setsid -c opencode </dev/tty1 >/dev/tty1 2>&1 &\n"];
    [b appendString:@"for i in $(seq 1 10); do pgrep -f '^opencode$' >/dev/null 2>&1 && break; sleep 1; done\n"];
    [b appendString:@"if ! pgrep -f '^opencode$' >/dev/null 2>&1; then echo \"WARN setsid TUI did not start, retrying without setsid\"; opencode </dev/tty1 >/dev/tty1 2>&1 & for i in $(seq 1 10); do pgrep -f '^opencode$' >/dev/null 2>&1 && break; sleep 1; done; fi\n"];
    [b appendString:@"if pgrep -f '^opencode$' >/dev/null 2>&1; then echo \"CLI READY\"; else echo \"ERROR CLI did not start\"; fi\n"];
    [b appendString:@"sh /tmp/diag-snapshot.sh 2>/dev/null; true\n"];
    // Wait for the TUI to exit by polling, not `wait $!`:
    // setsid may fork, so $! is not reliably the TUI's PID.
    // The poll keeps the script — and the console shell — in
    // the foreground until the TUI exits.
    [b appendString:@"while pgrep -f '^opencode$' >/dev/null 2>&1; do sleep 5; done; echo \"CLI exited\"\n"];
    [b appendString:@"sudo systemctl start getty@tty1 2>/dev/null || true\n"];
    return b;
}

- (void)stopEngine {
    [self.healthTimer invalidate];
    self.healthTimer = nil;
    [self.bootWatchdogTimer invalidate];
    self.bootWatchdogTimer = nil;
    self.bootWatchdogFailAt = nil;
    self.toolsDownloadBytesReceived = 0;
    self.toolsDownloadBytesTotal = 0;
    // A stop means a start is being driven explicitly (health
    // restart): cancel any pending automatic retry.
    [self.autoStartRetryTimer invalidate];
    self.autoStartRetryTimer = nil;
    // Bump the serve generation so a start already in flight cannot
    // mark the engine Running again after this stop.
    self.serveGeneration++;
    self.serveProgressDone = NO;
    self.cliReady = NO;
    self.serverListening = NO;
    self.serveLaunchReported = NO;
    self.scriptStaleHandled = NO;
    self.bootStartedAt = nil;
    self.guestUpAt = nil;
    self.phase1SentAt = nil;
    self.scriptStartAt = nil;
    self.listeningAt = nil;
    self.lastHealthProbeAt = nil;
    self.guestDiagnosticsFetched = NO;
    self.lastGuestDiagnosticsText = nil;
    self.guestDiagnosticsFetchAttempts = 0;
    self.guestDiagnosticsRetryPending = NO;
    self.cliBootstrapSent = NO;
    self.warmUpDone = NO;
    self.terminalBootstrapSent = NO;
    self.terminalStarting = NO;
    self.healthProbeInFlight = NO;
    self.foregroundProbeDeferred = NO;
    self.lastProbeOK = NO;
    self.serverProbeEverOK = NO;
    self.lastProbeError = nil;
    self.lastProbeLoggedError = nil;
    // A group send in flight aborts on the generation check;
    // clear its state so a stale prompt cannot advance it.
    self.phase1AwaitingPrompt = NO;
    self.phase1Groups = nil;
    self.phase1GroupIndex = 0;
    self.phase1Complete = NO;
    self.postServeBootstrapSent = NO;
    self.diagnosticsBootstrapSent = NO;
    [self setServeProgress:0 status:nil];
#ifdef OC_KERNARIUM_LINKED
    [[OCKernGlue shared] stopGuest];
#endif
    [self appendEngineLog:@"Engine stopped"];
    [self setState:OCEngineStateStopped];
}

// Console liveness probe: type an echo nonce into the guest
// console and wait for it to come back. Three sends over a
// 10 s grace; a live shell answers in well under a second.
// The console is the ground truth for "guest alive": bridge
// and HTTP probes fail for serve-side reasons (busy CPU,
// dead serve, stale bridge) that say nothing about the guest.
- (void)probeGuestConsoleWithCompletion:(void (^)(BOOL alive))completion {
    // The expected answer is computed by the shell, so the
    // tty's echo of the typed command cannot fake a live
    // shell: only execution prints the nonce.
    unsigned a = 10 + arc4random_uniform(40);
    unsigned b = 10 + arc4random_uniform(40);
    NSString *nonce = [NSString stringWithFormat:@"OC-ALIVE-%u", a + b];
    NSString *command = [NSString stringWithFormat:@"echo OC-ALIVE-$((%u+%u))\n", a, b];
    self.consoleProbeNonce = nonce;
    self.consoleProbeSeen = NO;
    __weak typeof(self) weakSelf = self;
    __block NSInteger sends = 0;
    __block void (^poll)(void);
    poll = ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) { completion(NO); return; }
        if (strongSelf.consoleProbeSeen) {
            strongSelf.consoleProbeNonce = nil;
            completion(YES);
            return;
        }
        if (sends >= 3) {
            strongSelf.consoleProbeNonce = nil;
            completion(NO);
            return;
        }
        sends++;
        [[OCKernGlue shared] sendConsoleText:command];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), poll);
    };
    poll();
}

// Serve recovery without a guest restart: probe the console;
// a live guest relaunches serve in place (phase 1 + boot
// script, which stops any wedged serve first). Only a
// console silent through the whole grace earns a full guest
// restart — a probe failure alone never stops the guest
// (device log 2026-12-09: screen off/on, probe timeout +
// auth failure under serve CPU load, guest restart,
// request_stop spent the process, -3 forever).
- (void)recoverServeWithReason:(NSString *)reason {
    if (self.foregroundRecoveryInFlight) return;
    self.foregroundRecoveryInFlight = YES;
    NSUInteger generation = self.serveGeneration;
    [self appendEngineLog:[NSString stringWithFormat:@"Recovery: %@ — probing the guest console", reason]];
    __weak typeof(self) weakSelf = self;
    [self probeGuestConsoleWithCompletion:^(BOOL alive) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.foregroundRecoveryInFlight = NO;
        if (generation != strongSelf.serveGeneration) return;
        if (strongSelf.state == OCEngineStateStopped) return;
        if (alive) {
            [strongSelf appendEngineLog:@"Recovery: guest console alive — relaunching serve in-guest"];
            [strongSelf setState:OCEngineStateStarting];
            [strongSelf setServeProgress:0.5 status:@"Restarting server…"];
            strongSelf.healthGraceUntil = [NSDate dateWithTimeIntervalSinceNow:60];
            [strongSelf startServeWithCompletion:^(BOOL started, NSError * _Nullable error) { (void)started; (void)error; }];
            return;
        }
        [strongSelf appendEngineLog:@"Recovery: guest console silent through the grace — restarting the guest"];
        [strongSelf stopEngine];
        [strongSelf startEngineWithCompletion:^(BOOL started, NSError * _Nullable error) { (void)started; (void)error; }];
    }];
}

// Foreground return, after KernGlue resumed the guest (or
// confirmed it never quiesced): sockets can die across an iOS
// suspension even when the process lived, so probe the server,
// rebind the bridges once if the probe fails, and only restart
// the engine when the guest is truly dead. Every step logs by
// name, so a failed restart names the step that failed.
- (void)handleForegroundReturn {
#ifdef OC_KERNARIUM_LINKED
    if (self.state != OCEngineStateRunning && self.state != OCEngineStateStarting) {
        [self appendEngineLog:[NSString stringWithFormat:@"Foreground: engine not running (state %@) — the restart path owns recovery", self.stateDescription]];
        return;
    }
    if (self.state == OCEngineStateStarting) {
        // A boot in flight is not a dead server: the probe
        // would fail by definition, and the restart verdict
        // would stop the boot it meant to save (device log
        // 2026-12-06: foreground at "Guest init running"
        // restarted the engine and the boot died). Record
        // the intent; the probe and bridge rebind run when
        // the boot reaches Running.
        self.foregroundProbeDeferred = YES;
        [self appendEngineLog:@"Foreground: boot in flight — deferring probe/restart"];
        return;
    }
    if (self.foregroundRecoveryInFlight) return;
    self.foregroundRecoveryInFlight = YES;
    NSUInteger generation = self.serveGeneration;
    [self appendEngineLog:@"Foreground: re-probing server"];
    __weak typeof(self) weakSelf = self;
    [self checkHealthWithCompletion:^(BOOL healthy, NSDictionary * _Nullable info) {
        (void)info;
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (generation != strongSelf.serveGeneration) { strongSelf.foregroundRecoveryInFlight = NO; return; }
        if (healthy) {
            strongSelf.foregroundRecoveryInFlight = NO;
            strongSelf.healthFailures = 0;
            [strongSelf appendEngineLog:@"Foreground: server probe OK — engine healthy"];
            [strongSelf startHealthTimer];
            return;
        }
        [strongSelf appendEngineLog:@"Foreground: server probe failed — rebinding bridges"];
        [[OCKernGlue shared] rebindBridges:^{
            __weak typeof(strongSelf) weakInner = strongSelf;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                typeof(strongSelf) innerSelf = weakInner;
                if (!innerSelf) return;
                if (generation != innerSelf.serveGeneration) { innerSelf.foregroundRecoveryInFlight = NO; return; }
                [innerSelf appendEngineLog:@"Foreground: re-probing server after bridge rebind"];
                [innerSelf checkHealthWithCompletion:^(BOOL healthyAfterRebind, NSDictionary * _Nullable infoAfter) {
                    (void)infoAfter;
                    if (generation != innerSelf.serveGeneration) { innerSelf.foregroundRecoveryInFlight = NO; return; }
                    innerSelf.foregroundRecoveryInFlight = NO;
                    if (healthyAfterRebind) {
                        innerSelf.healthFailures = 0;
                        [innerSelf appendEngineLog:@"Foreground: server probe OK after bridge rebind — engine healthy"];
                        [innerSelf startHealthTimer];
                        return;
                    }
                    // Probe + rebind both failed. The verdict
                    // is the console's, not the probe's: a live
                    // console relaunches serve in-guest; only
                    // a silent console restarts the guest.
                    innerSelf.foregroundRecoveryInFlight = NO;
                    [innerSelf recoverServeWithReason:@"foreground probe failed after bridge rebind"];
                }];
            });
        }];
    }];
#else
    [self appendEngineLog:@"Foreground: engine core not linked — nothing to re-probe"];
#endif
}

- (void)startHealthTimer {
    // Idempotent: the "server listening" marker and the 20 s
    // fallback both call this; only the first one starts the
    // timer. The first probe fires at once ([timer fire]),
    // not on the next 5 s tick — the marker already proves
    // the server answers /api/info in the guest, so the first
    // probe should succeed in under a second and the engine
    // goes healthy ~6 s after serve launch, as in the
    // pre-77b9a2f runs.
    if (self.healthTimer) return;
    self.healthFailures = 0;
    __weak typeof(self) weakSelf = self;
    // 1 s tick while starting: the first probe fires at
    // once, and a failed first probe (bridge proxy still
    // coming up) retries in 1 s, not 5 — the 5 s tick
    // added up to 5 s after the server was already
    // answering. Once running, probes gate to every 5 s.
    self.healthTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) { [timer invalidate]; return; }
        if (strongSelf.serveProgressDone && strongSelf.lastHealthProbeAt &&
            [[NSDate date] timeIntervalSinceDate:strongSelf.lastHealthProbeAt] < 5.0) return;
        strongSelf.lastHealthProbeAt = [NSDate date];
        [strongSelf checkHealthWithCompletion:^(BOOL healthy, NSDictionary * _Nullable info) {
            (void)info;
            if (healthy) {
                strongSelf.healthFailures = 0;
                // The server is up: a later failure gets a fresh
                // automatic retry (the once-per-launch timer).
                strongSelf.autoStartRetryUsed = NO;
                if (!strongSelf.serveProgressDone) {
                    strongSelf.serveProgressDone = YES;
                    [strongSelf setServeProgress:1.0 status:@"Engine running"];
                    [strongSelf appendEngineLog:@"Server healthy at 127.0.0.1:4096"];
                    // Host-side boot timing: every leg from
                    // guest boot to Connected, so the next
                    // device log proves where the seconds
                    // went (the guest logs its own stages).
                    {
                        NSDate *now = [NSDate date];
                        // Never emit -1: a serve relaunch on a live
                        // guest has no fresh boot mark, so fall
                        // back to the script start (the relaunch's
                        // own zero point).
                        NSDate *bootMark = strongSelf.bootStartedAt ?: strongSelf.scriptStartAt ?: now;
                        long long msBoot = (long long)([now timeIntervalSinceDate:bootMark] * 1000);
                        long long msGuest = strongSelf.guestUpAt ? (long long)([strongSelf.guestUpAt timeIntervalSinceDate:bootMark] * 1000) : 0;
                        NSDate *guestMark = strongSelf.guestUpAt ?: bootMark;
                        NSDate *scriptMark = strongSelf.scriptStartAt ?: guestMark;
                        NSDate *listeningMark = strongSelf.listeningAt ?: now;
                        long long msPhase1 = (long long)([scriptMark timeIntervalSinceDate:guestMark] * 1000);
                        long long msScript = (long long)([listeningMark timeIntervalSinceDate:scriptMark] * 1000);
                        long long msProbe = (long long)([now timeIntervalSinceDate:listeningMark] * 1000);
                        long long msLoginToListening = (long long)([listeningMark timeIntervalSinceDate:guestMark] * 1000);
                        [strongSelf appendEngineLog:[NSString stringWithFormat:@"TIMING host total=%lldms guest-boot=%lldms phase1=%lldms script=%lldms probe=%lldms login-to-listening=%lldms", msBoot, msGuest, msPhase1, msScript, msProbe, msLoginToListening]];
                    }
                    // Phase 2 of the bootstrap goes now, not with
                    // the serve launch — and not as typed console
                    // input. Typing a multi-KB script dropped
                    // bytes even into a ready shell (df597d2: the
                    // diag-snapshot heredoc opener was lost so the
                    // script was never written, the fbdev.conf
                    // heredoc was mangled, and the ai.opencode
                    // line split mid-flag so `gpu` exited 127 and
                    // the desktop never started). The server
                    // answering means it can receive the scripts
                    // as files, so the deliver methods write them
                    // through the server's file API and type only
                    // one-line `sh` commands. 2 s later, so the
                    // curl loop has finished breaking.
                    // Phase 2 is the CLI terminal: it goes on the
                    // first healthy probe, 2 s later so the curl
                    // loop has finished breaking. There is no
                    // phase 2a any more: the t3 server was removed
                    // (2026-11-27, user direction — UI only, no
                    // t3 server), so the CLI no longer waits on
                    // any t3 marker or watchdog.
                    // Warm-up first (sessions, then models), then
                    // the post-serve tuning script and the
                    // diagnostics bootstrap: the first user
                    // tap should hit a warm server and a filled
                    // cache, not cold provider init. The TUI is
                    // not started here any more; it starts on
                    // first Terminal open (startTerminalIfNeeded)
                    // so it cannot compete with serve while chat
                    // loads. 2 s delay so the curl loop has
                    // finished breaking.
                    if (!strongSelf.warmUpDone) {
                        __weak OCEngine *weakEngine = strongSelf;
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            OCEngine *engine = weakEngine;
                            if (!engine) return;
                            if (engine.state == OCEngineStateStopped) return;
                            [engine runWarmUpIfNeeded];
                        });
                        // Bootstrap backstop: warm-up normally
                        // triggers the post-serve bootstrap at
                        // its end; if warm-up hangs, the
                        // bootstrap still lands 60 s after
                        // listening (idempotent via
                        // cliBootstrapSent).
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(60.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            OCEngine *engine = weakEngine;
                            if (!engine) return;
                            if (engine.state == OCEngineStateStopped) return;
                            [engine deliverCliBootstrapIfNeeded];
                        });
                    }
                    // Running now means the server answers, not the
                    // CLI marker: the marker is a console line
                    // and the console drops post-TUI output, so the
                    // state must not wait on it — otherwise the
                    // startup screen never presents the tabs
                    // (maybePresentTabs gates on Running) and the
                    // user is stuck on "Starting…".
                    if (strongSelf.state != OCEngineStateRunning) [strongSelf setState:OCEngineStateRunning];
                    // A foreground return that landed mid-boot
                    // deferred its probe and bridge rebind to
                    // now: the boot reached Running, so run
                    // the deferred recovery once.
                    if (strongSelf.foregroundProbeDeferred) {
                        strongSelf.foregroundProbeDeferred = NO;
                        [strongSelf appendEngineLog:@"Foreground: boot reached running — running the deferred probe"];
                        [strongSelf handleForegroundReturn];
                    }
                }
                return;
            }
            // First start can still be booting; ignore failures
            // until the grace period ends.
            if (strongSelf.healthGraceUntil && [[NSDate date] compare:strongSelf.healthGraceUntil] == NSOrderedAscending) return;
            strongSelf.healthFailures++;
            if (strongSelf.healthFailures >= 3) {
                // Three failed probes say serve is not
                // answering; they do not say the guest died.
                // A busy serve times probes out (device log
                // 2026-12-09: timeout + auth failure at 167%
                // serve CPU, then a guest restart spent the
                // process). Recover by console verdict:
                // relaunch serve in-guest, restart the guest
                // only if the console is silent.
                strongSelf.healthFailures = 0;
                [strongSelf recoverServeWithReason:@"three consecutive health probe failures"];
            }
        }];
    }];
    [self.healthTimer fire];
}

- (void)checkHealthWithCompletion:(void (^)(BOOL, NSDictionary * _Nullable))completion {
    // Healthy means the guest is up AND the server answers /api/info
    // through the same vsock bridge the native UI uses. The
    // The cliReady flag is deliberately NOT a gate here: it is a
    // console marker, and the console proved unreliable twice — the
    // echo of the typed READY loop fired the old DESKTOP READY 1 s
    // after serve launch (containsString), and the post-TUI console
    // output that would carry a real READY is dropped (the console
    // drops output once the TUI takes over). Gating health on it
    // would restart the engine every 5 minutes whenever the console
    // drops the marker. The server probe is the honest health
    // signal; the terminal view is available as a tab regardless,
    // and a real CLI READY still lands in the engine log when it
    // arrives.
    // The probe is one small HTTP request; at most one is in flight,
    // and while one runs the last result answers, so a slow probe
    // cannot pile up on the 5 s health timer. Probe failures log on
    // transition only.
#ifdef OC_KERNARIUM_LINKED
    if (![[OCKernGlue shared] booted]) { completion(NO, nil); return; }
    if (self.healthProbeInFlight) { completion(self.lastProbeOK, nil); return; }
    self.healthProbeInFlight = YES;
    OCSettings *settings = [OCSettings shared];
    OCServerClient *client = [[OCServerClient alloc] initWithServerURL:settings.serverURL password:[settings serverPassword]];
    __weak typeof(self) weakSelf = self;
    [client healthCheckWithCompletion:^(BOOL ok, NSDictionary * _Nullable info, NSError * _Nullable error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) { completion(NO, nil); return; }
        strongSelf.healthProbeInFlight = NO;
        strongSelf.lastProbeOK = ok;
        if (ok) {
            if (!strongSelf.serverProbeEverOK) {
                strongSelf.serverProbeEverOK = YES;
                [strongSelf appendEngineLog:@"Server probe: /api/info 200 (native UI path works)"];
            } else if (strongSelf.lastProbeLoggedError) {
                [strongSelf appendEngineLog:@"Server probe: /api/info 200 again"];
            }
            strongSelf.lastProbeError = nil;
            strongSelf.lastProbeLoggedError = nil;
        } else {
            NSString *detail = error.localizedDescription ?: @"unknown error";
            strongSelf.lastProbeError = detail;
            if (![detail isEqualToString:strongSelf.lastProbeLoggedError ?: @""]) {
                strongSelf.lastProbeLoggedError = detail;
                [strongSelf appendEngineLog:[NSString stringWithFormat:@"Server probe failed: %@", detail]];
            }
        }
        completion(ok, info);
    }];
#else
    completion(NO, nil);
#endif
}

// Guest diagnostics through the server's file API, not the
// console: the console drops post-TUI output, so the diagnostics
// file the bootstrap writes (and copies to ~/cli-diag.txt) is read
// over HTTP through the vsock bridge instead — the same channel
// the /api/info probe proves every run. The diagnostics file is
// written ~20 s after serve starts (diag-snapshot.sh runs before
// the TUI starts, diag-loop.sh refreshes it every 10 s), so the
// first fetch usually misses: a miss schedules a retry in 10 s,
// up to 12 attempts (~2 min). Every miss is logged with its
// attempt number, so the engine log shows the retry history
// instead of one silent miss (977334d: the fetch missed once at
// 15:30:21 and the later opens retried silently while the file
// was never written, because the desktop script had never run).
- (void)fetchGuestDiagnosticsIfNeeded {
    // Repeated, not once per boot: the guest rewrites
    // /tmp/cli-diag.txt every 10 s, and the first fetch
    // usually lands before the TUI starts (25bb172: the only
    // fetched block was the too-early first snapshot). Stop
    // only at the attempt cap (12 x 10 s ~= 2 min) or when the
    // engine stops. One fetch or retry pending at a time, so
    // viewDidAppear, the post-CLI trigger and the
    // deliverCliBootstrap call below all funnel into one
    // cadence instead of stacking timers.
    if (self.guestDiagnosticsFetchAttempts >= 8) return;
    if (self.guestDiagnosticsRetryPending) return;
    if (self.state == OCEngineStateStopped) return;
    // Diagnostics are background work: while the user loads
    // chats/models or a turn runs, defer instead of competing
    // for the bridge and the server. A deferral does not
    // consume an attempt.
    if ([OCServerClient diagnosticsShouldDefer]) {
        self.guestDiagnosticsRetryPending = YES;
        __weak typeof(self) weakDefer = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            typeof(self) deferSelf = weakDefer;
            if (!deferSelf) return;
            deferSelf.guestDiagnosticsRetryPending = NO;
            if (deferSelf.state == OCEngineStateStopped) return;
            [deferSelf appendEngineLog:@"Guest diagnostics deferred (interactive request or turn active)"];
            [deferSelf fetchGuestDiagnosticsIfNeeded];
        });
        return;
    }
    self.guestDiagnosticsFetchAttempts++;
    NSUInteger attempt = self.guestDiagnosticsFetchAttempts;
    OCSettings *settings = [OCSettings shared];
    OCServerClient *client = [[OCServerClient alloc] initWithServerURL:settings.serverURL password:[settings serverPassword]];
    __weak typeof(self) weakSelf = self;
    [client readFileAtPath:@"cli-diag.txt" background:YES completion:^(NSString * _Nullable text, NSError * _Nullable error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (text.length) {
            strongSelf.guestDiagnosticsFetched = YES;
            // Log only when the block changed: the state moves as
            // the TUI starts, so the log gets the
            // transitions (early / TUI up / TUI down / ready)
            // instead of twelve copies of the same block.
            if (![text isEqualToString:strongSelf.lastGuestDiagnosticsText]) {
                strongSelf.lastGuestDiagnosticsText = text;
                [strongSelf appendEngineLog:[NSString stringWithFormat:@"Guest diagnostics (via server) [fetch %lu]:\n%@", (unsigned long)attempt, text]];
            }
        } else {
            [strongSelf appendEngineLog:[NSString stringWithFormat:@"Guest diagnostics not available via server yet (attempt %lu/8: %@)", (unsigned long)attempt, error ? error.localizedDescription : @"no file"]];
        }
        // Re-fetch in 10 s whether this one hit or missed: a hit
        // is a snapshot, not the final state, and the next one is
        // the one that names the TUI's fate.
        if (attempt < 8 && !strongSelf.guestDiagnosticsRetryPending) {
            strongSelf.guestDiagnosticsRetryPending = YES;
            __weak typeof(self) weakRetry = strongSelf;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                typeof(self) retrySelf = weakRetry;
                if (!retrySelf) return;
                retrySelf.guestDiagnosticsRetryPending = NO;
                if (retrySelf.state == OCEngineStateStopped) return;
                [retrySelf fetchGuestDiagnosticsIfNeeded];
            });
        }
    }];
}

// One diagnostics read on demand, for a chat turn that just
// failed: the boot-time cadence above stops after 12 attempts,
// but diag-loop.sh keeps rewriting ~/cli-diag.txt every 10 s,
// so a single read here captures the serve log tail from the
// failure moment. No retry chain; the chat calls it once per
// failed turn.
- (void)fetchGuestDiagnosticsNow {
    if (self.state == OCEngineStateStopped) return;
    // A failed turn just finished; if another interactive
    // request is already in flight, wait 5 s so the snapshot
    // read does not pile onto it.
    if ([OCServerClient hasInteractiveRequestInFlight]) {
        __weak typeof(self) weakDefer = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakDefer fetchGuestDiagnosticsNow];
        });
        return;
    }
    OCSettings *settings = [OCSettings shared];
    OCServerClient *client = [[OCServerClient alloc] initWithServerURL:settings.serverURL password:[settings serverPassword]];
    __weak typeof(self) weakSelf = self;
    [client readFileAtPath:@"cli-diag.txt" background:YES completion:^(NSString * _Nullable text, NSError * _Nullable error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (text.length) {
            strongSelf.guestDiagnosticsFetched = YES;
            strongSelf.lastGuestDiagnosticsText = text;
            [strongSelf appendEngineLog:[NSString stringWithFormat:@"Guest diagnostics (via server) [on demand]:\n%@", text]];
        } else {
            [strongSelf appendEngineLog:[NSString stringWithFormat:@"Guest diagnostics not available via server [on demand: %@]", error ? error.localizedDescription : @"no file"]];
        }
    }];
}

@end
