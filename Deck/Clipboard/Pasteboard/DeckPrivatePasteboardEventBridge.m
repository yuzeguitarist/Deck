// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Runtime bridge for pboard's private invalidation push path. The bridge only
// exposes "pasteboard changed" triggers; Deck still reads real content through
// NSPasteboard, keeping the private API surface narrow and fallback trivial.

#import "DeckPrivatePasteboardEventBridge.h"

#import <dlfcn.h>
#import <objc/message.h>
#import <stdint.h>
#import <xpc/xpc.h>

#if defined(DEBUG) && DEBUG
static BOOL DeckPBTraceEnabled(void) {
    static BOOL enabled = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        const char *flag = getenv("DECK_PASTEBOARD_EVENT_TRACE");
        enabled = (flag != NULL && flag[0] == '1' && flag[1] == '\0');
    });
    return enabled;
}
#define DeckPBDebugLog(...) do { if (DeckPBTraceEnabled()) { NSLog(__VA_ARGS__); } } while (0)
#else
#define DeckPBDebugLog(...) ((void)0)
#endif

static NSString * const DeckPBErrorDomain = @"Deck.PrivatePasteboardEventBridge";

typedef xpc_object_t (*DeckCFXPCCreateXPCObjectFromCFObjectFunction)(CFTypeRef object);
typedef CFTypeRef (*DeckCFXPCCreateCFObjectFromXPCObjectFunction)(xpc_object_t object);

static const char *DeckPboardXPCServiceName = "com.apple.pasteboard.1";
static const char *DeckPboardMessageKey = "com.apple.pboard.message";
static const char *DeckPboardNameKey = "com.apple.pboard.pboardName";
static const char *DeckPboardUUIDKey = "com.apple.pboard.uuid";
static const char *DeckPboardGenerationKey = "com.apple.pboard.generation";
static const char *DeckPboardChangeKey = "com.apple.pboard.change";
static const char *DeckPboardIncludeAvailableDataKey = "com.apple.pboard.includeAvailableData";
static NSString * const DeckPboardGeneralName = @"Apple CFPasteboard general";
static NSString * const DeckPboardProtocolErrorCodeUserInfoKey = @"pboardProtocolErrorCode";

static BOOL DeckPBMsgSendBool(id object, SEL selector) {
    if (!object || !selector) { return NO; }
    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (signature.numberOfArguments != 2 || strcmp(signature.methodReturnType, @encode(BOOL)) != 0) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
}

static NSError *DeckPBMakeError(NSInteger code, NSString *reason, NSDictionary *extra) {
    NSMutableDictionary *userInfo = [NSMutableDictionary dictionaryWithObject:reason ?: @"Unknown private pasteboard bridge error"
                                                                       forKey:NSLocalizedDescriptionKey];
    if (extra) {
        [userInfo addEntriesFromDictionary:extra];
    }
    return [NSError errorWithDomain:DeckPBErrorDomain code:code userInfo:userInfo];
}

static BOOL DeckPBErrorMatchesPboardProtocolCode(NSError *error, int64_t protocolCode) {
    if (!error) { return NO; }
    NSNumber *value = error.userInfo[DeckPboardProtocolErrorCodeUserInfoKey];
    if ([value respondsToSelector:@selector(longLongValue)] &&
        value.longLongValue == protocolCode) {
        return YES;
    }
    NSString *description = error.localizedDescription ?: @"";
    return [description containsString:[NSString stringWithFormat:@": %lld", (long long)protocolCode]];
}

static NSString *DeckPBXPCDescription(xpc_object_t object) {
    if (!object) { return nil; }
    char *description = xpc_copy_description(object);
    if (!description) { return nil; }
    NSString *string = [NSString stringWithUTF8String:description] ?: @"<non-utf8-xpc-description>";
    free(description);
    static const NSUInteger maxLength = 600;
    if (string.length <= maxLength) { return string; }
    return [[string substringToIndex:maxLength] stringByAppendingString:@"…"];
}

static DeckCFXPCCreateXPCObjectFromCFObjectFunction DeckPBCreateXPCObjectFromCFObjectFunction(void) {
    static DeckCFXPCCreateXPCObjectFromCFObjectFunction function = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        function = (DeckCFXPCCreateXPCObjectFromCFObjectFunction)dlsym(RTLD_DEFAULT, "_CFXPCCreateXPCObjectFromCFObject");
    });
    return function;
}

