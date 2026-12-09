// OCKernGlue - see KernGlue.h.
// SPDX-License-Identifier: GPL-2.0-or-later
#import "KernGlue.h"
#import "KernariumRuntime.h"
#import "OCEngine.h"
#import "OCGuestInstall.h"
#import "OCVsockBridge.h"
#import "OCLocalhostProxy.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <os/proc.h>
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/stat.h>

// Local typedef: the header declares the getter as a plain function,
// not as a function-pointer type.
typedef const kernarium_runtime_api *(*OCKernariumGetApi)(void);

// The Linux guest's RAM is decided by the device from the
// process's own memory budget: os_proc_available_memory()
// plus the current footprint is the total the process may
// hold; the guest gets what is left after the runtime
// engine's bytes and a reserve for the app and GPU growth,
// rounded down to the runtime's admitted 64 MiB steps,
// capped by the process address-space measurement and by
// the runtime's own ceiling (min(9152 MiB window, physical
// RAM), stepped; see guest_memory_budget.hpp
// process_guest_memory_ceiling_mib). The runtime's GPU
// budget plan then double-checks the choice: a size the
// plan calls short of its floor steps down until it
// clears. Floor 1024 MiB. (96e29b7 sized from physical
// RAM alone and picked 4608 MiB against a 4011 MiB budget
// on the user's phone; the arithmetic below is the fix,
// and the boot log prints every input.) vCPUs scale with
// the host, clamped to 2..4:
// with 2, serve alone saturated both cores (119-136% CPU)
// while the TUI and tool shells queued behind it, and simple
// chat requests timed out. The host has 6 cores, so 4 guest
// vCPUs leave the app and iOS their share. The same count
// feeds plan_gpu_budget, whose gadget cache cap follows the
// vCPU count.
static const uint32_t kGuestMemoryFloorMiB = 1024;
// Reserve for the app's own growth (UI, GPU surfaces) beyond
// the engine bytes the runtime plan reports. The plan's
// short-of-floor check is the second guard, so the reserve
// covers app-side spikes, not the whole safety margin.
static const uint64_t kGuestMemoryReserveBytes = 512ULL << 20;

// The process's current memory footprint (phys_footprint
// via task_info). os_proc_available_memory() reports what
// is left under the process limit; budget + footprint is
// the total the process may hold, which is the number the
// guest size must fit inside.
static uint64_t OCPhysFootprintBytes(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        return (uint64_t)info.phys_footprint;
    }
    return 0;
}

// The native kernel window the runtime must reserve for a
// guest of guestBytes: the RAM, an auxiliary allowance of the
// same size clamped to 1..4 GiB, and a fixed 1 GiB + 44 KiB
// span (TermX TXNativeWindowBytes, mirroring
// native_kernel_layout.hpp).
static uint64_t OCNativeWindowBytes(uint64_t guestBytes) {
    const uint64_t page = 4096;
    uint64_t rounded = (guestBytes + page - 1) & ~(page - 1);
    uint64_t allowance = rounded;
    if (allowance < (1ULL << 30)) allowance = 1ULL << 30;
    if (allowance > (4ULL << 30)) allowance = 4ULL << 30;
    return rounded + allowance + (1ULL << 30) + (32ULL << 10) + 3 * 4096;
}

// The largest guest RAM whose native window fits the widest
// free address run above 48 GiB in this process, minus a
// 1 GiB + 64 MiB reserve; UINT32_MAX when the address space
// is uncapped (Extended Virtual Addressing) or unmeasurable,
// 0 when not even the smallest window fits. (TermX
// TXAddressSpaceGuestMemoryCapMiB.)
static uint32_t OCAddressSpaceGuestMemoryCapMiB(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS ||
        count < TASK_VM_INFO_COUNT || info.max_address == 0) {
        return UINT32_MAX;
    }
    uint64_t maxAddress = info.max_address;
    if (maxAddress >= (512ULL << 30)) {
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Address space: max %llu GiB (Extended Virtual Addressing), guest RAM uncapped",
            (unsigned long long)(maxAddress >> 30)]];
        return UINT32_MAX;
    }
    const uint64_t floorAddress = 48ULL << 30;
    uint64_t cursor = floorAddress;
    uint64_t widest = 0;
    BOOL answered = YES;
    while (cursor < maxAddress) {
        vm_address_t region = (vm_address_t)cursor;
        vm_size_t size = 0;
        vm_region_basic_info_data_64_t regionInfo;
        mach_msg_type_number_t regionCount = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t object = MACH_PORT_NULL;
        kern_return_t result = vm_region_64(mach_task_self(), &region, &size,
            VM_REGION_BASIC_INFO_64, (vm_region_info_t)&regionInfo,
            &regionCount, &object);
        if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
        if (result == KERN_INVALID_ADDRESS) {
            if (maxAddress - cursor > widest) widest = maxAddress - cursor;
            break;
        }
        if (result != KERN_SUCCESS || size == 0) { answered = NO; break; }
        uint64_t begin = (uint64_t)region;
        uint64_t end = begin + (uint64_t)size;
        if (begin >= maxAddress) {
            if (maxAddress - cursor > widest) widest = maxAddress - cursor;
            break;
        }
        if (end <= cursor) break;
        if (begin > cursor && begin - cursor > widest) widest = begin - cursor;
        cursor = end;
    }
    if (!answered) return UINT32_MAX;
    const uint64_t reserve = (1ULL << 30) + (64ULL << 20);
    uint64_t room = widest > reserve ? widest - reserve : 0;
    uint32_t capMiB = 0;
    if (OCNativeWindowBytes(512ULL << 20) <= room) {
        uint64_t low = 0;
        uint64_t high = ((1ULL << 20) - 512) / 64;
        while (low < high) {
            uint64_t middle = (low + high + 1) / 2;
            if (OCNativeWindowBytes((512 + middle * 64) << 20) <= room) low = middle;
            else high = middle - 1;
        }
        capMiB = (uint32_t)(512 + low * 64);
    }
    [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Address space: max %llu GiB, widest free run %llu MiB above 48 GiB, guest RAM cap %u MiB",
        (unsigned long long)(maxAddress >> 30),
        (unsigned long long)(widest >> 20), capMiB]];
    return capMiB;
}

// The runtime's ceiling for this process: the iOS window
// maximum (9152 MiB) and the host's RAM, whichever is lower,
// never below 4096, taken down to the admitted steps
// (512 + 64 MiB steps).
static uint32_t OCGuestMemoryCeilingMiB(uint64_t physicalMiB) {
    uint64_t top = 9152;
    if (physicalMiB != 0 && physicalMiB < top) top = physicalMiB;
    if (top < 4096) top = 4096;
    return (uint32_t)(512 + (top - 512) / 64 * 64);
}

// Device-decided guest RAM. The process may hold
// budgetAvailable + footprint bytes in total; the guest
// must satisfy guest + engineBytes + reserve <= that
// total, so the guest gets the remainder, rounded down
// to an admitted 64 MiB step, capped by the
// address-space measurement and the runtime ceiling,
// floored at 1024 MiB. engineBytes comes from the
// runtime's GPU budget plan (the gadget cache follows
// the vCPU count, so the plan's engine bytes do not
// depend on the guest size being chosen). Every input
// is logged at the call site so the choice is auditable
// from engine.log.
static uint32_t OCComputeGuestMemoryMiB(uint64_t engineBytes,
                                        uint64_t *outBudgetAvailable,
                                        uint64_t *outFootprint,
                                        uint32_t *outCeilingMiB,
                                        uint32_t *outAddressCapMiB) {
    uint64_t physicalMiB = [NSProcessInfo processInfo].physicalMemory >> 20;
    uint32_t ceilingMiB = OCGuestMemoryCeilingMiB(physicalMiB);
    uint64_t budgetAvailable = (uint64_t)os_proc_available_memory();
    uint64_t footprint = OCPhysFootprintBytes();
    uint64_t total = budgetAvailable + footprint;
    uint64_t committed = engineBytes + kGuestMemoryReserveBytes;
    uint64_t guestMiB = total > committed ? (total - committed) >> 20 : 0;
    guestMiB = (guestMiB / 64) * 64;
    if (guestMiB > ceilingMiB) guestMiB = ceilingMiB;
    // Workload cap: serve RSS is ~277 MB and the tool bundle is
    // small, so guest RAM past 2 GiB buys nothing and costs
    // footprint — the 3264 MiB sizing was jetsam-killed 13 s
    // after a successful listening (device log 2026-12-09).
    // The budget arithmetic stays the upper bound below the
    // cap; the cap only trims the excess.
    if (guestMiB > 2048) {
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Guest RAM: capped at 2048 MiB (budget arithmetic gave %llu MiB; serve RSS ~277 MB)", (unsigned long long)guestMiB]];
        guestMiB = 2048;
    }
    uint32_t capMiB = OCAddressSpaceGuestMemoryCapMiB();
    if (capMiB != UINT32_MAX) {
        if (capMiB == 0) {
            [[OCEngine shared] appendEngineLogSync:@"Address space cannot hold even the smallest guest window; guest RAM 512 MiB"];
            guestMiB = 512;
        } else if (guestMiB > capMiB) {
            guestMiB = capMiB;
        }
    }
    if (guestMiB < kGuestMemoryFloorMiB && capMiB != 0) {
        // The floor overrides the arithmetic: the guest
        // cannot run smaller, and the runtime's refusal
        // step-down is the backstop if even the floor
        // does not fit.
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Guest RAM: budget arithmetic gives %llu MiB, below the %u MiB floor — using the floor",
            (unsigned long long)guestMiB, kGuestMemoryFloorMiB]];
        guestMiB = kGuestMemoryFloorMiB;
    }
    if (outBudgetAvailable) *outBudgetAvailable = budgetAvailable;
    if (outFootprint) *outFootprint = footprint;
    if (outCeilingMiB) *outCeilingMiB = ceilingMiB;
    if (outAddressCapMiB) *outAddressCapMiB = capMiB;
    return (uint32_t)guestMiB;
}

static uint32_t OCGuestCPUCount(void) {
    NSUInteger host = [NSProcessInfo processInfo].processorCount;
    if (host < 2) return 2;
    if (host > 4) return 4;
    return (uint32_t)host;
}
// Writable space, in GiB. The boot formats the overlay once (the
// TermX persistent-upper patch reuses an existing ext4 upper), and
// the app reuses the file on every boot, so this is persistent
// guest storage now, not session scratch. Kept at 4 GiB; a size
// picker is a later UI decision.
static const uint64_t kOverlayGiB = 4;
static const NSUInteger kConsoleChunkBytes = 512;

