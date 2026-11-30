#import "SPSampler.h"
#import "SPMemoryView.h"
#import "SPSMC.h"
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <sys/sysctl.h>
#import <net/if.h>
#import <net/if_dl.h>
#import <net/route.h>
#import <ifaddrs.h>
#import <arpa/inet.h>
#import <libproc.h>
#import <dlfcn.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/hidsystem/IOHIDEventSystemClient.h>
#import <SystemConfiguration/SystemConfiguration.h>

// Private HID APIs (stable for years, also used by powermetrics): needed for the
// SSD temperature, which the SMC does not expose on Apple Silicon.
typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;
IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef);
int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef, CFDictionaryRef);
IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef, int64_t, int32_t, int64_t);
CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef, CFStringRef);
double IOHIDEventGetFloatValue(IOHIDEventRef, int32_t);
// Private, used by pmset: 0 = every source, Bluetooth peripherals included.
CFTypeRef IOPSCopyPowerSourcesByType(int type);
#define kSPHIDTemperature 15

static double nowSec(void) { return [NSProcessInfo processInfo].systemUptime; }

static uint64_t sysctlU64(const char *name) {
    uint64_t v = 0; size_t sz = sizeof v;
    if (sysctlbyname(name, &v, &sz, NULL, 0) != 0) return 0;
    return sz == 4 ? (uint32_t)v : v;
}

// Plausible temperature: drop keys at 0, placeholders and broken readings.
static BOOL plausible(double t) { return !isnan(t) && t > 5 && t < 130; }

@interface SPSampler ()
@property (readwrite) double cpuTotal, cpuUser, cpuSystem;
@property (readwrite) NSArray<NSNumber *> *coreLoads;
@property (readwrite) NSUInteger eCores, pCores;
@property (readwrite) double load1, load5, load15;
@property (readwrite) NSTimeInterval uptime;
@property (readwrite) double gpuUtil, gpuRenderer, gpuTiler;
@property (readwrite, copy) NSString *chipName;
@property (readwrite) NSInteger gpuCores;
@property (readwrite) uint64_t memTotal, memUsed, memApp, memWired, memCompressed, memCached, swapUsed, swapTotal;
@property (readwrite) int memPressure;
@property (readwrite) double swapInRate;
@property (readwrite) double netIn, netOut;
@property (readwrite) uint64_t netSessionIn, netSessionOut;
@property (readwrite, copy) NSString *netIface, *netIP, *netTunnel;
@property (readwrite) double diskRead, diskWrite;
@property (readwrite) NSArray<NSDictionary *> *volumes;
@property (readwrite) double cpuTemp, cpuTempMax, gpuTemp, ssdTemp, power;
@property (readwrite) NSArray<NSDictionary *> *fans;
@property (readwrite) NSArray<NSDictionary *> *batteries;
@end

@implementation SPSampler {
    // CPU: previous sample's ticks, per core (user, system, idle, nice)
    NSMutableData *_prevTicks;
    // network / disk: previous counters
    uint64_t _prevIn, _prevOut, _prevRead, _prevWrite;
    double _prevNetT, _prevDiskT;
    // memory: previous paging counters
    uint64_t _prevSwapIn;
    double _prevMemT;
    BOOL _haveNet, _haveDisk;
    // sensors: SMC keys discovered once
    NSArray<NSString *> *_cpuKeys, *_gpuKeys;
    IOHIDEventSystemClientRef _hid;
    // processes: previous CPU time per pid
    NSMutableDictionary<NSNumber *, NSNumber *> *_prevProcCPU;
    double _prevProcT;
    mach_timebase_info_data_t _tb;
}

