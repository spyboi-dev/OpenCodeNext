// OCGuestInstall - see OCGuestInstall.h.
// SPDX-License-Identifier: GPL-2.0-or-later
#import "OCGuestInstall.h"
#import "OCEngine.h"
#import <CommonCrypto/CommonDigest.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <UIKit/UIKit.h>
#import <mach/mach.h>
#import <netinet/in.h>
#import <string.h>
#import <zlib.h>

// Guest image: the plain TermX slim fix10 base, mirrored
// 2026-12-06 as release rootfs-termx-fix10
// (termx-slim-fix10.ext4.gz, 148,018,654 bytes, identical bytes
// to TermX's rootfs-20261129-slim-fix10): guest user termx,
// home /home/termx, hostname iphone. The image carries no
// OpenCode tools: the boot script (fetched by phase 1 into the
// overlay) installs the tool bundle on first boot, so the base
// download is 148 MB and tool updates never re-download it.
// Hashes are TermX's pin (GuestInstall.m). A version difference
// is an update, not a failure: an installed image from an older
// release boots as-is (see guestInstalledAt:), and only a file
// that cannot be a guest image at all is damaged.
//
// Chunked delivery: the 141 MB .gz is split into 2 parts
// (100 MiB + remainder). The app downloads each part, verifies
// its SHA-256, and only then reassembles the .gz and verifies
// the whole archive hash. A part that fails verification is
// deleted and re-downloaded; already-verified parts are kept,
// so a killed Install resumes at the first missing part instead
// of restarting from zero.
//
// Download design (2026-11-24, the download crash): the transfer
// runs in a BACKGROUND NSURLSession (OCChunkedDownload below), so it
// lives in the nsurlsessiond daemon, not in the app process — the
// app's memory stays flat while 100 MB parts arrive, and the
// download survives the app being suspended or killed (the daemon
// finishes the part; the next Install resumes from the verified
// parts). The old design — [NSURLSession sharedSession] with a
// completion handler and a dispatch_semaphore_wait poll loop on a
// blocked GCD thread — kept the whole 1.16 GB transfer in-process
// while the app sat in the background on its location budget, and
// died SIGKILL-class (no CRASH line, no error, log stops
// mid-download) on two builds. The log never named the killer
// because nothing logged during the download at all: progress only
// updated the UI. So this file now logs every part start/finish and
// every 10% with bytes AND footprint, via appendEngineLogSync
// (synchronous; the engine-log write fsyncs), so the next log names
// the exact part, percent and footprint where it died.
//
// Resume data IS used now, but validated first (TermX 8c76d48:
// downloadTaskWithResumeData: THROWS NSInvalidArgumentException on
// a stale blob instead of returning nil, so a stale resume file
// made every Install tap crash in under a second). A blob is only
// used when it is a plist dictionary whose remote URL matches the
// part being downloaded, and the call is still wrapped in
// @try/@catch — a bad blob can only ever cost a fresh download,
// never a crash. A part that fails verification is deleted and
// re-downloaded; already-verified parts are kept, so a killed
// Install resumes at the first missing part instead of restarting
// from zero. Task creation is still wrapped in @try/@catch, and the
// install pipeline (assemble / gunzip / verify) runs on a background
// queue: the installed check SHA-256s a 4.46 GB image and must never
// run on the main thread.
// Extraction design (2026-11-25, the extraction crash): the
// download fix worked — the a29614b run verified all 12 parts and
// reached "Download verified" — but the app still died, now in the
// silent extraction phase (gunzip 1.16 GB -> 4.46 GB, then a full
// SHA-256 of the 4.46 GB image), with no log line and no error.
// Two causes, both fixed here: (1) SHA256OfFile and AssembleChunks
// loop readDataOfLength:1MB with no @autoreleasepool, so a 4.46 GB
// hash inside the install block can retain gigabytes of dead
// NSData past the jetsam limit; every streaming loop now drains
// per chunk. (2) The extraction had no logging and no resumability
// — a kill mid-extraction forced a full 1.16 GB re-download (parts
// deleted, archive deleted at install start). The verified archive
// is now kept until the swap succeeds, so a kill costs a
// re-extraction; the extraction logs every 10% with bytes and
// footprint; and the background-task expiration handler stops the
// gunzip cleanly instead of being frozen mid-write and killed
// while suspended.
NSString *const kOCGuestImageChunkBaseURL =
    @"https://github.com/spyboi-dev/OpenCodeNext/releases/download/rootfs-termx-fix10/";
// The on-disk name stays stable across base releases: the
// fingerprint and the update flow key on this path, and an
// older release's image at the same path is an update, not a
// missing install.
NSString *const kOCGuestImageName = @"opencode-debian-trixie-arm64.ext4";
NSString *const kOCGuestImageGzSHA256 = @"58a52f4d6a88ea4ae7ce9d9e6aab44f97870f9b0d6c164768694590ca74d3990";
NSString *const kOCGuestImageSHA256 = @"1d90a9d5cd5194925c495643de2732fa33544f8cd82bd589b1bb2ab3d17d0089";
const long long kOCGuestImageSize = 1073741824; // extracted .ext4 size in bytes

// Chunk table: 2 parts, 100 MiB + 43,161,054 bytes. Reassembly
// hashes to kOCGuestImageGzSHA256 (verified at build time).
static const NSInteger kOCGuestImageChunkCount = 2;
static NSString *const kOCGuestImageChunkNames[] = {
    @"termx-slim-fix10.ext4.gz.part00",
    @"termx-slim-fix10.ext4.gz.part01",
};
static NSString *const kOCGuestImageChunkSHA256[] = {
    @"e8ef9a0c745cf3a73e0acf8e7d0ac96d11e0212f52d5e512dea5019767280683",
    @"0a788be2046f7d8ce633fe7f6ddc41038e6bd12680e632a4f03c8e67efd9d7f4",
};
static const long long kOCGuestImageChunkSizes[] = {
    104857600, 43161054,
};

// Stop flag for the extraction: set by the install pipeline's
// background-task expiration handler when iOS's ~30 s background
// budget runs out mid-extraction. The gunzip loop checks it per
// chunk and stops cleanly instead of being frozen mid-write and
// killed while suspended. Volatile: set on the main queue
// (expiration handler), read on the install queue.
static volatile BOOL s_extractionStopRequested = NO;

static NSString *SHA256OfFile(NSString *path, NSError **outError) {
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) {
        if (outError) *outError = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadNoSuchFileError userInfo:nil];
        return nil;
    }
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    while (YES) {
        // @autoreleasepool per chunk: readDataOfLength: returns an
        // autoreleased 1 MB NSData, and this loop runs inside the
        // install block on a GCD worker thread whose pool only
        // drains when the block returns. Without the pool, hashing
        // the 1.78 GB extracted image retains gigabytes of dead
        // NSData in the pool — on top of the ~2.4 GB already hashed
        // in this block (5 parts + the .gz) — and iOS SIGKILLs
        // the app past its jetsam limit with no crash line,
        // exactly the silent death the 2026-11-25 log shows (log
        // stops after "Download verified", no extraction lines, no
        // error). Whether Foundation elides the autorelease here is
        // not provable statically; the pool makes the footprint
        // flat either way.
        @autoreleasepool {
            NSData *chunk = [handle readDataOfLength:1 << 20];
            if (chunk.length == 0) break;
            CC_SHA256_Update(&ctx, chunk.bytes, (CC_LONG)chunk.length);
        }
    }
    [handle closeFile];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static BOOL FileHasHash(NSString *path, NSString *expected) {
    NSError *error = nil;
    NSString *hash = SHA256OfFile(path, &error);
    return hash && [hash isEqualToString:expected];
}

static BOOL FileHasSize(NSString *path, long long expected) {
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    // Cast: fileSize is unsigned long long; expected is always a
    // positive size here, so the comparison is exact. (Silences a
    // -Wsign-compare warning from the desktop-branch port.)
    return attrs && [attrs fileSize] == (unsigned long long)expected;
}

// Human-readable byte counts for the log (TermX TXFormatBytes).
// Decimal gigabytes with one decimal, for the free-space reason
// the startup window shows ("4.6 GB needed, 2.1 GB free").
static NSString *OCFormatGB(unsigned long long bytes) {
    return [NSString stringWithFormat:@"%.1f GB", (double)bytes / 1e9];
}

