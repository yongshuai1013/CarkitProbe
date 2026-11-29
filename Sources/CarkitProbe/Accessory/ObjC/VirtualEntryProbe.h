#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// CoreAccessories 虛擬外設入口探針（本專案自寫，只做探測）：
/// 查 iOS 15 上有沒有 Reloc／wloc「不配對方案」用的虛擬外設入口。
/// 依序查 (a) 框架載入 (b) ACCTransportClient 類別 (c) 關鍵方法
/// 簽名 (d) 試建一次 connection／endpoint 並 publish、隨即拆除。
/// 每步結果以 report handler 逐行回報（界面顯示與日誌共用）；
/// 不建立常駐傳輸、不搬 wloc 的傳輸實作。
@interface VirtualEntryProbe : NSObject

/// 同步執行（請在背景佇列呼叫）；handler 在呼叫端執行緒逐行回報。
+ (void)runWithReportHandler:(void (^)(NSString *line))handler;

@end

NS_ASSUME_NONNULL_END
