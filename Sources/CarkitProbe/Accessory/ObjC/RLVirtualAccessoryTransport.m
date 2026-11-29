#import "RLVirtualAccessoryTransport.h"
#import <dlfcn.h>
#import <errno.h>
#import <objc/message.h>
#import <stdatomic.h>
#import <sys/socket.h>
#import <unistd.h>

/// CoreAccessories 私有框架 ACCTransportClient 的接口形狀（事實性 ABI
/// 資料：探針批已在 iOS 15.8.8 真機逐項驗過簽名一致）。
@protocol RLACCTransportClient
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

/// create／publish 與拆除共用一條序列化佇列：新傳輸的建立嚴格排在
/// 舊傳輸拆除之後，避免同名端點在 accessoryd 內疊床。
static dispatch_queue_t RLVAALifecycleQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.yongshuai.carkitprobe.virtual-accessory.lifecycle",
                                      DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static NSString * const RLVAAErrorDomain = @"com.yongshuai.carkitprobe.virtual-accessory";
static const NSInteger RLVAAErrorTransient = 1;
static const NSInteger RLVAAErrorIncompatible = 2;

static NSError *RLVAAError(NSInteger code, NSString *detail) {
    return [NSError errorWithDomain:RLVAAErrorDomain code:code
                          userInfo:@{NSLocalizedDescriptionKey: detail}];
}

/// 呼叫私有接口前逐個驗 ABI 簽名（比照探針的做法），不符即不呼叫。
static BOOL RLVAHasSignature(id receiver, NSString *name, NSString *result,
                             NSArray<NSString *> *arguments) {
    NSMethodSignature *signature = nil;
    @try {
        signature = [receiver methodSignatureForSelector:NSSelectorFromString(name)];
    } @catch (NSException *exception) {
        return NO;
    }
    if (!signature || strcmp(signature.methodReturnType, result.UTF8String) ||
        signature.numberOfArguments != arguments.count + 2) return NO;
    for (NSUInteger i = 0; i < arguments.count; i++) {
        if (strcmp([signature getArgumentTypeAtIndex:i + 2], arguments[i].UTF8String)) return NO;
    }
    return YES;
}

@interface RLVirtualAccessoryTransport () {
    id<RLACCTransportClient> _client;
    NSLock *_writeLock;
    atomic_int _bridgeFD;
    atomic_bool _closed;
    dispatch_group_t _pump;
    void (^_eventHandler)(NSString *, NSDictionary *);
}
@end

@implementation RLVirtualAccessoryTransport

