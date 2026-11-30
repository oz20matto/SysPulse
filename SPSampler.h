#import <Foundation/Foundation.h>

// Collects every system metric. Readings are split by cost:
//   sampleFast    → CPU, GPU, RAM, network, disk (every tick)
//   sampleSensors → temperatures, fans, power (SMC + HID)
//   sampleSlow    → volumes, network interface, batteries
// Missing values are NAN (double) or -1 (integers).
@interface SPSampler : NSObject

- (void)sampleFast;
- (void)sampleSensors;
- (void)sampleSlow;
// Heaviest processes (only those readable without privileges: our own).
// Each entry: @{ @"name", @"cpu" (0..N cores), @"mem" (bytes) }.
- (NSArray<NSDictionary *> *)topProcessesByCPU:(BOOL)byCPU count:(NSUInteger)n;
// Memory per app, as Activity Monitor groups it: helpers, renderers and XPC services
// are added to the app responsible for them. Each entry: @{ @"name", @"mem", @"path" (app bundle, may be absent) }.
- (NSArray<NSDictionary *> *)topAppsByMemory:(NSUInteger)n;

// CPU (0..1)
@property (readonly) double cpuTotal, cpuUser, cpuSystem;
@property (readonly) NSArray<NSNumber *> *coreLoads;   // in logical-core order
@property (readonly) NSUInteger eCores, pCores;        // E-cores come first
@property (readonly) double load1, load5, load15;
@property (readonly) NSTimeInterval uptime;

// GPU (0..1, NAN if unavailable)
@property (readonly, copy) NSString *chipName;         // e.g. "Apple M4"
@property (readonly) NSInteger gpuCores;               // -1 if unknown
@property (readonly) double gpuUtil, gpuRenderer, gpuTiler;

// RAM (byte)
@property (readonly) uint64_t memTotal, memUsed, memApp, memWired, memCompressed, memCached, swapUsed, swapTotal;
@property (readonly) int memPressure;                  // 1 normal, 2 warning, 4 critical
// What you actually feel: bytes/s read back from swap (apps waiting on the disk).
// NAN until the second sample.
@property (readonly) double swapInRate;

// Network (bytes/s and bytes since the app launched)
@property (readonly) double netIn, netOut;
@property (readonly) uint64_t netSessionIn, netSessionOut;
@property (readonly, copy) NSString *netIface, *netIP;
@property (readonly, copy) NSString *netTunnel;        // active VPN tunnel (nil if none)

// Disk (bytes/s); volumes: @{ @"name", @"total", @"free", @"internal" }
@property (readonly) double diskRead, diskWrite;
@property (readonly) NSArray<NSDictionary *> *volumes;

// Sensors (°C, W); fans: @{ @"rpm", @"min", @"max" }
@property (readonly) double cpuTemp, cpuTempMax, gpuTemp, ssdTemp, power;
@property (readonly) NSArray<NSDictionary *> *fans;

// Batteries: @{ @"name", @"percent", @"charging", @"category" (Keyboard/Mouse/Trackpad/…) }
@property (readonly) NSArray<NSDictionary *> *batteries;

@end