- (instancetype)init {
    if ((self = [super init])) {
        _prevTicks = [NSMutableData data];
        _prevProcCPU = [NSMutableDictionary dictionary];
        mach_timebase_info(&_tb);
        _memTotal = sysctlU64("hw.memsize");
        _pCores = (NSUInteger)sysctlU64("hw.perflevel0.logicalcpu");
        _eCores = (NSUInteger)sysctlU64("hw.perflevel1.logicalcpu");
        _gpuUtil = _gpuRenderer = _gpuTiler = NAN;
        _cpuTemp = _cpuTempMax = _gpuTemp = _ssdTemp = _power = NAN;
        _netIface = @""; _netIP = @""; _gpuCores = -1;
        char brand[128] = {0}; size_t bl = sizeof brand;
        _chipName = sysctlbyname("machdep.cpu.brand_string", brand, &bl, NULL, 0) == 0 ? @(brand) : @"";
        _volumes = @[]; _fans = @[]; _batteries = @[]; _coreLoads = @[];

        SPSMC *smc = [SPSMC shared];
        // Apple Silicon: Tp* = performance cores, Te* = efficiency cores, Tg* = GPU.
        // Intel: TC*/TG*. Keep only keys with plausible readings.
        NSMutableArray *cpu = [NSMutableArray array], *gpu = [NSMutableArray array];
        for (NSString *k in [smc floatKeysWithPrefixes:@[@"Tp", @"Te", @"TC"]]) if (plausible([smc read:k])) [cpu addObject:k];
        for (NSString *k in [smc floatKeysWithPrefixes:@[@"Tg", @"TG"]]) if (plausible([smc read:k])) [gpu addObject:k];
        _cpuKeys = cpu; _gpuKeys = gpu;

        _hid = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
        if (_hid) IOHIDEventSystemClientSetMatching(_hid, (__bridge CFDictionaryRef)@{ @"PrimaryUsagePage": @0xff00, @"PrimaryUsage": @5 });
    }
    return self;
}

- (void)dealloc { if (_hid) CFRelease(_hid); }

#pragma mark - fast

- (void)sampleFast {
    [self sampleCPU];
    [self sampleGPU];
    [self sampleMemory];
    [self sampleNetwork];
    [self sampleDisk];
}

- (void)sampleCPU {
    natural_t ncpu = 0; processor_info_array_t info = NULL; mach_msg_type_number_t cnt = 0;
    if (host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &ncpu, &info, &cnt) != KERN_SUCCESS) return;
    size_t bytes = sizeof(integer_t) * CPU_STATE_MAX * ncpu;
    const integer_t *cur = (const integer_t *)info;
    const integer_t *prev = _prevTicks.length == bytes ? _prevTicks.bytes : NULL;
    NSMutableArray *loads = [NSMutableArray arrayWithCapacity:ncpu];
    uint64_t su = 0, ss = 0, st = 0;
    for (natural_t i = 0; i < ncpu; i++) {
        const integer_t *c = cur + i * CPU_STATE_MAX;
        uint32_t d[CPU_STATE_MAX];
        for (int s = 0; s < CPU_STATE_MAX; s++) d[s] = (uint32_t)c[s] - (prev ? (uint32_t)prev[i * CPU_STATE_MAX + s] : 0);
        uint64_t busy = (uint64_t)d[CPU_STATE_USER] + d[CPU_STATE_SYSTEM] + d[CPU_STATE_NICE];
        uint64_t total = busy + d[CPU_STATE_IDLE];
        [loads addObject:@(total ? (double)busy / total : 0)];
        su += (uint64_t)d[CPU_STATE_USER] + d[CPU_STATE_NICE]; ss += d[CPU_STATE_SYSTEM]; st += total;
    }
    [_prevTicks setLength:0]; [_prevTicks appendBytes:info length:bytes];
    vm_deallocate(mach_task_self(), (vm_address_t)info, cnt * sizeof(integer_t));
    if (!prev) return; // first sample: baseline only
    self.coreLoads = loads;
    self.cpuUser = st ? (double)su / st : 0;
    self.cpuSystem = st ? (double)ss / st : 0;
    self.cpuTotal = self.cpuUser + self.cpuSystem;

    double la[3];
    if (getloadavg(la, 3) == 3) { self.load1 = la[0]; self.load5 = la[1]; self.load15 = la[2]; }
    struct timeval boot; size_t sz = sizeof boot;
    if (sysctlbyname("kern.boottime", &boot, &sz, NULL, 0) == 0) self.uptime = [NSDate date].timeIntervalSince1970 - boot.tv_sec;
}

