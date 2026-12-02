// OCServerClient - talks to the real OpenCode server over HTTP + SSE.
#import "OCServerClient.h"
#import "OCUtil.h"
#import "OCEngine.h"

// One in-flight GET and every completion waiting on it. Duplicate
// GETs (Threads refresh + warm-up, chat poll + SSE reload, picker
// + Settings) share a single request instead of piling onto the
// vsock bridge while the guest server is busy.
@interface OCInFlightRequest : NSObject
@property (nonatomic, strong) NSURLSessionDataTask *task;
@property (nonatomic, strong) NSMutableArray *completions; // status completions
@property (nonatomic, strong) NSDate *startedAt;
@property (nonatomic, copy) NSString *tag;
@property (nonatomic, assign) BOOL interactive;
@end

@implementation OCInFlightRequest
@end

static NSMutableDictionary<NSString *, OCInFlightRequest *> *OCInFlightRequests(void) {
    static NSMutableDictionary *requests;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ requests = [NSMutableDictionary dictionary]; });
    return requests;
}

static NSLock *OCClientStateLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSLock alloc] init]; });
    return lock;
}

static NSInteger OCInteractiveInFlightCount = 0;
static NSDate *OCLastInteractiveAt = nil;
static BOOL OCTurnActive = NO;

static void OCLogNet(NSString *line) {
    [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Net: %@", line]];
}

static long long OCMillisecondsSince(NSDate *date) {
    return (long long)llround(-[date timeIntervalSinceNow] * 1000.0);
}

@interface OCServerClient ()
@property (nonatomic, copy) NSString *serverURL;
@property (nonatomic, copy, nullable) NSString *password;
@property (nonatomic, strong, nullable) NSURLSession *eventSession;
@property (nonatomic, strong, nullable) NSURLSessionDataTask *eventTask;
@property (nonatomic, strong) NSMutableData *eventBuffer;
@property (nonatomic, assign) BOOL eventStreamWanted;
- (void)runRequest:(NSMutableURLRequest *)req tag:(nullable NSString *)tag coalesce:(BOOL)coalesce interactive:(BOOL)interactive
    statusCompletion:(void (^)(id _Nullable json, NSInteger status, NSError * _Nullable error))completion;
- (void)get:(NSString *)path tag:(nullable NSString *)tag timeout:(NSTimeInterval)timeout completion:(void (^)(id _Nullable, NSError * _Nullable))completion;
- (void)post:(NSString *)path body:(nullable NSDictionary *)body tag:(nullable NSString *)tag timeout:(NSTimeInterval)timeout
    statusCompletion:(void (^)(id _Nullable, NSInteger, NSError * _Nullable))completion;
@end

@implementation OCServerClient

- (instancetype)initWithServerURL:(NSString *)serverURL password:(nullable NSString *)password {
    if ((self = [super init])) {
        _serverURL = [serverURL copy];
        _password = [password copy];
        _eventBuffer = [NSMutableData data];
    }
    return self;
}

#pragma mark - HTTP plumbing

- (NSString *)authHeader {
    if (!self.password.length) return @"";
    NSString *raw = [@"opencode:" stringByAppendingString:self.password];
    NSData *data = [raw dataUsingEncoding:NSUTF8StringEncoding];
    return [@"Basic " stringByAppendingString:[data base64EncodedStringWithOptions:0]];
}

- (NSMutableURLRequest *)requestForPath:(NSString *)path method:(NSString *)method body:(nullable NSDictionary *)body {
    NSURL *url = [NSURL URLWithString:[self.serverURL stringByAppendingString:path]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = method;
    req.timeoutInterval = 30;
    NSString *auth = [self authHeader];
    if (auth.length) [req setValue:auth forHTTPHeaderField:@"Authorization"];
    if (body) {
        req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }
    return req;
}

+ (BOOL)hasInteractiveRequestInFlight {
    [OCClientStateLock() lock];
    BOOL busy = OCInteractiveInFlightCount > 0;
    [OCClientStateLock() unlock];
    return busy;
}

+ (NSTimeInterval)secondsSinceInteractiveRequest {
    [OCClientStateLock() lock];
    NSDate *last = OCLastInteractiveAt;
    [OCClientStateLock() unlock];
    if (!last) return 1e9;
    return -[last timeIntervalSinceNow];
}

+ (void)setTurnActive:(BOOL)active {
    [OCClientStateLock() lock];
    OCTurnActive = active;
    if (active) OCLastInteractiveAt = [NSDate date];
    [OCClientStateLock() unlock];
}

+ (BOOL)diagnosticsShouldDefer {
    [OCClientStateLock() lock];
    BOOL defer = OCTurnActive || OCInteractiveInFlightCount > 0 ||
        (OCLastInteractiveAt && -[OCLastInteractiveAt timeIntervalSinceNow] < 20.0);
    [OCClientStateLock() unlock];
    return defer;
}

+ (void)noteInteractiveStarted {
    [OCClientStateLock() lock];
    OCInteractiveInFlightCount++;
    OCLastInteractiveAt = [NSDate date];
    [OCClientStateLock() unlock];
}

+ (void)noteInteractiveFinished {
    [OCClientStateLock() lock];
    if (OCInteractiveInFlightCount > 0) OCInteractiveInFlightCount--;
    OCLastInteractiveAt = [NSDate date];
    [OCClientStateLock() unlock];
}

#pragma mark - Disk cache

+ (NSString *)cacheDirectory {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [[docs stringByAppendingPathComponent:@"Engine"] stringByAppendingPathComponent:@"cache"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

+ (NSString *)cachePathForName:(NSString *)name {
    return [[self cacheDirectory] stringByAppendingPathComponent:name];
}

+ (NSArray *)readCacheNamed:(NSString *)name label:(NSString *)label {
    NSString *path = [self cachePathForName:name];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) {
        OCLogNet([NSString stringWithFormat:@"cache miss %@", label]);
        return nil;
    }
    id json = [OCUtil jsonObjectFromData:data];
    if (![json isKindOfClass:[NSDictionary class]] || ![json[@"data"] isKindOfClass:[NSArray class]]) {
        OCLogNet([NSString stringWithFormat:@"cache miss %@ (unreadable)", label]);
        return nil;
    }
    NSArray *items = json[@"data"];
    NSNumber *updatedAt = json[@"updatedAt"];
    long long ageMs = 0;
    if ([updatedAt isKindOfClass:[NSNumber class]]) {
        ageMs = (long long)llround(([[NSDate date] timeIntervalSince1970] * 1000.0) - updatedAt.doubleValue);
        if (ageMs < 0) ageMs = 0;
    }
    OCLogNet([NSString stringWithFormat:@"cache hit %@ ageMs=%lld count=%lu", label, ageMs, (unsigned long)items.count]);
    return items;
}

+ (void)writeCacheNamed:(NSString *)name label:(NSString *)label items:(NSArray *)items {
    if (!items) return;
    NSDictionary *payload = @{
        @"updatedAt": @((long long)llround([[NSDate date] timeIntervalSince1970] * 1000.0)),
        @"data": items,
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!data.length) return;
    NSString *path = [self cachePathForName:name];
    NSString *tmp = [path stringByAppendingString:@".tmp"];
    if ([data writeToFile:tmp atomically:NO]) {
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        [[NSFileManager defaultManager] moveItemAtPath:tmp toPath:path error:nil];
        OCLogNet([NSString stringWithFormat:@"cache write %@ count=%lu", label, (unsigned long)items.count]);
    }
}

+ (NSArray *)cachedSessions { return [self readCacheNamed:@"sessions.json" label:@"sessions"]; }
+ (NSArray *)cachedModels { return [self readCacheNamed:@"models.json" label:@"models"]; }
+ (void)cacheSessions:(NSArray *)sessions { [self writeCacheNamed:@"sessions.json" label:@"sessions" items:sessions]; }
+ (void)cacheModels:(NSArray *)models { [self writeCacheNamed:@"models.json" label:@"models" items:models]; }

+ (void)upsertCachedSession:(NSDictionary *)session {
    NSString *sessionID = session[@"id"];
    if (![sessionID isKindOfClass:[NSString class]] || !sessionID.length) return;
    NSMutableArray *items = [[self readCacheNamed:@"sessions.json" label:@"sessions"] mutableCopy] ?: [NSMutableArray array];
    NSUInteger found = NSNotFound;
    for (NSUInteger i = 0; i < items.count; i++) {
        id item = items[i];
        if ([item isKindOfClass:[NSDictionary class]] && [item[@"id"] isEqual:sessionID]) { found = i; break; }
    }
    if (found != NSNotFound) [items replaceObjectAtIndex:found withObject:session];
    else [items insertObject:session atIndex:0];
    [self cacheSessions:items];
}

+ (void)removeCachedSessionWithID:(NSString *)sessionID {
    if (!sessionID.length) return;
    NSMutableArray *items = [[self readCacheNamed:@"sessions.json" label:@"sessions"] mutableCopy];
    if (!items) return;
    NSMutableArray *kept = [NSMutableArray array];
    for (id item in items) {
        if ([item isKindOfClass:[NSDictionary class]] && [item[@"id"] isEqual:sessionID]) continue;
        [kept addObject:item];
    }
    [self cacheSessions:kept];
}

#pragma mark - Request execution

- (NSString *)coalesceKeyForRequest:(NSURLRequest *)req {
    return [NSString stringWithFormat:@"%@ %@ %@", req.HTTPMethod ?: @"GET", req.URL.absoluteString ?: @"", self.serverURL ?: @""];
}

- (void)runRequest:(NSMutableURLRequest *)req completion:(void (^)(id _Nullable json, NSError * _Nullable error))completion {
    [self runRequest:req statusCompletion:^(id _Nullable json, NSInteger status, NSError * _Nullable error) {
        (void)status;
        completion(json, error);
    }];
}

- (void)runRequest:(NSMutableURLRequest *)req statusCompletion:(void (^)(id _Nullable json, NSInteger status, NSError * _Nullable error))completion {
    [self runRequest:req tag:nil coalesce:NO interactive:YES statusCompletion:completion];
}

- (void)runRequest:(NSMutableURLRequest *)req tag:(nullable NSString *)tag coalesce:(BOOL)coalesce interactive:(BOOL)interactive
    statusCompletion:(void (^)(id _Nullable json, NSInteger status, NSError * _Nullable error))completion {
    BOOL canCoalesce = coalesce && [req.HTTPMethod isEqualToString:@"GET"];
    NSString *key = canCoalesce ? [self coalesceKeyForRequest:req] : nil;
    if (canCoalesce) {
        [OCClientStateLock() lock];
        OCInFlightRequest *existing = OCInFlightRequests()[key];
        if (existing) {
            [existing.completions addObject:[completion copy]];
            [OCClientStateLock() unlock];
            if (tag.length) OCLogNet([NSString stringWithFormat:@"%@ coalesced", tag]);
            return;
        }
        OCInFlightRequest *flight = [[OCInFlightRequest alloc] init];
        flight.completions = [NSMutableArray arrayWithObject:[completion copy]];
        flight.startedAt = [NSDate date];
        flight.tag = tag ?: @"";
        flight.interactive = interactive;
        OCInFlightRequests()[key] = flight;
        [OCClientStateLock() unlock];
    }
    NSDate *startedAt = [NSDate date];
    if (interactive) [OCServerClient noteInteractiveStarted];
    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        (void)weakSelf;
        NSInteger status = 0;
        id json = nil;
        NSError *resultError = error;
        if (!error) {
            NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
            status = http.statusCode;
            if (status < 200 || status >= 300) {
                // Surface the server's own error message when it sent
                // one (form validation, session busy, ...): "Server
                // returned HTTP 400" alone gives the user nothing to
                // act on.
                NSString *msg = nil;
                if (data.length) {
                    id parsed = [OCUtil jsonObjectFromData:data];
                    if ([parsed isKindOfClass:[NSDictionary class]] && [parsed[@"message"] isKindOfClass:[NSString class]])
                        msg = parsed[@"message"];
                }
                if (!msg.length) msg = [NSString stringWithFormat:@"Server returned HTTP %ld", (long)status];
                resultError = [NSError errorWithDomain:@"OCServerClient" code:status
                                             userInfo:@{NSLocalizedDescriptionKey: msg}];
            } else if (data.length) {
                json = [OCUtil jsonObjectFromData:data];
            }
        }
        if (tag.length) {
            OCLogNet([NSString stringWithFormat:@"%@ http=%ld ms=%lld", tag, (long)status, OCMillisecondsSince(startedAt)]);
        }
        if (interactive) [OCServerClient noteInteractiveFinished];
        NSMutableArray *completions = nil;
        if (canCoalesce) {
            [OCClientStateLock() lock];
            OCInFlightRequest *flight = OCInFlightRequests()[key];
            completions = flight.completions;
            [OCInFlightRequests() removeObjectForKey:key];
            [OCClientStateLock() unlock];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completions.count) {
                for (id block in completions) {
                    void (^cb)(id, NSInteger, NSError *) = block;
                    cb(json, status, resultError);
                }
            } else {
                completion(json, status, resultError);
            }
        });
    }];
    if (canCoalesce) {
        [OCClientStateLock() lock];
        OCInFlightRequest *flight = OCInFlightRequests()[key];
        if (flight) flight.task = task;
        [OCClientStateLock() unlock];
    }
    [task resume];
}

