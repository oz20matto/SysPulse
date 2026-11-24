#import "SPSampler.h"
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
#import <IOKit/IOKitLib.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/hidsystem/IOHIDEventSystemClient.h>
#import <SystemConfiguration/SystemConfiguration.h>

// API HID private (stabili da anni, usate anche da powermetrics): servono per la
// temperatura dell'SSD, che l'SMC su Apple Silicon non espone.
typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;
IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef);
int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef, CFDictionaryRef);
IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef, int64_t, int32_t, int64_t);
CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef, CFStringRef);
double IOHIDEventGetFloatValue(IOHIDEventRef, int32_t);
// Privata, usata da pmset: 0 = tutte le sorgenti, periferiche Bluetooth incluse.
CFTypeRef IOPSCopyPowerSourcesByType(int type);
#define kSPHIDTemperature 15

static double nowSec(void) { return [NSProcessInfo processInfo].systemUptime; }

static uint64_t sysctlU64(const char *name) {
    uint64_t v = 0; size_t sz = sizeof v;
    if (sysctlbyname(name, &v, &sz, NULL, 0) != 0) return 0;
    return sz == 4 ? (uint32_t)v : v;
}

// Temperatura plausibile: scarta chiavi a 0, placeholder e letture rotte.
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
    // CPU: tick del campione precedente, per core (user, system, idle, nice)
    NSMutableData *_prevTicks;
    // rete / disco: contatori precedenti
    uint64_t _prevIn, _prevOut, _prevRead, _prevWrite;
    double _prevNetT, _prevDiskT;
    BOOL _haveNet, _haveDisk;
    // sensori: chiavi SMC scoperte una volta
    NSArray<NSString *> *_cpuKeys, *_gpuKeys;
    IOHIDEventSystemClientRef _hid;
    // processi: tempo CPU precedente per pid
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
        // Apple Silicon: Tp* = core performance, Te* = core efficiency, Tg* = GPU.
        // Intel: TC*/TG*. Si tengono solo le chiavi con letture plausibili.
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

#pragma mark - veloci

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
    if (!prev) return; // primo campione: solo baseline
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
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &cnt) != KERN_SUCCESS) return;
    uint64_t page = vm_kernel_page_size;
    // Stessi conti di Monitoraggio Attività: usata = app + wired + compressa.
    uint64_t app = ((uint64_t)vm.internal_page_count - vm.purgeable_count) * page;
    self.memApp = app;
    self.memWired = (uint64_t)vm.wire_count * page;
    self.memCompressed = (uint64_t)vm.compressor_page_count * page;
    self.memCached = ((uint64_t)vm.external_page_count + vm.purgeable_count) * page;
    self.memUsed = MIN(self.memTotal, app + self.memWired + self.memCompressed);

    struct xsw_usage sw; size_t sz = sizeof sw;
    if (sysctlbyname("vm.swapusage", &sw, &sz, NULL, 0) == 0) { self.swapUsed = sw.xsu_used; self.swapTotal = sw.xsu_total; }
    int lvl = 0; sz = sizeof lvl;
    self.memPressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &lvl, &sz, NULL, 0) == 0 ? lvl : 1;
}

- (void)sampleNetwork {
    if (!self.netIface.length) [self refreshInterface];
    unsigned int idx = self.netIface.length ? if_nametoindex(self.netIface.UTF8String) : 0;
    if (!idx) { self.netIn = self.netOut = 0; return; }
    // NET_RT_IFLIST2 dà contatori a 64 bit (getifaddrs li tronca a 32 → wrap a 4 GB).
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
    // Con VPN/proxy in modalità TUN l'interfaccia primaria è un tunnel (utun…):
    // si misura la scheda fisica, che porta tutto il traffico reale.
    NSString *tunnel = nil;
    if ([iface hasPrefix:@"utun"] || [iface hasPrefix:@"ipsec"] || [iface hasPrefix:@"ppp"]) {
        NSString *phys = [self physicalInterface];
        if (phys) { tunnel = iface; iface = phys; }
    }
    _netTunnel = tunnel;
    if (![iface isEqualToString:self.netIface]) _haveNet = NO; // interfaccia cambiata: nuova baseline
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

// Prima scheda en* attiva con un indirizzo IPv4 (Ethernet / Wi-Fi).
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
    // un disco che si scollega fa scendere i totali: si salta il campione
    if (_haveDisk && t > _prevDiskT && rd >= _prevRead && wr >= _prevWrite) {
        self.diskRead = (rd - _prevRead) / (t - _prevDiskT);
        self.diskWrite = (wr - _prevWrite) / (t - _prevDiskT);
    }
    _prevRead = rd; _prevWrite = wr; _prevDiskT = t; _haveDisk = YES;
}