- (void)sampleGPU {
    io_iterator_t it;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) != KERN_SUCCESS) return;
    double util = NAN, rend = NAN, tiler = NAN;
    io_object_t o;
    while ((o = IOIteratorNext(it))) {
        NSDictionary *p = CFBridgingRelease(IORegistryEntryCreateCFProperty(o, CFSTR("PerformanceStatistics"), kCFAllocatorDefault, 0));
        if (self.gpuCores < 0) {
            NSNumber *gc = CFBridgingRelease(IORegistryEntryCreateCFProperty(o, CFSTR("gpu-core-count"), kCFAllocatorDefault, 0));
            if ([gc isKindOfClass:NSNumber.class]) self.gpuCores = gc.integerValue;
        }
        IOObjectRelease(o);
        if (![p isKindOfClass:NSDictionary.class]) continue;
        NSNumber *u = p[@"Device Utilization %"], *r = p[@"Renderer Utilization %"], *t = p[@"Tiler Utilization %"];
        if (u) util = fmax(isnan(util) ? 0 : util, u.doubleValue / 100.0);
        if (r) rend = fmax(isnan(rend) ? 0 : rend, r.doubleValue / 100.0);
        if (t) tiler = fmax(isnan(tiler) ? 0 : tiler, t.doubleValue / 100.0);
    }
    IOObjectRelease(it);
    self.gpuUtil = util; self.gpuRenderer = rend; self.gpuTiler = tiler;
}

- (void)sampleMemory {
    vm_statistics64_data_t vm; mach_msg_type_number_t cnt = HOST_VM_INFO64_COUNT;
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &cnt) != KERN_SUCCESS) { self.swapInRate = NAN; self.memPressure = -1; return; }
    uint64_t page = vm_kernel_page_size;
    // Same accounting as Activity Monitor: used = app + wired + compressed.
    uint64_t app = ((uint64_t)vm.internal_page_count - vm.purgeable_count) * page;
    self.memApp = app;
    self.memWired = (uint64_t)vm.wire_count * page;
    self.memCompressed = (uint64_t)vm.compressor_page_count * page;
    self.memCached = ((uint64_t)vm.external_page_count + vm.purgeable_count) * page;
    self.memUsed = MIN(self.memTotal, app + self.memWired + self.memCompressed);

    double t = nowSec(), dt = t - _prevMemT;
    if (_prevMemT > 0 && dt > 0.2) {
        // counters only grow; a smaller value means a reset, read as zero
        self.swapInRate = vm.swapins >= _prevSwapIn ? (vm.swapins - _prevSwapIn) * (double)page / dt : 0;
    } else if (_prevMemT <= 0) {
        self.swapInRate = NAN;
    }
    _prevSwapIn = vm.swapins; _prevMemT = t;

    struct xsw_usage sw; size_t sz = sizeof sw;
    if (sysctlbyname("vm.swapusage", &sw, &sz, NULL, 0) == 0) { self.swapUsed = sw.xsu_used; self.swapTotal = sw.xsu_total; }
    int lvl = 0; sz = sizeof lvl;
    self.memPressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &lvl, &sz, NULL, 0) == 0 ? lvl : -1;
}

- (void)sampleNetwork {
    if (!self.netIface.length) [self refreshInterface];
    unsigned int idx = self.netIface.length ? if_nametoindex(self.netIface.UTF8String) : 0;
    if (!idx) { self.netIn = self.netOut = 0; return; }
    // NET_RT_IFLIST2 gives 64-bit counters (getifaddrs truncates them to 32 → wrap at 4 GB).
    int mib[] = { CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0 };
    size_t len = 0;
    if (sysctl(mib, 6, NULL, &len, NULL, 0) != 0) return;
    NSMutableData *buf = [NSMutableData dataWithLength:len];
    if (sysctl(mib, 6, buf.mutableBytes, &len, NULL, 0) != 0) return;
    uint64_t in = 0, out = 0; BOOL found = NO;
    for (char *p = buf.mutableBytes, *end = p + len; p < end; ) {
        struct if_msghdr *h = (struct if_msghdr *)p;
        if (h->ifm_msglen == 0) break;
        if (h->ifm_type == RTM_IFINFO2 && h->ifm_index == idx) {
            struct if_msghdr2 *h2 = (struct if_msghdr2 *)p;
            in = h2->ifm_data.ifi_ibytes; out = h2->ifm_data.ifi_obytes; found = YES;
        }
        p += h->ifm_msglen;
    }
    if (!found) return;
    double t = nowSec();
    if (_haveNet && t > _prevNetT && in >= _prevIn && out >= _prevOut) {
        self.netIn = (in - _prevIn) / (t - _prevNetT);
        self.netOut = (out - _prevOut) / (t - _prevNetT);
        self.netSessionIn += in - _prevIn;
        self.netSessionOut += out - _prevOut;
    }
    _prevIn = in; _prevOut = out; _prevNetT = t; _haveNet = YES;
}