- (void)get:(NSString *)path completion:(void (^)(id _Nullable, NSError * _Nullable))completion {
    [self get:path tag:nil timeout:30 completion:completion];
}

- (void)get:(NSString *)path tag:(nullable NSString *)tag timeout:(NSTimeInterval)timeout completion:(void (^)(id _Nullable, NSError * _Nullable))completion {
    NSMutableURLRequest *req = [self requestForPath:path method:@"GET" body:nil];
    req.timeoutInterval = timeout;
    [self runRequest:req tag:tag coalesce:YES interactive:YES statusCompletion:^(id json, NSInteger status, NSError *error) {
        (void)status;
        completion(json, error);
    }];
}

- (void)post:(NSString *)path body:(nullable NSDictionary *)body completion:(void (^)(id _Nullable, NSError * _Nullable))completion {
    [self post:path body:body tag:nil timeout:30 statusCompletion:^(id json, NSInteger status, NSError *error) {
        (void)status;
        completion(json, error);
    }];
}

- (void)post:(NSString *)path body:(nullable NSDictionary *)body tag:(nullable NSString *)tag timeout:(NSTimeInterval)timeout
    statusCompletion:(void (^)(id _Nullable, NSInteger, NSError * _Nullable))completion {
    NSMutableURLRequest *req = [self requestForPath:path method:@"POST" body:body ?: @{}];
    req.timeoutInterval = timeout;
    [self runRequest:req tag:tag coalesce:NO interactive:YES statusCompletion:completion];
}

