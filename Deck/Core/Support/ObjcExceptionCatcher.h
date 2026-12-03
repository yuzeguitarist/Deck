// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ObjcExceptionCatcher : NSObject
+ (id _Nullable)try:(id _Nullable (^_Nonnull)(void))block
             error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
