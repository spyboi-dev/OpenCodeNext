// OCToolsInstall — see OCToolsInstall.h.
// SPDX-License-Identifier: GPL-2.0-or-later
#import "OCToolsInstall.h"
#import "OCGuestInstall.h"
#import "OCEngine.h"

// Release t10 carries boot.sh and tools.tar.xz. t1-t9
// stay published untouched: earlier builds pin their
// boot script hashes, and replacing an asset would break
// their script-update path. t10: bundle v5 carries
// OpenCode 2.5.1 (route and config compatibility smoked
// against the pinned binary before shipping); the script
// is t9 with the v5 pins. t9: bundle v4 carried OpenCode
// 2.5.0. t8: serve launches through an
// enabled systemd unit (opencode-serve.service) so serve
// init overlaps guest boot instead of starting after the
// console login, with Restart=on-failure relaunching a
// dead serve in-guest, and the watcher ignores widen to
// .local/.config/tmp/.npm/.bun. t7's warm-boot fast path,
// per-stage TIMING lines, and 250 ms listening poll carry
// over, as do t6's mode normalization, socat execution
// proof, and stage-tagged errors, and t5's DNS stub fix,
// serve-first order, and background apt extras.
NSString *const kOCBootScriptSHA256 = @"d5aa847da7c0e9371c6236cb62fa25bc57b4f8873b05670c735fe946e225d5fc";
const long long kOCBootScriptSize = 36166;
NSString *const kOCToolBundleSHA256 = @"7c562f3899863e205655e001c56e7a3c91179433f96758e577f997256fdff8e0";
const long long kOCToolBundleSize = 131389424;

static NSString *const kOCToolsBaseURL = @"https://github.com/spyboi-dev/OpenCodeNext/releases/download/t10";
static NSString *const kOCVerifiedToolsKey = @"oc.verified-tools";

static void OCToolsLog(NSString *line) {
    if (!line.length) return;
    [[OCEngine shared] appendEngineLogSync:line];
}

@implementation OCToolsInstall

+ (NSString *)toolsDirectory {
    return [[[OCEngine shared] engineDirectory] stringByAppendingPathComponent:@"tools"];
}

+ (NSString *)bootScriptPath {
    return [[self toolsDirectory] stringByAppendingPathComponent:@"boot.sh"];
}

+ (NSString *)bundlePath {
    return [[self toolsDirectory] stringByAppendingPathComponent:@"tools.tar.xz"];
}

// Verified fingerprint per file (path, size, mtime, hash),
// the same shape as the rootfs fingerprint in
// OCGuestInstall: the verdict counts only for the exact
// file it was recorded for, so any size or mtime change
// voids it and the next check hashes again.
+ (NSDictionary *)verifiedToolsFingerprint {
    NSDictionary *d = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kOCVerifiedToolsKey];
    return [d isKindOfClass:[NSDictionary class]] ? d : @{};
}

+ (void)recordVerifiedFingerprintForPath:(NSString *)path hash:(NSString *)hash {
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    if (!attrs || !hash.length) return;
    NSMutableDictionary *all = [[self verifiedToolsFingerprint] mutableCopy];
    all[path.lastPathComponent] = @{
        @"path": path,
        @"size": @([attrs fileSize]),
        @"mtime": @([[attrs fileModificationDate] timeIntervalSince1970]),
        @"hash": hash,
    };
    [[NSUserDefaults standardUserDefaults] setObject:all forKey:kOCVerifiedToolsKey];
}

+ (BOOL)fileIsCurrentAtPath:(NSString *)path pinnedHash:(NSString *)pinnedHash {
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    if (!attrs) return NO;
    NSDictionary *fp = [self verifiedToolsFingerprint][path.lastPathComponent];
    if ([fp isKindOfClass:[NSDictionary class]] &&
        [fp[@"path"] isEqual:path] &&
        [fp[@"size"] unsignedLongLongValue] == [attrs fileSize] &&
        fabs([fp[@"mtime"] doubleValue] - [[attrs fileModificationDate] timeIntervalSince1970]) < 0.001 &&
        [fp[@"hash"] isEqual:pinnedHash]) {
        return YES;
    }
    NSString *hash = [OCGuestInstall SHA256OfImageAt:path];
    if (!hash) return NO;
    if ([hash isEqualToString:pinnedHash]) {
        [self recordVerifiedFingerprintForPath:path hash:hash];
        return YES;
    }
    return NO;
}

+ (BOOL)toolsCurrent {
    return [self fileIsCurrentAtPath:[self bootScriptPath] pinnedHash:kOCBootScriptSHA256] &&
           [self fileIsCurrentAtPath:[self bundlePath] pinnedHash:kOCToolBundleSHA256];
}

+ (long long)toolsDownloadBytes {
    long long bytes = 0;
    if (![self fileIsCurrentAtPath:[self bootScriptPath] pinnedHash:kOCBootScriptSHA256]) bytes += kOCBootScriptSize;
    if (![self fileIsCurrentAtPath:[self bundlePath] pinnedHash:kOCToolBundleSHA256]) bytes += kOCToolBundleSize;
    return bytes;
}