#pragma mark - sensori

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
    double p = [smc read:@"PSTR"]; // potenza totale del sistema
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

#pragma mark - lenti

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
        if (total < 1000000000ULL) continue; // immagini disco/partizioni minuscole
        // "importante" include lo spazio purgeable (come Finder); se assente, libero puro
        NSNumber *freeImp = v[NSURLVolumeAvailableCapacityForImportantUsageKey];
        uint64_t freeB = freeImp.longLongValue > 0 ? freeImp.unsignedLongLongValue : [v[NSURLVolumeAvailableCapacityKey] unsignedLongLongValue];
        BOOL root = [u.path isEqualToString:@"/"];
        [vols addObject:@{ @"name": v[NSURLVolumeLocalizedNameKey] ?: u.lastPathComponent, @"total": @(total), @"free": @(MIN(freeB, total)),
                           @"internal": @(root || [v[NSURLVolumeIsInternalKey] boolValue]), @"root": @(root) }];
    }
    // il disco di avvio per primo
    [vols sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"root"] compare:a[@"root"]];
    }];
    self.volumes = vols;
}

- (void)refreshBatteries {
    NSMutableArray *res = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    // Fonte principale: tutte le sorgenti di alimentazione, periferiche comprese
    // (tastiere/mouse BLE di terze parti come Logitech o NuPhy). È la stessa di
    // `pmset -g accps` e del widget Batterie; IOPSCopyPowerSourcesInfo darebbe
    // solo la batteria interna.
    CFTypeRef blob = IOPSCopyPowerSourcesByType(0);
    if (!blob) blob = IOPSCopyPowerSourcesInfo();
    if (blob) {
        NSArray *list = CFBridgingRelease(IOPSCopyPowerSourcesList(blob));
        for (id ps in list) {
            NSDictionary *d = (__bridge NSDictionary *)IOPSGetPowerSourceDescription(blob, (__bridge CFTypeRef)ps);
            NSNumber *cur = d[@kIOPSCurrentCapacityKey], *max = d[@kIOPSMaxCapacityKey];
            NSString *name = d[@kIOPSNameKey] ?: @"Batteria";
            if (!cur || max.intValue <= 0 || [seen containsObject:name]) continue;
            [seen addObject:name];
            [res addObject:@{ @"name": name, @"percent": @(lround(cur.doubleValue * 100 / max.doubleValue)),
                              @"charging": @([d[@kIOPSIsChargingKey] boolValue]),
                              @"category": d[@"Accessory Category"] ?: (d[@"Type"] ?: @"") }];
        }
        CFRelease(blob);
    }
    // Riserva: periferiche Apple che espongono BatteryPercent nell'IORegistry ma
    // non (ancora) come sorgente di alimentazione.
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
            // bit 1 di BatteryStatusFlags = in carica
            BOOL charging = [flags isKindOfClass:NSNumber.class] && (flags.intValue & 0x2);
            [res addObject:@{ @"name": name, @"percent": pct, @"charging": @(charging), @"category": @"" }];
        }
        IOObjectRelease(it);
    }
    self.batteries = res;
}

#pragma mark - processi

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
        // su Apple Silicon i tempi sono in tick mach, non nanosecondi
        double cpuNs = (double)(ti.pti_total_user + ti.pti_total_system) * _tb.numer / _tb.denom;
        nextCPU[@(pid)] = @(cpuNs);
        double rate = 0;
        NSNumber *prev = _prevProcCPU[@(pid)];
        if (haveRate && prev && cpuNs >= prev.doubleValue) rate = (cpuNs - prev.doubleValue) / (dt * 1e9);
        uint64_t mem = ti.pti_resident_size;
        struct rusage_info_v4 ru;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ru) == 0) mem = ru.ri_phys_footprint; // = colonna "Memoria"
        char name[2 * MAXCOMLEN + 1] = {0};
        proc_name(pid, name, sizeof name);
        [rows addObject:@{ @"name": name[0] ? @(name) : [NSString stringWithFormat:@"pid %d", pid], @"cpu": @(rate), @"mem": @(mem) }];
    }
    _prevProcCPU = nextCPU; _prevProcT = t;
    NSString *key = byCPU ? @"cpu" : @"mem";
    [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [b[key] compare:a[key]]; }];
    return [rows subarrayWithRange:NSMakeRange(0, MIN(n, rows.count))];
}

@end
