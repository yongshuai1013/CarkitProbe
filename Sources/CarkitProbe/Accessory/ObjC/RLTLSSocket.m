#import "RLTLSSocket.h"
#import "RLASN1DER.h"
#import <Security/Security.h>
#import <Security/SecureTransport.h>
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <netdb.h>
#import <netinet/tcp.h>
#import <poll.h>
#import <stdatomic.h>
#import <sys/socket.h>
#import <unistd.h>

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static NSError *RLSockError(RLErrorCode code, NSString *message) {
    return [NSError errorWithDomain:RLErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

// errno 留存（ddi-tls-desk §6 盲點）：RLSSLReadFunc 以 errSSLClosedAbort
// 收尾時，把底層 errno 記在這一格，供 readExactLength 組錯誤訊息時帶出
// ——-9806 本身分不出 ECONNRESET／EPIPE／ETIMEDOUT。語意：-1＝本次回調
// 未記錄（未知）；0＝本機主動關閉（_closedFlag／fd<0，無 errno 可言）；
// >0＝該次硬錯誤的 errno 值。每次進 RLSSLReadFunc 先重置為 -1。
static __thread int RLLastReadAbortErrno = -1;

@interface RLTLSSocket () {
@package
    atomic_int _fd;
    int _wakePipe[2];
    atomic_bool _closedFlag;
    atomic_bool _nudgedFlag;
    SSLContextRef _sslContext;
    CFAbsoluteTime _ioDeadline;
    NSMutableData *_readBuffer;
    // 握手尾段量測（0.7.2，-9806 格）：SSLHandshake 成功返回的時刻，
    // 與第一讀之前 MSG_PEEK 探測的留存結果。peek 語意：>0＝有資料待讀、
    // 0＝對端 FIN、-1＝探測當下出錯（errno 另存）、-2＝無 fd 可探。
    CFAbsoluteTime _handshakeCompletedAt;
    BOOL _firstReadProbeDone;
    long _firstReadProbePeek;
    int _firstReadProbeErrno;
    double _firstReadProbeIntervalMs;
}
@end

static BOOL RLVerifyPeerTrust(SSLContextRef ctx,
                              SecCertificateRef _Nullable rootCert,
                              SecCertificateRef _Nullable deviceCert,
                              NSError * _Nullable * _Nullable error) {
    if (!rootCert && !deviceCert) {
        return YES;
    }

    SecTrustRef peerTrust = NULL;
    OSStatus st = SSLCopyPeerTrust(ctx, &peerTrust);
    if (st != errSecSuccess || !peerTrust) {
        if (error) {
            *error = RLSockError(RLErrorTLSHandshake, @"Missing peer TLS trust during lockdown handshake");
        }
        return NO;
    }

    CFArrayRef chain = SecTrustCopyCertificateChain(peerTrust);
    CFIndex count = chain ? CFArrayGetCount(chain) : 0;
    if (count == 0) {
        if (chain) CFRelease(chain);
        CFRelease(peerTrust);
        if (error) {
            *error = RLSockError(RLErrorTLSHandshake, @"Peer presented no TLS certificate");
        }
        return NO;
    }

    if (deviceCert) {
        SecCertificateRef peerLeaf = (SecCertificateRef)CFArrayGetValueAtIndex(chain, 0);
        SecKeyRef peerKey = peerLeaf ? SecCertificateCopyKey(peerLeaf) : NULL;
        SecKeyRef expectedKey = SecCertificateCopyKey(deviceCert);
        NSData *peerKeyData = peerKey ? CFBridgingRelease(SecKeyCopyExternalRepresentation(peerKey, NULL)) : nil;
        NSData *expectedKeyData = expectedKey ? CFBridgingRelease(SecKeyCopyExternalRepresentation(expectedKey, NULL)) : nil;
        if (peerKey) CFRelease(peerKey);
        if (expectedKey) CFRelease(expectedKey);
        CFRelease(chain);
        CFRelease(peerTrust);

        if (peerKeyData.length > 0 && [peerKeyData isEqualToData:expectedKeyData]) {
            return YES;
        }
        if (error) {
            *error = RLSockError(RLErrorTLSHandshake, @"Lockdown server certificate public key mismatch");
        }
        return NO;
    }

    CFRelease(chain);
    SecPolicyRef policy = SecPolicyCreateBasicX509();
    if (policy) {
        SecTrustSetPolicies(peerTrust, policy);
        CFRelease(policy);
    }
    NSArray *anchors = @[(__bridge id)rootCert];
    SecTrustSetAnchorCertificates(peerTrust, (__bridge CFArrayRef)anchors);
    SecTrustSetAnchorCertificatesOnly(peerTrust, true);

    CFErrorRef trustErr = NULL;
    BOOL trusted = SecTrustEvaluateWithError(peerTrust, &trustErr);
    CFRelease(peerTrust);
    if (!trusted) {
        NSError *nsErr = CFBridgingRelease(trustErr);
        if (error) {
            *error = RLSockError(RLErrorTLSHandshake,
                                 [NSString stringWithFormat:@"Lockdown server trust failed: %@", nsErr.localizedDescription ?: @"untrusted"]);
        }
        return NO;
    }
    return YES;
}

static int RLPollFD(int fd, int wakeFD, const atomic_bool *closedFlag, short events, CFAbsoluteTime deadline) {
    while (1) {
        CFAbsoluteTime remaining = deadline - CFAbsoluteTimeGetCurrent();
        if (remaining <= 0) {
            return 0; // timeout
        }
        int timeoutMs = (int)MIN(remaining * 1000.0, 30000.0);
        if (timeoutMs < 1) timeoutMs = 1;

        struct pollfd fds[2];
        fds[0].fd = fd;
        fds[0].events = events;
        fds[0].revents = 0;

        nfds_t nfds = 1;
        if (wakeFD >= 0) {
            fds[1].fd = wakeFD;
            fds[1].events = POLLIN;
            fds[1].revents = 0;
            nfds = 2;
        }

        int rc = poll(fds, nfds, timeoutMs);
        if (rc < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (rc == 0) {
            if (CFAbsoluteTimeGetCurrent() >= deadline) return 0;
            continue;
        }
        if (nfds == 2 && (fds[1].revents & (POLLIN | POLLHUP | POLLERR))) {
            if (closedFlag && atomic_load(closedFlag)) {
                errno = ECANCELED;
                return -2; // cancelled via close
            }
            // Drain transient nudge wakeups and wake caller cleanly.
            uint8_t drain[64];
            while (read(wakeFD, drain, sizeof(drain)) > 0) {}
            return 0;
        }
        if (fds[0].revents & (POLLERR | POLLNVAL)) {
            int soErr = 0;
            socklen_t len = sizeof(soErr);
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len);
            errno = soErr ?: EIO;
            return -1;
        }
        return 1;
    }
}

static OSStatus RLSSLReadFunc(SSLConnectionRef connection, void *data, size_t *dataLength) {
    RLTLSSocket *sock = (__bridge RLTLSSocket *)connection;
    size_t requested = *dataLength;
    *dataLength = 0;
    RLLastReadAbortErrno = -1;

    int fd = atomic_load(&sock->_fd);
    if (atomic_load(&sock->_closedFlag) || fd < 0) {
        RLLastReadAbortErrno = 0;
        return errSSLClosedAbort;
    }

    uint8_t *buf = (uint8_t *)data;
    size_t totalRead = 0;

    while (totalRead < requested) {
        if (atomic_load(&sock->_closedFlag)) {
            *dataLength = totalRead;
            RLLastReadAbortErrno = 0;
            return errSSLClosedAbort;
        }

        ssize_t n = recv(fd, buf + totalRead, requested - totalRead, 0);
        if (n > 0) {
            totalRead += (size_t)n;
            continue;
        }
        if (n == 0) {
            *dataLength = totalRead;
            return totalRead > 0 ? errSecSuccess : errSSLClosedGraceful;
        }
        if (errno == EINTR) continue;
        if (errno == EAGAIN || errno == EWOULDBLOCK) {
            int ready = RLPollFD(fd, sock->_wakePipe[0], &sock->_closedFlag, POLLIN, sock->_ioDeadline);
            if (ready > 0) continue;
            *dataLength = totalRead;
            if (ready == 0) return errSSLWouldBlock;
            // ready<0：-1 時 errno 為 RLPollFD 帶回的 SO_ERROR／poll errno；
            // -2（被 close 喚醒）時 RLPollFD 已把 errno 設為 ECANCELED。
            RLLastReadAbortErrno = errno;
            return errSSLClosedAbort;
        }
        RLLastReadAbortErrno = errno;
        *dataLength = totalRead;
        return errSSLClosedAbort;
    }

    *dataLength = totalRead;
    return errSecSuccess;
}

static OSStatus RLSSLWriteFunc(SSLConnectionRef connection, const void *data, size_t *dataLength) {
    RLTLSSocket *sock = (__bridge RLTLSSocket *)connection;
    size_t requested = *dataLength;
    *dataLength = 0;

    int fd = atomic_load(&sock->_fd);
    if (atomic_load(&sock->_closedFlag) || fd < 0) {
        return errSSLClosedAbort;
    }

    const uint8_t *buf = (const uint8_t *)data;
    size_t totalWritten = 0;

    while (totalWritten < requested) {
        if (atomic_load(&sock->_closedFlag)) {
            *dataLength = totalWritten;
            return errSSLClosedAbort;
        }

        ssize_t n = send(fd, buf + totalWritten, requested - totalWritten, 0);
        if (n > 0) {
            totalWritten += (size_t)n;
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            int ready = RLPollFD(fd, sock->_wakePipe[0], &sock->_closedFlag, POLLOUT, sock->_ioDeadline);
            if (ready > 0) continue;
            *dataLength = totalWritten;
            if (ready == 0) return errSSLWouldBlock;
            return errSSLClosedAbort;
        }
        *dataLength = totalWritten;
        return errSSLClosedAbort;
    }

    *dataLength = totalWritten;
    return errSecSuccess;
}

@implementation RLTLSSocket

- (instancetype)initWithFileDescriptor:(int)fd {
    self = [super init];
    if (!self) return nil;

    atomic_init(&_fd, fd);
    _wakePipe[0] = -1;
    _wakePipe[1] = -1;
    if (pipe(_wakePipe) == 0) {
        fcntl(_wakePipe[0], F_SETFL, O_NONBLOCK);
        fcntl(_wakePipe[1], F_SETFL, O_NONBLOCK);
    }

    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }

    atomic_init(&_closedFlag, false);
    atomic_init(&_nudgedFlag, false);
    _sslContext = NULL;
    _readBuffer = [NSMutableData data];
    return self;
}

- (nullable instancetype)initConnectedToHost:(NSString *)host
                                        port:(uint16_t)port
                                     timeout:(NSTimeInterval)timeout
                                       error:(NSError * _Nullable * _Nullable)error {
    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_family = AF_UNSPEC;

    char portStr[16];
    snprintf(portStr, sizeof(portStr), "%u", (unsigned)port);

    struct addrinfo *res = NULL;
    int gai = getaddrinfo(host.UTF8String, portStr, &hints, &res);
    if (gai != 0 || !res) {
        if (error) {
            *error = RLSockError(RLErrorSocketConnect,
                                 [NSString stringWithFormat:@"Cannot resolve %@:%u (%s)",
                                  host, port, gai_strerror(gai)]);
        }
        return nil;
    }

    int sockfd = -1;
    int lastErrno = ECONNREFUSED;
    CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + MAX(timeout, 0.5);

    for (struct addrinfo *p = res; p != NULL; p = p->ai_next) {
        int fd = socket(p->ai_family, p->ai_socktype, p->ai_protocol);
        if (fd < 0) {
            lastErrno = errno;
            continue;
        }
        int one = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
        int flags = fcntl(fd, F_GETFL, 0);
        if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);

        int rc = connect(fd, p->ai_addr, p->ai_addrlen);
        if (rc == 0) {
            sockfd = fd;
            break;
        }
        if (errno == EINPROGRESS) {
            int ready = RLPollFD(fd, -1, NULL, POLLOUT, deadline);
            if (ready > 0) {
                int soErr = 0;
                socklen_t len = sizeof(soErr);
                if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0 && soErr == 0) {
                    sockfd = fd;
                    break;
                }
                lastErrno = soErr ?: ECONNREFUSED;
            } else if (ready == 0) {
                lastErrno = ETIMEDOUT;
            } else {
                lastErrno = errno;
            }
        } else {
            lastErrno = errno;
        }
        close(fd);
    }

    freeaddrinfo(res);

    if (sockfd < 0) {
        if (error) {
            NSString *hint = (lastErrno == ETIMEDOUT || lastErrno == EHOSTUNREACH || lastErrno == ENETUNREACH)
                ? @" (Check that LocalDevVPN / loopback VPN is active)"
                : @"";
            *error = RLSockError(RLErrorSocketConnect,
                                 [NSString stringWithFormat:@"Connect to %@:%u failed: %s%@",
                                  host, port, strerror(lastErrno), hint]);
        }
        return nil;
    }

    return [self initWithFileDescriptor:sockfd];
}

