#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Common byte-stream socket interface shared by RLTLSSocket (VPN path) and
/// RLStreamSocket (virtual-accessory path), enabling a single IAP2Link implementation.
@protocol RLSocketProtocol <NSObject>

- (BOOL)writeData:(NSData *)data
          timeout:(NSTimeInterval)timeout
            error:(NSError * _Nullable * _Nullable)error;

- (nullable NSData *)readExactLength:(NSUInteger)length
                             timeout:(NSTimeInterval)timeout
                            timedOut:(BOOL * _Nullable)timedOut
                               error:(NSError * _Nullable * _Nullable)error;

- (void)nudge;
- (void)close;

@end

NS_ASSUME_NONNULL_END
