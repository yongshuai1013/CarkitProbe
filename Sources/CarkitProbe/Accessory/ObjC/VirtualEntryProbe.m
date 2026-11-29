#import "VirtualEntryProbe.h"
#import <dlfcn.h>
#import <objc/message.h>

/// 入口的接口形狀（事實性 ABI 資料，與 wloc RLVirtualAccessoryTransport
/// 在 iOS 27 上驗過的相同）：CoreAccessories 私有框架的
/// ACCTransportClient。這裡只宣告探針要查／要試的最小面。
@protocol VEPACCTransportClient
- (NSString *)createConnectionWithType:(int)type andIdentifier:(NSString *)identifier;
- (NSString *)createEndpointWithTransportType:(int)type andProtocol:(int)protocol
                               andIdentifier:(NSString *)identifier
                           andDataOutHandler:(void (^)(NSString *, NSString *, NSData *))handler
                       forConnectionWithUUID:(NSString *)connection publishConnection:(BOOL)publish;
- (BOOL)publishConnectionWithUUID:(NSString *)connection;
- (BOOL)processIncomingData:(NSData *)data forEndpointWithUUID:(NSString *)endpoint;
- (BOOL)destroyEndpointWithUUID:(NSString *)endpoint;
- (BOOL)destroyConnectionWithUUID:(NSString *)connection;
@end

static NSString * const VEPFrameworkPath =
    @"/System/Library/PrivateFrameworks/CoreAccessories.framework/CoreAccessories";
static NSString * const VEPFrameworkDir =
    @"/System/Library/PrivateFrameworks/CoreAccessories.framework";

typedef void (^VEPReport)(NSString *line);

static void VEPReportLine(VEPReport report, NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    if (report) report(line);
}

/// 查一個方法的簽名是否與預期 ABI 相符，結果逐行回報。
/// 回 YES 表示存在且簽名相符。
static BOOL VEPCheckSignature(id receiver, NSString *name, NSString *expectedReturn,
                              NSArray<NSString *> *expectedArgs, VEPReport report) {
    SEL selector = NSSelectorFromString(name);
    NSMethodSignature *signature = nil;
    @try {
        signature = [receiver methodSignatureForSelector:selector];
    } @catch (NSException *exception) {
        VEPReportLine(report, @"方法 %@: 檢查時例外 %@（%@）", name, exception.name, exception.reason ?: @"");
        return NO;
    }
    if (!signature) {
        VEPReportLine(report, @"方法 %@: 缺（methodSignatureForSelector 回 nil）", name);
        return NO;
    }
    NSMutableArray<NSString *> *actualArgs = [NSMutableArray array];
    for (NSUInteger i = 2; i < signature.numberOfArguments; i++) {
        [actualArgs addObject:[NSString stringWithUTF8String:[signature getArgumentTypeAtIndex:i]]];
    }
    NSString *actualReturn = [NSString stringWithUTF8String:signature.methodReturnType];
    BOOL match = [actualReturn isEqualToString:expectedReturn] &&
                 [actualArgs isEqualToArray:expectedArgs];
    if (match) {
        VEPReportLine(report, @"方法 %@: 在，簽名相符（回 %@，參數 %@）",
                      name, actualReturn, [actualArgs componentsJoinedByString:@","]);
    } else {
        VEPReportLine(report, @"方法 %@: 在但簽名不符（實際回 %@，參數 %@；預期回 %@，參數 %@）",
                      name, actualReturn, [actualArgs componentsJoinedByString:@","],
                      expectedReturn, [expectedArgs componentsJoinedByString:@","]);
    }
    return match;
}

@implementation VirtualEntryProbe