- (void)dealloc {
    [self close];
    if (_sslContext) {
        CFRelease(_sslContext);
        _sslContext = NULL;
    }
    int fd = atomic_exchange(&_fd, -1);
    if (fd >= 0) {
        close(fd);
    }
    if (_wakePipe[0] >= 0) {
        close(_wakePipe[0]);
        _wakePipe[0] = -1;
    }
    if (_wakePipe[1] >= 0) {
        close(_wakePipe[1]);
        _wakePipe[1] = -1;
    }
}

- (BOOL)isTLSActive {
    return _sslContext != NULL;
}

- (BOOL)isClosed {
    return atomic_load(&_closedFlag);
}

- (BOOL)upgradeToTLSWithCertificates:(NSArray *)certificates
                             timeout:(NSTimeInterval)timeout
                               error:(NSError * _Nullable * _Nullable)error {
    return [self upgradeToTLSWithCertificates:certificates
                              rootCertificate:NULL
                            deviceCertificate:NULL
                                      timeout:timeout
                                        error:error];
}

- (BOOL)upgradeToTLSWithCertificates:(NSArray *)certificates
                     rootCertificate:(nullable SecCertificateRef)rootCertificate
                   deviceCertificate:(nullable SecCertificateRef)deviceCertificate
                             timeout:(NSTimeInterval)timeout
                               error:(NSError * _Nullable * _Nullable)error {
    if (self.isClosed) {
        if (error) *error = RLSockError(RLErrorSocketClosed, @"Socket is closed");
        return NO;
    }
    if (_sslContext) {
        return YES;
    }

    SSLContextRef ctx = SSLCreateContext(kCFAllocatorDefault, kSSLClientSide, kSSLStreamType);
    if (!ctx) {
        if (error) *error = RLSockError(RLErrorTLSHandshake, @"Failed to allocate SSLContext");
        return NO;
    }

    OSStatus st = SSLSetIOFuncs(ctx, RLSSLReadFunc, RLSSLWriteFunc);
    if (st == errSecSuccess) st = SSLSetConnection(ctx, (__bridge SSLConnectionRef)self);
    if (st == errSecSuccess) st = SSLSetProtocolVersionMin(ctx, kTLSProtocol12);
    if (st == errSecSuccess) st = SSLSetSessionOption(ctx, kSSLSessionOptionBreakOnServerAuth, true);
    if (st == errSecSuccess && certificates.count > 0) {
        st = SSLSetCertificate(ctx, (__bridge CFArrayRef)certificates);
    }

    if (st != errSecSuccess) {
        CFRelease(ctx);
        if (error) {
            *error = RLSockError(RLErrorTLSHandshake,
                                 [NSString stringWithFormat:@"TLS configuration failed (OSStatus %d)", (int)st]);
        }
        return NO;
    }

    _ioDeadline = CFAbsoluteTimeGetCurrent() + MAX(timeout, 1.0);
    while (1) {
        st = SSLHandshake(ctx);
        if (st == errSecSuccess) {
            break;
        }
        if (st == -9841) { // errSSLServerAuthCompleted（新版 SDK 已移除常數名，比照探針修復一改字面值）
            if (!RLVerifyPeerTrust(ctx, rootCertificate, deviceCertificate, error)) {
                CFRelease(ctx);
                return NO;
            }
            continue;
        }
        if (st == errSSLWouldBlock) {
            if (CFAbsoluteTimeGetCurrent() >= _ioDeadline) {
                CFRelease(ctx);
                if (error) *error = RLSockError(RLErrorTLSHandshake, @"TLS handshake timed out");
                return NO;
            }
            continue;
        }
        CFRelease(ctx);
        if (error) {
            *error = RLSockError(RLErrorTLSHandshake,
                                 [NSString stringWithFormat:@"TLS handshake failed (OSStatus %d)", (int)st]);
        }
        return NO;
    }

    _sslContext = ctx;
    _handshakeCompletedAt = CFAbsoluteTimeGetCurrent();
    return YES;
}