- (void)delete:(NSString *)path completion:(void (^)(id _Nullable, NSError * _Nullable))completion {
    NSMutableURLRequest *req = [self requestForPath:path method:@"DELETE" body:nil];
    [self runRequest:req completion:completion];
}

+ (NSArray *)dataArrayFromResponse:(nullable id)json {
    // The server wraps lists as {location, data: [...]}, but
    // accept a bare top-level array too: a shape the unwrap
    // does not know must not read as an empty list.
    if ([json isKindOfClass:[NSArray class]]) return json;
    if ([json isKindOfClass:[NSDictionary class]]) {
        id data = json[@"data"];
        if ([data isKindOfClass:[NSArray class]]) return data;
    }
    return @[];
}

#pragma mark - Health, sessions, messages

- (void)healthCheckWithCompletion:(void (^)(BOOL, NSDictionary * _Nullable, NSError * _Nullable))completion {
    // A 5 s timeout, not the shared 30 s: the health probe is
    // a poll (the 5 s timer retries), and a healthy server
    // answers /api/info in under a second. A probe fired
    // before the server is ready hangs the full timeout
    // through the vsock bridge instead of failing fast
    // (77b9a2f: first probe hung 30 s, healthy at 41 s),
    // so 5 s bounds that to one tick. Other calls keep 30 s.
    NSMutableURLRequest *req = [self requestForPath:@"/api/info" method:@"GET" body:nil];
    req.timeoutInterval = 5;
    // Background: the 5 s probe must not count as user activity,
    // or diagnostics deferral would never clear.
    [self runRequest:req tag:nil coalesce:NO interactive:NO statusCompletion:^(id json, NSInteger status, NSError *error) {
        (void)status;
        if (error) { completion(NO, nil, error); return; }
        completion(YES, [json isKindOfClass:[NSDictionary class]] ? json : @{}, nil);
    }];
}