static NSString *const kGlueErrorDomain = @"OCKernGlue";

static NSError *GlueError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:kGlueErrorDomain code:code
                         userInfo:@{NSLocalizedDescriptionKey: message ?: @"Guest failed"}];
}

// Forward declaration: the C console callback below runs before the
// class extension is visible in this file.
@interface OCKernGlue (ConsoleForward)
- (void)handleConsoleData:(NSData *)data;
@end

static void ConsoleOutput(void *context, const void *buffer, size_t length) {
    OCKernGlue *glue = (__bridge OCKernGlue *)context;
    if (!glue) return;
    NSData *data = [NSData dataWithBytes:buffer length:length];
    [glue handleConsoleData:data];
}

// Canonicalize a path with realpath(): /var is a symlink to
// /private/var, so the guest paths the app builds start with
// /var/mobile/... while the framework resolves
// /private/var/mobile/... . The runtime's own path checks
// (std::filesystem) refuse the symlinked form with a bare -1 —
// TermX hit the identical -1 and fixed it this way (termx
// 2682d24). Falls back to canonicalizing the parent directory and
// re-appending the last component when the file itself does not
// exist yet (the session record is created by the runtime during
// the run; the guest dir may not exist before the first install).
static NSString *OCCanonicalizePath(NSString *path) {
    if (!path.length) return path;
    char resolved[PATH_MAX];
    if (realpath(path.UTF8String, resolved)) {
        return [NSString stringWithUTF8String:resolved];
    }
    NSString *parent = [path stringByDeletingLastPathComponent];
    NSString *name = [path lastPathComponent];
    if (parent.length && realpath(parent.UTF8String, resolved)) {
        return [[NSString stringWithUTF8String:resolved] stringByAppendingPathComponent:name];
    }
    return path;
}

// Whether a host path can be named in a `ubd<n>=` kernel argument
// as itself: the runtime's uml::block::usable_ubd_path, replicated
// (space, tab, newline, vertical tab, form feed, carriage return,
// 0xA0, double quote, comma, colon).
static BOOL OCPathUsableOnKernelCommandLine(const char *path) {
    if (!path || !path[0]) return NO;
    for (const unsigned char *p = (const unsigned char *)path; *p; p++) {
        switch (*p) {
            case ' ': case '\t': case '\n': case '\v': case '\f': case '\r':
            case 0xA0: case '"': case ',': case ':':
                return NO;
            default: break;
        }
    }
    return YES;
}

// Words for the quiesce settle report (KernariumRuntime.h: the
// KERNARIUM_RUNTIME_GUEST_STORAGE_* and
// KERNARIUM_RUNTIME_GUEST_SUSPENSION_* values), so the log reads
// instead of numbering.
static NSString *OCGuestStorageWord(uint32_t storage) {
    switch (storage) {
        case KERNARIUM_RUNTIME_GUEST_STORAGE_NOT_REPORTED: return @"not-reported";
        case KERNARIUM_RUNTIME_GUEST_STORAGE_CONFIRMED: return @"confirmed";
        case KERNARIUM_RUNTIME_GUEST_STORAGE_NO_GUEST: return @"no-guest";
        case KERNARIUM_RUNTIME_GUEST_STORAGE_UNCONFIRMED: return @"unconfirmed";
        case KERNARIUM_RUNTIME_GUEST_STORAGE_REFUSED: return @"refused";
        case KERNARIUM_RUNTIME_GUEST_STORAGE_UNREACHABLE: return @"unreachable";
        default: return @"?";
    }
}

// Words for a run() result: the negated uml_emulator errors
// and the runtime's own results, so the log reads instead of
// numbering.
static NSString *OCRunResultWord(int result) {
    switch (result) {
        case -1: return @"INVALID_ARGUMENT";
        case -2: return @"OUT_OF_MEMORY";
        case -3: return @"UNSUPPORTED";
        case -4: return @"RUNTIME_ERROR";
        case KERNARIUM_RUNTIME_RESULT_MEMORY_REFUSED: return @"MEMORY_REFUSED";
        case KERNARIUM_RUNTIME_RESULT_RESTART_LOOP: return @"RESTART_LOOP";
        default: return @"?";
    }
}

static NSString *OCGuestSuspensionWord(uint32_t suspension) {
    switch (suspension) {
        case KERNARIUM_RUNTIME_GUEST_SUSPENSION_NOT_ASKED: return @"not-asked";
        case KERNARIUM_RUNTIME_GUEST_SUSPENSION_SUSPENDED: return @"suspended";
        case KERNARIUM_RUNTIME_GUEST_SUSPENSION_NOT_SUSPENDED: return @"not-suspended";
        default: return @"?";
    }
}

@interface OCKernGlue () {
    const kernarium_runtime_api *_api;
    // _Atomic: written on the run thread, read on the lifecycle
    // queue and the main thread.
    _Atomic(BOOL) _running;
    BOOL _booted;
    BOOL _booting;
    BOOL _hostRequestedStop;
    // Serial queue ordering every guest lifecycle call (boot,
    // quiesce, resume, stop): a boot requested during a stop queues
    // behind the stop's completion, and run() is never called
    // while a previous run thread is alive (the
    // restart-after-background fix; TermX's discipline).
    dispatch_queue_t _lifecycleQueue;
    // YES while a block is executing on _lifecycleQueue.
    _Atomic(BOOL) _lifecycleBusy;
    // YES once quiesce_resident has suspended the guest: the
    // foreground must call resume() before the guest can run
    // again. Set only when the settle report confirms suspension.
    _Atomic(BOOL) _quiesced;
    // Signaled by the run thread after run() returns; the stop and
    // boot paths wait on it (bounded, logged) so a new run()
    // never races the previous session's teardown.
    dispatch_semaphore_t _runThreadDone;
    // Boot-failure recovery: 0 on the first attempt, 1 after the
    // one automatic retry. Never loops.
    NSInteger _bootAttempt;
    // Each run() launch bumps _runGeneration; boot waiters belong
    // to _pendingBootGeneration, so a superseded run's end cannot
    // drain a newer boot's waiters.
    NSUInteger _runGeneration;
    NSUInteger _pendingBootGeneration;
    // YES once the current run reached the login prompt.
    BOOL _reachedLoginThisRun;
    // How the last run() ended, set on the run thread before
    // it signals exit: 0 none yet, 1 clean guest power-off,
    // 2 host stop, 3 memory refused (nothing started), 4
    // failure. Only a clean power-off releases the runtime
    // for another in-process run; a host stop or failure
    // spends the process (run() then returns
    // -UML_EMULATOR_UNSUPPORTED forever), so _processSpent
    // gates every later boot with a named relaunch reason
    // instead of a -3 retry loop.
    _Atomic(NSInteger) _lastRunEndKind;
    _Atomic(BOOL) _processSpent;
    // YES when the in-flight stop had to issue request_stop: a
    // host stop spends the runtime even when run() then returns
    // 0 (device log 2026-12-09: request_stop, run() 0, next
    // run() -3), so the run-end classification must not read
    // that 0 as a clean guest power-off.
    _Atomic(BOOL) _stopUsedRequestStop;
    // Generation of the last run whose end classifyRunEnd has
    // processed on the lifecycle queue. A boot waits for the
    // previous run's classification, not just its thread exit,
    // so prepareAndLaunchRun never races the previous run's
    // teardown bookkeeping.
    NSUInteger _classifiedGeneration;
    // Guest memory for the next boot: device-decided at each
    // boot (OCComputeGuestMemoryMiB), stepped down after a
    // memory refusal (the runtime's guidance: lower the size
    // and try again), at most 3 step-downs, never below 768.
    uint32_t _bootMemoryMiB;
    NSUInteger _memoryStepDowns;
    // YES from stopGuest until the stop completes on the lifecycle
    // queue: a boot requested meanwhile queues behind it.
    BOOL _stopping;
    // Last console byte time (CFAbsoluteTime), guarded by
    // @synchronized(self): the foreground resume verifies the
    // guest answered, and the dead-guest verdict reads it.
    CFAbsoluteTime _lastConsoleByteTime;
    // Held for the whole run: the boot struct hands the runtime C
    // strings, and they must stay alive until run() returns. The
    // boot struct itself is an ivar for the same reason: run() runs
    // on a background thread after this method has returned, so a
    // stack-local struct would be gone by the time it is read.
    kernarium_runtime_boot _boot;
    NSString *_rootfsPath;
    NSString *_overlayPath;
    NSString *_sessionRecordPath;
    MTKView *_guestView;
    NSMutableArray<void (^)(BOOL, NSError * _Nullable)> *_bootWaiters;
    OCVsockBridge *_serverBridge;
    OCVsockBridge *_appBridge;
    // The general localhost proxy (guest ports beyond 4096/8000).
    // Started with the bridges, stopped with them. Dormant until
    // the guest image carries tx-vsock-bridge (slim image rebuild).
    OCLocalhostProxy *_localhostProxy;
    dispatch_queue_t _consoleQueue;
}
- (void)handleConsoleData:(NSData *)data;
- (void)startBridges;
- (void)stopBridges;
- (NSString *)overlayPath;
- (NSString *)legacyOverlayPath;
// Lifecycle (see guestEnterBackground: in KernGlue.h). The boot,
// quiesce, resume and stop bodies run on _lifecycleQueue; the
// boot's UIKit work hops to the main queue inside it.
- (void)bootOnLifecycleQueue;
- (void)prepareAndLaunchRun;
- (BOOL)waitForRunThreadExitWithTimeout:(NSTimeInterval)timeout label:(NSString *)label;
- (void)classifyRunEnd:(int)result generation:(NSUInteger)generation reachedLogin:(BOOL)reachedLogin;
- (void)quiesceGuestForBackground;
- (void)logPreviousSessionEndState;
@end

@implementation OCKernGlue