// 握手尾段探測（0.7.2，-9806 格）：第一讀（首次 SSLRead）之前，對
// 底層 fd 做一次非阻塞 MSG_PEEK（1 byte、不消費），把傳輸層當下
// 狀態留存並發事件。0.7.1 場證顯示出事那次 SSLRead 根本沒呼叫到
// 傳輸讀取回調就回 errSSLClosedAbort（RLLastReadAbortErrno 全程
// -1），指向 SSL 層在握手尾段已把連線標成中止；此探測讓下一場能
// 三分：peek=0＝對端 FIN、peek=-1 且 errno=ECONNRESET＝對端 RST、
// peek>0 或 errno=EAGAIN＝傳輸層還活著、屬 SSL 層內部中止。
// 只量測、不改任何 I/O 行為；每條 TLS 連線只做一次。
- (void)runFirstReadProbeIfNeeded {
    if (_firstReadProbeDone || !_sslContext) {
        return;
    }
    _firstReadProbeDone = YES;

    int fd = atomic_load(&_fd);
    long peek = -2;
    int probeErrno = 0;
    if (fd >= 0) {
        uint8_t byte = 0;
        ssize_t n = recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT);
        if (n >= 0) {
            peek = (long)n;
        } else {
            peek = -1;
            probeErrno = errno;
        }
    }
    _firstReadProbePeek = peek;
    _firstReadProbeErrno = probeErrno;
    _firstReadProbeIntervalMs = (_handshakeCompletedAt > 0)
        ? (CFAbsoluteTimeGetCurrent() - _handshakeCompletedAt) * 1000.0
        : -1.0;

    if (self.eventHandler) {
        self.eventHandler(@"lockdown_service_first_read_probe", @{
            @"peek": @(_firstReadProbePeek),
            @"errno": @(_firstReadProbeErrno),
            @"interval_ms": @(_firstReadProbeIntervalMs),
        });
    }
}

