// Copyright © 2024–2026 Yuze Pan. All rights reserved.

#import "ObjcExceptionCatcher.h"

@implementation ObjcExceptionCatcher

+ (id)try:(id (^)(void))block error:(NSError **)error {
    @try {
        return block ? block() : nil;
    } @catch (NSException *exception) {
        if (error) {
            *error = [NSError errorWithDomain:@"Deck.ObjCException"
                                         code:1
                                     userInfo:@{
                NSLocalizedDescriptionKey: exception.reason ?: @"Objective-C exception",
                @"name": exception.name ?: @""
            }];
        }
        return nil;
    }
}

@end