static DeckCFXPCCreateCFObjectFromXPCObjectFunction DeckPBCreateCFObjectFromXPCObjectFunction(void) {
    static DeckCFXPCCreateCFObjectFromXPCObjectFunction function = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        function = (DeckCFXPCCreateCFObjectFromXPCObjectFunction)dlsym(RTLD_DEFAULT, "_CFXPCCreateCFObjectFromXPCObject");
    });
    return function;
}

static xpc_object_t DeckPBCreateXPCStringObject(NSString *string) {
    DeckCFXPCCreateXPCObjectFromCFObjectFunction function = DeckPBCreateXPCObjectFromCFObjectFunction();
    if (function) {
        xpc_object_t value = function((__bridge CFStringRef)string);
        if (value) { return value; }
    }
    return xpc_string_create(string.UTF8String);
}

static NSString *DeckPBStringFromXPCObject(xpc_object_t object) {
    if (!object) { return nil; }
    xpc_type_t type = xpc_get_type(object);
    if (type == XPC_TYPE_STRING) {
        const char *value = xpc_string_get_string_ptr(object);
        return value ? [NSString stringWithUTF8String:value] : nil;
    }

    DeckCFXPCCreateCFObjectFromXPCObjectFunction function = DeckPBCreateCFObjectFromXPCObjectFunction();
    if (function) {
        CFTypeRef cfValue = function(object);
        if (cfValue) {
            id value = CFBridgingRelease(cfValue);
            if ([value isKindOfClass:NSString.class]) { return value; }
            if ([value respondsToSelector:@selector(description)]) { return [value description]; }
        }
    }

    return DeckPBXPCDescription(object);
}

static NSString *DeckPBMessageFromXPCDictionary(xpc_object_t dictionary) {
    if (!dictionary || xpc_get_type(dictionary) != XPC_TYPE_DICTIONARY) { return nil; }
    const char *message = xpc_dictionary_get_string(dictionary, DeckPboardMessageKey);
    if (message) { return [NSString stringWithUTF8String:message]; }
    return DeckPBStringFromXPCObject(xpc_dictionary_get_value(dictionary, DeckPboardMessageKey));
}

static BOOL DeckPBPboardMessageIsInvalidation(NSString *message) {
    return [message isEqualToString:@"com.apple.pboard.invalidate-entries"] ||
        [message isEqualToString:@"com.apple.pboard.invalidate-cache"] ||
        [message isEqualToString:@"com.apple.pboard.flush-entries"];
}

@interface DeckPrivatePasteboardEvent ()

@property (nonatomic) DeckPrivatePasteboardEventSource source;
@property (nonatomic, copy) NSString *transportName;
@property (nonatomic, copy, nullable) NSString *pasteboardName;
@property (nonatomic, copy) NSString *messageName;
@property (nonatomic, copy, nullable) NSString *rawEventClassName;
@property (nonatomic, copy, nullable) NSString *eventBodyClassName;
@property (nonatomic, copy, nullable) NSString *rawEventDescription;
@property (nonatomic) NSTimeInterval receivedAtUptime;

- (instancetype)initWithSource:(DeckPrivatePasteboardEventSource)source
                 transportName:(NSString *)transportName
                pasteboardName:(NSString * _Nullable)pasteboardName
                   messageName:(NSString *)messageName
              rawEventClassName:(NSString * _Nullable)rawEventClassName
             eventBodyClassName:(NSString * _Nullable)eventBodyClassName
            rawEventDescription:(NSString * _Nullable)rawEventDescription;

@end

@implementation DeckPrivatePasteboardEvent

- (instancetype)initWithSource:(DeckPrivatePasteboardEventSource)source
                 transportName:(NSString *)transportName
                pasteboardName:(NSString *)pasteboardName
                   messageName:(NSString *)messageName
              rawEventClassName:(NSString *)rawEventClassName
             eventBodyClassName:(NSString *)eventBodyClassName
            rawEventDescription:(NSString *)rawEventDescription {
    self = [super init];
    if (self) {
        _source = source;
        _transportName = [transportName copy];
        _pasteboardName = [pasteboardName copy];
        _messageName = [messageName copy];
        _rawEventClassName = [rawEventClassName copy];
        _eventBodyClassName = [eventBodyClassName copy];
        _rawEventDescription = [rawEventDescription copy];
        _receivedAtUptime = NSProcessInfo.processInfo.systemUptime;
    }
    return self;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<%@:%p transport=%@ message=%@ pasteboard=%@>",
            NSStringFromClass(self.class),
            self,
            self.transportName,
            self.messageName,
            self.pasteboardName ?: @"<nil>"];
}

