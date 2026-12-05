// OCServerClient - talks to the real OpenCode server over HTTP + SSE.
// Server: opencode serve on 127.0.0.1:4096 (the in-app engine).
// Auth: HTTP Basic, user "opencode", password from the Keychain, on every call.
// API verified against opencode 2.3.0 (pinned source a6b15d33).
// SSE: GET /api/event, events arrive as `data: {json}\n\n`, envelope
// {id, type, data}. The client parses each event and forwards it to its
// delegate; it never assumes a fixed set of event types.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@protocol OCServerEventDelegate <NSObject>
- (void)serverClientDidReceiveEvent:(NSDictionary *)event;
- (void)serverClientEventStreamDidFail:(NSError *)error;
@end

@interface OCServerClient : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, weak, nullable) id<OCServerEventDelegate> eventDelegate;
@property (nonatomic, readonly) BOOL eventStreamRunning;
- (instancetype)initWithServerURL:(NSString *)serverURL password:(nullable NSString *)password;

// Disk cache for the two lists the user opens constantly. The
// cache is written on every successful list fetch and read
// synchronously by Threads and the Model picker so first paint
// never waits on the guest server. Reads log cache hit/miss.
+ (nullable NSArray *)cachedSessions;
+ (nullable NSArray *)cachedModels;
+ (void)cacheSessions:(NSArray *)sessions;
+ (void)cacheModels:(NSArray *)models;
+ (void)upsertCachedSession:(NSDictionary *)session;
+ (void)removeCachedSessionWithID:(NSString *)sessionID;

// Request discipline shared across client instances: duplicate
// GETs coalesce, interactive activity is tracked so guest
// diagnostics can defer, and the chat marks a running turn.
+ (BOOL)hasInteractiveRequestInFlight;
+ (NSTimeInterval)secondsSinceInteractiveRequest;
+ (void)setTurnActive:(BOOL)active;
+ (BOOL)diagnosticsShouldDefer;

- (void)healthCheckWithCompletion:(void (^)(BOOL ok, NSDictionary * _Nullable info, NSError * _Nullable error))completion;
- (void)listSessionsWithCompletion:(void (^)(NSArray * _Nullable sessions, NSError * _Nullable error))completion;
- (void)createSessionWithTitle:(nullable NSString *)title agent:(nullable NSString *)agent
                    completion:(void (^)(NSDictionary * _Nullable session, NSError * _Nullable error))completion;
- (void)deleteSession:(NSString *)sessionID completion:(void (^)(NSError * _Nullable error))completion;
// Delete with the HTTP status (0 on transport failure) and the
// retry attempt number, so Threads can treat a 404 as done and
// log each attempt with its duration.
- (void)deleteSession:(NSString *)sessionID attempt:(NSUInteger)attempt
     statusCompletion:(void (^)(NSInteger status, NSError * _Nullable error))completion;
- (void)fetchSession:(NSString *)sessionID completion:(void (^)(NSDictionary * _Nullable session, NSError * _Nullable error))completion;
- (void)forkSession:(NSString *)sessionID completion:(void (^)(NSDictionary * _Nullable session, NSError * _Nullable error))completion;
- (void)fetchMessagesForSession:(NSString *)sessionID
                     completion:(void (^)(NSArray * _Nullable messages, NSError * _Nullable error))completion;
- (void)sendPrompt:(NSString *)text toSession:(NSString *)sessionID
        completion:(void (^)(NSDictionary * _Nullable message, NSError * _Nullable error))completion;
- (void)sendPrompt:(NSString *)text files:(nullable NSArray<NSDictionary *> *)files toSession:(NSString *)sessionID
        completion:(void (^)(NSDictionary * _Nullable message, NSError * _Nullable error))completion;
// Same prompt call, but the completion also gets the HTTP
// status (0 when the request never reached the server), so
// the chat can log exactly what the server answered.
- (void)sendPrompt:(NSString *)text files:(nullable NSArray<NSDictionary *> *)files toSession:(NSString *)sessionID
    statusCompletion:(void (^)(NSDictionary * _Nullable message, NSInteger status, NSError * _Nullable error))completion;
- (void)interruptSession:(NSString *)sessionID completion:(void (^)(NSError * _Nullable error))completion;
- (void)listModelsWithCompletion:(void (^)(NSArray * _Nullable models, NSError * _Nullable error))completion;
- (void)listProvidersWithCompletion:(void (^)(NSArray * _Nullable providers, NSError * _Nullable error))completion;
- (void)setModel:(NSString *)modelID providerID:(NSString *)providerID forSession:(NSString *)sessionID
      completion:(void (^)(NSError * _Nullable error))completion;
- (void)fetchContextForSession:(NSString *)sessionID
                    completion:(void (^)(NSDictionary * _Nullable context, NSError * _Nullable error))completion;
- (void)fetchDiffForSession:(NSString *)sessionID
                 completion:(void (^)(NSArray * _Nullable diff, NSError * _Nullable error))completion;
- (void)revertSession:(NSString *)sessionID completion:(void (^)(NSError * _Nullable error))completion;
- (void)unrevertSession:(NSString *)sessionID completion:(void (^)(NSError * _Nullable error))completion;
- (void)fetchTodosForSession:(NSString *)sessionID
                  completion:(void (^)(NSArray * _Nullable todos, NSError * _Nullable error))completion;
- (void)fetchPermissionsForSession:(NSString *)sessionID
                        completion:(void (^)(NSArray * _Nullable requests, NSError * _Nullable error))completion;
- (void)replyPermission:(NSString *)requestID sessionID:(NSString *)sessionID
               decision:(NSString *)decision // "once", "always" or "reject"
             completion:(void (^)(NSError * _Nullable error))completion;
// Forms are how the question tool asks the user something: the
// agent blocks until a pending form is answered or cancelled.
// A form is {id, sessionID, title, fields:[{key, type, title,
// description, options, ...}]}; the reply body is
// {answer: {<field key>: value}}.
- (void)fetchFormsForSession:(NSString *)sessionID
                  completion:(void (^)(NSArray * _Nullable forms, NSError * _Nullable error))completion;
- (void)replyForm:(NSString *)formID sessionID:(NSString *)sessionID answer:(NSDictionary *)answer
       completion:(void (^)(NSError * _Nullable error))completion;
- (void)cancelForm:(NSString *)formID sessionID:(NSString *)sessionID
        completion:(void (^)(NSError * _Nullable error))completion;
- (void)listFilesAtPath:(NSString *)path
             completion:(void (^)(NSArray * _Nullable entries, NSError * _Nullable error))completion;
- (void)readFileAtPath:(NSString *)path
            completion:(void (^)(NSString * _Nullable content, NSError * _Nullable error))completion;
// Background variant for guest diagnostics: does not count as
// interactive activity, so diagnostics never defer themselves.
- (void)readFileAtPath:(NSString *)path background:(BOOL)background
            completion:(void (^)(NSString * _Nullable content, NSError * _Nullable error))completion;
- (void)writeFileAtPath:(NSString *)path content:(NSData *)content
             completion:(void (^)(NSString * _Nullable resolvedPath, NSError * _Nullable error))completion;
- (void)runShellCommand:(NSString *)command inSession:(NSString *)sessionID
             completion:(void (^)(NSDictionary * _Nullable shell, NSError * _Nullable error))completion;
- (void)shellOutput:(NSString *)shellID
         completion:(void (^)(NSDictionary * _Nullable output, NSError * _Nullable error))completion;

- (void)startEventStream;
- (void)stopEventStream;
@end

NS_ASSUME_NONNULL_END