static NSString *OCFormatBytes(unsigned long long bytes) {
    if (bytes >= (1ULL << 30)) {
        return [NSString stringWithFormat:@"%.2f GiB", (double)bytes / (double)(1ULL << 30)];
    }
    if (bytes >= (1ULL << 20)) {
        return [NSString stringWithFormat:@"%.0f MiB", (double)bytes / (double)(1ULL << 20)];
    }
    if (bytes >= (1ULL << 10)) {
        return [NSString stringWithFormat:@"%.0f KiB", (double)bytes / (double)(1ULL << 10)];
    }
    return [NSString stringWithFormat:@"%llu B", bytes];
}

// The app's own memory footprint (phys_footprint via task_info).
// Logged with every download milestone: if the app is ever killed
// mid-download again, the last footprint line says whether memory
// was climbing. (TermX TXCurrentFootprintBytes.)
static unsigned long long OCCurrentFootprintBytes(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        return (unsigned long long)info.phys_footprint;
    }
    return 0;
}

// One log line to the engine log, synchronously: a SIGKILL a
// millisecond later cannot lose it (the write fsyncs). Used for
// every download milestone, so a killed download leaves its exact
// position instead of silence.
static void OCInstallLog(NSString *line) {
    if (!line.length) return;
    [[OCEngine shared] appendEngineLogSync:line];
}

// Resume data is a plist the system wrote when a download was
// interrupted. It can go stale: the daemon temp file it names may
// be purged between runs, or the blob can be truncated. And
// downloadTaskWithResumeData: THROWS NSInvalidArgumentException on
// malformed data instead of returning nil — an unguarded call is an
// instant crash on every Install tap until the file is deleted.
// (TermX 8c76d48, same validation here.) Validate first (lenient:
// a plist dictionary with a remote URL), and still catch, so a bad
// blob can only ever cost a fresh download, never a crash. The
// remote URL must also match the part this blob is for: a resume
// blob for another part is stale by definition — resuming it would
// keep downloading the wrong bytes, which then fail the hash check.
static BOOL OCResumeDataIsUsable(NSData *data, NSString *partURLString) {
    if (!data.length) return NO;
    NSError *error = nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                         options:NSPropertyListImmutable
                                                          format:NULL
                                                           error:&error];
    if (![plist isKindOfClass:[NSDictionary class]]) return NO;
    NSString *remoteURL = plist[@"NSURLSessionResumeInfoRemoteURL"];
    if (![remoteURL isKindOfClass:[NSString class]] || !remoteURL.length) return NO;
    if (![remoteURL isEqualToString:partURLString]) return NO;
    return YES;
}

// Disk-full, anywhere in the error chain: an NSURLSession failure
// can carry ENOSPC as an NSPOSIXErrorDomain code, or as
// NSFileWriteOutOfSpaceError in the Cocoa domain, on the error
// itself or on its underlying error. A full disk is not a Wi-Fi
// problem, and the old generic "check Wi-Fi" message sent the user
// to the wrong fix. (TermX, same helper.)
static BOOL OCErrorIsOutOfSpace(NSError *error) {
    for (NSError *e = error; e; e = e.userInfo[NSUnderlyingErrorKey]) {
        if (![e isKindOfClass:[NSError class]]) break;
        if ([e.domain isEqualToString:NSPOSIXErrorDomain] && e.code == ENOSPC) return YES;
        if ([e.domain isEqualToString:NSCocoaErrorDomain] && e.code == NSFileWriteOutOfSpaceError) return YES;
    }
    return NO;
}

// Network failure, anywhere in the error chain: the
// recoverable kind. No connection, a lost connection, DNS
// and timeout failures all heal when connectivity returns,
// so callers wait and retry instead of surfacing an error.
// Certificate and cancellation failures are excluded on
// purpose: retrying them forever would spin on a problem
// only a person (or a fixed server) can change.
static BOOL OCErrorIsNetworkFailure(NSError *error) {
    for (NSError *e = error; e; e = e.userInfo[NSUnderlyingErrorKey]) {
        if (![e isKindOfClass:[NSError class]]) break;
        if ([e.domain isEqualToString:NSURLErrorDomain]) {
            switch (e.code) {
                case NSURLErrorTimedOut:
                case NSURLErrorCannotFindHost:
                case NSURLErrorCannotConnectToHost:
                case NSURLErrorNetworkConnectionLost:
                case NSURLErrorDNSLookupFailed:
                case NSURLErrorNotConnectedToInternet:
                case NSURLErrorInternationalRoamingOff:
                case NSURLErrorCallIsActive:
                case NSURLErrorDataNotAllowed:
                case NSURLErrorCannotLoadFromNetwork:
                    return YES;
                default:
                    break;
            }
        }
        if ([e.domain isEqualToString:NSPOSIXErrorDomain]) {
            switch (e.code) {
                case ENETDOWN:
                case ENETUNREACH:
                case EHOSTUNREACH:
                case ECONNRESET:
                case ETIMEDOUT:
                    return YES;
                default:
                    break;
            }
        }
    }
    return NO;
}

// The error-string form of a network failure. The prefix
// is the contract downloadErrorIsNetworkFailure: reads;
// the rest stays human-readable for the log.
static NSString *OCNetworkErrorString(NSError *error) {
    return [NSString stringWithFormat:@"network:%@", error.localizedDescription ?: @"network unavailable"];
}

static BOOL OCReachabilityIsUsable(SCNetworkReachabilityRef reachability) {
    SCNetworkReachabilityFlags flags = 0;
    if (!SCNetworkReachabilityGetFlags(reachability, &flags)) return NO;
    BOOL reachable = (flags & kSCNetworkReachabilityFlagsReachable) != 0;
    BOOL connectionRequired = (flags & kSCNetworkReachabilityFlagsConnectionRequired) != 0;
    return reachable && !connectionRequired;
}

static void OCReachabilityCallback(SCNetworkReachabilityRef target,
                                   SCNetworkReachabilityFlags flags,
                                   void *info) {
    (void)target; (void)flags;
    dispatch_semaphore_t sem = (__bridge dispatch_semaphore_t)info;
    if (sem) dispatch_semaphore_signal(sem);
}

// Block until reachability reports a usable path. The
// callback wakes the wait the moment the path changes
// (airplane mode off, Wi-Fi rejoined); the 30 s re-check
// covers a missed callback. A path that already reads
// usable costs one short pause, so a transient failure
// (a dropped connection on a live path) still backs off
// instead of hot-looping.
static void OCWaitForNetworkReturn(void) {
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_len = sizeof(addr);
    addr.sin_family = AF_INET;
    SCNetworkReachabilityRef reachability =
        SCNetworkReachabilityCreateWithAddress(NULL, (const struct sockaddr *)&addr);
    if (!reachability) {
        [NSThread sleepForTimeInterval:5];
        return;
    }
    if (OCReachabilityIsUsable(reachability)) {
        CFRelease(reachability);
        [NSThread sleepForTimeInterval:3];
        return;
    }
    OCInstallLog(@"Download: waiting for the phone's network connection to return");
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    dispatch_queue_t queue = dispatch_queue_create("com.spyboy.opencode.reachability", DISPATCH_QUEUE_SERIAL);
    SCNetworkReachabilityContext context = { 0, CFBridgingRetain(sem), NULL, NULL, NULL };
    SCNetworkReachabilitySetCallback(reachability, OCReachabilityCallback, &context);
    SCNetworkReachabilitySetDispatchQueue(reachability, queue);
    while (!OCReachabilityIsUsable(reachability)) {
        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_SEC)));
    }
    SCNetworkReachabilitySetCallback(reachability, NULL, NULL);
    SCNetworkReachabilitySetDispatchQueue(reachability, NULL);
    dispatch_sync(queue, ^{});
    CFBridgingRelease(context.info);
    CFRelease(reachability);
    OCInstallLog(@"Download: network connection returned — resuming");
}

// Free bytes on the volume holding path, or 0 when it cannot be
// measured (fails open: the install proceeds and the real error,
// if any, names itself).
static unsigned long long OCFreeSpaceAtPath(NSString *path) {
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfFileSystemForPath:path error:nil];
    NSNumber *free = attrs[NSFileSystemFreeSize];
    return free ? [free unsignedLongLongValue] : 0;
}

// Progress is always reported on the main queue (the interface
// contract in OCGuestInstall.h); the install itself runs on a
// background queue.
static void ReportProgress(void (^progress)(double, NSString *, long long, long long, NSInteger, NSInteger),
                           double fraction, NSString *step,
                           long long bytesReceived, long long bytesTotal,
                           NSInteger part, NSInteger partTotal) {
    if (!progress) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        progress(fraction, step, bytesReceived, bytesTotal, part, partTotal);
    });
}