@end

@interface DeckPrivatePasteboardEventBridge ()

@property (nonatomic) dispatch_queue_t callbackQueue;
@property (nonatomic, copy, nullable) NSString *targetPasteboardName;
@property (nonatomic, copy) NSString *pboardWireName;
@property (nonatomic, strong, nullable) xpc_object_t pboardWireNameXPC;
@property (nonatomic) BOOL running;
@property (nonatomic, copy) NSString *activeTransportName;

@property (nonatomic) dispatch_queue_t pboardQueue;
@property (nonatomic, strong) xpc_connection_t pboardConnection;
@property (nonatomic, strong) xpc_object_t pboardUUID;
@property (nonatomic) uint64_t pboardGeneration;
@property (nonatomic) uint64_t pboardChange;
@property (nonatomic) BOOL pboardTransportRunning;
@property (nonatomic) BOOL pboardResubscribeInFlight;
@property (nonatomic) uint64_t pboardLastResubscribedGeneration;
@property (nonatomic) uint64_t pboardPendingResubscribeGeneration;
@property (nonatomic, copy) void (^pboardEventBlock)(xpc_object_t event);

- (void)resubscribePboardInvalidationOnQueueWithReason:(NSString *)reason;
- (void)resubscribePboardInvalidationOnQueueWithReason:(NSString *)reason force:(BOOL)force;
- (void)updatePboardStateFromReply:(xpc_object_t)reply context:(NSString *)context;
- (xpc_object_t)sendPboardRefreshCacheWithChange:(uint64_t)change
                                          reason:(NSString *)reason
                                           error:(NSError **)error;

@end

@implementation DeckPrivatePasteboardEventBridge

- (instancetype)initWithCallbackQueue:(dispatch_queue_t)callbackQueue {
    return [self initWithCallbackQueue:callbackQueue pasteboardName:nil];
}

- (instancetype)initWithCallbackQueue:(dispatch_queue_t)callbackQueue
                       pasteboardName:(NSString *)pasteboardName {
    self = [super init];
    if (self) {
        _callbackQueue = callbackQueue ?: dispatch_get_main_queue();
        _targetPasteboardName = [pasteboardName copy];
        if (!pasteboardName ||
            pasteboardName.length == 0 ||
            [pasteboardName isEqualToString:NSPasteboardNameGeneral] ||
            [pasteboardName isEqualToString:@"NSGeneralPboard"]) {
            _pboardWireName = DeckPboardGeneralName;
        } else {
            _pboardWireName = [pasteboardName copy];
        }
        _pboardWireNameXPC = DeckPBCreateXPCStringObject(_pboardWireName);
        _activeTransportName = @"disabled";
    }
    return self;
}

- (BOOL)startWithError:(NSError **)error {
    if (self.running) { return YES; }

    NSError *pboardError = nil;
    BOOL pboardOK = NO;

    @try {
        pboardOK = [self startPboardXPCTransportWithError:&pboardError];
        if (!pboardOK) {
            DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard XPC transport unavailable: %@", pboardError.localizedDescription ?: @"unknown");
        }
    } @catch (NSException *exception) {
        pboardOK = NO;
        pboardError = DeckPBMakeError(
            100,
            exception.reason ?: @"Private pasteboard bridge raised an Objective-C exception",
            @{ @"exception": exception.name ?: @"" }
        );
    }

    if (!pboardOK) {
        [self clearPboardObjects];
        self.running = NO;
        self.activeTransportName = @"disabled";
        if (error) {
            *error = pboardError ?: DeckPBMakeError(101, @"Private pasteboard bridge failed to start", nil);
        }
        return NO;
    }

    [self refreshActiveTransportName];
    self.running = YES;
    return YES;
}

- (void)stop {
    self.running = NO;
    self.activeTransportName = @"disabled";
    self.pboardTransportRunning = NO;
    self.pboardResubscribeInFlight = NO;
    if (self.pboardConnection) {
        xpc_connection_cancel(self.pboardConnection);
    }
    [self clearPboardObjects];
}

- (void)refreshPboardSubscriptionWithReason:(NSString *)reason {
    dispatch_queue_t queue = self.pboardQueue;
    if (!queue) {
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard resubscribe skipped reason=%@ because pboard queue is unavailable", reason ?: @"<nil>");
        return;
    }

    __weak typeof(self) weakSelf = self;
    dispatch_async(queue, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) { return; }
        [self resubscribePboardInvalidationOnQueueWithReason:reason ?: @"manual refresh" force:YES];
    });
}