- (void)refreshInterface {
    NSString *iface = @"";
    NSDictionary *g = CFBridgingRelease(SCDynamicStoreCopyValue(NULL, CFSTR("State:/Network/Global/IPv4")));
    if ([g isKindOfClass:NSDictionary.class] && [g[@"PrimaryInterface"] isKindOfClass:NSString.class]) iface = g[@"PrimaryInterface"];
    // With a VPN/proxy in TUN mode the primary interface is a tunnel (utun…):
    // measure the physical NIC, which carries all the real traffic.
    NSString *tunnel = nil;
    if ([iface hasPrefix:@"utun"] || [iface hasPrefix:@"ipsec"] || [iface hasPrefix:@"ppp"]) {
        NSString *phys = [self physicalInterface];
        if (phys) { tunnel = iface; iface = phys; }
    }
    _netTunnel = tunnel;
    if (![iface isEqualToString:self.netIface]) _haveNet = NO; // interface changed: new baseline
    self.netIface = iface;
    NSString *ip = @"";
    struct ifaddrs *ifs;
    if (iface.length && getifaddrs(&ifs) == 0) {
        for (struct ifaddrs *a = ifs; a; a = a->ifa_next) {
            if (!a->ifa_addr || a->ifa_addr->sa_family != AF_INET || strcmp(a->ifa_name, iface.UTF8String)) continue;
            char s[INET_ADDRSTRLEN];
            if (inet_ntop(AF_INET, &((struct sockaddr_in *)a->ifa_addr)->sin_addr, s, sizeof s)) { ip = @(s); break; }
        }
        freeifaddrs(ifs);
    }
    self.netIP = ip;
}

// First active en* NIC with an IPv4 address (Ethernet / Wi-Fi).
- (NSString *)physicalInterface {
    struct ifaddrs *ifs; NSString *res = nil;
    if (getifaddrs(&ifs) != 0) return nil;
    for (struct ifaddrs *a = ifs; a; a = a->ifa_next) {
        if (!a->ifa_addr || a->ifa_addr->sa_family != AF_INET || strncmp(a->ifa_name, "en", 2)) continue;
        if ((a->ifa_flags & (IFF_UP | IFF_RUNNING)) != (IFF_UP | IFF_RUNNING)) continue;
        res = @(a->ifa_name); break;
    }
    freeifaddrs(ifs);
    return res;
}

- (void)sampleDisk {
    io_iterator_t it;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &it) != KERN_SUCCESS) return;
    uint64_t rd = 0, wr = 0; io_object_t o;
    while ((o = IOIteratorNext(it))) {
        NSDictionary *s = CFBridgingRelease(IORegistryEntryCreateCFProperty(o, CFSTR("Statistics"), kCFAllocatorDefault, 0));
        IOObjectRelease(o);
        if (![s isKindOfClass:NSDictionary.class]) continue;
        rd += [s[@"Bytes (Read)"] unsignedLongLongValue];
        wr += [s[@"Bytes (Write)"] unsignedLongLongValue];
    }
    IOObjectRelease(it);
    double t = nowSec();
    // a disk that disconnects makes the totals drop: skip the sample
    if (_haveDisk && t > _prevDiskT && rd >= _prevRead && wr >= _prevWrite) {
        self.diskRead = (rd - _prevRead) / (t - _prevDiskT);
        self.diskWrite = (wr - _prevWrite) / (t - _prevDiskT);
    }
    _prevRead = rd; _prevWrite = wr; _prevDiskT = t; _haveDisk = YES;
}

#pragma mark - sensors

static double avgMax(SPSMC *smc, NSArray<NSString *> *keys, double *maxOut) {
    double sum = 0, mx = NAN; int n = 0;
    for (NSString *k in keys) {
        double v = [smc read:k];
        if (!plausible(v)) continue;
        sum += v; n++; mx = isnan(mx) ? v : fmax(mx, v);
    }
    if (maxOut) *maxOut = mx;
    return n ? sum / n : NAN;
}

