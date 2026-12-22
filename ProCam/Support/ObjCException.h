#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// AVFoundation reports invalid configurations by raising NSException, which Swift cannot
/// catch and which terminates the app. This shim turns them into a returned error string.
@interface ObjCException : NSObject

/// Runs `block`. Returns nil on success, or "Name: reason" if it raised an NSException.
+ (nullable NSString *)catching:(NS_NOESCAPE void (^)(void))block;

@end

NS_ASSUME_NONNULL_END