// OCChunkedDownload: one background download, owned for the
// process lifetime. It is the NSURLSessionDownloadDelegate, so
// progress, completion, resume data and the background wake-up all
// arrive here even when the app was killed and relaunched in the
// background: the daemon (nsurlsessiond) owns the transfer, not the
// app process, so a part keeps downloading while the app is
// suspended and finishes even if the app died — and the next
// Install finds the part already verified instead of restarting
// from zero. (TermX TXRootfsDownload, same shape, single file;
// here one part at a time, 5 parts in sequence.)
//
// Why a background session (2026-11-24, the download crash): the
// old code used [NSURLSession sharedSession] with a completion
// handler and a dispatch_semaphore_wait poll loop on a blocked GCD
// thread — the whole 451 MB transfer ran in-process while the app
// sat on its background location budget, and died SIGKILL-class
// (no CRASH line, no error, log stops mid-download) on two builds.
// A background session moves the transfer out of the app's memory
// budget entirely, so the app's footprint stays flat while parts
// arrive; the only in-process work per part is a SHA-256 verify.
//
// The session identifier is stable across builds: the daemon
// matches pending tasks by identifier, so a part started by an
// older build is still delivered to this build's delegate. A
// task's taskDescription carries its destination path, so a part
// that finished while the app was dead is moved into place by the
// delegate on relaunch with no pipeline running.
static NSString *const kOCGuestDownloadSessionID = @"com.spyboy.opencode.guestdownload";

@interface OCChunkedDownload : NSObject <NSURLSessionDownloadDelegate>
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong, nullable) NSURLSessionDownloadTask *task;
@property (nonatomic, copy, nullable) NSString *currentURLString;
@property (nonatomic, copy, nullable) NSString *currentDstPath;
@property (nonatomic, copy, nullable) NSString *currentPartName;
@property (nonatomic, copy, nullable) void (^progressBlock)(double);
@property (nonatomic, copy, nullable) void (^completionBlock)(BOOL ok, NSString * _Nullable error);
@property (nonatomic, copy, nullable) void (^backgroundCompletion)(void);
@property (nonatomic) int64_t received;
@property (nonatomic) int64_t expected;
@property (nonatomic) NSInteger lastLoggedPercent; // -1 until the first 10%
@end

static OCChunkedDownload *s_sharedDownload = nil;

@implementation OCChunkedDownload

+ (instancetype)sharedDownload {
    // Thread-safe: installGuestTo: starts on a background queue and
    // the background-wake path calls this from the main thread, so
    // two threads can race a plain nil check and create two sessions
    // with the same identifier (the second invalidates the first,
    // and its tasks die with it). (TermX, same note.)
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s_sharedDownload = [[OCChunkedDownload alloc] init];
        s_sharedDownload.lastLoggedPercent = -1;
        NSURLSessionConfiguration *config =
            [NSURLSessionConfiguration backgroundSessionConfigurationWithIdentifier:kOCGuestDownloadSessionID];
        config.allowsCellularAccess = YES;
        config.sessionSendsLaunchEvents = YES;
        s_sharedDownload.session = [NSURLSession sessionWithConfiguration:config
                                                                 delegate:s_sharedDownload
                                                            delegateQueue:nil];
        [[NSNotificationCenter defaultCenter] addObserver:s_sharedDownload
                                                 selector:@selector(memoryWarning:)
                                                     name:UIApplicationDidReceiveMemoryWarningNotification
                                                   object:nil];
    });
    return s_sharedDownload;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)memoryWarning:(NSNotification *)note {
    (void)note;
    OCInstallLog([NSString stringWithFormat:@"MEMORY WARNING during download: %@ — %@ of %@ received, footprint %@",
                  self.currentPartName ?: @"?",
                  OCFormatBytes((unsigned long long)MAX(0, self.received)),
                  OCFormatBytes((unsigned long long)MAX(0, self.expected)),
                  OCFormatBytes(OCCurrentFootprintBytes())]);
}

// Re-attach after a background relaunch: create the session (if it
// does not exist yet) so the daemon delivers its pending events to
// this delegate, and hold the system completion handler until the
// session has delivered them all. Called from the AppDelegate
// background-session handler. (TermX, same shape.)
+ (void)reconnectBackgroundSessionWithCompletionHandler:(void (^)(void))handler {
    OCChunkedDownload *dl = [self sharedDownload];
    @synchronized (dl) {
        dl.backgroundCompletion = handler;
    }
    OCInstallLog([NSString stringWithFormat:@"Background URL session event: %@", kOCGuestDownloadSessionID]);
}

// Resume file for a part: <partname>.resume, next to the part in
// the Documents staging folder.
- (NSString *)resumePathForDstPath:(NSString *)dstPath {
    return [dstPath stringByAppendingString:@".resume"];
}

// Download one part (urlString -> dstPath). The transfer runs in
// the daemon; this call blocks the calling thread on a semaphore
// until the delegate reports the part done or failed — the thread
// is parked, not working, and the app's memory stays flat. If the
// daemon is already downloading this part (the app died mid-part
// and was relaunched), attach to that task instead of creating a
// second one for the same URL. Calls progress (0..1 within this
// part) and completion (YES when the file is in place) — completion
// is invoked exactly once per call. Safe to call from any thread.
- (void)downloadPartAtURL:(NSString *)urlString
                   toPath:(NSString *)dstPath
                 progress:(void (^)(double))progress
               completion:(void (^)(BOOL ok, NSString * _Nullable error))completion {
    // Adopt a task the daemon is still running for this URL (the
    // app died mid-part and the user tapped Install again before
    // it finished): creating a second task for the same URL would
    // download the same 100 MB twice and race the move. The query
    // is local and fast; the 10 s cap means a stuck query can only
    // ever cost a duplicate task, never a hang.
    __block NSArray<NSURLSessionDownloadTask *> *inflight = nil;
    dispatch_semaphore_t found = dispatch_semaphore_create(0);
    [self.session getTasksWithCompletionHandler:^(NSArray<NSURLSessionDataTask *> *dataTasks,
                                                  NSArray<NSURLSessionUploadTask *> *uploadTasks,
                                                  NSArray<NSURLSessionDownloadTask *> *downloadTasks) {
        (void)dataTasks; (void)uploadTasks;
        inflight = downloadTasks;
        dispatch_semaphore_signal(found);
    }];
    dispatch_semaphore_wait(found, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)));
    @synchronized (self) {
        for (NSURLSessionDownloadTask *t in inflight) {
            if (t.state == NSURLSessionTaskStateRunning &&
                [t.originalRequest.URL.absoluteString isEqualToString:urlString]) {
                OCInstallLog([NSString stringWithFormat:@"Download: part %@ is already downloading in the background — waiting for it",
                              [urlString lastPathComponent]]);
                self.task = t;
                self.currentURLString = urlString;
                self.currentDstPath = dstPath;
                self.currentPartName = [urlString lastPathComponent];
                self.progressBlock = progress;
                self.completionBlock = completion;
                self.received = t.countOfBytesReceived;
                self.expected = t.countOfBytesExpectedToReceive;
                self.lastLoggedPercent = -1;
                return;
            }
        }
    }

    // No live task for this part: start one, resuming from
    // validated resume data when it exists.
    NSURLSessionDownloadTask *task = nil;
    NSString *resumePath = [self resumePathForDstPath:dstPath];
    NSData *resumeData = [NSData dataWithContentsOfFile:resumePath];
    if (resumeData.length > 0 && OCResumeDataIsUsable(resumeData, urlString)) {
        OCInstallLog([NSString stringWithFormat:@"Download: Resuming part %@ from saved resume data (%@)",
                      [urlString lastPathComponent], OCFormatBytes((unsigned long long)resumeData.length)]);
        @try {
            task = [self.session downloadTaskWithResumeData:resumeData];
        } @catch (NSException *exception) {
            // Stale resume data throws instead of returning nil.
            // Log it, drop the blob, and start fresh — never crash.
            OCInstallLog([NSString stringWithFormat:@"Download: resume data threw %@ — starting part %@ fresh",
                          exception.name ?: @"?", [urlString lastPathComponent]]);
            task = nil;
        }
        if (!task) [[NSFileManager defaultManager] removeItemAtPath:resumePath error:nil];
    } else if (resumeData.length > 0) {
        OCInstallLog([NSString stringWithFormat:@"Download: saved resume data for part %@ failed validation — discarding it",
                      [urlString lastPathComponent]]);
        [[NSFileManager defaultManager] removeItemAtPath:resumePath error:nil];
    }
    if (!task) {
        NSURL *url = [NSURL URLWithString:urlString];
        if (!url) {
            if (completion) completion(NO, @"bad download URL");
            return;
        }
        @try {
            task = [self.session downloadTaskWithURL:url];
        } @catch (NSException *exception) {
            OCInstallLog([NSString stringWithFormat:@"Download: creating the task for part %@ threw %@",
                          [urlString lastPathComponent], exception.name ?: @"?"]);
            if (completion) completion(NO, @"could not start the download — try again");
            return;
        }
        if (!task) {
            if (completion) completion(NO, @"could not start the download — try again");
            return;
        }
    }
    // The destination rides on the task: a part that finished
    // while the app was dead is moved into place by the delegate
    // on relaunch with no pipeline running.
    task.taskDescription = dstPath;
    @synchronized (self) {
        self.task = task;
        self.currentURLString = urlString;
        self.currentDstPath = dstPath;
        self.currentPartName = [urlString lastPathComponent];
        self.progressBlock = progress;
        self.completionBlock = completion;
        self.received = 0;
        self.expected = 0;
        self.lastLoggedPercent = -1;
    }
    [task resume];
}