+ (BOOL)generalPasteboardShouldExcludeFromHistory {
    NSPasteboard *pasteboard = NSPasteboard.generalPasteboard;
    SEL selector = NSSelectorFromString(@"_shouldExcludeFromHistory");
    if (![pasteboard respondsToSelector:selector]) { return NO; }

    @try {
        return DeckPBMsgSendBool(pasteboard, selector);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

+ (BOOL)hasLocalDataForType:(NSPasteboardType)type inItem:(NSPasteboardItem *)item {
    // PasteboardGetItemFlavorFlags can say "not promised" even for an unfulfilled AppKit provider.
    SEL selector = NSSelectorFromString(@"_isPromisedType:");
    @try {
        if (![item respondsToSelector:selector]) return NO;
        NSMethodSignature *signature = [item methodSignatureForSelector:selector];
        if (signature.numberOfArguments != 3 || strcmp(signature.methodReturnType, @encode(BOOL)) != 0 ||
            strcmp([signature getArgumentTypeAtIndex:2], @encode(id)) != 0) return NO;
        return !((BOOL (*)(id, SEL, id))objc_msgSend)(item, selector, type);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

#pragma mark - pboard XPC invalidation transport

- (BOOL)startPboardXPCTransportWithError:(NSError **)error {
    DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] starting pboard/XPC invalidation transport service=%s pasteboard=%@",
                   DeckPboardXPCServiceName, self.pboardWireName);

    self.pboardQueue = dispatch_queue_create("deck.private-pboard.xpc", DISPATCH_QUEUE_SERIAL);
    xpc_connection_t connection = xpc_connection_create_mach_service(DeckPboardXPCServiceName, self.pboardQueue, 0);
    if (!connection) {
        if (error) { *error = DeckPBMakeError(300, @"xpc_connection_create_mach_service returned nil", nil); }
        return NO;
    }

    __weak typeof(self) weakSelf = self;
    void (^eventBlock)(xpc_object_t event) = ^(xpc_object_t event) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) { return; }
        [self handlePboardXPCEvent:event];
    };
    self.pboardEventBlock = eventBlock;
    xpc_connection_set_event_handler(connection, eventBlock);
    xpc_connection_activate(connection);
    self.pboardConnection = connection;

    xpc_object_t createReply = [self sendPboardMessage:@"com.apple.pboard.create"
                                                  uuid:nil
                                         configureBody:nil
                                                 error:error];
    if (!createReply) {
        xpc_connection_cancel(connection);
        [self clearPboardObjects];
        return NO;
    }

    xpc_object_t uuid = xpc_dictionary_get_value(createReply, DeckPboardUUIDKey);
    if (!uuid) {
        if (error) {
            *error = DeckPBMakeError(301, @"pboard create reply did not include uuid", @{
                @"reply": DeckPBXPCDescription(createReply) ?: @"<nil>"
            });
        }
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard create missing uuid reply=%@", DeckPBXPCDescription(createReply));
        xpc_connection_cancel(connection);
        [self clearPboardObjects];
        return NO;
    }

    self.pboardUUID = uuid;
    self.pboardGeneration = xpc_dictionary_get_uint64(createReply, DeckPboardGenerationKey);
    self.pboardChange = xpc_dictionary_get_uint64(createReply, DeckPboardChangeKey);
    DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard create ok generation=%llu change=%llu uuid=%@ reply=%@",
                   self.pboardGeneration,
                   self.pboardChange,
                   DeckPBXPCDescription(uuid) ?: @"<nil>",
                   DeckPBXPCDescription(createReply) ?: @"<nil>");

    xpc_object_t countsReply = [self sendPboardMessage:@"com.apple.pboard.get-counts"
                                                  uuid:self.pboardUUID
                                         configureBody:nil
                                                 error:error];
    if (!countsReply) {
        xpc_connection_cancel(connection);
        [self clearPboardObjects];
        return NO;
    }
    [self updatePboardStateFromReply:countsReply context:@"initial get-counts"];
    DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard get-counts ok generation=%llu change=%llu reply=%@",
                   self.pboardGeneration,
                   self.pboardChange,
                   DeckPBXPCDescription(countsReply) ?: @"<nil>");

    NSError *refreshError = nil;
    xpc_object_t refreshReply = [self sendPboardRefreshCacheWithChange:self.pboardChange
                                                                reason:@"initial bootstrap"
                                                                 error:&refreshError];
    if (refreshReply) {
        [self updatePboardStateFromReply:refreshReply context:@"initial refresh-cache"];
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard refresh-cache ok generation=%llu change=%llu reply=%@",
                       self.pboardGeneration,
                       self.pboardChange,
                       DeckPBXPCDescription(refreshReply) ?: @"<nil>");
    } else {
        // get-counts is the key subscription step. refresh-cache is useful but not
        // mandatory for trigger-only mode, so keep the connection alive.
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard refresh-cache failed but get-counts subscription is active: %@",
                       refreshError.localizedDescription ?: @"unknown");
    }

    self.pboardTransportRunning = YES;
    self.pboardResubscribeInFlight = NO;
    self.pboardLastResubscribedGeneration = 0;
    self.pboardPendingResubscribeGeneration = 0;
    [self refreshActiveTransportName];
    DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard/XPC invalidation transport ready");
    return YES;
}