// Download one file and verify it. Runs on the caller's
// queue (the ensure queue); the transfer itself runs in the
// background session's daemon via OCGuestInstall's shared
// downloader, so the app's footprint stays flat. A network
// failure waits for the connection to return and retries
// without limit (the step reads Waiting for connection…);
// only fatal failures and repeated hash mismatches fail.
+ (BOOL)downloadFileNamed:(NSString *)name
                   toPath:(NSString *)path
               pinnedHash:(NSString *)pinnedHash
                   pinnedSize:(long long)pinnedSize
                  progress:(void (^)(double, NSString *))progress
                     error:(NSString **)error {
    NSString *urlString = [NSString stringWithFormat:@"%@/%@", kOCToolsBaseURL, name];
    NSInteger hashMismatches = 0;
    NSInteger fatalFailures = 0;
    for (NSInteger attempt = 1;; attempt++) {
        OCToolsLog([NSString stringWithFormat:@"Tools download: %@ (attempt %ld)", name, (long)attempt]);
        __block BOOL ok = NO;
        __block NSString *dlError = nil;
        __block double lastFraction = 0;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [OCGuestInstall downloadFileAtURL:urlString toPath:path progress:^(double fraction) {
            lastFraction = fraction;
            if (progress) progress(fraction, @"Downloading tools");
        } completion:^(BOOL success, NSString * _Nullable e) {
            ok = success;
            dlError = e;
            dispatch_semaphore_signal(done);
        }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        if (!ok) {
            NSString *shown = [dlError hasPrefix:@"network:"] ? [dlError substringFromIndex:@"network:".length] : dlError;
            OCToolsLog([NSString stringWithFormat:@"Tools download: %@ attempt %ld failed: %@", name, (long)attempt, shown ?: @"unknown"]);
            if ([OCGuestInstall downloadErrorIsNetworkFailure:dlError]) {
                if (progress) progress(lastFraction, @"Waiting for connection…");
                [OCGuestInstall waitForNetworkReturn];
                continue;
            }
            fatalFailures++;
            if (fatalFailures >= 3) {
                if (error) *error = shown ?: @"check your connection";
                return NO;
            }
            [NSThread sleepForTimeInterval:3];
            continue;
        }
        NSString *hash = [OCGuestInstall SHA256OfImageAt:path];
        if ([hash isEqualToString:pinnedHash]) {
            [self recordVerifiedFingerprintForPath:path hash:hash];
            OCToolsLog([NSString stringWithFormat:@"Tools download: %@ verified (%lld bytes)", name, pinnedSize]);
            return YES;
        }
        // Wrong bytes: a fresh download can still fix a
        // corrupted transfer; repeated mismatches are a
        // damaged download, not a network problem.
        hashMismatches++;
        OCToolsLog([NSString stringWithFormat:@"Tools download: %@ hash mismatch %ld (got %@)", name, (long)hashMismatches, hash ?: @"unreadable"]);
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        if (hashMismatches >= 3) {
            if (error) *error = @"the download was damaged";
            return NO;
        }
    }
}

+ (void)ensureToolsWithProgress:(void (^)(double, NSString *, long long, long long))progress
                     completion:(void (^)(BOOL, NSString * _Nullable))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:[self toolsDirectory] withIntermediateDirectories:YES attributes:nil error:nil];

        struct { NSString *name; NSString *path; NSString *hash; long long size; } files[2] = {
            { @"boot.sh", [self bootScriptPath], kOCBootScriptSHA256, kOCBootScriptSize },
            { @"tools.tar.xz", [self bundlePath], kOCToolBundleSHA256, kOCToolBundleSize },
        };
        long long total = 0;
        for (int i = 0; i < 2; i++) {
            if (![self fileIsCurrentAtPath:files[i].path pinnedHash:files[i].hash]) total += files[i].size;
        }
        if (total == 0) {
            OCToolsLog(@"Tools: host copies current, no download");
            dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(YES, nil); });
            return;
        }
        OCToolsLog([NSString stringWithFormat:@"Tools download: %lld bytes to fetch", total]);
        long long doneBytes = 0;
        for (int i = 0; i < 2; i++) {
            if ([self fileIsCurrentAtPath:files[i].path pinnedHash:files[i].hash]) continue;
            long long base = doneBytes;
            long long fileTotal = files[i].size;
            void (^fileProgress)(double, NSString *) = ^(double f, NSString *step) {
                if (!progress) return;
                long long received = base + (long long)(f * (double)fileTotal);
                double overall = total > 0 ? (double)received / (double)total : 1;
                dispatch_async(dispatch_get_main_queue(), ^{
                    progress(overall, step ?: @"Downloading tools", received, total);
                });
            };
            NSString *error = nil;
            BOOL ok = [self downloadFileNamed:files[i].name toPath:files[i].path
                                   pinnedHash:files[i].hash pinnedSize:files[i].size
                                     progress:fileProgress error:&error];
            if (!ok) {
                dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(NO, error); });
                return;
            }
            doneBytes += files[i].size;
        }
        OCToolsLog(@"Tools: host copies downloaded and verified");
        dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(YES, nil); });
    });
}

@end