// Invoke the current waiter's completion exactly once, on the
// calling queue. Nil when no pipeline is waiting (a part that
// finished while the app was away): the file is already moved by
// then, and the next Install resumes from it.
- (void)completeCurrentWaiter:(BOOL)ok error:(NSString * _Nullable)error {
    void (^cb)(BOOL, NSString * _Nullable) = nil;
    @synchronized (self) {
        cb = self.completionBlock;
        self.completionBlock = nil;
        self.progressBlock = nil;
        self.task = nil;
    }
    if (cb) cb(ok, error);
}

#pragma mark - NSURLSessionDownloadDelegate

- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
      didWriteData:(int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    (void)session; (void)downloadTask; (void)bytesWritten;
    void (^pb)(double) = nil;
    @synchronized (self) {
        self.received = totalBytesWritten;
        self.expected = totalBytesExpectedToWrite;
        pb = self.progressBlock;
    }
    if (totalBytesExpectedToWrite > 0) {
        double f = (double)totalBytesWritten / (double)totalBytesExpectedToWrite;
        NSInteger pct = (NSInteger)(f * 100.0);
        @synchronized (self) {
            if (pct >= self.lastLoggedPercent + 10) {
                self.lastLoggedPercent = (pct / 10) * 10;
                OCInstallLog([NSString stringWithFormat:@"Download part %@: %ld%% · %@ of %@ · footprint %@",
                              self.currentPartName ?: @"?",
                              (long)pct,
                              OCFormatBytes((unsigned long long)totalBytesWritten),
                              OCFormatBytes((unsigned long long)totalBytesExpectedToWrite),
                              OCFormatBytes(OCCurrentFootprintBytes())]);
            }
        }
        if (pb) pb(f);
    }
}

- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
didFinishDownloadingToURL:(NSURL *)location {
    (void)session;
    NSString *dstPath = downloadTask.taskDescription;
    NSString *partName = dstPath.lastPathComponent ?: downloadTask.originalRequest.URL.lastPathComponent ?: @"?";
    if (!dstPath.length || !location) {
        [self completeCurrentWaiter:NO error:@"could not save the download"];
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:dstPath error:nil];
    NSError *moveError = nil;
    BOOL moved = [fm moveItemAtURL:location toURL:[NSURL fileURLWithPath:dstPath] error:&moveError];
    if (!moved) {
        OCInstallLog([NSString stringWithFormat:@"Download part %@: could not save the finished part: %@",
                      partName, moveError.localizedDescription ?: @"?"]);
        [self completeCurrentWaiter:NO error:@"could not save the download"];
        return;
    }
    // The part is on disk; its resume blob (if any) is now stale.
    [[NSFileManager defaultManager] removeItemAtPath:[self resumePathForDstPath:dstPath] error:nil];
    OCInstallLog([NSString stringWithFormat:@"Download part %@: finished, %@ received",
                  partName, OCFormatBytes((unsigned long long)self.received)]);
    [self completeCurrentWaiter:YES error:nil];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    (void)session;
    if (!error) return; // success is handled by didFinishDownloadingToURL
    NSString *dstPath = nil;
    NSString *urlString = nil;
    @synchronized (self) {
        dstPath = self.currentDstPath;
        urlString = self.currentURLString;
    }
    if (!dstPath.length) dstPath = task.taskDescription;
    if (!urlString.length) urlString = task.originalRequest.URL.absoluteString;
    NSString *partName = dstPath.lastPathComponent ?: urlString.lastPathComponent ?: @"?";
    // Save resume data so the next attempt continues mid-part
    // instead of from zero. It is validated before any use (see
    // OCResumeDataIsUsable), so a stale blob can never crash the
    // next Install.
    NSData *resumeData = error.userInfo[NSURLSessionDownloadTaskResumeData];
    if (resumeData.length > 0 && dstPath.length) {
        [resumeData writeToFile:[self resumePathForDstPath:dstPath] atomically:YES];
        OCInstallLog([NSString stringWithFormat:@"Download part %@: saved resume data (%@) — the next Install continues from %@",
                      partName, OCFormatBytes((unsigned long long)resumeData.length),
                      OCFormatBytes((unsigned long long)MAX(0, self.received))]);
    }
    if (OCErrorIsOutOfSpace(error)) {
        OCInstallLog([NSString stringWithFormat:@"Download part %@: failed, out of space at %@ of %@",
                      partName,
                      OCFormatBytes((unsigned long long)MAX(0, self.received)),
                      OCFormatBytes((unsigned long long)MAX(0, self.expected))]);
        [self completeCurrentWaiter:NO error:@"the phone ran out of free space while downloading — free some space and try again"];
        return;
    }
    OCInstallLog([NSString stringWithFormat:@"Download part %@: failed at %@ of %@: %@",
                  partName,
                  OCFormatBytes((unsigned long long)MAX(0, self.received)),
                  OCFormatBytes((unsigned long long)MAX(0, self.expected)),
                  error.localizedDescription ?: @"?"]);
    if (OCErrorIsNetworkFailure(error)) {
        // Recoverable: the caller waits for the connection
        // and retries; no error reaches the screen.
        [self completeCurrentWaiter:NO error:OCNetworkErrorString(error)];
        return;
    }
    [self completeCurrentWaiter:NO error:@"download failed — check Wi-Fi and try again"];
}

- (void)URLSessionDidFinishEventsForBackgroundURLSession:(NSURLSession *)session {
    (void)session;
    void (^handler)(void) = nil;
    @synchronized (self) {
        handler = self.backgroundCompletion;
        self.backgroundCompletion = nil;
    }
    if (handler) {
        OCInstallLog(@"Background download events delivered");
        handler();
    }
}

@end

// Downloads one chunk to dstPath. Returns YES when the file is in
// place. Reports this chunk's 0..1 progress via progressBlock. The
// transfer itself runs in the background session's daemon (see
// OCChunkedDownload); this call only parks the calling thread until
// the delegate reports the part done or failed.
static BOOL DownloadChunk(NSString *urlString, NSString *dstPath, void (^progressBlock)(double), NSString **errorOut) {
    if (!urlString.length || !dstPath.length) return NO;
    __block BOOL ok = NO;
    __block NSString *downloadError = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[OCChunkedDownload sharedDownload] downloadPartAtURL:urlString
                                                   toPath:dstPath
                                                 progress:progressBlock
                                               completion:^(BOOL success, NSString * _Nullable error) {
        ok = success;
        downloadError = error;
        dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    if (errorOut) *errorOut = downloadError;
    return ok;
}

// Appends each chunk file to dstPath in order, streaming 1 MB at a
// time so memory stays flat. Returns NO (and removes a partial dst)
// on failure.
static BOOL AssembleChunks(NSArray<NSString *> *chunkPaths, NSString *dstPath) {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:dstPath error:nil];
    if (![fm createFileAtPath:dstPath contents:nil attributes:nil]) return NO;
    NSFileHandle *out = [NSFileHandle fileHandleForWritingAtPath:dstPath];
    if (!out) return NO;
    BOOL ok = YES;
    for (NSString *chunkPath in chunkPaths) {
        NSFileHandle *in = [NSFileHandle fileHandleForReadingAtPath:chunkPath];
        if (!in) { ok = NO; break; }
        while (YES) {
            // @autoreleasepool per chunk, same as SHA256OfFile
            // above: without it the 1 MB autoreleased NSData from
            // every read accumulates in the install block's pool
            // for the whole 451 MB assembly.
            @autoreleasepool {
                NSData *data = [in readDataOfLength:1 << 20];
                if (data.length == 0) break;
                @try {
                    [out writeData:data];
                } @catch (NSException *exception) {
                    ok = NO;
                    break;
                }
            }
        }
        [in closeFile];
        if (!ok) break;
    }
    [out closeFile];
    if (!ok) [fm removeItemAtPath:dstPath error:nil];
    return ok;
}