+ (instancetype)shared {
    static OCKernGlue *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[OCKernGlue alloc] init]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _bootWaiters = [NSMutableArray array];
        _consoleQueue = dispatch_queue_create("com.spyboy.opencode.kernConsole", DISPATCH_QUEUE_SERIAL);
        // Serial queue for the guest lifecycle calls (boot, quiesce,
        // resume, stop): the order is the fix — a resume must wait
        // for a quiesce in flight, and a boot must wait for a stop.
        _lifecycleQueue = dispatch_queue_create("dev.spyboy.opencode.lifecycle", DISPATCH_QUEUE_SERIAL);
        _quiesced = NO;
        _bootMemoryMiB = kGuestMemoryFloorMiB;
        // The runtime framework is deliberately NOT loaded here.
        // dlopen runs the framework's static initializers, and one
        // that dies under LiveContainer would kill the launch before
        // any screen appears. It loads on the first real Start
        // (ensureRuntimeLoaded), never at app launch; until then
        // _api is NULL and the engine honestly reports not-ready.
        [[OCEngine shared] appendEngineLogSync:@"Kernarium runtime load deferred until first Start"];
    }
    return self;
}

// Load the runtime framework on demand (first Start), and install
// the guest executor once it is up. Safe to call again: a loaded
// runtime returns YES at once. A failed load logs the exact reason
// (loadRuntime) and returns NO; the caller reports it honestly and
// never boots. Must not be called at app launch.
//
// Serialized: auto-start loads on a background thread while a
// manual Start loads on the main thread, and two concurrent loads
// would dlopen twice and install the executor twice.
- (BOOL)ensureRuntimeLoaded {
    @synchronized (self) {
        if (_api) return YES;
        _api = [self loadRuntime];
        if (!_api) return NO;
        [self installGuestExecutor];
        return YES;
    }
}

// The framework is linked into the Mac-built IPA only, so resolve it
// at run time instead of linking the symbol: the Linux build (which
// has no framework) still compiles and links, and a build without
// the framework fails honestly at this point instead of at launch.
- (const kernarium_runtime_api *)loadRuntime {
    NSBundle *bundle = [NSBundle mainBundle];
    NSString *frameworkBinary = [[bundle pathForResource:@"KRuntime_6_18_4K" ofType:@"framework"]
        stringByAppendingPathComponent:@"KRuntime_6_18_4K"];
    if (!frameworkBinary.length) {
        // LiveContainer and other hosts can move the bundle: fall
        // back to the executable-relative Frameworks directory.
        NSString *exeDir = [[bundle executablePath] stringByDeletingLastPathComponent];
        frameworkBinary = [[[exeDir stringByAppendingPathComponent:@"Frameworks"]
            stringByAppendingPathComponent:@"KRuntime_6_18_4K.framework"]
            stringByAppendingPathComponent:@"KRuntime_6_18_4K"];
    }
    if (!frameworkBinary.length) {
        [[OCEngine shared] appendEngineLogSync:@"Kernarium runtime did not load: framework path not found in bundle"];
        return NULL;
    }
    if (![[NSFileManager defaultManager] fileExistsAtPath:frameworkBinary]) {
        [[OCEngine shared] appendEngineLogSync:@"Kernarium runtime did not load: KRuntime_6_18_4K.framework is not in this build"];
        return NULL;
    }
    // RTLD_GLOBAL, not RTLD_LOCAL: the guest kernel's ELF loader
    // resolves its Darwin imports through dlsym(RTLD_DEFAULT), so
    // the framework's symbols (e.g. darwin_uml_guest_shutdown) must
    // be globally visible or the guest dies 30 s into boot with an
    // unresolved-symbol error and exits 126 (TermX ba05bc4).
    void *handle = dlopen(frameworkBinary.UTF8String, RTLD_NOW | RTLD_GLOBAL);
    if (!handle) {
        const char *err = dlerror();
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Kernarium runtime did not load: dlopen failed: %s", err ? err : "unknown error"]];
        return NULL;
    }
    OCKernariumGetApi getApi =
        (OCKernariumGetApi)dlsym(handle, "kernarium_runtime_get_api_v28");
    if (!getApi) {
        [[OCEngine shared] appendEngineLogSync:@"Kernarium runtime did not load: kernarium_runtime_get_api_v28 not found in framework"];
        return NULL;
    }
    const kernarium_runtime_api *api = getApi();
    if (!api || api->abi_version != KERNARIUM_RUNTIME_API_VERSION) {
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Kernarium runtime did not load: ABI version mismatch (got %u, want %u)", api ? (unsigned)api->abi_version : 0, (unsigned)KERNARIUM_RUNTIME_API_VERSION]];
        return NULL;
    }
    [[OCEngine shared] appendEngineLogSync:@"Kernarium runtime loaded"];
    return api;
}

- (BOOL)runtimeLoaded { return _api != NULL; }
- (BOOL)booted { return _booted; }

- (NSString *)guestDirectory {
    return [[[OCEngine shared] engineDirectory] stringByAppendingPathComponent:@"guest"];
}

- (NSString *)guestImagePath {
    return [[self guestDirectory] stringByAppendingPathComponent:kOCGuestImageName];
}

- (MTKView *)guestView {
    if (!_guestView) {
        // run() refuses a null view: the guest framebuffer needs a
        // Metal view even though this app never shows it. The view
        // is full-screen and lives behind the tab bar.
        _guestView = [[MTKView alloc] initWithFrame:[UIScreen mainScreen].bounds];
        _guestView.hidden = NO;
    }
    return _guestView;
}

- (void)installGuestExecutor {
    if (!_api) {
        [[OCEngine shared] appendEngineLogSync:@"Guest executor not installed: Kernarium runtime did not load"];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [OCEngine shared].guestExecutor = ^(NSString *command, NSString *workingDirectory,
                                        void (^completion)(NSString * _Nullable, NSInteger)) {
        (void)workingDirectory;
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_booted) {
            if (completion) completion(nil, 1);
            return;
        }
        // Console send, not process spawn: there is no exit code to
        // report. The ack means "typed at the console", nothing more.
        [strongSelf sendConsoleText:command];
        if (completion) completion(@"", 0);
    };
    [[OCEngine shared] appendEngineLogSync:@"Guest executor installed (Kernarium console)"];
}

// The persistent overlay lives in Documents/Engine/guest next to
// rootfs and session.json (TermX's shape: Documents/guest/
// termx-data.ext4, created once and reused). NSTemporaryDirectory
// can be purged by iOS, so the old tmp location would lose the disk.
- (NSString *)overlayPath {
    return OCCanonicalizePath([[self guestDirectory] stringByAppendingPathComponent:@"opencode-overlay.ext4"]);
}

// The old location, kept only for the one-time migration in
// createOverlayWithError and for resetGuestDataWithError (a reset
// before the first boot after the move must also clear it, or the
// next boot would migrate it back in).
- (NSString *)legacyOverlayPath {
    return OCCanonicalizePath([NSTemporaryDirectory() stringByAppendingPathComponent:@"opencode-overlay.ext4"]);
}

// Create the sparse overlay file the boot formats once on ubd1
// (the TermX persistent-upper patch in the fork framework: the
// boot reuses an existing ext4 upper instead of formatting). The
// file is created ONLY if it does not exist and reused on every
// later boot, so sessions, logins and /root/Projects survive a
// guest reboot. The path must name no spaces, quotes, commas or
// colons (the runtime names it on the kernel command line).
// Canonicalized: /var is a symlink to /private/var (see
// OCCanonicalizePath above).
// First boot after the move: if no overlay exists at the new path
// but the old tmp overlay is still on disk, move it (same volume,
// a rename) so the last run's data survives the switch. The move
// only happens for a regular file of exactly 4 GiB; anything else
// is left alone and a fresh overlay is created.
- (BOOL)createOverlayWithError:(NSString **)error {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = OCCanonicalizePath([self guestDirectory]);
    NSError *dirError = nil;
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&dirError]) {
        if (error) *error = @"could not create the guest directory";
        return NO;
    }
    NSString *path = [dir stringByAppendingPathComponent:@"opencode-overlay.ext4"];
    struct stat st;
    if (stat(path.UTF8String, &st) == 0) {
        if (!S_ISREG(st.st_mode)) {
            if (error) *error = @"the overlay path is not a file";
            return NO;
        }
        _overlayPath = path;
        [[OCEngine shared] appendEngineLogSync:@"Overlay reused (persistent guest data)"];
        return YES;
    }
    // One-time migration from the old tmp location.
    NSString *legacy = [self legacyOverlayPath];
    if (stat(legacy.UTF8String, &st) == 0 && S_ISREG(st.st_mode) && st.st_size == ((off_t)kOverlayGiB << 30)) {
        if (rename(legacy.UTF8String, path.UTF8String) == 0) {
            _overlayPath = path;
            [[OCEngine shared] appendEngineLogSync:@"Overlay moved from tmp (first boot after the move)"];
            return YES;
        }
        [[OCEngine shared] appendEngineLogSync:@"Overlay move from tmp failed, creating a fresh overlay"];
    }
    int fd = open(path.UTF8String, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (fd < 0) {
        if (errno == EEXIST && stat(path.UTF8String, &st) == 0 && S_ISREG(st.st_mode)) {
            // Created between the stat and the open: reuse it.
            _overlayPath = path;
            [[OCEngine shared] appendEngineLogSync:@"Overlay reused (persistent guest data)"];
            return YES;
        }
        if (error) *error = @"could not create the overlay disk";
        return NO;
    }
    off_t size = (off_t)kOverlayGiB << 30;
    BOOL ok = ftruncate(fd, size) == 0;
    close(fd);
    if (!ok) {
        if (error) *error = @"could not size the overlay disk";
        return NO;
    }
    _overlayPath = path;
    // A session record means a guest ran before: the overlay was
    // deleted (the Files app can reach it) and this fresh one
    // replaces it. Name that instead of calling it a first boot.
    BOOL hadPreviousSession = [fm fileExistsAtPath:[[self guestDirectory] stringByAppendingPathComponent:@"session.json"]];
    [[OCEngine shared] appendEngineLogSync:hadPreviousSession
        ? @"Overlay recreated (4 GiB; the previous guest data file was missing)"
        : @"Overlay created (4 GiB, first boot)"];
    return YES;
}

