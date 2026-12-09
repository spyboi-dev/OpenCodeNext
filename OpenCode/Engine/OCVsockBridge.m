// OCVsockBridge - see OCVsockBridge.h.
// SPDX-License-Identifier: GPL-2.0-or-later
#import "OCVsockBridge.h"
#import "OCEngine.h"
#import <arpa/inet.h>
#import <netinet/in.h>
#import <netinet/tcp.h>
#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>

static const uint32_t kVsockConnectTimeoutMs = 5000;
static const NSUInteger kMaxTrackedFds = 256;

// Small HTTP requests must not wait on Nagle or a shallow
// buffer while the guest server is busy: TCP_NODELAY on the
// loopback side, 256 KB socket buffers on both fds (best
// effort; the vsock fd ignores what it does not support).
// Keep-alive is untouched: the fd pair stays open until
// either side closes, so NSURLSession reuses connections
// across requests instead of paying a new vsock connect
// (and a new guest socat fork) per request.
static void OCTuneBridgeFd(int fd, BOOL tcp) {
    int one = 1;
    if (tcp) setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    int size = 262144;
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, sizeof(size));
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, sizeof(size));
}

@interface OCVsockBridge () {
    OCVsockConnectBlock _connectVsock;
    int _listenerFd;
    BOOL _running;
    uint16_t _localPort;
    uint32_t _vsockPort;
    NSMutableSet<NSNumber *> *_liveFds;
    NSLock *_fdsLock;
    NSTimeInterval _lastConnectFailLogAt;
    NSUInteger _suppressedConnectFails;
    NSTimeInterval _lastCloseLogAt;
    NSUInteger _suppressedCloses;
}
@end

@implementation OCVsockBridge

- (instancetype)initWithConnectVsock:(OCVsockConnectBlock)connectVsock {
    if ((self = [super init])) {
        _connectVsock = [connectVsock copy];
        _listenerFd = -1;
        _liveFds = [NSMutableSet set];
        _fdsLock = [[NSLock alloc] init];
    }
    return self;
}

- (BOOL)running { return _running; }
- (uint16_t)localPort { return _localPort; }
- (uint32_t)vsockPort { return _vsockPort; }

- (void)trackFd:(int)fd {
    [_fdsLock lock];
    if (_liveFds.count < kMaxTrackedFds) [_liveFds addObject:@(fd)];
    [_fdsLock unlock];
}

- (void)untrackFd:(int)fd {
    [_fdsLock lock];
    [_liveFds removeObject:@(fd)];
    [_fdsLock unlock];
}

- (BOOL)startOnLocalPort:(uint16_t)localPort vsockPort:(uint32_t)vsockPort error:(NSError **)error {
    if (_running) return YES;
    if (!_connectVsock) {
        if (error) *error = [NSError errorWithDomain:@"OCVsockBridge" code:1 userInfo:@{NSLocalizedDescriptionKey: @"No vsock connect function (runtime not loaded)"}];
        return NO;
    }
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:@"OCVsockBridge" code:2 userInfo:@{NSLocalizedDescriptionKey: @"Could not open the loopback socket"}];
        return NO;
    }
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(localPort);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(fd, 64) != 0) {
        close(fd);
        if (error) *error = [NSError errorWithDomain:@"OCVsockBridge" code:3 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Could not listen on 127.0.0.1:%u", localPort]}];
        return NO;
    }
    _listenerFd = fd;
    _localPort = localPort;
    _vsockPort = vsockPort;
    _running = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [weakSelf acceptLoop];
    });
    return YES;
}

- (void)stop {
    _running = NO;
    if (_listenerFd >= 0) {
        // Closing the listener unblocks accept(); shutdown first so a
        // thread stuck in accept() wakes even on platforms where
        // close() alone does not.
        shutdown(_listenerFd, SHUT_RDWR);
        close(_listenerFd);
        _listenerFd = -1;
    }
    [_fdsLock lock];
    NSArray<NSNumber *> *fds = [_liveFds allObjects];
    [_fdsLock unlock];
    for (NSNumber *n in fds) {
        shutdown(n.intValue, SHUT_RDWR);
        close(n.intValue);
    }
}

- (void)acceptLoop {
    while (_running) {
        int client = accept(_listenerFd, NULL, NULL);
        if (client < 0) {
            if (!_running) return;
            continue;
        }
        OCTuneBridgeFd(client, YES);
        [self trackFd:client];
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [weakSelf handleClient:client];
        });
    }
}