@interface OCGuestInstall (Private)

+ (void)installGuestToOnQueue:(NSString *)rootfsPath
                     progress:(void (^)(double, NSString *, long long, long long, NSInteger, NSInteger))progress
                   completion:(void (^)(BOOL, NSString *))completion;
+ (NSDictionary *)verifiedRootfsFingerprint;
+ (BOOL)verifiedFingerprintMatchesPath:(NSString *)path attrs:(NSDictionary *)attrs;

@end

// Verified-image fingerprint: once the install pipeline has
// SHA-256'd the extracted image, the verdict is remembered in
// NSUserDefaults as the file's path, size, modification date AND
// the hash it verified as. guestInstalledAt — called on the boot
// path (KernGlue) and at install start/end — then answers from
// that fingerprint with a stat call instead of re-hashing 1.78 GB.
// The fingerprint only counts for the exact file it was recorded
// for: any size or mtime change voids it. The recorded hash is
// what tells an older release from the current one without
// hashing: a fingerprint hash that differs from kOCGuestImageSHA256
// means the image is an older release — an update is available,
// not a failure. (TermX c2f4ed5, same mechanism.)
static NSString *const kOCVerifiedRootfsKey = @"oc.verified-rootfs";

@implementation OCGuestInstall

// Cheap by design: exists + size + read-only bit, then the
// recorded fingerprint or the ext4 magic. NEVER a hash here —
// this runs on the boot path (KernGlue), and a full SHA-256 of
// 1.78 GB on every boot is the stall the fingerprint exists to
// avoid. A version difference is NOT a failure: an older release
// that is a valid ext4 image boots exactly like the current one,
// and the update is offered separately. Only a file that cannot
// be a guest image at all — wrong size, or not ext4 — is damaged.
// Launch recovery for an interrupted swap: the pipeline moves the
// live image to .old, moves .new into place, records the
// fingerprint, then deletes .old. A kill between those steps must
// not strand the phone imageless or leave a stale .old behind.
+ (void)recoverInterruptedSwapAt:(NSString *)rootfsPath {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *oldPath = [rootfsPath stringByAppendingString:@".old"];
    BOOL live = [fm fileExistsAtPath:rootfsPath];
    BOOL old = [fm fileExistsAtPath:oldPath];
    if (!live && old) {
        if ([fm moveItemAtPath:oldPath toPath:rootfsPath error:nil]) {
            OCInstallLog(@"Install recovery: restored previous image");
        }
    } else if (live && old) {
        [fm removeItemAtPath:oldPath error:nil];
        OCInstallLog(@"Install recovery: removed leftover previous image after a completed swap");
    }
}

+ (BOOL)guestInstalledAt:(NSString *)rootfsPath error:(NSString **)error {
    [self recoverInterruptedSwapAt:rootfsPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [fm attributesOfItemAtPath:rootfsPath error:nil];
    if (!attrs) {
        if (error) *error = @"The system image is not installed";
        return NO;
    }
    // This exact file was already hash-verified: the verdict
    // stands, whatever release it was verified as. The fingerprint
    // is checked before any size comparison: an older release's
    // image has a different size than this build's, and a size
    // gate here would call every older image damaged.
    if ([self verifiedFingerprintMatchesPath:rootfsPath attrs:attrs]) return YES;
    // Not yet verified by this build, or the file changed since it
    // was: a half-extracted file still carries write bits, so it
    // is not installed — and hashing it would only waste a second.
    if ([attrs filePosixPermissions] & 0222) {
        if (error) *error = @"The system image is not verified. Reinstall it";
        return NO;
    }
    // Read-only, no fingerprint: an image installed by an older
    // build, or an older release. If it is a real ext4 image it
    // boots; only a file that is not ext4 at all is damaged.
    if ([self imageLooksLikeExt4At:rootfsPath]) return YES;
    if (error) *error = @"The system image is damaged. Reinstall it";
    return NO;
}

+ (NSDictionary *)verifiedRootfsFingerprint {
    id fp = [[NSUserDefaults standardUserDefaults] objectForKey:kOCVerifiedRootfsKey];
    return [fp isKindOfClass:[NSDictionary class]] ? fp : nil;
}

+ (BOOL)verifiedFingerprintMatchesPath:(NSString *)path attrs:(NSDictionary *)attrs {
    NSDictionary *fp = [self verifiedRootfsFingerprint];
    if (!fp) return NO;
    // Compare canonicalized: the fingerprint is recorded with
    // the install path (/var/...), while the boot path is
    // canonicalized to /private/var/... before run(), so an
    // exact compare missed and the Boot config line logged
    // rootfsSHA256=unrecorded for a verified image.
    NSString *recorded = [fp[@"path"] isKindOfClass:[NSString class]] ? [fp[@"path"] stringByResolvingSymlinksInPath] : nil;
    if (![recorded isEqualToString:[path stringByResolvingSymlinksInPath]]) return NO;
    if ([fp[@"size"] unsignedLongLongValue] != [attrs fileSize]) return NO;
    NSDate *mtime = fp[@"mtime"];
    if (![mtime isKindOfClass:[NSDate class]]) return NO;
    return [mtime isEqualToDate:[attrs fileModificationDate]];
}

+ (void)recordVerifiedFingerprintForPath:(NSString *)path attrs:(NSDictionary *)attrs hash:(NSString *)hash {
    NSMutableDictionary *fp = [NSMutableDictionary dictionaryWithDictionary:
        @{@"path": path,
          @"size": @([attrs fileSize]),
          @"mtime": [attrs fileModificationDate]}];
    if ([hash isKindOfClass:[NSString class]] && hash.length) fp[@"sha256"] = hash;
    [[NSUserDefaults standardUserDefaults] setObject:fp forKey:kOCVerifiedRootfsKey];
}

// The hash this exact file was verified as, from its fingerprint —
// or nil when no fingerprint (or no hash field in it) answers for
// this file. Cheap: a stat plus a defaults read, never a hash.
+ (nullable NSString *)installedImageVerifiedHashAt:(NSString *)rootfsPath {
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:rootfsPath error:nil];
    if (!attrs) return nil;
    if (![self verifiedFingerprintMatchesPath:rootfsPath attrs:attrs]) return nil;
    NSString *hash = [self verifiedRootfsFingerprint][@"sha256"];
    return [hash isKindOfClass:[NSString class]] ? hash : nil;
}

+ (long long)fullDownloadSize {
    long long total = 0;
    for (NSInteger i = 0; i < kOCGuestImageChunkCount; i++) total += kOCGuestImageChunkSizes[i];
    return total;
}

// Cheap: is the installed image already this build's release? Only
// the fingerprint's recorded hash can answer without hashing 1.78 GB.
+ (BOOL)installedImageIsCurrentReleaseAt:(NSString *)rootfsPath {
    NSString *hash = [self installedImageVerifiedHashAt:rootfsPath];
    return hash != nil && [hash isEqualToString:kOCGuestImageSHA256];
}

// The ext4 superblock magic 0xEF53 at offset 1080 (1024-byte boot
// sector + 56 bytes into the superblock), little-endian. A two-byte
// pread: the cheap proof a read-only image with no fingerprint is a
// real ext4 filesystem, not a truncated or foreign file.
+ (BOOL)imageLooksLikeExt4At:(NSString *)path {
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return NO;
    @try {
        [handle seekToFileOffset:1080];
        NSData *magic = [handle readDataOfLength:2];
        [handle closeFile];
        if (magic.length != 2) return NO;
        const uint8_t *b = (const uint8_t *)magic.bytes;
        return b[0] == 0x53 && b[1] == 0xEF;
    } @catch (NSException *exception) {
        return NO;
    }
}

+ (nullable NSString *)SHA256OfImageAt:(NSString *)path {
    NSError *error = nil;
    return SHA256OfFile(path, &error);
}

