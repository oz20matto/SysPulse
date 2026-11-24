#import "SPSMC.h"
#import <IOKit/IOKitLib.h>

// Strutture del protocollo AppleSMC (selector 2 = kSMCHandleYPCEvent).
typedef struct { char major, minor, build, reserved; uint16_t release; } SMCVers;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } SMCPLimit;
typedef struct { uint32_t dataSize; uint32_t dataType; char dataAttributes; } SMCKeyInfo;
typedef struct {
    uint32_t key; SMCVers vers; SMCPLimit pLimitData; SMCKeyInfo keyInfo;
    char result, status, data8; uint32_t data32; unsigned char bytes[32];
} SMCKeyData;

enum { kSMCReadKey = 5, kSMCGetKeyFromIndex = 8, kSMCGetKeyInfo = 9 };

static uint32_t fourcc(const char *s) { return ((uint32_t)s[0] << 24) | ((uint32_t)s[1] << 16) | ((uint32_t)s[2] << 8) | (uint32_t)s[3]; }
static NSString *fourccString(uint32_t k) {
    char c[5] = { (char)(k >> 24), (char)(k >> 16), (char)(k >> 8), (char)k, 0 };
    return [NSString stringWithUTF8String:c] ?: @"";
}

@implementation SPSMC {
    io_connect_t _conn;
    NSMutableDictionary<NSString *, NSValue *> *_info; // chiave → SMCKeyInfo (cache)
    NSArray<NSString *> *_allKeys;
}

+ (instancetype)shared {
    static SPSMC *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [SPSMC new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _info = [NSMutableDictionary dictionary];
        io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
        if (svc) {
            if (IOServiceOpen(svc, mach_task_self(), 0, &_conn) != KERN_SUCCESS) _conn = 0;
            IOObjectRelease(svc);
        }
    }
    return self;
}

- (BOOL)isOpen { return _conn != 0; }

- (BOOL)call:(SMCKeyData *)in out:(SMCKeyData *)out {
    size_t sz = sizeof(SMCKeyData);
    return IOConnectCallStructMethod(_conn, 2, in, sizeof(SMCKeyData), out, &sz) == KERN_SUCCESS && out->result == 0;
}

- (BOOL)keyInfo:(NSString *)key into:(SMCKeyInfo *)ki {
    NSValue *v = _info[key];
    if (v) { [v getValue:ki size:sizeof(SMCKeyInfo)]; return ki->dataSize > 0; }
    SMCKeyData in = {0}, out = {0};
    in.key = fourcc(key.UTF8String); in.data8 = kSMCGetKeyInfo;
    BOOL ok = [self call:&in out:&out];
    SMCKeyInfo info = ok ? out.keyInfo : (SMCKeyInfo){0};
    _info[key] = [NSValue valueWithBytes:&info objCType:@encode(SMCKeyInfo)];
    *ki = info;
    return ok && info.dataSize > 0;
}

- (double)read:(NSString *)key {
    if (!_conn || key.length != 4) return NAN;
    SMCKeyInfo ki;
    if (![self keyInfo:key into:&ki]) return NAN;
    SMCKeyData in = {0}, out = {0};
    in.key = fourcc(key.UTF8String); in.keyInfo.dataSize = ki.dataSize; in.data8 = kSMCReadKey;
    if (![self call:&in out:&out]) return NAN;
    const unsigned char *b = out.bytes;
    switch (ki.dataType) {
        case 0x666c7420: { float f; memcpy(&f, b, 4); return f; }              // 'flt '
        case 0x75693820: return b[0];                                          // 'ui8 '
        case 0x75693136: return (b[0] << 8) | b[1];                            // 'ui16'
        case 0x75693332: return ((uint32_t)b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]; // 'ui32'
        case 0x73703738: return (int16_t)((b[0] << 8) | b[1]) / 256.0;         // 'sp78'
        case 0x66706532: return ((b[0] << 8) | b[1]) / 4.0;                    // 'fpe2'
        default: return NAN;
    }
}

- (NSArray<NSString *> *)allKeys {
    if (_allKeys || !_conn) return _allKeys ?: @[];
    double n = [self read:@"#KEY"];
    NSMutableArray *keys = [NSMutableArray array];
    for (uint32_t i = 0; i < (uint32_t)(isnan(n) ? 0 : n); i++) {
        SMCKeyData in = {0}, out = {0};
        in.data8 = kSMCGetKeyFromIndex; in.data32 = i;
        if ([self call:&in out:&out]) [keys addObject:fourccString(out.key)];
    }
    _allKeys = keys;
    return keys;
}

- (NSArray<NSString *> *)floatKeysWithPrefixes:(NSArray<NSString *> *)prefixes {
    NSMutableArray *res = [NSMutableArray array];
    for (NSString *k in [self allKeys]) {
        BOOL match = NO;
        for (NSString *p in prefixes) if ([k hasPrefix:p]) { match = YES; break; }
        if (!match) continue;
        SMCKeyInfo ki;
        if ([self keyInfo:k into:&ki] && ki.dataType == 0x666c7420) [res addObject:k];
    }
    return res;
}

@end
