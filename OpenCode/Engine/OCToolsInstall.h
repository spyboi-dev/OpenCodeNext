// OCToolsInstall: the host-side copy of the guest's tools.
//
// The guest image is the plain TermX slim base; OpenCode and
// Node arrive as a tool bundle the boot script installs into
// the overlay on first boot. The app downloads both files
// itself — boot.sh and tools.tar.xz from the t2 release —
// verifies their SHA-256 against the pins below, and keeps
// them in Documents/Engine/tools. At boot the guest asks for
// what it needs (an OC-RECV console line) and the app pushes
// the bytes over the vsock bridge, so first boot never
// depends on guest DNS or guest internet (2026-12-07: the
// guest-side fetch ran ~1 s after the login prompt, DNS
// failed, and the boot hung with no named error).
//
// A verified fingerprint (path, size, mtime, hash) is
// remembered per file, so the boot path answers "current"
// with a stat instead of hashing 121 MB on every launch.
// SPDX-License-Identifier: GPL-2.0-or-later
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// The boot script this build pushes. The pin is the version
// and the integrity check in one: phase 1 compares the
// overlay copy against it, and the host download verifies
// against it before the file counts as current.
extern NSString *const kOCBootScriptSHA256;
extern const long long kOCBootScriptSize;
extern NSString *const kOCToolBundleSHA256;
extern const long long kOCToolBundleSize;

@interface OCToolsInstall : NSObject

// Documents/Engine/tools — beside the guest data, visible in
// the Files app like every other engine-owned file.
+ (NSString *)toolsDirectory;
+ (NSString *)bootScriptPath;
+ (NSString *)bundlePath;

// True when both files are on disk and verified against
// their pins (fingerprint first, one hash when the
// fingerprint cannot answer). Cheap enough for the boot
// path; records the fingerprint after a successful hash.
+ (BOOL)toolsCurrent;

// Bytes ensureTools would download: the pinned sizes of the
// files that are missing or stale, 0 when current. The
// startup window names this size in the update row.
+ (long long)toolsDownloadBytes;

// Download whichever of boot.sh / tools.tar.xz is missing
// or stale, verify each against its pin, and keep it in
// toolsDirectory. Progress (0..1 overall, step, bytes
// received, bytes total) is called on the main queue;
// completion exactly once, on the main queue. A network
// failure waits for the connection to return and retries
// (step: Waiting for connection…), so a required download
// never surfaces an error for a recoverable failure; only
// fatal failures and repeated hash mismatches fail, the
// latter as damaged.
+ (void)ensureToolsWithProgress:(void (^ _Nullable)(double fraction, NSString *step, long long bytesReceived, long long bytesTotal))progress
                     completion:(void (^ _Nullable)(BOOL ok, NSString * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