- (xpc_object_t)sendPboardMessage:(NSString *)messageName
                             uuid:(xpc_object_t)uuid
                    configureBody:(void (^ _Nullable)(xpc_object_t message))configureBody
                            error:(NSError **)error {
    xpc_connection_t connection = self.pboardConnection;
    if (!connection) {
        if (error) { *error = DeckPBMakeError(310, @"pboard XPC connection is not available", nil); }
        return nil;
    }

    xpc_object_t message = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(message, DeckPboardMessageKey, messageName.UTF8String);

    xpc_object_t nameObject = self.pboardWireNameXPC;
    if (nameObject) {
        xpc_dictionary_set_value(message, DeckPboardNameKey, nameObject);
    } else {
        xpc_dictionary_set_string(message, DeckPboardNameKey, self.pboardWireName.UTF8String);
    }

    if (uuid) {
        xpc_dictionary_set_value(message, DeckPboardUUIDKey, uuid);
    }
    if (configureBody) {
        configureBody(message);
    }

    DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard send %@", DeckPBXPCDescription(message) ?: messageName);
    // A changed protocol may never reply. Bound each private request so the
    // main thread can keep servicing NSPasteboard. Never wait on pboardQueue
    // for a reply dispatched to that same queue during resubscription.
    dispatch_semaphore_t received = dispatch_semaphore_create(0);
    __block xpc_object_t reply = nil;
    xpc_connection_send_message_with_reply(connection, message, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                                           ^(xpc_object_t response) {
        reply = response;
        dispatch_semaphore_signal(received);
    });
    if (dispatch_semaphore_wait(received, dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC)) != 0) {
        if (error) { *error = DeckPBMakeError(314, [NSString stringWithFormat:@"pboard %@ timed out", messageName], nil); }
        return nil;
    }
    if (!reply) {
        if (error) { *error = DeckPBMakeError(311, [NSString stringWithFormat:@"pboard %@ returned nil reply", messageName], nil); }
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard reply nil for %@", messageName);
        return nil;
    }

    if (xpc_get_type(reply) == XPC_TYPE_ERROR) {
        NSString *description = DeckPBStringFromXPCObject(reply) ?: DeckPBXPCDescription(reply) ?: @"pboard XPC error";
        if (error) {
            *error = DeckPBMakeError(312, [NSString stringWithFormat:@"pboard %@ failed: %@", messageName, description], @{
                @"reply": DeckPBXPCDescription(reply) ?: @"<nil>"
            });
        }
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard %@ error %@", messageName, DeckPBXPCDescription(reply) ?: @"<nil>");
        return nil;
    }

    if (xpc_get_type(reply) != XPC_TYPE_DICTIONARY) {
        if (error) { *error = DeckPBMakeError(315, [NSString stringWithFormat:@"unexpected pboard %@ reply type", messageName], nil); }
        return nil;
    }
    NSString *replyMessage = DeckPBMessageFromXPCDictionary(reply);
    xpc_object_t errorValue = xpc_dictionary_get_value(reply, "com.apple.pboard.error");
    if (errorValue) {
        NSString *description = DeckPBStringFromXPCObject(errorValue) ?: DeckPBXPCDescription(errorValue) ?: @"pboard protocol error";
        int64_t protocolCode = xpc_dictionary_get_int64(reply, "com.apple.pboard.error");
        if (error) {
            *error = DeckPBMakeError(313, [NSString stringWithFormat:@"pboard %@ protocol error: %@", messageName, description], @{
                @"reply": DeckPBXPCDescription(reply) ?: @"<nil>",
                @"replyMessage": replyMessage ?: @"<nil>",
                DeckPboardProtocolErrorCodeUserInfoKey: @(protocolCode)
            });
        }
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard %@ protocol error reply=%@", messageName, DeckPBXPCDescription(reply) ?: @"<nil>");
        return nil;
    }

    return reply;
}