// Delete the overlay file ONLY — the guest's saved data (sessions,
// logins, /root/Projects). The rootfs and session.json are never
// touched. Also deletes the legacy tmp overlay, which is the same
// logical disk at the old location: without that, a reset before
// the first boot after the move would leave the tmp file behind and
// the next boot would migrate it back in.
// Only unlinks paths that are exactly "opencode-overlay.ext4" in
// the guest directory or the tmp directory and are regular files;
// anything else refuses instead of deleting. Safe to call while
// the guest is shutting down: unlinking an open file only removes
// the directory entry, and the next boot creates a fresh overlay.
// The caller stops the engine first (see OCSettingsViewController).
- (BOOL)resetGuestDataWithError:(NSString **)error {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *paths = @[[self overlayPath], [self legacyOverlayPath]];
    BOOL deletedAny = NO;
    for (NSString *path in paths) {
        // Guard: only the exact overlay filename, and only a
        // regular file. A directory or anything else at that
        // path refuses instead of deleting.
        if (![path.lastPathComponent isEqualToString:@"opencode-overlay.ext4"]) continue;
        struct stat st;
        if (stat(path.UTF8String, &st) != 0) continue; // absent: nothing to delete
        if (!S_ISREG(st.st_mode)) {
            if (error) *error = @"the overlay path is not a file";
            return NO;
        }
        NSError *removeError = nil;
        if (![fm removeItemAtPath:path error:&removeError]) {
            if (error) *error = [NSString stringWithFormat:@"could not delete the guest data: %@", removeError.localizedDescription ?: @"unknown error"];
            return NO;
        }
        deletedAny = YES;
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Guest data deleted: %@", path]];
    }
    if (!deletedAny) {
        [[OCEngine shared] appendEngineLogSync:@"Guest data reset: no overlay file on disk (already fresh)"];
    }
    return YES;
}

- (void)finishBootWithSuccess:(BOOL)ok error:(nullable NSError *)error {
    NSArray<void (^)(BOOL, NSError * _Nullable)> *waiters = [_bootWaiters copy];
    [_bootWaiters removeAllObjects];
    _booting = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        for (void (^w)(BOOL, NSError * _Nullable) in waiters) w(ok, error);
    });
}

// Repeat the runtime's own path gate (KernariumRuntime.mm,
// run(): usableFile / immutableExt4Rootfs / usable_ubd_path, plus
// the session-record length check) on the boot struct's own C
// strings, immediately before run(), each result logged. The
// runtime prints its refusal to stderr, which this app never
// sees — so a failure here refuses the boot with the named cause
// instead of handing possibly bad paths to the runtime and getting
// a bare -1 back. Runs on the canonical strings (bootWithCompletion
// canonicalizes first); the POSIX stat calls are the same semantics
// as the runtime's std::filesystem checks for a regular file and
// its permission bits.
- (BOOL)preflightBootPathsWithReason:(NSString **)reason {
    const char *rootfs = _boot.rootfs_path;
    const char *overlay = _boot.overlay_path;
    const char *session = _boot.session_record_path;
    [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Boot paths: rootfs=%s overlay=%s session=%s", rootfs ?: "", overlay ?: "", session ?: ""]];
    struct stat st;
    // rootfs: a regular file.
    if (!rootfs || !rootfs[0]) {
        if (reason) *reason = @"rootfs path is empty";
        return NO;
    }
    if (stat(rootfs, &st) != 0) {
        if (reason) *reason = [NSString stringWithFormat:@"rootfs is not a regular file: %s (errno %d)", rootfs, errno];
        return NO;
    }
    if (!S_ISREG(st.st_mode)) {
        if (reason) *reason = [NSString stringWithFormat:@"rootfs is not a regular file: %s", rootfs];
        return NO;
    }
    // rootfs: a .ext4 image must carry no write bits at all
    // (runtime immutableExt4Rootfs).
    NSString *rootfsPath = [NSString stringWithUTF8String:rootfs];
    if ([[rootfsPath.pathExtension lowercaseString] isEqualToString:@"ext4"]) {
        if (st.st_mode & (S_IWUSR | S_IWGRP | S_IWOTH)) {
            if (reason) *reason = [NSString stringWithFormat:@"rootfs is writable (mode %o) — the runtime requires a read-only image", st.st_mode & 0777];
            return NO;
        }
    }
    // overlay: a regular file.
    if (!overlay || !overlay[0]) {
        if (reason) *reason = @"overlay path is empty";
        return NO;
    }
    if (stat(overlay, &st) != 0) {
        if (reason) *reason = [NSString stringWithFormat:@"overlay is not a regular file: %s (errno %d)", overlay, errno];
        return NO;
    }
    if (!S_ISREG(st.st_mode)) {
        if (reason) *reason = [NSString stringWithFormat:@"overlay is not a regular file: %s", overlay];
        return NO;
    }
    // kernel command line: no spaces, quotes, commas or colons.
    if (!OCPathUsableOnKernelCommandLine(rootfs) || !OCPathUsableOnKernelCommandLine(overlay)) {
        if (reason) *reason = @"a boot path cannot be named on the kernel command line (space, quote, comma or colon)";
        return NO;
    }
    // session record: non-empty, under PATH_MAX (runtime run() gate).
    size_t sessionLen = session ? strlen(session) : 0;
    if (sessionLen == 0 || sessionLen >= PATH_MAX) {
        if (reason) *reason = @"session record path is empty or too long";
        return NO;
    }
    [[OCEngine shared] appendEngineLogSync:@"Boot pre-flight: rootfs OK (regular, read-only), overlay OK (regular), kernel command line OK"];
    return YES;
}

- (void)bootWithCompletion:(void (^)(BOOL, NSError * _Nullable))completion {
    if (_booted && !_stopping) {
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(YES, nil); });
        return;
    }
    if (completion) [_bootWaiters addObject:[completion copy]];
    if (_booting) return;
    // Claim the boot synchronously so concurrent calls queue as
    // waiters; the work runs on the lifecycle queue, behind any
    // stop or quiesce in flight.
    _booting = YES;
    _bootAttempt = 0;
    _memoryStepDowns = 0;
    __weak typeof(self) weakSelf = self;
    dispatch_async(_lifecycleQueue, ^{
        typeof(self) strongSelf = weakSelf;
        if (strongSelf) [strongSelf bootOnLifecycleQueue];
    });
}

- (void)bootOnLifecycleQueue {
    [self bootOnLifecycleQueueAttempt:0];
}

- (void)bootOnLifecycleQueueAttempt:(NSUInteger)attempt {
    // The previous run's end classification is dispatched to
    // this same serial queue by the run thread, so it can sit
    // behind this boot block (stop block, boot block, classify
    // block). Booting before the classification runs races the
    // previous run's teardown: prepareAndLaunchRun would read
    // _processSpent and the session record before they settle.
    // Re-queue behind the classification instead; bounded so a
    // lost classification fails by name rather than looping.
    if (_runGeneration > _classifiedGeneration) {
        if (attempt >= 50) {
            [self finishBootWithSuccess:NO error:GlueError(10, @"The previous guest run did not finish stopping")];
            return;
        }
        __weak typeof(self) weakSelf = self;
        dispatch_async(_lifecycleQueue, ^{
            typeof(self) strongSelf = weakSelf;
            if (strongSelf) [strongSelf bootOnLifecycleQueueAttempt:attempt + 1];
        });
        return;
    }
    // A spent process cannot run another guest: only a clean
    // guest power-off releases the runtime, and every run()
    // after a host stop or failure returns
    // -UML_EMULATOR_UNSUPPORTED. Refuse by name instead of
    // looping on -3.
    if (_processSpent) {
        [[OCEngine shared] appendEngineLogSync:@"Boot refused: the previous run did not end in a clean power-off, so this process cannot run the guest again — relaunch required"];
        [self finishBootWithSuccess:NO error:GlueError(11, @"The engine needs the app relaunched to start again")];
        return;
    }
    // No run() while a previous run thread is alive: the runtime
    // still holds the previous session until run() returns, and a
    // second run() against it fails instantly (-4 — the
    // restart-after-background failure). Wait for the exit first.
    if (_running) {
        [[OCEngine shared] appendEngineLogSync:@"Boot: waiting for the previous run thread to exit"];
        if (![self waitForRunThreadExitWithTimeout:60 label:@"Boot"]) {
            [self finishBootWithSuccess:NO error:GlueError(10, @"The previous guest run did not finish stopping")];
            return;
        }
        [[OCEngine shared] appendEngineLogSync:@"Boot: previous run thread exited — booting"];
    }
    _lifecycleBusy = YES;
    // The boot body touches UIKit (guest view, parking), so it
    // runs on the main queue; the lifecycle queue waits for the
    // launch, not for the boot itself (the login prompt arrives
    // via the console).
    __weak typeof(self) weakSelf = self;
    dispatch_sync(dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (strongSelf) [strongSelf prepareAndLaunchRun];
    });
    _lifecycleBusy = NO;
}

// Bounded wait for the run thread to return, on the lifecycle
// queue: polls _running with the run's semaphore as the wakeup,
// logs once when the wait passes 5 s, and names the overrun when
// the bound expires.
- (BOOL)waitForRunThreadExitWithTimeout:(NSTimeInterval)timeout label:(NSString *)label {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    BOOL loggedWait = NO;
    while (_running) {
        NSTimeInterval remaining = [deadline timeIntervalSinceNow];
        if (remaining <= 0) {
            [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"%@: run thread did not exit in %.0f s", label, timeout]];
            return NO;
        }
        if (!loggedWait && remaining < timeout - 5) {
            loggedWait = YES;
            [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"%@: run thread still exiting after 5 s — still waiting", label]];
        }
        dispatch_semaphore_t done = _runThreadDone;
        if (done) {
            dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)));
        } else {
            [NSThread sleepForTimeInterval:0.05];
        }
    }
    return YES;
}