// One accepted connection: open the vsock stream, then pump both
// directions until either side closes. A half-close (the guest's
// shutdown(SHUT_WR), which a blocking read can miss) is honoured by
// polling: when one direction hits EOF we shut down the write side of
// the other, so the peer sees a clean EOF instead of a hang.
- (void)handleClient:(int)client {
    NSTimeInterval openedAt = [NSDate timeIntervalSinceReferenceDate];
    int vsock = _connectVsock(_vsockPort, kVsockConnectTimeoutMs);
    if (vsock < 0) {
        // Nothing listens in the guest yet (server not up, or the
        // guest-side socat proxy is not running). Fail fast with a
        // refused connection so health checks retry instead of hanging.
        // Log at most once per 30 s (with the suppressed count):
        // a health probe every 5 s against a down server would
        // otherwise bury the boot story in identical lines.
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (now - _lastConnectFailLogAt >= 30.0) {
            if (_suppressedConnectFails > 0) {
                [[OCEngine shared] appendEngineLog:[NSString stringWithFormat:@"Bridge %u: guest connect failed (nothing listening in the guest; %lu more suppressed)", _vsockPort, (unsigned long)_suppressedConnectFails]];
            } else {
                [[OCEngine shared] appendEngineLog:[NSString stringWithFormat:@"Bridge %u: guest connect failed (nothing listening in the guest)", _vsockPort]];
            }
            _lastConnectFailLogAt = now;
            _suppressedConnectFails = 0;
        } else {
            _suppressedConnectFails++;
        }
        [self untrackFd:client];
        close(client);
        return;
    }
    OCTuneBridgeFd(vsock, NO);
    [self trackFd:vsock];
    __weak typeof(self) weakSelf = self;
    dispatch_group_t group = dispatch_group_create();
    dispatch_group_enter(group);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [weakSelf pumpFrom:client to:vsock];
        dispatch_group_leave(group);
    });
    dispatch_group_enter(group);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [weakSelf pumpFrom:vsock to:client];
        dispatch_group_leave(group);
    });
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    shutdown(client, SHUT_RDWR);
    shutdown(vsock, SHUT_RDWR);
    close(client);
    close(vsock);
    [self untrackFd:client];
    [self untrackFd:vsock];
    // Throttled like connect failures (one line per 30 s with
    // the suppressed count): a busy server closes dozens of
    // short connections a minute, and one line each buried the
    // boot story (device log 2026-12-09). The aggregate still
    // shows a reconnect loop as a rising suppressed count.
    NSTimeInterval lived = [NSDate timeIntervalSinceReferenceDate] - openedAt;
    NSTimeInterval closeNow = [NSDate timeIntervalSinceReferenceDate];
    @synchronized (self) {
        if (closeNow - _lastCloseLogAt >= 30.0) {
            if (_suppressedCloses > 0) {
                [[OCEngine shared] appendEngineLog:[NSString stringWithFormat:@"Bridge %u: connection closed after %.1fs (%lu more closed in the last 30 s)", _vsockPort, lived, (unsigned long)_suppressedCloses]];
            } else {
                [[OCEngine shared] appendEngineLog:[NSString stringWithFormat:@"Bridge %u: connection closed after %.1fs", _vsockPort, lived]];
            }
            _lastCloseLogAt = closeNow;
            _suppressedCloses = 0;
        } else {
            _suppressedCloses++;
        }
    }
}

- (void)pumpFrom:(int)src to:(int)dst {
    uint8_t buffer[65536];
    while (YES) {
        struct pollfd pfd;
        pfd.fd = src;
        pfd.events = POLLIN;
        pfd.revents = 0;
        int ready = poll(&pfd, 1, 5000);
        if (ready <= 0) {
            // Timeout: keep waiting while the bridge runs; an error
            // or hangup ends this direction.
            if (ready < 0) { shutdown(dst, SHUT_WR); return; }
            if (!_running) { shutdown(dst, SHUT_WR); return; }
            continue;
        }
        if (pfd.revents & (POLLERR | POLLHUP | POLLNVAL)) {
            // Hangup can arrive with bytes still buffered: drain
            // what is readable first, then tell the peer no more
            // bytes are coming. Returning without the shutdown
            // left the peer waiting for an EOF that never came,
            // so a dropped stream read as a hang until the
            // client's own timeout.
            if (pfd.revents & POLLIN) {
                ssize_t n = read(src, buffer, sizeof(buffer));
                if (n > 0) {
                    ssize_t off = 0;
                    while (off < n) {
                        ssize_t w = write(dst, buffer + off, (size_t)(n - off));
                        if (w <= 0) break;
                        off += w;
                    }
                }
            }
            shutdown(dst, SHUT_WR);
            return;
        }
        if (!(pfd.revents & POLLIN)) continue;
        ssize_t n = read(src, buffer, sizeof(buffer));
        if (n <= 0) {
            // EOF or error: tell the peer no more bytes are coming
            // this way, so it sees a clean EOF instead of a hang.
            // The opposite direction keeps pumping.
            shutdown(dst, SHUT_WR);
            return;
        }
        ssize_t off = 0;
        while (off < n) {
            ssize_t w = write(dst, buffer + off, (size_t)(n - off));
            if (w <= 0) { shutdown(dst, SHUT_WR); return; }
            off += w;
        }
    }
}

@end