- (void)listSessionsWithCompletion:(void (^)(NSArray * _Nullable, NSError * _Nullable))completion {
    [self get:@"/api/session" tag:@"session-list" timeout:60 completion:^(id json, NSError *error) {
        NSArray *items = error ? nil : [OCServerClient dataArrayFromResponse:json];
        if (!error && items) [OCServerClient cacheSessions:items];
        completion(items, error);
    }];
}

- (void)createSessionWithTitle:(nullable NSString *)title agent:(nullable NSString *)agent
                    completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion {
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    if (title.length) body[@"title"] = title;
    if (agent.length) body[@"agent"] = agent;
    [self post:@"/api/session" body:body tag:@"session-create" timeout:60 statusCompletion:^(id json, NSInteger status, NSError *error) {
        (void)status;
        NSDictionary *session = nil;
        if ([json isKindOfClass:[NSDictionary class]] && [json[@"data"] isKindOfClass:[NSDictionary class]]) session = json[@"data"];
        if (!error && session) [OCServerClient upsertCachedSession:session];
        completion(session, error);
    }];
}

- (void)fetchSession:(NSString *)sessionID completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@", sessionID];
    [self get:path completion:^(id json, NSError *error) {
        NSDictionary *session = nil;
        if ([json isKindOfClass:[NSDictionary class]] && [json[@"data"] isKindOfClass:[NSDictionary class]]) session = json[@"data"];
        completion(session, error);
    }];
}