- (void)updatePboardStateFromReply:(xpc_object_t)reply context:(NSString *)context {
    if (!reply || xpc_get_type(reply) != XPC_TYPE_DICTIONARY) { return; }

    uint64_t replyGeneration = xpc_dictionary_get_uint64(reply, DeckPboardGenerationKey);
    uint64_t replyChange = xpc_dictionary_get_uint64(reply, DeckPboardChangeKey);

    if (replyGeneration > 0) {
        if (self.pboardGeneration == 0 || replyGeneration >= self.pboardGeneration) {
            self.pboardGeneration = replyGeneration;
            if (replyChange > 0) { self.pboardChange = replyChange; }
            return;
        }

        // pboard can occasionally return metadata for the previous generation
        // while get-counts has already advanced (observed after sleep/wake and
        // watchdog resubscribe). Generation is the stable ordering signal; do
        // not roll the bridge state backwards or later coalescing will skip the
        // wrong daemon push.
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard ignored stale %@ generation=%llu change=%llu currentGeneration=%llu currentChange=%llu",
                       context ?: @"reply",
                       (unsigned long long)replyGeneration,
                       (unsigned long long)replyChange,
                       (unsigned long long)self.pboardGeneration,
                       (unsigned long long)self.pboardChange);
        return;
    }

    if (replyChange > 0) { self.pboardChange = replyChange; }
}

- (xpc_object_t)sendPboardRefreshCacheWithChange:(uint64_t)change
                                          reason:(NSString *)reason
                                           error:(NSError **)error {
    NSError *firstError = nil;
    xpc_object_t refreshReply = [self sendPboardMessage:@"com.apple.pboard.refresh-cache"
                                                   uuid:self.pboardUUID
                                          configureBody:^(xpc_object_t message) {
        xpc_dictionary_set_bool(message, DeckPboardIncludeAvailableDataKey, false);
        if (change > 0) {
            xpc_dictionary_set_uint64(message, DeckPboardChangeKey, change);
        }
    }
                                                  error:&firstError];
    if (refreshReply) { return refreshReply; }

    if (!DeckPBErrorMatchesPboardProtocolCode(firstError, -22)) {
        if (error) { *error = firstError; }
        return nil;
    }

    // -22 is EINVAL from the private protocol. In practice it can happen after
    // sleep/wake when our cached change token is no longer accepted. The
    // reverse-engineered CoreFoundation path treats `change` as optional, and
    // get-counts has already re-entered the invalidation client set, so retry
    // once without the stale token before considering refresh-cache unavailable.
    DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard refresh-cache returned -22 with change=%llu reason=%@; retrying without change token",
                   (unsigned long long)change,
                   reason ?: @"<nil>");

    NSError *retryError = nil;
    refreshReply = [self sendPboardMessage:@"com.apple.pboard.refresh-cache"
                                      uuid:self.pboardUUID
                             configureBody:^(xpc_object_t message) {
        xpc_dictionary_set_bool(message, DeckPboardIncludeAvailableDataKey, false);
    }
                                     error:&retryError];
    if (refreshReply) { return refreshReply; }

    if (error) { *error = retryError ?: firstError; }
    return nil;
}

- (void)handlePboardXPCEvent:(xpc_object_t)event {
    if (!event) { return; }

    xpc_type_t type = xpc_get_type(event);
    if (type == XPC_TYPE_ERROR) {
        NSString *description = DeckPBStringFromXPCObject(event) ?: DeckPBXPCDescription(event) ?: @"pboard XPC connection error";
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard async error %@", description);
        if (self.running || self.pboardTransportRunning) {
            NSError *error = DeckPBMakeError(320, description, @{
                @"transport": @"pboard/XPC invalidation"
            });
            [self handlePboardTransportFailure:error];
        }
        return;
    }

    if (type != XPC_TYPE_DICTIONARY) {
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard async non-dictionary event=%@", DeckPBXPCDescription(event) ?: @"<nil>");
        return;
    }

    NSString *message = DeckPBMessageFromXPCDictionary(event);
    if (!DeckPBPboardMessageIsInvalidation(message)) { return; }

    uint64_t generation = xpc_dictionary_get_uint64(event, DeckPboardGenerationKey);
    uint64_t change = xpc_dictionary_get_uint64(event, DeckPboardChangeKey);
    NSString *eventDescription = nil;
#if defined(DEBUG) && DEBUG
    if (DeckPBTraceEnabled()) {
        eventDescription = DeckPBXPCDescription(event);
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard async dictionary message=%@ generation=%llu change=%llu event=%@",
                       message,
                       generation,
                       change,
                       eventDescription ?: @"<nil>");
    }