- (void)sampleSensors {
    SPSMC *smc = [SPSMC shared];
    double mx;
    self.cpuTemp = avgMax(smc, _cpuKeys, &mx); self.cpuTempMax = mx;
    self.gpuTemp = avgMax(smc, _gpuKeys, NULL);
    double p = [smc read:@"PSTR"]; // total system power
    self.power = (!isnan(p) && p > 0 && p < 2000) ? p : NAN;

    NSMutableArray *fans = [NSMutableArray array];
    double nf = [smc read:@"FNum"];
    for (int i = 0; i < (isnan(nf) ? 0 : (int)nf) && i < 8; i++) {
        double rpm = [smc read:[NSString stringWithFormat:@"F%dAc", i]];
        if (isnan(rpm)) continue;
        double mn = [smc read:[NSString stringWithFormat:@"F%dMn", i]], mxr = [smc read:[NSString stringWithFormat:@"F%dMx", i]];
        [fans addObject:@{ @"rpm": @(rpm), @"min": @(isnan(mn) ? 0 : mn), @"max": @(isnan(mxr) ? 0 : mxr) }];
    }
    self.fans = fans;

    double ssd = NAN;
    if (_hid) {
        NSArray *svcs = CFBridgingRelease(IOHIDEventSystemClientCopyServices(_hid));
        for (id s in svcs) {
            IOHIDServiceClientRef sc = (__bridge IOHIDServiceClientRef)s;
            NSString *name = CFBridgingRelease(IOHIDServiceClientCopyProperty(sc, CFSTR("Product")));
            if (![name isKindOfClass:NSString.class] || ![name containsString:@"NAND"]) continue;
            IOHIDEventRef e = IOHIDServiceClientCopyEvent(sc, kSPHIDTemperature, 0, 0);
            if (!e) continue;
            double v = IOHIDEventGetFloatValue(e, kSPHIDTemperature << 16);
            CFRelease(e);
            if (plausible(v)) ssd = isnan(ssd) ? v : fmax(ssd, v);
        }
    }
    self.ssdTemp = ssd;
}

#pragma mark - slow

- (void)sampleSlow {
    [self refreshInterface];
    [self refreshVolumes];
    [self refreshBatteries];
}

- (void)refreshVolumes {
    NSArray *keys = @[NSURLVolumeLocalizedNameKey, NSURLVolumeTotalCapacityKey, NSURLVolumeAvailableCapacityForImportantUsageKey,
                      NSURLVolumeAvailableCapacityKey, NSURLVolumeIsInternalKey, NSURLVolumeIsBrowsableKey];
    NSArray<NSURL *> *urls = [[NSFileManager defaultManager] mountedVolumeURLsIncludingResourceValuesForKeys:keys
                                                                                                    options:NSVolumeEnumerationSkipHiddenVolumes];
    NSMutableArray *vols = [NSMutableArray array];
    for (NSURL *u in urls) {
        NSDictionary *v = [u resourceValuesForKeys:keys error:nil];
        if (![v[NSURLVolumeIsBrowsableKey] boolValue]) continue;
        uint64_t total = [v[NSURLVolumeTotalCapacityKey] unsignedLongLongValue];
        if (total < 1000000000ULL) continue; // tiny disk images/partitions
        // "important" includes purgeable space (like Finder); if missing, pure free space
        NSNumber *freeImp = v[NSURLVolumeAvailableCapacityForImportantUsageKey];
        uint64_t freeB = freeImp.longLongValue > 0 ? freeImp.unsignedLongLongValue : [v[NSURLVolumeAvailableCapacityKey] unsignedLongLongValue];
        BOOL root = [u.path isEqualToString:@"/"];
        [vols addObject:@{ @"name": v[NSURLVolumeLocalizedNameKey] ?: u.lastPathComponent, @"total": @(total), @"free": @(MIN(freeB, total)),
                           @"internal": @(root || [v[NSURLVolumeIsInternalKey] boolValue]), @"root": @(root) }];
    }
    // startup disk first
    [vols sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"root"] compare:a[@"root"]];
    }];
    self.volumes = vols;
}