- (BOOL)writeData:(NSData *)data
          timeout:(NSTimeInterval)timeout
            error:(NSError * _Nullable * _Nullable)error {
    if (self.isClosed) {
        if (error) *error = RLSockError(RLErrorSocketClosed, @"Socket is closed");
        return NO;
    }
    if (data.length == 0) return YES;

    _ioDeadline = CFAbsoluteTimeGetCurrent() + MAX(timeout, 0.1);
    const uint8_t *bytes = data.bytes;
    size_t offset = 0;
    size_t total = data.length;

    while (offset < total) {
        if (self.isClosed) {
            if (error) *error = RLSockError(RLErrorSocketClosed, @"Socket closed during write");
            return NO;
        }

        if (_sslContext) {
            size_t processed = 0;
            OSStatus st = SSLWrite(_sslContext, bytes + offset, total - offset, &processed);
            offset += processed;
            if (st == errSecSuccess) continue;
            if (st == errSSLWouldBlock) {
                if (CFAbsoluteTimeGetCurrent() >= _ioDeadline) {
                    if (error) *error = RLSockError(RLErrorSocketTimeout, @"TLS write timed out");
                    return NO;
                }
                continue;
            }
            if (error) {
                *error = RLSockError(RLErrorSocketIO,
                                     [NSString stringWithFormat:@"TLS write failed (OSStatus %d)", (int)st]);
            }
            return NO;
        } else {
            int fd = atomic_load(&_fd);
            if (fd < 0) {
                if (error) *error = RLSockError(RLErrorSocketClosed, @"Socket is closed");
                return NO;
            }
            ssize_t n = send(fd, bytes + offset, total - offset, 0);
            if (n > 0) {
                offset += (size_t)n;
                continue;
            }
            if (n < 0 && errno == EINTR) continue;
            if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
                int ready = RLPollFD(fd, _wakePipe[0], &_closedFlag, POLLOUT, _ioDeadline);
                if (ready > 0) continue;
                if (ready == 0) {
                    if (CFAbsoluteTimeGetCurrent() < _ioDeadline) {
                        continue;
                    }
                    if (error) *error = RLSockError(RLErrorSocketTimeout, @"Socket write timed out");
                } else {
                    if (error) *error = RLSockError(RLErrorSocketClosed, @"Socket closed during write");
                }
                return NO;
            }
            if (error) {
                *error = RLSockError(RLErrorSocketIO,
                                     [NSString stringWithFormat:@"Socket write failed: %s", strerror(errno)]);
            }
            return NO;
        }
    }
    return YES;
}