- (instancetype)initWithEventHandler:(void (^ _Nullable)(NSString *, NSDictionary<NSString *, id> *))handler
                               error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    atomic_init(&_bridgeFD, -1);
    atomic_init(&_closed, false);
    _writeLock = [NSLock new];
    _pump = dispatch_group_create();
    _eventHandler = [handler copy];
    BOOL initialized = NO;
    if (error) *error = nil;
    @try {
        static void *framework;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            framework = dlopen("/System/Library/PrivateFrameworks/CoreAccessories.framework/CoreAccessories",
                               RTLD_NOW | RTLD_LOCAL);
        });
        if (!framework) {
            if (error) *error = RLVAAError(RLVAAErrorIncompatible, @"找不到 CoreAccessories 框架");
            return nil;
        }
        Class cls = NSClassFromString(@"ACCTransportClient");
        if (!cls || !RLVAHasSignature(cls, @"sharedClient", @"@", @[])) {
            if (error) *error = RLVAAError(RLVAAErrorIncompatible, @"ACCTransportClient 類別或 +sharedClient 不可用");
            return nil;
        }
        _client = ((id (*)(id, SEL))objc_msgSend)(cls, NSSelectorFromString(@"sharedClient"));
        if (!_client) {
            if (error) *error = RLVAAError(RLVAAErrorIncompatible, @"+sharedClient 回 nil");
            return nil;
        }
        NSArray *signatures = @[
            @[@"createConnectionWithType:andIdentifier:", @"@", @[@"i", @"@"]],
            @[@"createEndpointWithTransportType:andProtocol:andIdentifier:andDataOutHandler:forConnectionWithUUID:publishConnection:",
              @"@", @[@"i", @"i", @"@", @"@?", @"@", @"B"]],
            @[@"publishConnectionWithUUID:", @"B", @[@"@"]],
            @[@"processIncomingData:forEndpointWithUUID:", @"B", @[@"@", @"@"]],
            @[@"destroyEndpointWithUUID:", @"B", @[@"@"]],
            @[@"destroyConnectionWithUUID:", @"B", @[@"@"]],
        ];
        for (NSArray *signature in signatures) {
            if (!RLVAHasSignature(_client, signature[0], signature[1], signature[2])) {
                if (error) *error = RLVAAError(RLVAAErrorIncompatible,
                    [NSString stringWithFormat:@"方法 ABI 不符：%@", signature[0]]);
                return nil;
            }
        }
        int pair[2];
        if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0) {
            if (error) *error = RLVAAError(RLVAAErrorTransient,
                [NSString stringWithFormat:@"建立本機橋接 socketpair 失敗：%s", strerror(errno)]);
            return nil;
        }
        _socket = [[RLVirtualStreamSocket alloc] initWithFileDescriptor:pair[0]];
        atomic_store(&_bridgeFD, pair[1]);
        int noSigPipe = 1;
        int sockBufSize = 65536;
        struct timeval timeout = {.tv_sec = 1, .tv_usec = 500000};
        setsockopt(pair[1], SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, sizeof(noSigPipe));
        setsockopt(pair[1], SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
        setsockopt(pair[1], SOL_SOCKET, SO_SNDBUF, &sockBufSize, sizeof(sockBufSize));
        setsockopt(pair[1], SOL_SOCKET, SO_RCVBUF, &sockBufSize, sizeof(sockBufSize));
        setsockopt(pair[0], SOL_SOCKET, SO_SNDBUF, &sockBufSize, sizeof(sockBufSize));
        setsockopt(pair[0], SOL_SOCKET, SO_RCVBUF, &sockBufSize, sizeof(sockBufSize));

        NSString *identifier = [@"com.yongshuai.carkitprobe.virtual."
            stringByAppendingString:NSUUID.UUID.UUIDString];
        __weak typeof(self) weakSelf = self;
        __block NSError *setupError = nil;
        // 建立序列化在 lifecycle 佇列上：嚴格排在前一傳輸的拆除之後。
        // connection 0＝Virtual、transport 5＝Generic、protocol 4＝iAP2
        // （探針批已在 iOS 15.8.8 真機以同組常數建會話成功）。
        dispatch_sync(RLVAALifecycleQueue(), ^{
            self->_connectionUUID = [self->_client createConnectionWithType:0 andIdentifier:identifier];
            if (!self->_connectionUUID) {
                setupError = RLVAAError(RLVAAErrorTransient, @"建立虛擬連線失敗（createConnection 回 nil）");
                return;
            }
            self->_endpointUUID = [self->_client createEndpointWithTransportType:5 andProtocol:4
                andIdentifier:identifier
                andDataOutHandler:^(NSString *connection, NSString *endpoint, NSData *data) {
                    [weakSelf receiveData:data];
                } forConnectionWithUUID:self->_connectionUUID publishConnection:NO];
            if (!self->_endpointUUID || ![self->_client publishConnectionWithUUID:self->_connectionUUID]) {
                setupError = RLVAAError(RLVAAErrorTransient, @"建立虛擬端點或 publish 失敗");
                return;
            }
        });
        if (setupError) {
            if (error) *error = setupError;
            return nil;
        }
        [self emit:@"virtual_accessory_published"
            fields:@{@"connection": _connectionUUID, @"endpoint": _endpointUUID}];

        // 泵線程：會話寫進橋接 fd 的位元組 → processIncomingData 送入端點。
        int pumpFD = pair[1];
        dispatch_group_async(_pump, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            uint8_t bytes[8192];
            for (;;) {
                ssize_t count = recv(pumpFD, bytes, sizeof(bytes), 0);
                if (count < 0 && errno == EINTR) continue;
                if (count <= 0) break;
                @autoreleasepool {
                    RLVirtualAccessoryTransport *transport = weakSelf;
                    if (!transport ||
                        ![transport forwardData:[NSData dataWithBytes:bytes length:(NSUInteger)count]]) break;
                }
            }
        });

        // 偵測來回：iAP2 偵測位元組寫入會話 socket、讀回原樣回送，
        // 確認 accessoryd 已接上這條端點（至多三試）。
        const uint8_t detectionBytes[] = {0xff, 0x55, 0x02, 0x00, 0xee, 0x10};
        NSData *detection = [NSData dataWithBytes:detectionBytes length:sizeof(detectionBytes)];
        BOOL detectionConfirmed = NO;
        NSError *lastDetectionError = nil;
        for (int attempt = 1; attempt <= 3; attempt++) {
            lastDetectionError = nil;
            if (![_socket writeData:detection timeout:1.5 error:&lastDetectionError]) break;
            BOOL timedOut = NO;
            NSData *echo = [_socket readExactLength:detection.length timeout:1.2
                                           timedOut:&timedOut error:&lastDetectionError];
            if ([echo isEqualToData:detection]) {
                detectionConfirmed = YES;
                break;
            }
            if (!timedOut && lastDetectionError) break;
        }
        if (!detectionConfirmed) {
            if (error) *error = lastDetectionError ?:
                RLVAAError(RLVAAErrorTransient, @"虛擬外設偵測未確認（accessoryd 未回送偵測位元組）");
            return nil;
        }
        [self emit:@"virtual_accessory_detection_confirmed" fields:@{}];
        initialized = YES;
        return self;
    } @catch (NSException *exception) {
        if (error) *error = RLVAAError(RLVAAErrorTransient, exception.reason ?: exception.name);
        return nil;
    } @finally {
        // 初始化失敗也要把已取得的端點與 fd 全數釋放；成功實例保留
        // socket 至 close／dealloc。
        if (!initialized) [self close];
    }
}