#endif

    if (generation > 0) { self.pboardGeneration = generation; }
    if (change > 0) { self.pboardChange = change; }

    DeckPrivatePasteboardEvent *bridgeEvent = [[DeckPrivatePasteboardEvent alloc]
        initWithSource:DeckPrivatePasteboardEventSourcePboardXPC
        transportName:@"pboard/XPC invalidation"
        pasteboardName:self.targetPasteboardName
        messageName:message ?: @"pboard/XPC"
        rawEventClassName:@"OS_xpc_dictionary"
        eventBodyClassName:nil
        rawEventDescription:eventDescription];

    void (^handler)(DeckPrivatePasteboardEvent *) = self.eventHandler;
    if (!handler) {
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard invalidation dropped because eventHandler is nil");
        return;
    }

    dispatch_async(self.callbackQueue, ^{
        handler(bridgeEvent);
    });

    [self resubscribePboardInvalidationOnQueueWithReason:[NSString stringWithFormat:@"after %@", message ?: @"invalidation"]];
}

- (void)clearPboardObjects {
    self.pboardConnection = nil;
    self.pboardUUID = nil;
    self.pboardGeneration = 0;
    self.pboardChange = 0;
    self.pboardTransportRunning = NO;
    self.pboardResubscribeInFlight = NO;
    self.pboardLastResubscribedGeneration = 0;
    self.pboardPendingResubscribeGeneration = 0;
    self.pboardEventBlock = nil;
    self.pboardQueue = nil;
    [self refreshActiveTransportName];
}

- (void)resubscribePboardInvalidationOnQueueWithReason:(NSString *)reason {
    [self resubscribePboardInvalidationOnQueueWithReason:reason force:NO];
}