// Runs on the main queue (from bootOnLifecycleQueue): the boot
// preparation and the run() launch.
- (void)prepareAndLaunchRun {
    if (!_api && ![self ensureRuntimeLoaded]) {
        [self finishBootWithSuccess:NO error:GlueError(1, @"The Kernarium runtime framework did not load in this build")];
        return;
    }
    NSString *installError = nil;
    if (![OCGuestInstall guestInstalledAt:[self guestImagePath] error:&installError]) {
        [self finishBootWithSuccess:NO error:GlueError(2, installError ?: @"Guest image is not installed — run first-launch setup first")];
        return;
    }
    NSString *overlayError = nil;
    if (![self createOverlayWithError:&overlayError]) {
        [self finishBootWithSuccess:NO error:GlueError(3, overlayError ?: @"Could not create the overlay disk")];
        return;
    }
    _hostRequestedStop = NO;
    _stopping = NO;
    // A stale _quiesced from a previous run must not survive into
    // a fresh boot: a stopped guest has nothing to resume, and a
    // YES here would make the next foreground call resume() on a
    // guest that never suspended.
    _quiesced = NO;
    _reachedLoginThisRun = NO;
    // Clear any GPU hold left over from a backgrounded boot that
    // failed: this boot must start with the GPU free.
    if (_api && _api->set_gpu_hold) _api->set_gpu_hold(0);
    // The bridge claims 127.0.0.1:4096 before the guest boots, so
    // health checks fail fast with connection-refused instead of
    // hanging while the server is not up yet.
    [self startBridges];
    // Guest RAM is decided by the device at each boot; a
    // step-down retry keeps its lowered size instead of
    // re-measuring back up. The runtime's GPU budget plan
    // supplies the engine bytes for the sizing arithmetic
    // and then double-checks the chosen size: a size the
    // plan calls short of its floor steps down until it
    // clears, so the guest never asks for memory the
    // process limit cannot hold.
    uint64_t budgetAvailable = 0;
    uint64_t footprint = 0;
    uint32_t ceilingMiB = 0;
    uint32_t addressCapMiB = UINT32_MAX;
    uint32_t guestCPUs = OCGuestCPUCount();
    kernarium_runtime_gpu_budget budget;
    memset(&budget, 0, sizeof(budget));
    budget.struct_size = (uint32_t)sizeof(budget);
    if (_api->plan_gpu_budget) {
        _api->plan_gpu_budget(kGuestMemoryFloorMiB, guestCPUs, 0, 0, 0, &budget);
    }
    if (_memoryStepDowns == 0) {
        _bootMemoryMiB = OCComputeGuestMemoryMiB(budget.engine_bytes, &budgetAvailable, &footprint, &ceilingMiB, &addressCapMiB);
    } else {
        budgetAvailable = (uint64_t)os_proc_available_memory();
        footprint = OCPhysFootprintBytes();
        ceilingMiB = OCGuestMemoryCeilingMiB([NSProcessInfo processInfo].physicalMemory >> 20);
    }
    if (_api->plan_gpu_budget) {
        _api->plan_gpu_budget(_bootMemoryMiB, guestCPUs, 0, 0, 0, &budget);
        NSUInteger planSteps = 0;
        while (budget.short_of_floor && _bootMemoryMiB > kGuestMemoryFloorMiB && planSteps < 4) {
            _bootMemoryMiB -= 256;
            planSteps++;
            _api->plan_gpu_budget(_bootMemoryMiB, guestCPUs, 0, 0, 0, &budget);
        }
        if (planSteps > 0) {
            [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Guest RAM: budget plan short of floor — stepped down to %u MiB", _bootMemoryMiB]];
        }
        if (budget.short_of_floor) {
            [[OCEngine shared] appendEngineLogSync:@"Warning: low memory headroom for the guest — booting anyway"];
        }
    }
    [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Guest RAM: budget %llu + footprint %llu - engine %llu - reserve %llu = %llu available -> %u MiB",
        (unsigned long long)budgetAvailable,
        (unsigned long long)footprint,
        (unsigned long long)budget.engine_bytes,
        (unsigned long long)kGuestMemoryReserveBytes,
        (unsigned long long)(budgetAvailable + footprint > budget.engine_bytes + kGuestMemoryReserveBytes
            ? budgetAvailable + footprint - budget.engine_bytes - kGuestMemoryReserveBytes : 0),
        _bootMemoryMiB]];
    [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Guest resources: memoryMiB=%u budgetAvailable=%llu footprint=%llu reserve=%llu ceiling=%u addressCap=%u vCPUs=%u engineBytes=%llu shortOfFloor=%d",
        _bootMemoryMiB,
        (unsigned long long)budgetAvailable,
        (unsigned long long)footprint,
        (unsigned long long)kGuestMemoryReserveBytes,
        ceilingMiB, addressCapMiB, guestCPUs,
        (unsigned long long)budget.engine_bytes,
        budget.short_of_floor ? 1 : 0]];
    _api->set_console_output_callback(ConsoleOutput, (__bridge void *)self);
    MTKView *view = self.guestView;
    // The guest framebuffer view is created and parked here, on the
    // first real boot — never at app launch. run() needs a valid
    // Metal view, and parking it behind the tab bar keeps the same
    // end state the launch-time park used to produce, just later.
    // bootWithCompletion runs on the main thread, so this UIKit
    // work is on the right thread.
    [self parkGuestView];
    CGFloat scale = [UIScreen mainScreen].scale;
    _rootfsPath = [self guestImagePath];
    _sessionRecordPath = [[self guestDirectory] stringByAppendingPathComponent:@"session.json"];
    // Canonicalize the boot paths before anything reads them: /var
    // is a symlink to /private/var, and the runtime's path checks
    // refuse the symlinked form with a bare -1 (TermX 2682d24).
    // Log it when it changes anything: that is the evidence the
    // fix fired. The overlay was already canonicalized at creation.
    NSString *oldRootfs = _rootfsPath;
    NSString *oldSession = _sessionRecordPath;
    _rootfsPath = OCCanonicalizePath(_rootfsPath);
    _sessionRecordPath = OCCanonicalizePath(_sessionRecordPath);
    if (![_rootfsPath isEqualToString:oldRootfs] || ![_sessionRecordPath isEqualToString:oldSession]) {
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Canonicalized boot paths: rootfs %@ -> %@, session %@ -> %@", oldRootfs, _rootfsPath, oldSession, _sessionRecordPath]];
    }
    memset(&_boot, 0, sizeof(_boot));
    _boot.struct_size = (uint32_t)sizeof(_boot);
    _boot.width = (uint32_t)(view.bounds.size.width * scale);
    _boot.height = (uint32_t)(view.bounds.size.height * scale);
    _boot.dots_per_inch = 160;
    _boot.guest_memory_mib = _bootMemoryMiB;
    _boot.guest_processor_count = guestCPUs;
    _boot.rootfs_path = _rootfsPath.UTF8String;
    _boot.overlay_path = _overlayPath.UTF8String;
    _boot.session_record_path = _sessionRecordPath.UTF8String;
    _boot.use_jit = 0; // gadget (interpreter) engine: no JIT, no debugger
    // Pre-flight: repeat the runtime's own path gate on the boot
    // struct's strings before run() sees them. A failure refuses
    // the boot with the named cause instead of a bare -1.
    NSString *preflightReason = nil;
    if (![self preflightBootPathsWithReason:&preflightReason]) {
        [self stopBridges];
        [self finishBootWithSuccess:NO error:GlueError(9, preflightReason ?: @"Boot refused: a guest path failed the pre-flight check")];
        return;
    }
    // Name the exact boot configuration run() is about to
    // receive, so a refusal is self-diagnosing from the log:
    // sizes and the fingerprint hash, never a re-hash here.
    {
        struct stat rootfsStat, overlayStat;
        long long rootfsBytes = stat(_boot.rootfs_path, &rootfsStat) == 0 ? (long long)rootfsStat.st_size : -1;
        long long overlayBytes = stat(_boot.overlay_path, &overlayStat) == 0 ? (long long)overlayStat.st_size : -1;
        NSString *rootfsHash = [OCGuestInstall installedImageVerifiedHashAt:_rootfsPath] ?: @"unrecorded";
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Boot config: memoryMiB=%u vCPUs=%u display=%ux%u@%u useJIT=%u rootfsBytes=%lld rootfsSHA256=%@ overlayBytes=%lld",
            _boot.guest_memory_mib, _boot.guest_processor_count,
            _boot.width, _boot.height, _boot.dots_per_inch, _boot.use_jit,
            rootfsBytes, rootfsHash, overlayBytes]];
    }
    // The boot struct's C strings must stay valid until run()
    // returns, on the run's own thread: copy them into buffers this
    // boot owns, so no NSString UTF8String lifetime question can
    // remain (TermX 2682d24). The run's block frees them after
    // run() returns; a second boot allocates its own buffers, so
    // the two can never share one.
    char *bootRootfs = _boot.rootfs_path ? strdup(_boot.rootfs_path) : NULL;
    char *bootOverlay = _boot.overlay_path ? strdup(_boot.overlay_path) : NULL;
    char *bootSession = _boot.session_record_path ? strdup(_boot.session_record_path) : NULL;
    if (!bootRootfs || !bootOverlay || (_boot.session_record_path && !bootSession)) {
        free(bootRootfs); free(bootOverlay); free(bootSession);
        [self stopBridges];
        [self finishBootWithSuccess:NO error:GlueError(9, @"Boot refused: could not copy the guest paths")];
        return;
    }
    _boot.rootfs_path = bootRootfs;
    _boot.overlay_path = bootOverlay;
    _boot.session_record_path = bootSession;
    _runGeneration++;
    _pendingBootGeneration = _runGeneration;
    NSUInteger generation = _runGeneration;
    dispatch_semaphore_t runDone = dispatch_semaphore_create(0);
    _runThreadDone = runDone;
    // The runtime's guidance: read session.json before booting
    // again; it names how the previous session ended (clean
    // power-off, host stop, or running-without-end = killed).
    [self logPreviousSessionEndState];
    _running = YES;
    [[OCEngine shared] appendEngineLogSync:@"Guest boot started (Kernarium, Debian 13)"];
    // The runtime's own display activity log
    // (UML_GPU_DISPLAY_ACTIVITY_LOG): the only host-side record of
    // whether a guest scanout was presented, dropped, or refused
    // and why — the app cannot see it any other way. It is a file,
    // not stderr, because the emulator's stderr shares the guest
    // console and loses lines under load. The shipped framework is
    // built with the plain kernarium-ios-device preset, not the
    // app-store one, so the log is live in it; if it ever were not,
    // this is a harmless no-op. Set before run(): the log opens on
    // first use, and the file is included in the full log text.
    NSString *displayLogPath = [[[OCEngine shared] engineDirectory] stringByAppendingPathComponent:@"display-activity.log"];
    setenv("UML_GPU_DISPLAY_ACTIVITY_LOG", displayLogPath.UTF8String, 1);
    // run() blocks until the guest stops, so it owns its own thread.
    // The boot struct lives in an ivar (see above); its C strings
    // are the strdup'd buffers above, freed after run() returns.
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) { dispatch_semaphore_signal(runDone); return; }
        int result = strongSelf->_api->run(view, &strongSelf->_boot);
        // Record how the run ended before anything waits on
        // it: only a clean power-off (result 0) releases the
        // runtime for another in-process run. A memory
        // refusal started nothing, so it spends nothing.
        if (result == 0 && !strongSelf->_stopUsedRequestStop) {
            strongSelf->_lastRunEndKind = 1;
        } else if (result == KERNARIUM_RUNTIME_RESULT_MEMORY_REFUSED) {
            strongSelf->_lastRunEndKind = 3;
        } else if (strongSelf->_hostRequestedStop || strongSelf->_stopping) {
            strongSelf->_lastRunEndKind = 2;
        } else {
            strongSelf->_lastRunEndKind = 4;
        }
        if (strongSelf->_lastRunEndKind == 2 || strongSelf->_lastRunEndKind == 4) {
            strongSelf->_processSpent = YES;
        }
        free((void *)strongSelf->_boot.rootfs_path);
        free((void *)strongSelf->_boot.overlay_path);
        free((void *)strongSelf->_boot.session_record_path);
        strongSelf->_boot.rootfs_path = NULL;
        strongSelf->_boot.overlay_path = NULL;
        strongSelf->_boot.session_record_path = NULL;
        BOOL reachedLogin = strongSelf->_reachedLoginThisRun;
        strongSelf->_running = NO;
        strongSelf->_booted = NO;
        [strongSelf stopBridges];
        // Wake any stop or boot waiting on this run's exit, then
        // classify the end on the lifecycle queue, behind whatever
        // is already queued there.
        dispatch_semaphore_signal(runDone);
        dispatch_async(strongSelf->_lifecycleQueue, ^{
            [strongSelf classifyRunEnd:result generation:generation reachedLogin:reachedLogin];
        });
    });
}

