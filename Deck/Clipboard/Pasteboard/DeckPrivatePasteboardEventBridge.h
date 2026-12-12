// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Runtime bridge for Apple private pasteboard change events.

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, DeckPrivatePasteboardEventSource) {
    DeckPrivatePasteboardEventSourcePboardXPC = 1,
};

@interface DeckPrivatePasteboardEvent : NSObject

@property (nonatomic, readonly) DeckPrivatePasteboardEventSource source;
@property (nonatomic, copy, readonly) NSString *transportName;
@property (nonatomic, copy, nullable, readonly) NSString *pasteboardName;
@property (nonatomic, copy, readonly) NSString *messageName;
@property (nonatomic, copy, nullable, readonly) NSString *rawEventClassName;
@property (nonatomic, copy, nullable, readonly) NSString *eventBodyClassName;
@property (nonatomic, copy, nullable, readonly) NSString *rawEventDescription;
@property (nonatomic, readonly) NSTimeInterval receivedAtUptime;

- (instancetype)init NS_UNAVAILABLE;

@end

@interface DeckPrivatePasteboardEventBridge : NSObject

@property (nonatomic, copy, nullable) void (^eventHandler)(DeckPrivatePasteboardEvent *event);
@property (nonatomic, copy, nullable) void (^failureHandler)(NSError *error);

@property (nonatomic, readonly, getter=isRunning) BOOL running;
@property (nonatomic, copy, readonly) NSString *activeTransportName;

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithCallbackQueue:(dispatch_queue_t)callbackQueue;
- (instancetype)initWithCallbackQueue:(dispatch_queue_t)callbackQueue
                       pasteboardName:(NSString * _Nullable)pasteboardName NS_DESIGNATED_INITIALIZER;

- (BOOL)startWithError:(NSError * _Nullable * _Nullable)error;
- (void)stop;

/// Re-enters pboard's invalidation client set after a daemon push or watchdog miss.
/// Safe to call even when the pboard/XPC transport is unavailable; it will log and no-op.
- (void)refreshPboardSubscriptionWithReason:(NSString *)reason;

/// Mirrors Spotlight's private `-[NSPasteboard _shouldExcludeFromHistory]` check.
/// Returns NO on older systems or if the selector is unavailable/fails.
+ (BOOL)generalPasteboardShouldExcludeFromHistory;

/// Whether AppKit knows that this type is already present. Unknown means NO.
+ (BOOL)hasLocalDataForType:(NSPasteboardType)type inItem:(NSPasteboardItem *)item
    NS_SWIFT_NAME(hasLocalData(for:in:));

@end

NS_ASSUME_NONNULL_END