- (void)refreshBatteries {
    NSMutableArray *res = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    // Primary source: every power source, peripherals included
    // (third-party BLE keyboards and mice too). Same source as
    // `pmset -g accps` and the Batteries widget; IOPSCopyPowerSourcesInfo would
    // return only the internal battery.
    CFTypeRef blob = IOPSCopyPowerSourcesByType(0);
    if (!blob) blob = IOPSCopyPowerSourcesInfo();
    if (blob) {
        NSArray *list = CFBridgingRelease(IOPSCopyPowerSourcesList(blob));
        for (id ps in list) {
            NSDictionary *d = (__bridge NSDictionary *)IOPSGetPowerSourceDescription(blob, (__bridge CFTypeRef)ps);
            NSNumber *cur = d[@kIOPSCurrentCapacityKey], *max = d[@kIOPSMaxCapacityKey];
            NSString *name = d[@kIOPSNameKey] ?: NSLocalizedString(@"Battery", nil);
            if (!cur || max.intValue <= 0 || [seen containsObject:name]) continue;
            [seen addObject:name];
            [res addObject:@{ @"name": name, @"percent": @(lround(cur.doubleValue * 100 / max.doubleValue)),
                              @"charging": @([d[@kIOPSIsChargingKey] boolValue]),
                              @"category": d[@"Accessory Category"] ?: (d[@"Type"] ?: @"") }];
        }
        CFRelease(blob);
    }
    // Fallback: Apple peripherals that expose BatteryPercent in the IORegistry but
    // not (yet) as a power source.
    for (NSString *cls in @[@"AppleDeviceManagementHIDEventService", @"IOHIDDevice"]) {
        io_iterator_t it;
        if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls.UTF8String), &it) != KERN_SUCCESS) continue;
        io_object_t o;
        while ((o = IOIteratorNext(it))) {
            NSNumber *pct = CFBridgingRelease(IORegistryEntryCreateCFProperty(o, CFSTR("BatteryPercent"), kCFAllocatorDefault, 0));
            NSString *name = CFBridgingRelease(IORegistryEntryCreateCFProperty(o, CFSTR("Product"), kCFAllocatorDefault, 0));
            NSNumber *flags = CFBridgingRelease(IORegistryEntryCreateCFProperty(o, CFSTR("BatteryStatusFlags"), kCFAllocatorDefault, 0));
            IOObjectRelease(o);
            if (![pct isKindOfClass:NSNumber.class] || ![name isKindOfClass:NSString.class] || !name.length || [seen containsObject:name]) continue;
            [seen addObject:name];
            // bit 1 of BatteryStatusFlags = charging
            BOOL charging = [flags isKindOfClass:NSNumber.class] && (flags.intValue & 0x2);
            [res addObject:@{ @"name": name, @"percent": pct, @"charging": @(charging), @"category": @"" }];
        }
        IOObjectRelease(it);
    }
    self.batteries = res;
}

#pragma mark - processes

- (NSArray<NSDictionary *> *)topProcessesByCPU:(BOOL)byCPU count:(NSUInteger)n {
    int cnt = proc_listallpids(NULL, 0);
    if (cnt <= 0) return @[];
    NSMutableData *buf = [NSMutableData dataWithLength:sizeof(pid_t) * (cnt + 64)];
    cnt = proc_listallpids(buf.mutableBytes, (int)buf.length);
    const pid_t *pids = buf.bytes;
    double t = nowSec(), dt = t - _prevProcT;
    BOOL haveRate = _prevProcT > 0 && dt > 0.2;
    NSMutableDictionary *nextCPU = [NSMutableDictionary dictionaryWithCapacity:cnt];
    NSMutableArray *rows = [NSMutableArray array];
    for (int i = 0; i < cnt; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        struct proc_taskinfo ti;
        if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, sizeof ti) != sizeof ti) continue;
        // on Apple Silicon times are in mach ticks, not nanoseconds
        double cpuNs = (double)(ti.pti_total_user + ti.pti_total_system) * _tb.numer / _tb.denom;
        nextCPU[@(pid)] = @(cpuNs);
        double rate = 0;
        NSNumber *prev = _prevProcCPU[@(pid)];
        if (haveRate && prev && cpuNs >= prev.doubleValue) rate = (cpuNs - prev.doubleValue) / (dt * 1e9);
        uint64_t mem = ti.pti_resident_size;
        struct rusage_info_v4 ru;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ru) == 0) mem = ru.ri_phys_footprint; // = "Memory" column
        char name[2 * MAXCOMLEN + 1] = {0};
        proc_name(pid, name, sizeof name);
        // proc_name stops at 32 bytes and can cut a multibyte character in half; @(name) is then nil.
        NSString *procName = [NSString stringWithUTF8String:name];
        if (!procName.length) procName = [NSString stringWithFormat:@"pid %d", pid];
        [rows addObject:@{ @"name": procName, @"cpu": @(rate), @"mem": @(mem) }];
    }
    _prevProcCPU = nextCPU; _prevProcT = t;
    NSString *key = byCPU ? @"cpu" : @"mem";
    [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [b[key] compare:a[key]]; }];
    return [rows subarrayWithRange:NSMakeRange(0, MIN(n, rows.count))];
}