// Runs on _lifecycleQueue after run() returns and the run thread
// has exited: names the end, finishes the pending boot when this
// run is still the pending one, and runs the one bounded retry
// a memory refusal allows (lowered guest size). A run failure
// spends the process, so it never retries.
- (void)classifyRunEnd:(int)result generation:(NSUInteger)generation reachedLogin:(BOOL)reachedLogin {
    _classifiedGeneration = generation;
    BOOL isPendingBoot = (_booting && generation == _pendingBootGeneration);
    if (result == 0) {
        // request_stop can also return 0 while the runtime is
        // spent; only a guest power-off releases the process.
        [[OCEngine shared] appendEngineLogSync:_stopUsedRequestStop
            ? @"Guest run ended after request_stop (process spent)"
            : @"Guest powered off"];
        if (isPendingBoot) [self finishBootWithSuccess:NO error:GlueError(4, @"Guest powered off")];
        return;
    }
    if (result == KERNARIUM_RUNTIME_RESULT_RESTART_LOOP) {
        if (isPendingBoot) [self finishBootWithSuccess:NO error:GlueError(5, @"Guest kept restarting — see the console log")];
        return;
    }
    if (_hostRequestedStop || _stopping) {
        // A host stop returns an error from run(), not 0. That is
        // a clean stop, not a failure.
        [[OCEngine shared] appendEngineLogSync:@"Guest stopped by the app"];
        if (isPendingBoot) [self finishBootWithSuccess:NO error:GlueError(6, @"Guest stopped")];
        return;
    }
    [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Guest run failed (%d %@) — see Boot config above for the configuration passed", result, OCRunResultWord(result)]];
    // No retry after a run failure: the run spent this
    // process (only a clean power-off releases the runtime),
    // so another run() would return -3 forever. The one
    // retryable end is a memory refusal, where nothing
    // started: lower the guest size once and try again, per
    // the runtime's guidance. Pre-run failures (install,
    // pre-flight) never reach run() and keep their own
    // recovery in OCEngine.
    if (result == KERNARIUM_RUNTIME_RESULT_MEMORY_REFUSED && isPendingBoot && _memoryStepDowns < 3 && _bootMemoryMiB > 768) {
        _memoryStepDowns++;
        uint32_t lowered = _bootMemoryMiB - 512;
        if (lowered < 768) lowered = 768;
        lowered = 512 + (lowered - 512) / 64 * 64;
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Boot refused for memory at %u MiB; stepping down to %u MiB (step-down %lu of 3)", _bootMemoryMiB, lowered, (unsigned long)_memoryStepDowns]];
        _bootMemoryMiB = lowered;
        [self logPreviousSessionEndState];
        _lifecycleBusy = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_sync(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (strongSelf) [strongSelf prepareAndLaunchRun];
        });
        _lifecycleBusy = NO;
        return;
    }
    if (isPendingBoot) {
        NSString *message = _processSpent
            ? @"The engine needs the app relaunched to start again"
            : [NSString stringWithFormat:@"Guest run failed (%d)", result];
        [self finishBootWithSuccess:NO error:GlueError(7, message)];
    }
}

// Read session.json (the runtime records how the guest's session
// ended there) and log the previous end state by name: clean
// power-off, host stop, or running-without-end (killed). Called
// before every run() launch and before the boot retry.
- (void)logPreviousSessionEndState {
    NSString *path = [[self guestDirectory] stringByAppendingPathComponent:@"session.json"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) {
        [[OCEngine shared] appendEngineLogSync:@"Previous session end: no record (first boot)"];
        return;
    }
    if (data.length > 65536) data = [data subdataWithRange:NSMakeRange(0, 65536)];
    NSString *record = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!record) record = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    NSCharacterSet *pad = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *endWord = nil;
    NSString *message = nil;
    for (NSString *line in [record componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:pad];
        if ([trimmed hasPrefix:@"end "]) {
            NSString *rest = [[trimmed substringFromIndex:4] stringByTrimmingCharactersInSet:pad];
            endWord = [[rest componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] firstObject];
        } else if ([trimmed hasPrefix:@"message "]) {
            message = [trimmed substringFromIndex:8];
        }
    }
    if (!endWord.length) {
        [[OCEngine shared] appendEngineLogSync:@"Previous session end: record present but no end state recorded"];
        return;
    }
    NSString *name;
    if ([endWord isEqualToString:@"running"]) name = @"running without end (killed)";
    else if ([endWord isEqualToString:@"stopped"]) name = @"host stop";
    else if ([endWord isEqualToString:@"powered-off"] || [endWord isEqualToString:@"poweroff"] || [endWord isEqualToString:@"shutdown"]) name = @"clean power-off";
    else if ([endWord isEqualToString:@"failed"]) name = @"run failed";
    else if ([endWord isEqualToString:@"guest-panic"] || [endWord isEqualToString:@"kernel-abort"]) name = @"guest panic";
    else if ([endWord isEqualToString:@"host-fault"]) name = @"host fault";
    else if ([endWord isEqualToString:@"process-exit"]) name = @"process exited";
    else name = endWord;
    [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Previous session end: %@ (session.json end '%@')", name, endWord]];
    if (message.length) {
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Previous session message: %@", [message stringByTrimmingCharactersInSet:pad]]];
    }
}

- (void)startBridges {
    if (!_api) return;
    __weak typeof(self) weakSelf = self;
    OCVsockConnectBlock connect = ^int(uint32_t port, uint32_t timeoutMs) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_api || !strongSelf->_api->connect_vsock) return -ENODEV;
        return strongSelf->_api->connect_vsock(port, timeoutMs);
    };
    _serverBridge = [[OCVsockBridge alloc] initWithConnectVsock:connect];
    NSError *error = nil;
    if (![_serverBridge startOnLocalPort:4096 vsockPort:4096 error:&error]) {
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Server bridge failed: %@", error.localizedDescription]];
    }
    _appBridge = [[OCVsockBridge alloc] initWithConnectVsock:connect];
    if (![_appBridge startOnLocalPort:8000 vsockPort:8000 error:&error]) {
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"App bridge failed: %@", error.localizedDescription]];
    }
    // The general localhost proxy: any other guest localhost port
    // answers at the phone's localhost (vsock 5999 to the guest
    // bridge). Dormant until the guest image carries the bridge.
    if (!_localhostProxy) _localhostProxy = [[OCLocalhostProxy alloc] init];
    [_localhostProxy startWithAPI:_api];
}

- (void)stopBridges {
    [_localhostProxy stop];
    [_serverBridge stop];
    _serverBridge = nil;
    [_appBridge stop];
    _appBridge = nil;
}