+ (void)runWithReportHandler:(void (^)(NSString *))handler {
    VEPReport report = handler;
    NSMutableArray<NSString *> *missing = [NSMutableArray array];

    // ---- (a) 框架載入 ----
    VEPReportLine(report, @"(a) 框架載入：%@", VEPFrameworkPath);
    BOOL fileExists = [[NSFileManager defaultManager] fileExistsAtPath:VEPFrameworkPath];
    VEPReportLine(report, @"(a) 框架檔存在: %@", fileExists ? @"是" : @"否");
    NSBundle *bundle = [NSBundle bundleWithPath:VEPFrameworkDir];
    NSError *bundleError = nil;
    BOOL bundleLoaded = bundle && [bundle loadAndReturnError:&bundleError];
    VEPReportLine(report, @"(a) NSBundle 載入: %@%@",
                  bundleLoaded ? @"成功" : @"失敗",
                  bundleLoaded ? @"" : [NSString stringWithFormat:@"（%@）",
                      bundleError.localizedDescription ?: @"bundle 為 nil"]);
    void *handle = dlopen(VEPFrameworkPath.UTF8String, RTLD_NOW | RTLD_LOCAL);
    if (handle) {
        VEPReportLine(report, @"(a) dlopen: 成功（handle %p）", handle);
    } else {
        const char *err = dlerror();
        VEPReportLine(report, @"(a) dlopen: 失敗（%s）", err ? err : "未知錯誤");
    }
    if (!handle) {
        [missing addObject:@"框架無法 dlopen 載入"];
        VEPReportLine(report, @"判定：入口不在——%@", [missing componentsJoinedByString:@"；"]);
        return;
    }

    // ---- (b) 關鍵類別 ----
    // wloc 的傳輸層只點名這一個類別，其餘物件皆由它產生。
    Class clientClass = NSClassFromString(@"ACCTransportClient");
    VEPReportLine(report, @"(b) 類別 ACCTransportClient: %@", clientClass ? @"在" : @"缺");
    if (!clientClass) {
        [missing addObject:@"類別 ACCTransportClient 不存在"];
        VEPReportLine(report, @"判定：入口不在——%@", [missing componentsJoinedByString:@"；"]);
        return;
    }

    // ---- (c) 關鍵方法 ----
    VEPReportLine(report, @"(c) 方法檢查（類別方法 +sharedClient 與六個實例方法）：");
    BOOL classMethodOK = VEPCheckSignature(clientClass, @"sharedClient", @"@", @[], report);
    if (!classMethodOK) [missing addObject:@"+[ACCTransportClient sharedClient] 缺或簽名不符"];

    id<VEPACCTransportClient> client = nil;
    if (classMethodOK) {
        @try {
            client = ((id (*)(id, SEL))objc_msgSend)(clientClass, NSSelectorFromString(@"sharedClient"));
        } @catch (NSException *exception) {
            VEPReportLine(report, @"(c) 呼叫 +sharedClient 例外: %@（%@）", exception.name, exception.reason ?: @"");
        }
        VEPReportLine(report, @"(c) +sharedClient 回傳: %@", client ? @"非 nil" : @"nil");
        if (!client) [missing addObject:@"+sharedClient 回 nil"];
    }

    BOOL instanceMethodsOK = YES;
    if (client) {
        NSArray<NSArray *> *table = @[
            @[@"createConnectionWithType:andIdentifier:", @"@", @[@"i", @"@"]],
            @[@"createEndpointWithTransportType:andProtocol:andIdentifier:andDataOutHandler:forConnectionWithUUID:publishConnection:",
              @"@", @[@"i", @"i", @"@", @"@?", @"@", @"B"]],
            @[@"publishConnectionWithUUID:", @"B", @[@"@"]],
            @[@"processIncomingData:forEndpointWithUUID:", @"B", @[@"@", @"@"]],
            @[@"destroyEndpointWithUUID:", @"B", @[@"@"]],
            @[@"destroyConnectionWithUUID:", @"B", @[@"@"]],
        ];
        for (NSArray *row in table) {
            BOOL ok = VEPCheckSignature(client, row[0], row[1], row[2], report);
            if (!ok) {
                instanceMethodsOK = NO;
                [missing addObject:[NSString stringWithFormat:@"方法 %@ 缺或簽名不符", row[0]]];
            }
        }
    }
    if (!classMethodOK || !client || !instanceMethodsOK) {
        VEPReportLine(report, @"判定：入口不在——%@", [missing componentsJoinedByString:@"；"]);
        return;
    }

    // ---- (d) 試建一次會話（wloc 形狀：connection 0=Virtual、
    // transport 5=Generic、protocol 4=iAP2），建完即拆 ----
    VEPReportLine(report, @"(d) 試建會話（connection type 0、transport type 5、protocol 4）：");
    NSString *identifier = [@"com.yongshuai.carkitprobe.virtualprobe."
        stringByAppendingString:NSUUID.UUID.UUIDString];
    NSString *connectionUUID = nil;
    NSString *endpointUUID = nil;
    BOOL published = NO;
    NSString *sessionFailure = nil;

    NSMutableData *received = [NSMutableData data];
    NSLock *receivedLock = [NSLock new];
    dispatch_semaphore_t dataSignal = dispatch_semaphore_create(0);
    void (^dataOut)(NSString *, NSString *, NSData *) =
        ^(NSString *connection, NSString *endpoint, NSData *data) {
            if (![data isKindOfClass:NSData.class] || data.length == 0) return;
            [receivedLock lock];
            [received appendData:data];
            [receivedLock unlock];
            NSUInteger prefix = data.length < 16 ? data.length : 16;
            NSMutableString *hex = [NSMutableString string];
            const uint8_t *bytes = data.bytes;
            for (NSUInteger i = 0; i < prefix; i++) [hex appendFormat:@"%02x", bytes[i]];
            VEPReportLine(report, @"(d) 會話資料輸出: %lu bytes（前 %lu bytes: %@）",
                          (unsigned long)data.length, (unsigned long)prefix, hex);
            dispatch_semaphore_signal(dataSignal);
        };

    @try {
        connectionUUID = [client createConnectionWithType:0 andIdentifier:identifier];
        VEPReportLine(report, @"(d) createConnectionWithType:0 回: %@", connectionUUID ?: @"nil");
        if (!connectionUUID) {
            sessionFailure = @"createConnectionWithType:andIdentifier: 回 nil";
        } else {
            endpointUUID = [client createEndpointWithTransportType:5 andProtocol:4
                andIdentifier:identifier andDataOutHandler:dataOut
                forConnectionWithUUID:connectionUUID publishConnection:NO];
            VEPReportLine(report, @"(d) createEndpoint（transport 5／protocol 4）回: %@", endpointUUID ?: @"nil");
            if (!endpointUUID) {
                sessionFailure = @"createEndpointWithTransportType:... 回 nil";
            } else {
                published = [client publishConnectionWithUUID:connectionUUID];
                VEPReportLine(report, @"(d) publishConnectionWithUUID: 回 %@", published ? @"YES" : @"NO");
                if (!published) sessionFailure = @"publishConnectionWithUUID: 回 NO";
            }
        }
    } @catch (NSException *exception) {
        sessionFailure = [NSString stringWithFormat:@"例外 %@（%@）", exception.name, exception.reason ?: @""];
        VEPReportLine(report, @"(d) 建立會話例外: %@", sessionFailure);
    }

    // 偵測來回（附記，不計入判定）：照 wloc 的 iAP2 偵測位元組
    // 經 processIncomingData 送入端點，看資料輸出有沒有原樣回來。
    BOOL detectionEchoed = NO;
    if (connectionUUID && endpointUUID && published) {
        const uint8_t detectionBytes[] = {0xff, 0x55, 0x02, 0x00, 0xee, 0x10};
        NSData *detection = [NSData dataWithBytes:detectionBytes length:sizeof(detectionBytes)];
        BOOL accepted = NO;
        @try {
            accepted = [client processIncomingData:detection forEndpointWithUUID:endpointUUID];
        } @catch (NSException *exception) {
            VEPReportLine(report, @"(d) processIncomingData 例外: %@（%@）", exception.name, exception.reason ?: @"");
        }
        VEPReportLine(report, @"(d) processIncomingData（偵測位元組 6 bytes）回: %@", accepted ? @"YES" : @"NO");
        dispatch_semaphore_wait(dataSignal,
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)));
        [receivedLock lock];
        detectionEchoed = [received isEqualToData:detection];
        NSUInteger receivedCount = received.length;
        [receivedLock unlock];
        VEPReportLine(report, @"(d) 偵測來回: %@（1.5 秒內共收到 %lu bytes）",
                      detectionEchoed ? @"成功，資料輸出原樣回送" : @"未通",
                      (unsigned long)receivedCount);
    }

    // 拆除（能停就停）：無論上面成敗，建到的都拆掉。
    if (endpointUUID) {
        BOOL removed = NO;
        @try { removed = [client destroyEndpointWithUUID:endpointUUID]; }
        @catch (NSException *exception) {
            VEPReportLine(report, @"(d) destroyEndpoint 例外: %@（%@）", exception.name, exception.reason ?: @"");
        }
        VEPReportLine(report, @"(d) destroyEndpointWithUUID: 回 %@", removed ? @"YES" : @"NO");
    }
    if (connectionUUID) {
        BOOL removed = NO;
        @try { removed = [client destroyConnectionWithUUID:connectionUUID]; }
        @catch (NSException *exception) {
            VEPReportLine(report, @"(d) destroyConnection 例外: %@（%@）", exception.name, exception.reason ?: @"");
        }
        VEPReportLine(report, @"(d) destroyConnectionWithUUID: 回 %@", removed ? @"YES" : @"NO");
    }

    if (sessionFailure) {
        VEPReportLine(report, @"判定：入口不在——(d) 會話建立未成：%@", sessionFailure);
    } else {
        VEPReportLine(report, @"判定：入口在——(a) 框架／(b) 類別／(c) 方法全過，(d) 會話建立成功"
                              @"（connection／endpoint／publish）；偵測來回 %@（附記）",
                      detectionEchoed ? @"成功" : @"未通");
    }
}

@end
