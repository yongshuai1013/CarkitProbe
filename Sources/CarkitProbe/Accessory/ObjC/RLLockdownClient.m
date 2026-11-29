#import "RLLockdownClient.h"
#import "RLASN1DER.h"
#import <arpa/inet.h>

static const uint32_t kRLMaxPlistPacketSize = 4 * 1024 * 1024;
static NSString *const kRLLockdownLabel = @"CarkitProbe";

static NSError *RLLockdownErr(RLErrorCode code, NSString *message) {
    return [NSError errorWithDomain:RLErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

@implementation RLLockdownClient {
    RLTLSSocket *_socket;
    RLPairingRecord *_pairingRecord;
    NSArray *_sslCertificates;
    RLLockdownEventBlock _logHandler;
}

- (void)emit:(NSString *)event details:(NSDictionary<NSString *, id> *)details {
    if (_logHandler) {
        _logHandler(event, details ?: @{});
    }
}

- (nullable instancetype)initConnectedToHost:(NSString *)host
                                        port:(uint16_t)port
                               pairingRecord:(RLPairingRecord *)pairingRecord
                                     timeout:(NSTimeInterval)timeout
                                  logHandler:(nullable RLLockdownEventBlock)logHandler
                                       error:(NSError * _Nullable * _Nullable)error {
    self = [super init];
    if (!self) return nil;

    _host = [host copy];
    _port = port;
    _pairingRecord = pairingRecord;
    _logHandler = [logHandler copy];

    _sslCertificates = [pairingRecord copySSLCertificateArrayWithError:error];
    if (!_sslCertificates) {
        return nil;
    }

    _socket = [[RLTLSSocket alloc] initConnectedToHost:host port:port timeout:timeout error:error];
    if (!_socket) {
        return nil;
    }
    [self emit:@"lockdown_connected" details:@{@"host": host, @"port": @(port)}];

    // 1. QueryType sanity handshake
    NSDictionary *qtResp = [self sendPlistRequest:@{
        @"Label": kRLLockdownLabel,
        @"Request": @"QueryType",
    } timeout:timeout error:error];
    if (!qtResp) {
        [_socket close];
        return nil;
    }
    NSString *lockdownType = [qtResp[@"Type"] isKindOfClass:[NSString class]] ? qtResp[@"Type"] : @"";
    if (![lockdownType isEqualToString:@"com.apple.mobile.lockdown"]) {
        [_socket close];
        if (error) {
            *error = RLLockdownErr(RLErrorLockdownProtocol,
                                   [NSString stringWithFormat:@"Unexpected lockdown QueryType: %@", lockdownType]);
        }
        return nil;
    }

    // 2. StartSession
    NSDictionary *startSessionReq = @{
        @"Label": kRLLockdownLabel,
        @"Request": @"StartSession",
        @"HostID": pairingRecord.hostID,
        @"SystemBUID": pairingRecord.systemBUID,
    };
    NSDictionary *sessionResp = [self sendPlistRequest:startSessionReq timeout:timeout error:error];
    if (!sessionResp) {
        [_socket close];
        return nil;
    }
    if (sessionResp[@"Error"]) {
        [_socket close];
        if (error) {
            *error = RLLockdownErr(RLErrorLockdownRejected,
                                   [NSString stringWithFormat:@"lockdownd StartSession rejected: %@", sessionResp[@"Error"]]);
        }
        return nil;
    }

    _sessionID = [sessionResp[@"SessionID"] isKindOfClass:[NSString class]] ? [sessionResp[@"SessionID"] copy] : nil;
    BOOL enableSSL = [sessionResp[@"EnableSessionSSL"] isKindOfClass:[NSNumber class]]
        ? [sessionResp[@"EnableSessionSSL"] boolValue]
        : NO;

    [self emit:@"lockdown_session_started" details:@{@"ssl": @(enableSSL)}];

    // 3. Upgrade lockdownd control socket to TLS (STARTTLS) with peer certificate pinning
    if (enableSSL) {
        SecCertificateRef rootCert = [pairingRecord copyRootCertificate];
        SecCertificateRef deviceCert = [pairingRecord copyDeviceCertificate];
        BOOL upgraded = [_socket upgradeToTLSWithCertificates:_sslCertificates
                                              rootCertificate:rootCert
                                            deviceCertificate:deviceCert
                                                      timeout:timeout
                                                        error:error];
        if (rootCert) CFRelease(rootCert);
        if (deviceCert) CFRelease(deviceCert);
        if (!upgraded) {
            [_socket close];
            return nil;
        }
        [self emit:@"lockdown_tls_upgraded" details:@{}];
    }

    return self;
}

- (nullable RLTLSSocket *)startService:(NSString *)serviceName
                               timeout:(NSTimeInterval)timeout
                                 error:(NSError * _Nullable * _Nullable)error {
    NSMutableDictionary *req = [@{
        @"Label": kRLLockdownLabel,
        @"Request": @"StartService",
        @"Service": serviceName,
    } mutableCopy];
    if (_pairingRecord.escrowBag.length > 0) {
        req[@"EscrowBag"] = _pairingRecord.escrowBag;
    }

    NSDictionary *resp = [self sendPlistRequest:req timeout:timeout error:error];
    if (!resp) {
        return nil;
    }
    if (resp[@"Error"]) {
        if (error) {
            *error = RLLockdownErr(RLErrorLockdownRejected,
                                   [NSString stringWithFormat:@"StartService(%@) rejected: %@",
                                    serviceName, resp[@"Error"]]);
        }
        return nil;
    }

    NSNumber *portNum = [resp[@"Port"] isKindOfClass:[NSNumber class]] ? resp[@"Port"] : nil;
    if (!portNum || portNum.intValue <= 0 || portNum.intValue > 65535) {
        if (error) {
            *error = RLLockdownErr(RLErrorLockdownProtocol, @"StartService response missing valid Port");
        }
        return nil;
    }

    uint16_t servicePort = (uint16_t)portNum.unsignedShortValue;
    BOOL enableServiceSSL = [resp[@"EnableServiceSSL"] isKindOfClass:[NSNumber class]]
        ? [resp[@"EnableServiceSSL"] boolValue]
        : NO;

    [self emit:@"lockdown_service_started"
       details:@{@"service": serviceName, @"port": @(servicePort), @"ssl": @(enableServiceSSL)}];

    RLTLSSocket *serviceSocket = [[RLTLSSocket alloc] initConnectedToHost:self.host
                                                                     port:servicePort
                                                                  timeout:timeout
                                                                    error:error];
    if (!serviceSocket) {
        return nil;
    }

    if (enableServiceSSL) {
        // 消去槍（ddi-tls-desk §7 第 3 槍）：服務連線的客戶端呈現改探針形
        // ——證書陣列只帶 [identity]、不帶 RootCertificate；控制連線照舊
        // 用 _sslCertificates（含根憑證）。分 H4（服務端點挑呈現）與 H1。
        NSArray *serviceCertificates = [_pairingRecord copySSLIdentityOnlyArrayWithError:error];
        if (!serviceCertificates) {
            [serviceSocket close];
            return nil;
        }
        [self emit:@"lockdown_service_client_chain"
           details:@{@"service": serviceName,
                     @"certificates": @(serviceCertificates.count),
                     @"shape": @"identity-only"}];
        SecCertificateRef rootCert = [_pairingRecord copyRootCertificate];
        SecCertificateRef deviceCert = [_pairingRecord copyDeviceCertificate];
        BOOL upgraded = [serviceSocket upgradeToTLSWithCertificates:serviceCertificates
                                                    rootCertificate:rootCert
                                                  deviceCertificate:deviceCert
                                                            timeout:timeout
                                                              error:error];
        if (rootCert) CFRelease(rootCert);
        if (deviceCert) CFRelease(deviceCert);
        if (!upgraded) {
            [serviceSocket close];
            return nil;
        }
        [self emit:@"lockdown_service_tls_upgraded" details:@{@"service": serviceName}];
    }

    // 握手尾段量測（0.7.2）：服務 socket 第一讀前的傳輸層探測事件
    // 轉進本客戶端的 lockdown 事件通道，並補上服務名；socket 本體
    // 只負責探測與留存，不知服務名也不知日誌去向。
    __weak RLLockdownClient *weakSelf = self;
    serviceSocket.eventHandler = ^(NSString *event, NSDictionary<NSString *, id> *details) {
        RLLockdownClient *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        NSMutableDictionary *merged = [details mutableCopy];
        merged[@"service"] = serviceName;
        [strongSelf emit:event details:merged];
    };

    return serviceSocket;
}

- (nullable NSDictionary *)sendPlistRequest:(NSDictionary *)request
                                    timeout:(NSTimeInterval)timeout
                                      error:(NSError * _Nullable * _Nullable)error {
    NSError *serErr = nil;
    NSData *xmlData = [NSPropertyListSerialization dataWithPropertyList:request
                                                                 format:NSPropertyListXMLFormat_v1_0
                                                                options:0
                                                                  error:&serErr];
    if (!xmlData) {
        if (error) *error = serErr ?: RLLockdownErr(RLErrorLockdownProtocol, @"Failed to serialize lockdown plist");
        return nil;
    }

    uint32_t netLen = htonl((uint32_t)xmlData.length);
    NSMutableData *framed = [NSMutableData dataWithCapacity:4 + xmlData.length];
    [framed appendBytes:&netLen length:4];
    [framed appendData:xmlData];

    if (![_socket writeData:framed timeout:timeout error:error]) {
        return nil;
    }

    BOOL timedOut = NO;
    NSData *lenHeader = [_socket readExactLength:4 timeout:timeout timedOut:&timedOut error:error];
    if (!lenHeader) {
        if (timedOut && error) {
            *error = RLLockdownErr(RLErrorSocketTimeout, @"Timed out waiting for lockdown response header");
        }
        return nil;
    }

    uint32_t rawLen = 0;
    [lenHeader getBytes:&rawLen length:4];
    uint32_t payloadLen = ntohl(rawLen);
    if (payloadLen == 0 || payloadLen > kRLMaxPlistPacketSize) {
        if (error) {
            *error = RLLockdownErr(RLErrorLockdownProtocol,
                                   [NSString stringWithFormat:@"Invalid lockdown response length: %u", payloadLen]);
        }
        return nil;
    }

    NSData *payload = [_socket readExactLength:payloadLen timeout:timeout timedOut:&timedOut error:error];
    if (!payload) {
        if (timedOut && error) {
            *error = RLLockdownErr(RLErrorSocketTimeout, @"Timed out waiting for lockdown response payload");
        }
        return nil;
    }

    id parsed = [NSPropertyListSerialization propertyListWithData:payload
                                                          options:NSPropertyListImmutable
                                                           format:NULL
                                                            error:&serErr];
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        if (error) {
            *error = serErr ?: RLLockdownErr(RLErrorLockdownProtocol, @"Lockdown response is not a plist dictionary");
        }
        return nil;
    }
    return (NSDictionary *)parsed;
}

- (void)cancel {
    [_socket close];
}

- (void)close {
    if (_socket && !_socket.isClosed && _sessionID.length > 0) {
        NSDictionary *stopReq = @{
            @"Label": kRLLockdownLabel,
            @"Request": @"StopSession",
            @"SessionID": _sessionID,
        };
        (void)[self sendPlistRequest:stopReq timeout:1.0 error:nil];
    }
    _sessionID = nil;
    [_socket close];
}

- (void)dealloc {
    [_socket close];
}

@end