// One push attempt: connect vsock 5999, send the 2-byte
// guest TCP port, stream the file, half-close, and read
// the receiver's verdict. The receiver (phase 1's perl
// loop for boot.sh, the boot script's for the bundle)
// accepts in a loop, hash-checks each received file, and
// replies "OK" only when the hash matches; anything else
// ("BAD", EOF, silence) fails the attempt and the caller
// retries. Success therefore means the guest verified
// the bytes — never merely that the host wrote them.
// The 1c345aa probe (300 ms of silence = accepted) could
// write a whole file into a bridge stream whose guest
// connect was refused a moment later, report success,
// and leave the guest's one-connection receiver waiting
// forever. Returns YES only on an OK verdict.
- (BOOL)pushAttemptAtPath:(NSString *)path
          toGuestTCPPort:(uint16_t)port
                   total:(long long)total
                 attempt:(long)attempt
                progress:(void (^)(long long, long long, long))progress
                   error:(NSString **)errorOut {
    NSString *name = path.lastPathComponent;
    [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Tools push: %@ attempt %ld connecting to guest port %u", name, attempt, port]];
    int fd = _api->connect_vsock(5999, 2000);
    if (fd < 0) {
        *errorOut = @"the guest bridge refused the connection";
        return NO;
    }
    uint8_t header[2] = { (uint8_t)(port >> 8), (uint8_t)(port & 0xff) };
    if (write(fd, header, 2) != 2) {
        close(fd);
        *errorOut = @"the guest bridge closed during connect";
        return NO;
    }
    NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!file) {
        close(fd);
        *errorOut = @"the file to send is missing";
        return NO;
    }
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);

    long long sentTotal = 0;
    NSDate *lastByteAt = [NSDate date];
    BOOL failed = NO;
    NSString *failure = nil;
    while (!failed) {
        @autoreleasepool {
            NSData *chunk = [file readDataOfLength:65536];
            if (chunk.length == 0) break;
            const uint8_t *bytes = chunk.bytes;
            NSUInteger offset = 0;
            while (offset < chunk.length) {
                if ([[NSDate date] timeIntervalSinceDate:lastByteAt] > 15) {
                    failed = YES;
                    failure = @"the transfer stalled";
                    break;
                }
                struct pollfd pfd = { .fd = fd, .events = POLLOUT };
                int ready = poll(&pfd, 1, 5000);
                if (ready < 0 && errno == EINTR) continue;
                if (ready <= 0) continue;
                ssize_t n = write(fd, bytes + offset, chunk.length - offset);
                if (n > 0) {
                    offset += (NSUInteger)n;
                    sentTotal += n;
                    lastByteAt = [NSDate date];
                } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) {
                    continue;
                } else {
                    failed = YES;
                    failure = @"the transfer to the guest failed";
                    break;
                }
            }
            if (progress && !failed) progress(sentTotal, total, attempt);
        }
    }
    [file closeFile];
    if (failed) {
        close(fd);
        *errorOut = failure ?: @"the transfer to the guest failed";
        return NO;
    }
    // Half-close, then read the verdict token. The
    // receiver completes on byte count and replies OK or
    // BAD without waiting for EOF, so the verdict read
    // below depends only on the token arriving, never on
    // the stream closing.
    shutdown(fd, SHUT_WR);
    [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Tools push: %@ attempt %ld sent %lld bytes, waiting for the guest verdict", name, attempt, sentTotal]];
    NSMutableData *reply = [NSMutableData data];
    NSDate *replyDeadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while ([[NSDate date] compare:replyDeadline] == NSOrderedAscending) {
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        int ready = poll(&pfd, 1, 1000);
        if (ready < 0 && errno == EINTR) continue;
        if (ready <= 0) continue;
        char buf[256];
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n > 0) {
            [reply appendBytes:buf length:(NSUInteger)n];
            NSString *text = [[NSString alloc] initWithData:reply encoding:NSUTF8StringEncoding];
            NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([trimmed hasPrefix:@"OK"]) {
                close(fd);
                return YES;
            }
            if ([trimmed hasPrefix:@"BAD"]) {
                close(fd);
                *errorOut = @"the guest received a damaged copy";
                return NO;
            }
        } else if (n == 0) {
            break;
        } else if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
            break;
        }
    }
    close(fd);
    *errorOut = @"the guest didn't confirm the tools";
    return NO;
}

- (void)pushFileAtPath:(NSString *)path
     toGuestTCPPort:(uint16_t)port
           progress:(void (^)(long long, long long, long))progress
         completion:(void (^)(BOOL, NSString * _Nullable))completion {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        typeof(self) strongSelf = weakSelf;
        void (^finish)(BOOL, NSString *) = ^(BOOL ok, NSString *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(ok, error); });
        };
        if (!strongSelf || !strongSelf->_api || !strongSelf->_api->connect_vsock) {
            finish(NO, @"the guest bridge is not available");
            return;
        }
        NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
        if (!attrs) {
            finish(NO, @"the file to send is missing");
            return;
        }
        long long total = (long long)[attrs fileSize];
        NSString *name = path.lastPathComponent;
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Tools push: %@ %lld bytes to guest port %u", name, total, port]];
        NSDate *started = [NSDate date];
        // Bounded retries: the receiver may still be
        // starting, a bridge connect may be refused, a
        // copy may land damaged. Each attempt is verified
        // by the receiver's OK, so retrying is always safe.
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:150];
        NSString *lastError = @"the guest didn't accept the tools";
        for (long attempt = 1; attempt <= 10; attempt++) {
            if ([[NSDate date] compare:deadline] != NSOrderedAscending) break;
            NSString *error = nil;
            BOOL ok = [strongSelf pushAttemptAtPath:path
                                   toGuestTCPPort:port
                                            total:total
                                          attempt:attempt
                                         progress:progress
                                            error:&error];
            if (ok) {
                NSTimeInterval ms = [[NSDate date] timeIntervalSinceDate:started] * 1000;
                [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Tools push: %@ verified by the guest in %.0f ms (attempt %ld)", name, ms, attempt]];
                finish(YES, nil);
                return;
            }
            lastError = error ?: lastError;
            [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Tools push: %@ attempt %ld failed — %@", name, attempt, lastError]];
            // A refused connect usually means the receiver
            // is still binding: retry sooner. Other
            // failures keep the 1 s spacing.
            if (attempt < 10) {
                [NSThread sleepForTimeInterval:[lastError containsString:@"refused"] ? 0.5 : 1.0];
            }
        }
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Tools push: %@ gave up — %@", name, lastError]];
        finish(NO, lastError);
    });
}

// Restart the localhost proxy with the current configured ports
// (after the user edits them in Settings). No-op when the guest
// is not running. startWithAPI while running restarts cleanly.
- (BOOL)localhostProxyRunning {
    return _localhostProxy.running;
}

- (NSArray<NSNumber *> *)localhostAutoPorts {
    return _localhostProxy.autoPorts ?: @[];
}

- (void)restartLocalhostProxy {
    if (_localhostProxy && _api && _running) {
        [_localhostProxy startWithAPI:_api];
    }
}

- (void)sendConsoleText:(NSString *)text {
    if (!_api || !_running || !text.length) return;
    NSString *line = [text hasSuffix:@"\n"] ? text : [text stringByAppendingString:@"\n"];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) return;
    // Small chunks on a serial queue: a long bootstrap typed at once
    // can overflow the tty input buffer and lose its tail.
    __weak typeof(self) weakSelf = self;
    dispatch_async(_consoleQueue, ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_running) return;
        NSUInteger offset = 0;
        while (offset < data.length) {
            NSUInteger chunk = MIN(kConsoleChunkBytes, data.length - offset);
            NSData *part = [data subdataWithRange:NSMakeRange(offset, chunk)];
            (void)strongSelf->_api->send_console_input(part.bytes, part.length);
            offset += chunk;
            if (offset < data.length) [NSThread sleepForTimeInterval:0.05];
        }
    });
}

- (void)handleConsoleData:(NSData *)data {
    if (!data.length) return;
    @synchronized (self) { _lastConsoleByteTime = CFAbsoluteTimeGetCurrent(); }
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) return;
    // The bootstrap types the password with echo off, so it should
    // never appear here — but redact it anyway before anything is
    // logged or parsed.
    NSString *redact = self.consoleRedactString;
    if (redact.length && [text containsString:redact]) {
        text = [text stringByReplacingOccurrencesOfString:redact withString:@"****"];
    }
    if ([text containsString:@"UML_BOOT_ERROR:"]) {
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Guest boot error: %@", text]];
        if (_booting && !_booted) {
            [self finishBootWithSuccess:NO error:GlueError(8, @"Guest boot failed — see the console log")];
        }
        return;
    }
    if (_booting && !_booted) {
        if ([text containsString:@"UML_BOOT_SWITCH_ROOT:/sbin/init"]) {
            [[OCEngine shared] appendEngineLogSync:@"Guest init running — waiting for the login prompt"];
        }
        // A Linux guest has no boot_completed signal: "up" is the
        // `login: ` prompt on the console.
        if ([text containsString:@"login: "]) {
            _booted = YES;
            _reachedLoginThisRun = YES;
            [[OCEngine shared] appendEngineLogSync:@"Guest up (login prompt seen)"];
            [self finishBootWithSuccess:YES error:nil];
        }
    }
    [[OCEngine shared] handleGuestConsoleText:text];
}

- (void)stopGuest {
    // Mark the stop synchronously so a boot requested right after
    // queues behind the stop on the lifecycle queue instead of
    // racing it (bootWithCompletion's fast path already requires
    // !_stopping). _booted stays set until the run thread clears
    // it: the stop block below reads it to choose the clean
    // power-off path, and clearing it here made that check
    // always false, so every stop fell back to request_stop and
    // spent the process (device log 2026-12-09: screen off/on,
    // request_stop, next run -3).
    _hostRequestedStop = YES;
    _stopping = YES;
    _stopUsedRequestStop = NO;
    __weak typeof(self) weakSelf = self;
    dispatch_async(_lifecycleQueue, ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_lifecycleBusy = YES;
        if (strongSelf->_api && strongSelf->_running) {
            // Settle first, best effort: ask the guest to write
            // its filesystems back before it is stopped. This only
            // flushes the overlay file; the overlay itself is
            // persistent now, so the guest's files survive the
            // next boot.
            if (strongSelf->_api->sync) {
                kernarium_runtime_settle settle;
                memset(&settle, 0, sizeof(settle));
                settle.struct_size = (uint32_t)sizeof(settle);
                (void)strongSelf->_api->sync(&settle);
            }
            // Clean power-off first: only a guest power-off
            // releases the runtime for another in-process
            // run. A host stop (request_stop) spends the
            // process — every later run() returns
            // -UML_EMULATOR_UNSUPPORTED — so it is the
            // fallback, not the stop. The console shell is
            // idle at its prompt once booted; mid-boot there
            // is no shell to ask, so request_stop goes first.
            BOOL exited = NO;
            if (strongSelf->_booted) {
                // A quiesced guest cannot run the poweroff
                // command until it resumes; wake it first so
                // the clean path stays available.
                if (strongSelf->_quiesced && strongSelf->_api->resume) {
                    [[OCEngine shared] appendEngineLogSync:@"Stop: resuming the quiesced guest so it can power off cleanly"];
                    strongSelf->_api->resume();
                    strongSelf->_quiesced = NO;
                }
                [strongSelf sendConsoleText:@"sudo poweroff\n"];
                [[OCEngine shared] appendEngineLogSync:@"Stop: asked the guest to power off — waiting for run() to return"];
                exited = [strongSelf waitForRunThreadExitWithTimeout:15 label:@"Stop"];
                if (!exited) {
                    [[OCEngine shared] appendEngineLogSync:@"Stop: guest did not power off in 15 s — falling back to request_stop"];
                }
            }
            if (!exited && strongSelf->_running) {
                strongSelf->_stopUsedRequestStop = YES;
                if (strongSelf->_api->request_stop) strongSelf->_api->request_stop();
                [[OCEngine shared] appendEngineLogSync:@"Stop: request_stop issued — waiting for the run thread to exit"];
                exited = [strongSelf waitForRunThreadExitWithTimeout:10 label:@"Stop"];
            }
            if (exited && strongSelf->_lastRunEndKind == 1) {
                [[OCEngine shared] appendEngineLogSync:@"Stop: guest powered off cleanly — bootable again"];
            } else if (exited) {
                [[OCEngine shared] appendEngineLogSync:@"Stop: run ended without a clean power-off — the engine needs the app relaunched to start again"];
            } else {
                [[OCEngine shared] appendEngineLogSync:@"Stop: run thread did not exit — a boot now would race the previous session"];
            }
        }
        [strongSelf stopBridges];
        strongSelf->_quiesced = NO;
        strongSelf->_stopping = NO;
        strongSelf->_lifecycleBusy = NO;
    });
}