// The outermost "X.app" in a path: a browser's helpers live inside its own .app.
static NSString *outerBundle(NSString *path) {
    NSRange r = [path rangeOfString:@".app/"];
    if (r.location == NSNotFound) return [path hasSuffix:@".app"] ? path : nil;
    return [path substringToIndex:r.location + 4];
}

// Installed apps: the file name (Finder's; CFBundleDisplayName can be shorter).
// Any other bundle: CFBundleDisplayName, else CFBundleName, else the file name,
// from the unlocalized Info.plist, trimmed and non-empty. Cached per path —
// topAppsByMemory: runs every second, and only on the main thread.
static NSString *bundleAppName(NSString *bundle) {
    static NSMutableDictionary *cache;
    if (!cache) cache = [NSMutableDictionary new];
    NSString *name = cache[bundle];
    if (name) return name;
    name = bundle.lastPathComponent.stringByDeletingPathExtension;
    if (!SPIsUserAppPath(bundle)) {
        NSDictionary *info = [NSBundle bundleWithPath:bundle].infoDictionary;
        for (NSString *key in @[@"CFBundleDisplayName", @"CFBundleName"]) {
            NSString *s = [info[key] isKindOfClass:NSString.class] ? [info[key] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
            if (s.length) { name = s; break; }
        }
    }
    cache[bundle] = name;
    return name;
}

static NSString *pidPath(pid_t pid) {
    char buf[PROC_PIDPATHINFO_MAXSIZE];
    return proc_pidpath(pid, buf, sizeof buf) > 0 ? @(buf) : nil;
}

- (NSArray<NSDictionary *> *)topAppsByMemory:(NSUInteger)n {
    // Same call Activity Monitor uses to tie a WebKit page or an XPC service to its app; looked up at run time.
    static pid_t (*responsible)(pid_t);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ responsible = (pid_t (*)(pid_t))dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid"); });
    int cnt = proc_listallpids(NULL, 0);
    if (cnt <= 0) return @[];
    NSMutableData *buf = [NSMutableData dataWithLength:sizeof(pid_t) * (cnt + 64)];
    cnt = proc_listallpids(buf.mutableBytes, (int)buf.length);
    const pid_t *pids = buf.bytes;
    NSMutableDictionary<NSString *, NSMutableDictionary *> *apps = [NSMutableDictionary dictionary];
    for (int i = 0; i < cnt; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        struct rusage_info_v4 ru;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ru) != 0) continue;
        uint64_t mem = ru.ri_phys_footprint;
        pid_t owner = responsible ? responsible(pid) : pid;
        if (owner <= 0) owner = pid;
        NSString *bundle = outerBundle(pidPath(owner) ?: @"");
        if (!bundle && owner != pid) bundle = outerBundle(pidPath(pid) ?: @"");
        NSString *name;
        if (bundle) name = bundleAppName(bundle);
        else {
            char nm[2 * MAXCOMLEN + 1] = {0};
            proc_name(owner, nm, sizeof nm);
            if (!nm[0]) proc_name(pid, nm, sizeof nm);
            NSString *utf = [NSString stringWithUTF8String:nm];
            name = utf.length ? utf : [NSString stringWithFormat:@"pid %d", pid];
        }
        NSString *key = bundle ?: name;
        NSMutableDictionary *e = apps[key];
        if (!e) { e = [@{ @"name": name, @"mem": @0ULL } mutableCopy]; if (bundle) e[@"path"] = bundle; apps[key] = e; }
        e[@"mem"] = @([e[@"mem"] unsignedLongLongValue] + mem);
    }
    NSArray *rows = [apps.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [b[@"mem"] compare:a[@"mem"]]; }];
    return [rows subarrayWithRange:NSMakeRange(0, MIN(n, rows.count))];
}

@end