- (void)emit:(NSString *)event fields:(NSDictionary *)fields {
    if (_eventHandler) _eventHandler(event, fields);
}

/// 會話 → 裝置：把位元組送入端點；被拒即關 socket 讓會話層收尾。
- (BOOL)forwardData:(NSData *)data {
    if (atomic_load(&_closed)) return NO;
    BOOL accepted = [_client processIncomingData:data forEndpointWithUUID:_endpointUUID];
    if (!accepted) {
        [self emit:@"virtual_accessory_input_rejected" fields:@{}];
        [_socket close];
    }
    return accepted;
}

/// 裝置 → 會話：dataOut 回呼把位元組寫入橋接 fd（1.5 秒截止、
/// 寫鎖序列化）；失敗即關 socket 讓會話層收尾。
- (void)receiveData:(NSData *)data {
    if (![data isKindOfClass:NSData.class] || data.length == 0) return;
    if (atomic_load(&_closed)) return;
    [_writeLock lock];
    BOOL failed = NO;
    int fd = atomic_load(&_bridgeFD);
    if (!atomic_load(&_closed) && fd >= 0) {
        const uint8_t *bytes = data.bytes;
        NSUInteger offset = 0;
        CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + 1.5;
        while (offset < data.length && !atomic_load(&_closed)) {
            ssize_t count = send(fd, bytes + offset, data.length - offset, 0);
            if (count > 0) {
                offset += (NSUInteger)count;
                continue;
            }
            if (count < 0 && errno == EINTR) continue;
            if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
                if (CFAbsoluteTimeGetCurrent() < deadline) continue;
            }
            failed = YES;
            break;
        }
    }
    [_writeLock unlock];
    if (failed && !atomic_load(&_closed)) {
        [self emit:@"virtual_accessory_output_failed" fields:@{}];
        [_socket close];
    }
}

- (void)close {
    bool expected = false;
    if (!atomic_compare_exchange_strong(&_closed, &expected, true)) return;
    int fd = atomic_exchange(&_bridgeFD, -1);
    [_socket close];
    if (fd >= 0) shutdown(fd, SHUT_RDWR);

    // 拆除序列化在 lifecycle 佇列上：等泵線程收尾、等進行中的
    // receiveData 寫入退出，才拆 endpoint／connection 並關 fd；
    // 後建的傳輸會排在這之後。
    id<RLACCTransportClient> client = _client;
    NSString *endpoint = _endpointUUID;
    NSString *connection = _connectionUUID;
    dispatch_group_t pump = _pump;
    NSLock *writeLock = _writeLock;
    void (^handler)(NSString *, NSDictionary *) = _eventHandler;
    dispatch_async(RLVAALifecycleQueue(), ^{
        dispatch_group_wait(pump, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)));
        [writeLock lock];
        [writeLock unlock];
        @try {
            BOOL endpointRemoved = NO;
            @try {
                endpointRemoved = !endpoint || [client destroyEndpointWithUUID:endpoint];
            } @finally {
                BOOL connectionRemoved = !connection || [client destroyConnectionWithUUID:connection];
                if (handler) {
                    handler(@"virtual_accessory_closed",
                            @{@"endpoint_removed": @(endpointRemoved),
                              @"connection_removed": @(connectionRemoved)});
                }
            }
        } @catch (NSException *exception) {
            if (handler) {
                handler(@"virtual_accessory_cleanup_error",
                        @{@"detail": exception.reason ?: exception.name});
            }
        } @finally {
            if (fd >= 0) close(fd);
        }
    });
}

- (void)dealloc { [self close]; }

@end