- (void)resubscribePboardInvalidationOnQueueWithReason:(NSString *)reason force:(BOOL)force {
    if (!self.pboardTransportRunning || !self.pboardConnection || !self.pboardUUID) {
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard resubscribe skipped reason=%@ transportRunning=%d connection=%@ uuid=%@",
                       reason ?: @"<nil>",
                       self.pboardTransportRunning,
                       self.pboardConnection ? @"yes" : @"no",
                       self.pboardUUID ? @"yes" : @"no");
        return;
    }

    uint64_t requestedGeneration = self.pboardGeneration;
    if (!force &&
        requestedGeneration > 0 &&
        self.pboardLastResubscribedGeneration >= requestedGeneration) {
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard resubscribe skipped; generation already refreshed reason=%@ generation=%llu lastRefreshedGeneration=%llu",
              reason ?: @"<nil>",
              (unsigned long long)requestedGeneration,
              (unsigned long long)self.pboardLastResubscribedGeneration);
        return;
    }

    if (self.pboardResubscribeInFlight) {
        uint64_t pendingGeneration = (force || requestedGeneration == 0) ? UINT64_MAX : requestedGeneration;
        if (pendingGeneration > self.pboardPendingResubscribeGeneration) {
            self.pboardPendingResubscribeGeneration = pendingGeneration;
        }
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard resubscribe coalesced while in flight reason=%@ generation=%llu pendingGeneration=%llu force=%d",
              reason ?: @"<nil>",
              (unsigned long long)requestedGeneration,
              (unsigned long long)self.pboardPendingResubscribeGeneration,
              force ? 1 : 0);
        return;
    }

    self.pboardResubscribeInFlight = YES;
    uint64_t completedGeneration = requestedGeneration;
    DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard resubscribe begin reason=%@ generation=%llu force=%d using get-counts / refresh-cache",
          reason ?: @"<nil>",
          (unsigned long long)requestedGeneration,
          force ? 1 : 0);

    NSError *countsError = nil;
    xpc_object_t countsReply = [self sendPboardMessage:@"com.apple.pboard.get-counts"
                                                  uuid:self.pboardUUID
                                         configureBody:nil
                                                 error:&countsError];
    if (!countsReply) {
        self.pboardResubscribeInFlight = NO;
        self.pboardPendingResubscribeGeneration = 0;
        [self handlePboardTransportFailure:DeckPBMakeError(
            330,
            [NSString stringWithFormat:@"pboard resubscribe get-counts failed: %@", countsError.localizedDescription ?: @"unknown"],
            @{ NSUnderlyingErrorKey: countsError ?: DeckPBMakeError(331, @"unknown get-counts failure", nil),
               @"reason": reason ?: @"<nil>" }
        )];
        return;
    }

    [self updatePboardStateFromReply:countsReply context:@"resubscribe get-counts"];
    if (self.pboardGeneration > completedGeneration) { completedGeneration = self.pboardGeneration; }
    DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard resubscribe get-counts ok generation=%llu change=%llu reply=%@",
          self.pboardGeneration,
          self.pboardChange,
          DeckPBXPCDescription(countsReply) ?: @"<nil>");

    NSError *refreshError = nil;
    xpc_object_t refreshReply = [self sendPboardRefreshCacheWithChange:self.pboardChange
                                                                reason:reason ?: @"resubscribe"
                                                                 error:&refreshError];

    if (refreshReply) {
        [self updatePboardStateFromReply:refreshReply context:@"resubscribe refresh-cache"];
        if (self.pboardGeneration > completedGeneration) { completedGeneration = self.pboardGeneration; }
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard resubscribe refresh-cache ok generation=%llu change=%llu reply=%@",
              self.pboardGeneration,
              self.pboardChange,
              DeckPBXPCDescription(refreshReply) ?: @"<nil>");
    } else {
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard resubscribe refresh-cache failed but get-counts completed reason=%@ error=%@",
                       reason ?: @"<nil>",
                       refreshError.localizedDescription ?: @"unknown");
    }

    if (completedGeneration > self.pboardLastResubscribedGeneration) {
        self.pboardLastResubscribedGeneration = completedGeneration;
    }
    self.pboardResubscribeInFlight = NO;
    uint64_t pendingGeneration = self.pboardPendingResubscribeGeneration;
    self.pboardPendingResubscribeGeneration = 0;
    DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard resubscribe complete generation=%llu change=%llu reason=%@ lastRefreshedGeneration=%llu",
          (unsigned long long)self.pboardGeneration,
          (unsigned long long)self.pboardChange,
          reason ?: @"<nil>",
          (unsigned long long)self.pboardLastResubscribedGeneration);

    if (pendingGeneration == UINT64_MAX || pendingGeneration > self.pboardLastResubscribedGeneration) {
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard resubscribe pending generation detected; running again pendingGeneration=%llu lastRefreshedGeneration=%llu",
              (unsigned long long)pendingGeneration,
              (unsigned long long)self.pboardLastResubscribedGeneration);
        if (pendingGeneration != UINT64_MAX && pendingGeneration > self.pboardGeneration) {
            self.pboardGeneration = pendingGeneration;
        }
        [self resubscribePboardInvalidationOnQueueWithReason:@"pending generation detected after in-flight resubscribe"
                                                       force:(pendingGeneration == UINT64_MAX)];
    } else if (pendingGeneration > 0) {
        DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard resubscribe pending generation already covered pendingGeneration=%llu lastRefreshedGeneration=%llu",
              (unsigned long long)pendingGeneration,
              (unsigned long long)self.pboardLastResubscribedGeneration);
    }
}

- (void)emitFailure:(NSError *)error {
    if (!self.running) { return; }
    self.running = NO;
    self.activeTransportName = @"disabled";

    void (^handler)(NSError *) = self.failureHandler;
    if (!handler) { return; }

    dispatch_async(self.callbackQueue, ^{
        handler(error);
    });
}

- (void)handlePboardTransportFailure:(NSError *)error {
    DeckPBDebugLog(@"[DeckPrivatePasteboardEventBridge] pboard transport failure; cleaning old uuid/connection before retry. error=%@",
                   error.localizedDescription ?: @"unknown");

    if (self.pboardConnection) {
        xpc_connection_cancel(self.pboardConnection);
    }
    [self clearPboardObjects];
    [self emitFailure:error];
}

- (void)refreshActiveTransportName {
    self.activeTransportName = self.pboardTransportRunning ? @"pboard/XPC invalidation" : @"disabled";
}

@end