- (BOOL)guestRunning { return _running; }

- (BOOL)guestShowsActivity {
    if (!_running) return NO;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    CFAbsoluteTime consoleAt;
    @synchronized (self) { consoleAt = _lastConsoleByteTime; }
    if (consoleAt > 0 && now - consoleAt < 180) return YES;
    // Display activity: the runtime's scanout log, refreshed
    // while the guest presents frames.
    NSString *displayLogPath = [[[OCEngine shared] engineDirectory] stringByAppendingPathComponent:@"display-activity.log"];
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:displayLogPath error:nil];
    NSDate *modified = attrs[NSFileModificationDate];
    if (modified && [modified timeIntervalSinceNow] > -180) return YES;
    return NO;
}

// Background: with Running in Background keep-alive active the
// guest keeps running (GPU requests hold only); otherwise the
// guest quiesces so the next foreground return resumes a settled
// guest instead of probing a half-suspended one.
- (void)guestEnterBackground:(BOOL)keepAliveActive {
    if (!_api) return;
    if (!_running) {
        [[OCEngine shared] appendEngineLogSync:@"Background: no guest running — nothing to quiesce"];
        return;
    }
    if (keepAliveActive) {
        if (_booted) [self setGpuHold:YES];
        [[OCEngine shared] appendEngineLogSync:@"Background: Running in Background active — guest keeps running"];
        return;
    }
    if (!_booted) {
        // Mid-boot: the guest cannot suspend cleanly yet. iOS
        // freezes the process; the boot continues on return and
        // the foreground path re-probes.
        [[OCEngine shared] appendEngineLogSync:@"Background during boot: guest not quiesced (boot in flight)"];
        return;
    }
    // Hold the guest GPU while backgrounded: iOS revokes the GPU
    // within seconds, and the runtime must not submit work while
    // it is gone.
    [self setGpuHold:YES];
    __block UIBackgroundTaskIdentifier bgTask = UIBackgroundTaskInvalid;
    __block BOOL bgTaskEnded = NO;
    void (^endBgTask)(void) = ^{
        if (!bgTaskEnded && bgTask != UIBackgroundTaskInvalid) {
            bgTaskEnded = YES;
            [[UIApplication sharedApplication] endBackgroundTask:bgTask];
        }
    };
    bgTask = [[UIApplication sharedApplication] beginBackgroundTaskWithExpirationHandler:^{
        [[OCEngine shared] appendEngineLogSync:@"Background time expired during guest quiesce — ending the background task; the quiesce keeps running and the foreground resume waits for it"];
        dispatch_async(dispatch_get_main_queue(), endBgTask);
    }];
    if (bgTask == UIBackgroundTaskInvalid) {
        [[OCEngine shared] appendEngineLogSync:@"Could not begin a background task for the guest quiesce — quiescing anyway"];
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(_lifecycleQueue, ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) { dispatch_async(dispatch_get_main_queue(), endBgTask); return; }
        strongSelf->_lifecycleBusy = YES;
        [strongSelf quiesceGuestForBackground];
        strongSelf->_lifecycleBusy = NO;
        dispatch_async(dispatch_get_main_queue(), endBgTask);
    });
}

// Runs on _lifecycleQueue only: has the guest write its
// filesystems back, trims its cold page cache, enters full system
// suspend and flushes the host's files, with the guest RAM kept
// resident (no hibernation image). Sets _quiesced only when the
// report says the guest suspended; a guest that refused or did
// not answer is still running, and there is nothing to resume.
- (void)quiesceGuestForBackground {
    if (!_api || !_running || !_booted) return;
    if (_quiesced) {
        [[OCEngine shared] appendEngineLogSync:@"Background: guest already quiesced"];
        return;
    }
    kernarium_runtime_settle settle;
    memset(&settle, 0, sizeof(settle));
    settle.struct_size = (uint32_t)sizeof(settle);
    [[OCEngine shared] appendEngineLogSync:@"Background: quiescing the guest (quiesce_resident)"];
    int rc = _api->quiesce_resident ? _api->quiesce_resident(&settle) : -1;
    _quiesced = (rc >= 0 &&
                 settle.guest_suspension == KERNARIUM_RUNTIME_GUEST_SUSPENSION_SUSPENDED);
    if (_quiesced) {
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Background: guest quiesced (storage %@)", OCGuestStorageWord(settle.guest_storage)]];
    } else {
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Background: quiesce did not suspend (rc=%d, storage=%@, suspension=%@)", rc, OCGuestStorageWord(settle.guest_storage), OCGuestSuspensionWord(settle.guest_suspension)]];
    }
}

// Foreground: resume a quiesced guest first (on the lifecycle
// queue, so it waits for a quiesce still in flight), verify it
// answered, release the GPU hold, then hand back on the main
// queue for the server re-probe.
- (void)guestEnterForeground:(void (^)(BOOL))completion {
    __weak typeof(self) weakSelf = self;
    dispatch_async(_lifecycleQueue, ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) {
            if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
            return;
        }
        strongSelf->_lifecycleBusy = YES;
        if (strongSelf->_quiesced && strongSelf->_api && strongSelf->_running) {
            [[OCEngine shared] appendEngineLogSync:@"Foreground: resuming the quiesced guest"];
            CFAbsoluteTime mark;
            @synchronized (strongSelf) { mark = strongSelf->_lastConsoleByteTime; }
            if (strongSelf->_api->resume) strongSelf->_api->resume();
            // resume() returns void and says nothing about whether
            // the guest came back: wait briefly for a console byte
            // after the resume before claiming it resumed. If
            // nothing answers, _quiesced stays set so the next
            // foreground retries instead of stranding a suspended
            // guest labelled running.
            BOOL answered = NO;
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
            while ([deadline timeIntervalSinceNow] > 0) {
                CFAbsoluteTime now;
                @synchronized (strongSelf) { now = strongSelf->_lastConsoleByteTime; }
                if (now > mark) { answered = YES; break; }
                [NSThread sleepForTimeInterval:0.05];
            }
            if (answered) {
                strongSelf->_quiesced = NO;
                [[OCEngine shared] appendEngineLogSync:@"Foreground: guest resumed (console answered)"];
            } else {
                [[OCEngine shared] appendEngineLogSync:@"Foreground: resume did not answer within 2 s — guest may still be suspended"];
            }
        } else if (strongSelf->_api && strongSelf->_running) {
            [[OCEngine shared] appendEngineLogSync:@"Foreground: guest was not quiesced — no resume needed"];
        }
        strongSelf->_lifecycleBusy = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            // Release unconditionally (guard only on _api): a boot
            // that failed while backgrounded leaves _running NO,
            // and gating on it would leave the retry booting with
            // the GPU held.
            if (strongSelf->_api && strongSelf->_api->set_gpu_hold) strongSelf->_api->set_gpu_hold(0);
            if (completion) completion(strongSelf->_running && strongSelf->_booted);
        });
    });
}

- (void)rebindBridges:(void (^)(void))completion {
    __weak typeof(self) weakSelf = self;
    dispatch_async(_lifecycleQueue, ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_api || !strongSelf->_running) {
            [[OCEngine shared] appendEngineLogSync:@"Bridge rebind skipped: guest not running"];
            if (completion) dispatch_async(dispatch_get_main_queue(), completion);
            return;
        }
        [[OCEngine shared] appendEngineLogSync:@"Rebinding bridges (4096/8000 + localhost proxy)"];
        [strongSelf stopBridges];
        [strongSelf startBridges];
        [[OCEngine shared] appendEngineLogSync:@"Bridges rebound"];
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
    });
}

- (void)syncGuestWithCompletion:(void (^)(BOOL))completion {
    if (!_api || !_running || !_api->sync) {
        if (completion) completion(NO);
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_api || !strongSelf->_api->sync) {
            if (completion) completion(NO);
            return;
        }
        kernarium_runtime_settle settle;
        memset(&settle, 0, sizeof(settle));
        settle.struct_size = (uint32_t)sizeof(settle);
        (void)strongSelf->_api->sync(&settle);
        BOOL confirmed = settle.guest_storage == KERNARIUM_RUNTIME_GUEST_STORAGE_CONFIRMED;
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(confirmed); });
    });
}

- (void)setGpuHold:(BOOL)held {
    if (!_api || !_running || !_api->set_gpu_hold) return;
    (void)_api->set_gpu_hold(held ? 1 : 0);
}

- (void)sendTouchSlot:(uint32_t)slot x:(uint32_t)x y:(uint32_t)y pressed:(BOOL)pressed {
    if (!_api || !_running || !_api->send_touch) return;
    _api->send_touch(slot, x, y, pressed ? 1 : 0);
}

- (void)sendKeyCode:(uint16_t)code pressed:(BOOL)pressed {
    if (!_api || !_running || !_api->send_key) return;
    _api->send_key(code, pressed ? 1 : 0);
}

- (void)sendKeyboardUsage:(uint32_t)usage pressed:(BOOL)pressed {
    if (!_api || !_running || !_api->send_keyboard_usage) return;
    (void)_api->send_keyboard_usage(usage, pressed ? 1 : 0);
}

- (void)parkGuestView {
    MTKView *view = self.guestView;
    if (!view) return;
    UIWindow *window = [UIApplication sharedApplication].keyWindow;
    if (!window) window = [UIApplication sharedApplication].windows.firstObject;
    if (!window) return;
    view.frame = window.bounds;
    [window insertSubview:view atIndex:0];
}

@end
