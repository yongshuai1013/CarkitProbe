#import <Foundation/Foundation.h>
#import "RLVirtualStreamSocket.h"

NS_ASSUME_NONNULL_BEGIN

/// CoreAccessories 虛擬外設傳輸（虛擬端點批自寫，形狀照 wloc
/// RLVirtualAccessoryTransport）：以 ACCTransportClient 建一條
/// 軟體 iAP2 端點，經本機 socketpair 橋接成 RLSocketProtocol，
/// 讓 AccessoryLocationSession／IAP2Link 直接換傳輸使用。
/// 不需配對記錄、不需 LocalDevVPN 回環；iAP2 內的 MFi 鑑權照舊跑。
/// 錯誤 domain 為 com.yongshuai.carkitprobe.virtual-accessory：
/// code 1＝暫時性（可重連）、code 2＝ABI 不相容（永久、重連無用）。
@interface RLVirtualAccessoryTransport : NSObject

@property (nonatomic, strong, readonly) RLVirtualStreamSocket *socket;
@property (nonatomic, copy, readonly) NSString *connectionUUID;
@property (nonatomic, copy, readonly) NSString *endpointUUID;

/// 建立傳輸：驗 ABI→建 connection／endpoint→publish→偵測來回確認
/// accessoryd 有在收送。任一步失敗回 nil 並帶 error；成功時事件
/// 經 handler 回報（virtual_accessory_published 等）。
- (nullable instancetype)initWithEventHandler:(nullable void (^)(NSString *, NSDictionary<NSString *, id> *))handler
                                       error:(NSError * _Nullable * _Nullable)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// 立即解開 socket，並只拆這一實例建的 endpoint 與 connection
/// （拆除序列化在共用 lifecycle 佇列上，後建的傳輸會等拆完）。
- (void)close;

@end

NS_ASSUME_NONNULL_END