// The pipeline's one-time verify: full SHA-256 of the extracted
// image, run once after extraction. On success the fingerprint is
// recorded (with the hash), so every later guestInstalledAt call
// is a stat. A failure here is a genuinely damaged fresh download,
// so the error says damaged — a version difference is not
// corruption, and this function only ever runs against the file
// the pipeline just extracted for this release.
+ (BOOL)guestImageHashValidAt:(NSString *)rootfsPath error:(NSString **)error {
    NSError *hashError = nil;
    NSString *hash = SHA256OfFile(rootfsPath, &hashError);
    if (!hash || ![hash isEqualToString:kOCGuestImageSHA256]) {
        if (error) *error = @"The downloaded system image is damaged. Try again";
        return NO;
    }
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:rootfsPath error:nil];
    if (attrs) [self recordVerifiedFingerprintForPath:rootfsPath attrs:attrs hash:hash];
    return YES;
}

// Streaming gunzip of src (.gz) to dst. Returns NO with *error set on
// failure; the caller checks the hashes. progress, when given, is
// called with the total bytes written so far (throttled by the
// caller); the extraction logs every 10% with bytes and footprint,
// so a kill mid-extraction leaves its exact position instead of
// silence. Stops cleanly when the background budget expires
// (s_extractionStopRequested, set by the install's expiration
// handler): a partial dst is deleted, the error says paused, and
// the verified .gz is kept so the next Install resumes at
// extraction instead of re-downloading.
+ (BOOL)gunzipFile:(NSString *)src to:(NSString *)dst progress:(void (^)(unsigned long long))progress error:(NSString **)error {
    gzFile gz = gzopen(src.UTF8String, "rb");
    if (!gz) {
        if (error) *error = @"Couldn’t open the downloaded archive";
        return NO;
    }
    FILE *out = fopen(dst.UTF8String, "wb");
    if (!out) {
        gzclose(gz);
        if (error) *error = @"Couldn’t write the system image";
        return NO;
    }
    // 1 MiB stdio buffer, set before any I/O on the stream: the
    // default is the filesystem block size (4 KiB on APFS), which
    // turns a 1.78 GB extraction into ~1.1 M write() calls.
    setvbuf(out, NULL, _IOFBF, 1 << 20);
    // Heap buffer, never the stack: TermX's SIGBUS (commit d2b4f2e)
    // was a 1 MiB gunzip buffer on a 512 KiB GCD worker stack, so the
    // first gzread touched the guard page and died. 256 KiB heap.
    const size_t kGunzipBufferSize = 256 << 10;
    uint8_t *buffer = malloc(kGunzipBufferSize);
    if (!buffer) {
        fclose(out);
        gzclose(gz);
        if (error) *error = @"Couldn’t start extraction";
        return NO;
    }
    int n;
    BOOL ok = YES;
    BOOL stopped = NO;
    unsigned long long written = 0;
    while ((n = gzread(gz, buffer, (unsigned)kGunzipBufferSize)) > 0) {
        if (s_extractionStopRequested) { stopped = YES; ok = NO; break; }
        if (fwrite(buffer, 1, (size_t)n, out) != (size_t)n) { ok = NO; break; }
        written += (unsigned long long)n;
        if (progress) progress(written);
    }
    if (n < 0) ok = NO;
    free(buffer);
    fclose(out);
    gzclose(gz);
    if (!ok) {
        [[NSFileManager defaultManager] removeItemAtPath:dst error:nil];
        if (error) {
            *error = stopped ? @"Install paused. The verified archive is kept; tap Try Again to continue"
                             : @"The downloaded archive is corrupt. Try again";
        }
    }
    return ok;
}

+ (void)reconnectBackgroundSessionWithCompletionHandler:(void (^)(void))handler {
    [OCChunkedDownload reconnectBackgroundSessionWithCompletionHandler:handler];
}

+ (void)downloadFileAtURL:(NSString *)urlString
                   toPath:(NSString *)dstPath
                 progress:(void (^)(double))progress
               completion:(void (^)(BOOL, NSString * _Nullable))completion {
    [[OCChunkedDownload sharedDownload] downloadPartAtURL:urlString
                                                   toPath:dstPath
                                                 progress:progress
                                               completion:completion];
}

+ (BOOL)downloadErrorIsNetworkFailure:(NSString *)error {
    return [error hasPrefix:@"network:"];
}

+ (void)waitForNetworkReturn {
    OCWaitForNetworkReturn();
}

+ (void)installGuestTo:(NSString *)rootfsPath
              progress:(void (^)(double, NSString *, long long, long long, NSInteger, NSInteger))progress
            completion:(void (^)(BOOL, NSString *))completion {
    // The installed check SHA-256s a 1.78 GB image: never on the main
    // thread (TermX 8c76d48). The whole install runs on a background
    // queue; progress and completion hop to the main queue themselves.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self installGuestToOnQueue:rootfsPath progress:progress completion:completion];
    });
}