- (void)deleteSession:(NSString *)sessionID completion:(void (^)(NSError * _Nullable))completion {
    [self deleteSession:sessionID attempt:1 statusCompletion:^(NSInteger status, NSError *error) {
        (void)status;
        completion(error);
    }];
}

- (void)deleteSession:(NSString *)sessionID attempt:(NSUInteger)attempt
     statusCompletion:(void (^)(NSInteger status, NSError * _Nullable error))completion {
    // DELETE /api/session/:sessionID is the pinned 2.3.0 delete
    // route (session.remove, NoContent on success). A 404 means
    // an earlier timed-out attempt already landed; Threads
    // treats it as done.
    NSString *path = [NSString stringWithFormat:@"/api/session/%@", sessionID];
    NSMutableURLRequest *req = [self requestForPath:path method:@"DELETE" body:nil];
    req.timeoutInterval = 60;
    NSString *tag = [NSString stringWithFormat:@"session-delete attempt=%lu", (unsigned long)attempt];
    [self runRequest:req tag:tag coalesce:NO interactive:YES statusCompletion:^(id json, NSInteger status, NSError *error) {
        (void)json;
        if (!error || status == 404) [OCServerClient removeCachedSessionWithID:sessionID];
        completion(status, error);
    }];
}

- (void)forkSession:(NSString *)sessionID completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/fork", sessionID];
    [self post:path body:@{} completion:^(id json, NSError *error) {
        NSDictionary *session = nil;
        if ([json isKindOfClass:[NSDictionary class]] && [json[@"data"] isKindOfClass:[NSDictionary class]]) session = json[@"data"];
        completion(session, error);
    }];
}

