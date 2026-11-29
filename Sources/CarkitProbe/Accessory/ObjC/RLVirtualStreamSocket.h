#import <Foundation/Foundation.h>
#import "RLSocketProtocol.h"

NS_ASSUME_NONNULL_BEGIN

/// 本機 fd 位元流 socket（虛擬端點批自寫，語意照 wloc RLStreamSocket 的
/// 形狀）：包一個已連通的 file descriptor（虛擬傳輸的 socketpair 一端），
/// 供 IAP2Link 經 RLSocketProtocol 使用。
/// - 讀取逾時不丟已收的部分位元組（跨次累積，下次接著讀）；
/// - nudge 在封包邊界喚醒進行中的讀（回 timedOut，不關 socket）；
/// - close 立即解開進行中的讀／寫，執行緒安全。
@interface RLVirtualStreamSocket : NSObject <RLSocketProtocol>

@property (nonatomic, assign, readonly, getter=isClosed) BOOL closed;

/// 包住一個已連通的 fd（接管其所有權）。
- (instancetype)initWithFileDescriptor:(int)fd NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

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