+ (void)installGuestToOnQueue:(NSString *)rootfsPath
                     progress:(void (^)(double, NSString *, long long, long long, NSInteger, NSInteger))progress
                   completion:(void (^)(BOOL, NSString *))completion {
    static BOOL s_installInProgress = NO;
    BOOL alreadyRunning = NO;
    @synchronized(self) {
        alreadyRunning = s_installInProgress;
        if (!alreadyRunning) s_installInProgress = YES;
    }
    if (alreadyRunning) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(NO, @"install already in progress");
        });
        return;
    }
    // Background-task assertion around the whole pipeline (TermX
    // 8c76d48): the hash/gunzip/verify steps take longer than a
    // background wake's budget, and a kill mid-pipeline used to leave
    // a partial image plus a fresh resume blob. Here there is no blob,
    // but verified chunks are still worth keeping: the assertion is
    // ended in finish, the single funnel every exit goes through.
    // The expiration handler stops the extraction cleanly instead
    // of leaving the app frozen mid-gunzip: see s_extractionStopRequested.
    s_extractionStopRequested = NO;
    __block UIBackgroundTaskIdentifier bgTask =
        [[UIApplication sharedApplication] beginBackgroundTaskWithExpirationHandler:^{
            // The background budget (~30 s) ran out mid-pipeline.
            // If the extraction is running, stop it cleanly here
            // instead of being frozen mid-gunzip and killed while
            // suspended with no log line: the gunzip loop checks
            // the flag per chunk, deletes the partial .new, and
            // the verified archive is kept, so the next Install
            // resumes at extraction instead of re-downloading.
            // Expiration only ends the assertion; the pipeline
            // keeps its verified chunks and the next Install
            // resumes from them.
            OCInstallLog(@"Background time expired during install — stopping cleanly, the verified archive is kept");
            s_extractionStopRequested = YES;
        }];
    void (^finish)(BOOL, NSString *) = ^(BOOL ok, NSString *error) {
        if (bgTask != UIBackgroundTaskInvalid) {
            [[UIApplication sharedApplication] endBackgroundTask:bgTask];
            bgTask = UIBackgroundTaskInvalid;
        }
        @synchronized(self) { s_installInProgress = NO; }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(ok, error);
        });
    };

    // An interrupted swap from a killed earlier attempt is healed
    // before anything else reads the live path.
    [self recoverInterruptedSwapAt:rootfsPath];
    // Skip only when the installed image is already this build's
    // release. An older valid image is NOT skipped: Install (and
    // Update) means "get the current image", and the pipeline swaps
    // it in only after the new one verifies. (TermX c2f4ed5.)
    if ([self installedImageIsCurrentReleaseAt:rootfsPath]) {
        finish(YES, nil);
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *guestDir = [rootfsPath stringByDeletingLastPathComponent];
    [fm createDirectoryAtPath:guestDir withIntermediateDirectories:YES attributes:nil error:nil];
    // Download staging lives in Documents (guest/downloads), not
    // tmp: every engine-owned file sits in the Files-visible
    // Engine folder, and a verified archive survives an iOS tmp
    // purge between attempts. Parts and the assembled .gz are
    // removed by the pipeline as before.
    NSString *tmpDir = [guestDir stringByAppendingPathComponent:@"downloads"];
    [fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *gzPath = [tmpDir stringByAppendingPathComponent:@"opencode-rootfs.ext4.gz"];
    unsigned long long gzSize = 0;
    for (NSInteger i = 0; i < kOCGuestImageChunkCount; i++) gzSize += (unsigned long long)kOCGuestImageChunkSizes[i];
    NSMutableArray<NSString *> *chunkPaths = [NSMutableArray arrayWithCapacity:(NSUInteger)kOCGuestImageChunkCount];
    for (NSInteger i = 0; i < kOCGuestImageChunkCount; i++) {
        [chunkPaths addObject:[tmpDir stringByAppendingPathComponent:kOCGuestImageChunkNames[i]]];
    }
    // One-time migration: an interrupted install under the old
    // build staged parts (and possibly a verified archive) in
    // tmp. Move whatever is still there into Documents staging so
    // the resume below can keep it, then the tmp copies are gone.
    {
        NSString *legacyDir = NSTemporaryDirectory();
        NSMutableArray<NSString *> *legacyNames = [NSMutableArray arrayWithObject:@"opencode-rootfs.ext4.gz"];
        for (NSInteger i = 0; i < kOCGuestImageChunkCount; i++) {
            [legacyNames addObject:kOCGuestImageChunkNames[i]];
            [legacyNames addObject:[kOCGuestImageChunkNames[i] stringByAppendingString:@".resume"]];
        }
        BOOL movedAny = NO;
        for (NSString *name in legacyNames) {
            NSString *legacyPath = [legacyDir stringByAppendingPathComponent:name];
            NSString *stagedPath = [tmpDir stringByAppendingPathComponent:name];
            if ([fm fileExistsAtPath:legacyPath] && ![fm fileExistsAtPath:stagedPath]) {
                if ([fm moveItemAtPath:legacyPath toPath:stagedPath error:nil]) movedAny = YES;
            }
        }
        if (movedAny) OCInstallLog(@"Download staging moved from tmp to Documents/Engine/guest/downloads");
    }
    // The assembled .gz, once verified, is the resume point for the
    // whole install: a kill during extraction or verification must
    // cost a ~30 s re-extraction, never a 451 MB re-download. So
    // the archive is NOT deleted blindly here. If a verified .gz is
    // already on disk (a previous attempt got past assembly), the
    // download and the assembly are both skipped; if it is stale
    // or damaged it is deleted and the pipeline re-downloads.
    // (2026-11-25: the old code deleted the archive at install
    // start and the parts after assembly, so every kill during
    // extraction forced a full re-download — the crash loop.)
    BOOL haveVerifiedGz = FileHasSize(gzPath, (long long)gzSize) && FileHasHash(gzPath, kOCGuestImageGzSHA256);
    if (haveVerifiedGz) {
        OCInstallLog(@"Archive already downloaded and verified — skipping download and assembly");
        for (NSString *chunkPath in chunkPaths) {
            [fm removeItemAtPath:chunkPath error:nil];
            [fm removeItemAtPath:[chunkPath stringByAppendingString:@".resume"] error:nil];
        }
    } else {
        [fm removeItemAtPath:gzPath error:nil];
    }
    // The installed image is NOT deleted here: the pipeline
    // extracts to a side file and swaps it in only after the new
    // image is verified, so a failed or cancelled update leaves
    // the working image in place (see below).

    // Resume from the furthest verified stage. A size-correct .new
    // from an interrupted attempt goes straight to verification
    // (or to the swap when its fingerprint already proves it);
    // only a .new that fails verification falls back to
    // re-extraction, and only a missing archive falls back to
    // downloading.
    NSString *newPath = [rootfsPath stringByAppendingString:@".new"];
    BOOL haveExtractedNew = FileHasSize(newPath, kOCGuestImageSize);
    BOOL extractedVerified = NO;
    if (haveExtractedNew) {
        NSDictionary *newAttrs = [fm attributesOfItemAtPath:newPath error:nil];
        BOOL fingerprinted = newAttrs != nil &&
            [self verifiedFingerprintMatchesPath:newPath attrs:newAttrs] &&
            [[self verifiedRootfsFingerprint][@"sha256"] isEqualToString:kOCGuestImageSHA256];
        OCInstallLog(fingerprinted ? @"Install resume: stage=swap" : @"Install resume: stage=verify");
        ReportProgress(progress, 0.95, @"Verifying…", 0, 0, 0, 0);
        NSString *resumeVerifyError = nil;
        if (fingerprinted || [self guestImageHashValidAt:newPath error:&resumeVerifyError]) {
            extractedVerified = YES;
        } else {
            OCInstallLog(@"Extracted image failed verification — re-extracting");
            [fm removeItemAtPath:newPath error:nil];
            haveExtractedNew = NO;
        }
    } else if (haveVerifiedGz) {
        OCInstallLog(@"Install resume: stage=extract");
    } else {
        OCInstallLog(@"Install resume: stage=download");
    }

    // Free-space gate (TermX Phase 1: a download that dies on a
    // full disk used to look like a network failure, and the user
    // was sent to check Wi-Fi). Peak additional disk is the
    // archive (only when it still needs downloading) plus the
    // extracted .new plus margin. The live image is NOT added:
    // it already sits on disk, so freeSpace already excludes it,
    // and the swap renames rather than copies. (The old gate
    // added the live image again and refused installs with
    // several GB actually free.) Skipped entirely at the swap
    // stage, which needs no new space. Fails cleanly with the
    // real numbers instead of dying mid-extraction.
    if (!extractedVerified) {
        unsigned long long freeSpace = OCFreeSpaceAtPath(tmpDir);
        unsigned long long neededSpace = (haveVerifiedGz ? 0 : gzSize) + (unsigned long long)kOCGuestImageSize + (512ULL << 20);
        OCInstallLog([NSString stringWithFormat:@"Install: %@ free, %@ needed for the guest image",
                      OCFormatBytes(freeSpace), OCFormatBytes(neededSpace)]);
        if (freeSpace > 0 && freeSpace < neededSpace) {
            finish(NO, [NSString stringWithFormat:@"Not enough free space: %@ needed, %@ free",
                        OCFormatGB(neededSpace), OCFormatGB(freeSpace)]);
            return;
        }
    }

    // Download each chunk in order. A chunk that is already on disk
    // with the right size and SHA-256 is kept: that is the resume.
    // Skipped entirely when a verified archive is already on disk
    // (haveVerifiedGz above): the loop condition keeps it from
    // running at all, and the assembly below is guarded the same way.
    for (NSInteger i = 0; i < kOCGuestImageChunkCount && !haveVerifiedGz && !extractedVerified; i++) {
        NSString *chunkPath = chunkPaths[(NSUInteger)i];
        if (FileHasSize(chunkPath, kOCGuestImageChunkSizes[i]) && FileHasHash(chunkPath, kOCGuestImageChunkSHA256[i])) {
            OCInstallLog([NSString stringWithFormat:@"Part %ld of %ld already downloaded and verified — keeping it",
                          (long)(i + 1), (long)kOCGuestImageChunkCount]);
            long long keptBytes = 0;
            for (NSInteger k = 0; k <= i; k++) keptBytes += kOCGuestImageChunkSizes[k];
            ReportProgress(progress, (double)i / (double)kOCGuestImageChunkCount * 0.6,
                           [NSString stringWithFormat:@"Part %ld of %ld already downloaded…", (long)(i + 1), (long)kOCGuestImageChunkCount],
                           keptBytes, (long long)gzSize, i + 1, kOCGuestImageChunkCount);
            continue;
        }
        [fm removeItemAtPath:chunkPath error:nil];
        NSString *chunkURL = [kOCGuestImageChunkBaseURL stringByAppendingString:chunkPath.lastPathComponent];
        // Network failures retry without limit: the part
        // waits for the connection to return and resumes
        // (resume data keeps the bytes already received),
        // so airplane mode mid-install shows Waiting for
        // connection… and finishes by itself. Only fatal
        // failures (out of space, a save error) and
        // repeated verification failures surface, bounded.
        BOOL chunkOK = NO;
        int verificationFailures = 0;
        int fatalFailures = 0;
        NSString *lastFatalError = nil;
        for (int attempt = 1; !chunkOK; attempt++) {
            NSInteger chunkIndex = i;
            NSString *step = [NSString stringWithFormat:@"Downloading part %ld of %ld…", (long)(chunkIndex + 1), (long)kOCGuestImageChunkCount];
            OCInstallLog([NSString stringWithFormat:@"Downloading part %ld of %ld… (attempt %d)",
                          (long)(chunkIndex + 1), (long)kOCGuestImageChunkCount, attempt]);
            long long priorBytes = 0;
            for (NSInteger k = 0; k < chunkIndex; k++) priorBytes += kOCGuestImageChunkSizes[k];
            ReportProgress(progress, (double)chunkIndex / (double)kOCGuestImageChunkCount * 0.6, step,
                           priorBytes, (long long)gzSize, chunkIndex + 1, kOCGuestImageChunkCount);
            NSString *downloadError = nil;
            BOOL downloaded = DownloadChunk(chunkURL, chunkPath, ^(double chunkFraction) {
                double overall = (double)chunkIndex + chunkFraction;
                long long received = priorBytes + (long long)(chunkFraction * (double)kOCGuestImageChunkSizes[chunkIndex]);
                ReportProgress(progress, overall / (double)kOCGuestImageChunkCount * 0.6, step,
                               received, (long long)gzSize, chunkIndex + 1, kOCGuestImageChunkCount);
            }, &downloadError);
            if (!downloaded) {
                if ([OCGuestInstall downloadErrorIsNetworkFailure:downloadError]) {
                    ReportProgress(progress, (double)chunkIndex / (double)kOCGuestImageChunkCount * 0.6,
                                   @"Waiting for connection…",
                                   priorBytes, (long long)gzSize, chunkIndex + 1, kOCGuestImageChunkCount);
                    [OCGuestInstall waitForNetworkReturn];
                    continue;
                }
                lastFatalError = downloadError;
                fatalFailures++;
                OCInstallLog([NSString stringWithFormat:@"Part %ld of %ld download failed (%d): %@",
                              (long)(i + 1), (long)kOCGuestImageChunkCount, fatalFailures,
                              downloadError ?: @"unknown"]);
                if (fatalFailures >= 3) break;
                [NSThread sleepForTimeInterval:3];
                continue;
            }
            chunkOK = FileHasSize(chunkPath, kOCGuestImageChunkSizes[i]) && FileHasHash(chunkPath, kOCGuestImageChunkSHA256[i]);
            if (!chunkOK) {
                verificationFailures++;
                OCInstallLog([NSString stringWithFormat:@"Part %ld of %ld failed verification (%d) — re-downloading it",
                              (long)(i + 1), (long)kOCGuestImageChunkCount, verificationFailures]);
                [fm removeItemAtPath:chunkPath error:nil];
                if (verificationFailures >= 3) break;
            } else {
                OCInstallLog([NSString stringWithFormat:@"Part %ld of %ld downloaded and verified",
                              (long)(i + 1), (long)kOCGuestImageChunkCount]);
            }
        }
        if (!chunkOK) {
            finish(NO, lastFatalError ?: [NSString stringWithFormat:@"Part %ld of %ld couldn’t download. Check Wi-Fi and try again", (long)(i + 1), (long)kOCGuestImageChunkCount]);
            return;
        }
    }

    if (extractedVerified) {
        // Resumed at verify/swap: no download, assembly, or
        // extraction left to do.
    } else if (haveVerifiedGz) {
        ReportProgress(progress, 0.6, @"Archive ready…", 0, 0, 0, 0);
    } else {
        ReportProgress(progress, 0.6, @"Verifying the download…", 0, 0, 0, 0);
        if (!AssembleChunks(chunkPaths, gzPath) || !FileHasHash(gzPath, kOCGuestImageGzSHA256)) {
            [fm removeItemAtPath:gzPath error:nil];
            // The parts are kept (each passed its own SHA-256), so the next
            // Install only re-assembles instead of re-downloading.
            finish(NO, @"The download is damaged. Try again");
            return;
        }
        // The .gz is verified: the parts are redundant now (a later
        // failure is in gunzip, where re-downloading is the correct
        // recovery anyway), so drop them before the 1.78 GB extraction
        // — that keeps the extraction peak at .gz + new image + old
        // image instead of adding 451 MB of parts to it.
        for (NSString *chunkPath in chunkPaths) {
            [fm removeItemAtPath:chunkPath error:nil];
            [fm removeItemAtPath:[chunkPath stringByAppendingString:@".resume"] error:nil];
        }
        OCInstallLog(@"Download verified — part files removed to free space for extraction");
    }
    if (!extractedVerified) {
        ReportProgress(progress, 0.7, @"Extracting…", 0, 0, 0, 0);
        // Extract to a side file, not the live image: the installed
        // image keeps booting until the new one is verified, and a
        // failed update leaves it untouched instead of deleting a
        // working image and failing halfway (the 2026-11-23 lesson:
        // an update must never brick a setup that already works).
        // A stale .new from a killed earlier pipeline is dropped
        // first so a later free-space check stays honest. (A
        // size-correct .new was already resumed above and never
        // reaches this deletion.)
        [fm removeItemAtPath:newPath error:nil];
        OCInstallLog(@"Extracting the image — 1.78 GB, progress every 10%");
        __block NSInteger lastExtractLoggedPercent = 0;
        NSString *extractError = nil;
        if (![self gunzipFile:gzPath to:newPath progress:^(unsigned long long bytesWritten) {
            double f = (double)bytesWritten / (double)kOCGuestImageSize;
            NSInteger pct = (NSInteger)(f * 100.0);
            if (pct >= lastExtractLoggedPercent + 10) {
                lastExtractLoggedPercent = (pct / 10) * 10;
                OCInstallLog([NSString stringWithFormat:@"Extraction: %ld%% · %@ of %@ written · footprint %@",
                              (long)pct,
                              OCFormatBytes(bytesWritten),
                              OCFormatBytes((unsigned long long)kOCGuestImageSize),
                              OCFormatBytes(OCCurrentFootprintBytes())]);
                ReportProgress(progress, 0.7 + f * 0.25, @"Extracting…", 0, 0, 0, 0);
            }
        } error:&extractError]) {
            finish(NO, extractError);
            return;
        }
        OCInstallLog(@"Extraction finished — verifying the image…");
        // The verified .gz is NOT deleted here any more: it stays
        // until the swap below succeeds, so a kill during the verify
        // or the swap costs a re-extraction, never a re-download.
        ReportProgress(progress, 0.95, @"Verifying…", 0, 0, 0, 0);
        // The pipeline's own one-time verify, not guestInstalledAt:
        // the just-extracted file still carries write bits until the
        // chmod below, and guestInstalledAt treats that as unverified.
        NSString *verifyError = nil;
        if (![self guestImageHashValidAt:newPath error:&verifyError]) {
            [fm removeItemAtPath:newPath error:nil];
            finish(NO, verifyError ?: @"The system image couldn’t be verified. Try again");
            return;
        }
    }
    // The runtime requires a read-only image: no write bits at all.
    NSDictionary *attrs = @{NSFilePosixPermissions : @(0444)};
    [fm setAttributes:attrs ofItemAtPath:newPath error:nil];
    // Swap only now that the new image is verified. Order: live
    // -> .old, .new -> live, record the fingerprint, delete
    // .old. The old code deleted the live image first, so a
    // failed move left no image at all while its error claimed
    // the old one was still in place. Same directory throughout,
    // so every move is a rename. A failure after live -> .old
    // rolls .old back; a kill anywhere in the sequence is healed
    // by recoverInterruptedSwapAt: on the next launch or install.
    // The verified .new is kept on swap failure so the next
    // attempt resumes at the swap.
    NSString *oldPath = [rootfsPath stringByAppendingString:@".old"];
    [fm removeItemAtPath:oldPath error:nil];
    BOOL hadLive = [fm fileExistsAtPath:rootfsPath];
    NSError *swapError = nil;
    if (hadLive && ![fm moveItemAtPath:rootfsPath toPath:oldPath error:&swapError]) {
        OCInstallLog([NSString stringWithFormat:@"Install swap failed moving the previous image aside: %@", swapError.localizedDescription ?: @"unknown"]);
        finish(NO, @"Couldn’t install the new image. The previous image is still in place");
        return;
    }
    if (![fm moveItemAtPath:newPath toPath:rootfsPath error:&swapError]) {
        OCInstallLog([NSString stringWithFormat:@"Install swap failed moving the new image in: %@", swapError.localizedDescription ?: @"unknown"]);
        BOOL restored = hadLive && [fm moveItemAtPath:oldPath toPath:rootfsPath error:nil];
        if (restored) OCInstallLog(@"Install swap rolled back: previous image restored");
        finish(NO, restored ? @"Couldn’t install the new image. The previous image was restored"
                            : @"Couldn’t install the new image. Try again");
        return;
    }
    NSDictionary *finalAttrs = [fm attributesOfItemAtPath:rootfsPath error:nil];
    if (finalAttrs) [self recordVerifiedFingerprintForPath:rootfsPath attrs:finalAttrs hash:kOCGuestImageSHA256];
    [fm removeItemAtPath:oldPath error:nil];
    // Only now, with the new image swapped in and fingerprinted,
    // is the archive redundant: delete it.
    [fm removeItemAtPath:gzPath error:nil];
    OCInstallLog(@"Install complete — guest image ready");
    ReportProgress(progress, 1.0, @"Ready", 0, 0, 0, 0);
    finish(YES, nil);
}

@end