- (void)fetchMessagesForSession:(NSString *)sessionID completion:(void (^)(NSArray * _Nullable, NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/message", sessionID];
    [self get:path completion:^(id json, NSError *error) {
        completion(error ? nil : [OCServerClient dataArrayFromResponse:json], error);
    }];
}

- (void)sendPrompt:(NSString *)text toSession:(NSString *)sessionID
        completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion {
    [self sendPrompt:text files:nil toSession:sessionID completion:completion];
}

// The prompt body accepts {text, files: [{uri, name}]} (verified
// against pinned OpenCode 2.3.0): attached files ride along with
// the message. Phone-local files are uploaded to the guest first
// and referenced as file:// URIs; guest project files need no
// upload, their guest path is the URI.
- (void)sendPrompt:(NSString *)text files:(nullable NSArray<NSDictionary *> *)files toSession:(NSString *)sessionID
        completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion {
    [self sendPrompt:text files:files toSession:sessionID statusCompletion:^(NSDictionary * _Nullable message, NSInteger status, NSError * _Nullable error) {
        (void)status;
        completion(message, error);
    }];
}

- (void)sendPrompt:(NSString *)text files:(nullable NSArray<NSDictionary *> *)files toSession:(NSString *)sessionID
    statusCompletion:(void (^)(NSDictionary * _Nullable, NSInteger, NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/prompt", sessionID];
    NSMutableDictionary *body = [NSMutableDictionary dictionaryWithDictionary:@{@"text": text ?: @""}];
    if (files.count) body[@"files"] = files;
    NSMutableURLRequest *req = [self requestForPath:path method:@"POST" body:body];
    // 2.3.0 prompt admits the input durably and schedules the
    // agent loop; it does not wait for the turn. Admission can
    // still be slow while the server is busy, so allow 90 s and
    // let the chat reconcile a transport timeout from session
    // status/messages instead of calling the turn failed.
    req.timeoutInterval = 90;
    [self runRequest:req tag:@"prompt-post" coalesce:NO interactive:YES statusCompletion:^(id json, NSInteger status, NSError *error) {
        NSDictionary *message = nil;
        if ([json isKindOfClass:[NSDictionary class]] && [json[@"data"] isKindOfClass:[NSDictionary class]]) message = json[@"data"];
        completion(message, status, error);
    }];
}

- (void)interruptSession:(NSString *)sessionID completion:(void (^)(NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/interrupt", sessionID];
    [self post:path body:@{} completion:^(id json, NSError *error) { (void)json; completion(error); }];
}

#pragma mark - Models, providers, context, diff

- (void)listModelsWithCompletion:(void (^)(NSArray * _Nullable, NSError * _Nullable))completion {
    [self get:@"/api/model" tag:@"model-list" timeout:60 completion:^(id json, NSError *error) {
        NSArray *items = error ? nil : [OCServerClient dataArrayFromResponse:json];
        if (!error && items) [OCServerClient cacheModels:items];
        completion(items, error);
    }];
}

- (void)listProvidersWithCompletion:(void (^)(NSArray * _Nullable, NSError * _Nullable))completion {
    [self get:@"/api/provider" completion:^(id json, NSError *error) {
        completion(error ? nil : [OCServerClient dataArrayFromResponse:json], error);
    }];
}

- (void)setModel:(NSString *)modelID providerID:(NSString *)providerID forSession:(NSString *)sessionID
      completion:(void (^)(NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/model", sessionID];
    NSDictionary *body = @{@"model": @{@"id": modelID, @"providerID": providerID}};
    [self post:path body:body completion:^(id json, NSError *error) { (void)json; completion(error); }];
}

- (void)fetchContextForSession:(NSString *)sessionID completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/context", sessionID];
    [self get:path completion:^(id json, NSError *error) {
        NSDictionary *ctx = nil;
        if ([json isKindOfClass:[NSDictionary class]] && [json[@"data"] isKindOfClass:[NSDictionary class]]) ctx = json[@"data"];
        completion(ctx, error);
    }];
}

- (void)fetchDiffForSession:(NSString *)sessionID completion:(void (^)(NSArray * _Nullable, NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/diff", sessionID];
    [self get:path completion:^(id json, NSError *error) {
        completion(error ? nil : [OCServerClient dataArrayFromResponse:json], error);
    }];
}

- (void)revertSession:(NSString *)sessionID completion:(void (^)(NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/revert", sessionID];
    [self post:path body:@{} completion:^(id json, NSError *error) { (void)json; completion(error); }];
}

- (void)unrevertSession:(NSString *)sessionID completion:(void (^)(NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/unrevert", sessionID];
    [self post:path body:@{} completion:^(id json, NSError *error) { (void)json; completion(error); }];
}

// Todos: GET /api/session/:id/todo returns [{content, status,
// priority}]. Status is pending | in_progress | completed |
// cancelled.
- (void)fetchTodosForSession:(NSString *)sessionID completion:(void (^)(NSArray * _Nullable, NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/todo", sessionID];
    [self get:path completion:^(id json, NSError *error) {
        completion(error ? nil : [OCServerClient dataArrayFromResponse:json], error);
    }];
}

- (void)fetchPermissionsForSession:(NSString *)sessionID completion:(void (^)(NSArray * _Nullable, NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/permission", sessionID];
    [self get:path completion:^(id json, NSError *error) {
        completion(error ? nil : [OCServerClient dataArrayFromResponse:json], error);
    }];
}

- (void)replyPermission:(NSString *)requestID sessionID:(NSString *)sessionID decision:(NSString *)decision
             completion:(void (^)(NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/permission/%@/reply", sessionID, requestID];
    [self post:path body:@{@"decision": decision} completion:^(id json, NSError *error) { (void)json; completion(error); }];
}

#pragma mark - Forms (the question tool)

- (void)fetchFormsForSession:(NSString *)sessionID completion:(void (^)(NSArray * _Nullable, NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/form", sessionID];
    [self get:path completion:^(id json, NSError *error) {
        completion(error ? nil : [OCServerClient dataArrayFromResponse:json], error);
    }];
}

- (void)replyForm:(NSString *)formID sessionID:(NSString *)sessionID answer:(NSDictionary *)answer
       completion:(void (^)(NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/form/%@/reply", sessionID, formID];
    [self post:path body:@{@"answer": answer ?: @{}} completion:^(id json, NSError *error) { (void)json; completion(error); }];
}

- (void)cancelForm:(NSString *)formID sessionID:(NSString *)sessionID
        completion:(void (^)(NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/form/%@", sessionID, formID];
    [self delete:path completion:^(id json, NSError *error) { (void)json; completion(error); }];
}

#pragma mark - Files, shell

- (void)listFilesAtPath:(NSString *)path completion:(void (^)(NSArray * _Nullable, NSError * _Nullable))completion {
    NSString *encoded = [path stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    [self get:[NSString stringWithFormat:@"/api/fs/list?path=%@", encoded ?: @"/"] completion:^(id json, NSError *error) {
        completion(error ? nil : [OCServerClient dataArrayFromResponse:json], error);
    }];
}

- (void)readFileAtPath:(NSString *)path completion:(void (^)(NSString * _Nullable, NSError * _Nullable))completion {
    [self readFileAtPath:path background:NO completion:completion];
}

- (void)readFileAtPath:(NSString *)path background:(BOOL)background completion:(void (^)(NSString * _Nullable, NSError * _Nullable))completion {
    NSString *encoded = [path stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]];
    NSString *urlPath = [NSString stringWithFormat:@"/api/fs/read/%@", encoded ?: @""];
    NSURL *url = [NSURL URLWithString:[self.serverURL stringByAppendingString:urlPath]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = background ? 20 : 30;
    NSString *auth = [self authHeader];
    if (auth.length) [req setValue:auth forHTTPHeaderField:@"Authorization"];
    if (!background) [OCServerClient noteInteractiveStarted];
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        (void)response;
        if (!background) [OCServerClient noteInteractiveFinished];
        NSString *text = nil;
        if (!error && data.length) text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (!text && data.length) {
            id json = [OCUtil jsonObjectFromData:data];
            if ([json isKindOfClass:[NSDictionary class]] && [json[@"data"] isKindOfClass:[NSString class]]) text = json[@"data"];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(text, error); });
    }];
    [task resume];
}

- (void)writeFileAtPath:(NSString *)path content:(NSData *)content completion:(void (^)(NSString * _Nullable, NSError * _Nullable))completion {
    // POST /api/experimental/fs/write — the server writes the raw
    // request body to the path (absolute, or relative to the
    // location; unlike read it is not confined to it) and returns
    // the resolved absolute path in data.path. The desktop app
    // uploads attachments through this endpoint, and the 2.3.0
    // server in the guest has it (verified in the pinned source
    // and the shipped binary). The engine uses it to deliver the
    // CLI bootstrap script as a file instead of typing it
    // into the console (see OCEngine deliverCliBootstrap).
    NSString *encoded = [path stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    NSString *urlPath = [NSString stringWithFormat:@"/api/experimental/fs/write?path=%@", encoded ?: @""];
    NSURL *url = [NSURL URLWithString:[self.serverURL stringByAppendingString:urlPath]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 60;
    NSString *auth = [self authHeader];
    if (auth.length) [req setValue:auth forHTTPHeaderField:@"Authorization"];
    [req setValue:@"application/octet-stream" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = content;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        NSString *resolved = nil;
        NSError *resultError = error;
        if (!resultError) {
            NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
            if (http.statusCode < 200 || http.statusCode >= 300) {
                NSString *msg = [NSString stringWithFormat:@"Server returned HTTP %ld", (long)http.statusCode];
                resultError = [NSError errorWithDomain:@"OCServerClient" code:http.statusCode
                                              userInfo:@{NSLocalizedDescriptionKey: msg}];
            } else {
                if (data.length) {
                    id json = [OCUtil jsonObjectFromData:data];
                    if ([json isKindOfClass:[NSDictionary class]] && [json[@"data"] isKindOfClass:[NSDictionary class]]) {
                        id p = json[@"data"][@"path"];
                        if ([p isKindOfClass:[NSString class]]) resolved = p;
                    }
                }
                if (!resolved.length) resolved = path;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(resolved, resultError); });
    }];
    [task resume];
}

- (void)runShellCommand:(NSString *)command inSession:(NSString *)sessionID
             completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/session/%@/shell", sessionID];
    [self post:path body:@{@"command": command} completion:^(id json, NSError *error) {
        NSDictionary *shell = nil;
        if ([json isKindOfClass:[NSDictionary class]] && [json[@"data"] isKindOfClass:[NSDictionary class]]) shell = json[@"data"];
        completion(shell, error);
    }];
}

- (void)shellOutput:(NSString *)shellID completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion {
    NSString *path = [NSString stringWithFormat:@"/api/shell/%@/output", shellID];
    [self get:path completion:^(id json, NSError *error) {
        NSDictionary *out = nil;
        if ([json isKindOfClass:[NSDictionary class]] && [json[@"data"] isKindOfClass:[NSDictionary class]]) out = json[@"data"];
        completion(out, error);
    }];
}

#pragma mark - SSE event stream

- (BOOL)eventStreamRunning { return self.eventTask != nil; }

- (void)startEventStream {
    if (self.eventTask) return;
    self.eventStreamWanted = YES;
    NSURL *url = [NSURL URLWithString:[self.serverURL stringByAppendingString:@"/api/event"]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 0; // long-lived stream
    NSString *auth = [self authHeader];
    if (auth.length) [req setValue:auth forHTTPHeaderField:@"Authorization"];
    [req setValue:@"text/event-stream" forHTTPHeaderField:@"Accept"];
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration defaultSessionConfiguration];
    config.timeoutIntervalForRequest = 0;
    config.timeoutIntervalForResource = 0;
    self.eventSession = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:nil];
    self.eventTask = [self.eventSession dataTaskWithRequest:req];
    [self.eventBuffer setLength:0];
    [self.eventTask resume];
}

- (void)stopEventStream {
    self.eventStreamWanted = NO;
    [self.eventTask cancel];
    self.eventTask = nil;
    [self.eventSession invalidateAndCancel];
    self.eventSession = nil;
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    [self.eventBuffer appendData:data];
    // Parse complete `data: {...}\n\n` frames. Accept the
    // CRLF form too: a stream framed with \r\n\r\n would
    // otherwise never split, and every event would be lost.
    while (YES) {
        NSRange full = NSMakeRange(0, self.eventBuffer.length);
        NSRange lfRange = [self.eventBuffer rangeOfData:[@"\n\n" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:full];
        NSRange crlfRange = [self.eventBuffer rangeOfData:[@"\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:full];
        NSRange range = lfRange;
        if (crlfRange.location != NSNotFound && (range.location == NSNotFound || crlfRange.location < range.location))
            range = crlfRange;
        if (range.location == NSNotFound) break;
        NSData *frame = [self.eventBuffer subdataWithRange:NSMakeRange(0, range.location)];
        [self.eventBuffer replaceBytesInRange:NSMakeRange(0, range.location + range.length) withBytes:NULL length:0];
        NSString *text = [[NSString alloc] initWithData:frame encoding:NSUTF8StringEncoding];
        if (!text.length) continue;
        NSMutableString *payload = [NSMutableString string];
        for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
            if ([line hasPrefix:@"data:"]) [payload appendString:[line substringFromIndex:5]];
            else if ([line hasPrefix:@":"]) { /* comment / heartbeat, ignore */ }
        }
        NSString *trimmed = [payload stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!trimmed.length) continue;
        id json = [OCUtil jsonObjectFromString:trimmed];
        if ([json isKindOfClass:[NSDictionary class]]) {
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf.eventDelegate serverClientDidReceiveEvent:json];
            });
        }
    }
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(nullable NSError *)error {
    BOOL wasTask = (task == self.eventTask);
    self.eventTask = nil;
    if (!wasTask) return;
    if (!self.eventStreamWanted) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSError *e = error ?: [NSError errorWithDomain:@"OCServerClient" code:-1
                                              userInfo:@{NSLocalizedDescriptionKey: @"Event stream closed"}];
        [strongSelf.eventDelegate serverClientEventStreamDidFail:e];
        // Auto-reconnect after a short pause while the user still wants the stream.
        if (strongSelf.eventStreamWanted) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (strongSelf.eventStreamWanted && !strongSelf.eventTask) [strongSelf startEventStream];
            });
        }
    });
}

@end