- (nullable NSData *)readExactLength:(NSUInteger)length
                             timeout:(NSTimeInterval)timeout
                            timedOut:(BOOL * _Nullable)timedOut
                               error:(NSError * _Nullable * _Nullable)error {
    if (timedOut) *timedOut = NO;
    if (length == 0) return [NSData data];

    if (_readBuffer.length >= length) {
        NSData *slice = [_readBuffer subdataWithRange:NSMakeRange(0, length)];
        [_readBuffer replaceBytesInRange:NSMakeRange(0, length) withBytes:NULL length:0];
        return slice;
    }

    if (self.isClosed) {
        if (error) *error = RLSockError(RLErrorSocketClosed, @"Socket is closed");
        return nil;
    }

    _ioDeadline = CFAbsoluteTimeGetCurrent() + MAX(timeout, 0.001);
    uint8_t scratch[4096];

    while (_readBuffer.length < length) {
        if (self.isClosed) {
            if (error) *error = RLSockError(RLErrorSocketClosed, @"Socket closed during read");
            return nil;
        }

        size_t need = MIN(length - _readBuffer.length, sizeof(scratch));

        if (_sslContext) {
            [self runFirstReadProbeIfNeeded];
            size_t processed = 0;
            OSStatus st = SSLRead(_sslContext, scratch, need, &processed);
            if (processed > 0) {
                [_readBuffer appendBytes:scratch length:processed];
            }
            if (st == errSecSuccess) continue;
            if (st == errSSLWouldBlock) {
                if (_readBuffer.length >= length) break;
                if (CFAbsoluteTimeGetCurrent() >= _ioDeadline ||
                    (_readBuffer.length == 0 && atomic_exchange(&_nudgedFlag, false))) {
                    if (timedOut) *timedOut = YES;
                    return nil;
                }
                continue;
            }
            if (st == errSSLClosedGraceful || st == errSSLClosedNoNotify) {
                if (error) *error = RLSockError(RLErrorSocketClosed, @"Peer closed TLS stream");
                return nil;
            }
            if (error) {
                // errno 留存（ddi-tls-desk §6）：把 RLSSLReadFunc 記下的
                // 底層 errno 帶進訊息，讓 -9806 在日誌上分得出成因。
                // 0.7.2 補：若回調全程沒被呼叫到（errno 留存仍 -1），
                // 改帶握手尾段探測結果（no-io: peek/errno），分對端
                // RST／FIN 與 SSL 層內部中止。
                NSString *message;
                if (st == errSSLClosedAbort && RLLastReadAbortErrno < 0 && _firstReadProbeDone) {
                    message = [NSString stringWithFormat:@"TLS read failed (OSStatus %d, no-io: peek=%ld errno=%d)",
                               (int)st, _firstReadProbePeek, _firstReadProbeErrno];
                } else if (RLLastReadAbortErrno > 0) {
                    message = [NSString stringWithFormat:@"TLS read failed (OSStatus %d, errno %d: %s)",
                               (int)st, RLLastReadAbortErrno, strerror(RLLastReadAbortErrno)];
                } else if (RLLastReadAbortErrno == 0) {
                    message = [NSString stringWithFormat:@"TLS read failed (OSStatus %d, locally closed)",
                               (int)st];
                } else {
                    message = [NSString stringWithFormat:@"TLS read failed (OSStatus %d)", (int)st];
                }
                *error = RLSockError(RLErrorSocketIO, message);
            }
            return nil;
        } else {
            int fd = atomic_load(&_fd);
            if (fd < 0) {
                if (error) *error = RLSockError(RLErrorSocketClosed, @"Socket is closed");
                return nil;
            }
            ssize_t n = recv(fd, scratch, need, 0);
            if (n > 0) {
                [_readBuffer appendBytes:scratch length:(size_t)n];
                continue;
            }
            if (n == 0) {
                if (error) *error = RLSockError(RLErrorSocketClosed, @"Peer closed TCP stream");
                return nil;
            }
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                int ready = RLPollFD(fd, _wakePipe[0], &_closedFlag, POLLIN, _ioDeadline);
                if (ready > 0) continue;
                if (ready == 0) {
                    if (CFAbsoluteTimeGetCurrent() >= _ioDeadline ||
                        (_readBuffer.length == 0 && atomic_exchange(&_nudgedFlag, false))) {
                        if (timedOut) *timedOut = YES;
                        return nil;
                    }
                    continue;
                }
                if (error) *error = RLSockError(RLErrorSocketClosed, @"Socket closed during read");
                return nil;
            }
            if (error) {
                *error = RLSockError(RLErrorSocketIO,
                                     [NSString stringWithFormat:@"Socket read failed: %s", strerror(errno)]);
            }
            return nil;
        }
    }

    NSData *slice = [_readBuffer subdataWithRange:NSMakeRange(0, length)];
    [_readBuffer replaceBytesInRange:NSMakeRange(0, length) withBytes:NULL length:0];
    return slice;
}

- (void)nudge {
    if (atomic_load(&_closedFlag)) {
        return;
    }
    atomic_store(&_nudgedFlag, true);
    if (_wakePipe[1] >= 0) {
        uint8_t byte = 'W';
        (void)write(_wakePipe[1], &byte, 1);
    }
}

- (void)close {
    bool expected = false;
    if (atomic_compare_exchange_strong(&_closedFlag, &expected, true)) {
        if (_wakePipe[1] >= 0) {
            uint8_t byte = 1;
            (void)write(_wakePipe[1], &byte, 1);
        }
        int fd = atomic_load(&_fd);
        if (fd >= 0) {
            shutdown(fd, SHUT_RDWR);
        }
    }
}

@end

#pragma clang diagnostic pop
