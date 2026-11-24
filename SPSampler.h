#import <Foundation/Foundation.h>

// Raccoglie tutte le metriche del sistema. Le letture sono divise per costo:
//   sampleFast    → CPU, GPU, RAM, rete, disco (ogni tick)
//   sampleSensors → temperature, ventole, potenza (SMC + HID)
//   sampleSlow    → volumi, interfaccia di rete, batterie
// I valori assenti sono NAN (double) o -1 (interi).
@interface SPSampler : NSObject

- (void)sampleFast;
- (void)sampleSensors;
- (void)sampleSlow;
// Processi più pesanti (solo quelli leggibili senza privilegi: i propri).
// Ogni voce: @{ @"name", @"cpu" (0..N core), @"mem" (byte) }.
- (NSArray<NSDictionary *> *)topProcessesByCPU:(BOOL)byCPU count:(NSUInteger)n;

// CPU (0..1)
@property (readonly) double cpuTotal, cpuUser, cpuSystem;
@property (readonly) NSArray<NSNumber *> *coreLoads;   // nell'ordine dei core logici
@property (readonly) NSUInteger eCores, pCores;        // i core E vengono prima
@property (readonly) double load1, load5, load15;
@property (readonly) NSTimeInterval uptime;

// GPU (0..1, NAN se non disponibile)
@property (readonly, copy) NSString *chipName;         // es. "Apple M4"
@property (readonly) NSInteger gpuCores;               // -1 se ignoto
@property (readonly) double gpuUtil, gpuRenderer, gpuTiler;

// RAM (byte)
@property (readonly) uint64_t memTotal, memUsed, memApp, memWired, memCompressed, memCached, swapUsed, swapTotal;
@property (readonly) int memPressure;                  // 1 normale, 2 attenzione, 4 critica

// Rete (byte/s e byte dall'avvio dell'app)
@property (readonly) double netIn, netOut;
@property (readonly) uint64_t netSessionIn, netSessionOut;
@property (readonly, copy) NSString *netIface, *netIP;
@property (readonly, copy) NSString *netTunnel;        // tunnel VPN attivo (nil se nessuno)

// Disco (byte/s); volumi: @{ @"name", @"total", @"free", @"internal" }
@property (readonly) double diskRead, diskWrite;
@property (readonly) NSArray<NSDictionary *> *volumes;

// Sensori (°C, W); ventole: @{ @"rpm", @"min", @"max" }
@property (readonly) double cpuTemp, cpuTempMax, gpuTemp, ssdTemp, power;
@property (readonly) NSArray<NSDictionary *> *fans;

// Batterie: @{ @"name", @"percent", @"charging", @"category" (Keyboard/Mouse/Trackpad/…) }
@property (readonly) NSArray<NSDictionary *> *batteries;

@end
