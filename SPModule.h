#import <Cocoa/Cocoa.h>
#import "SPSampler.h"

typedef NS_ENUM(NSInteger, SPModuleKind) {
    SPModuleCPU, SPModuleGPU, SPModuleRAM, SPModuleDisk, SPModuleNetwork, SPModuleSensors, SPModuleBattery,
    SPModuleCount
};

// Un modulo = un'icona in barra + il contenuto del suo pannello. Legge dal
// sampler condiviso e tiene il proprio storico per i grafici.
@interface SPModule : NSObject
- (instancetype)initWithKind:(SPModuleKind)kind sampler:(SPSampler *)sampler;
@property (readonly) SPModuleKind kind;
@property (readonly) NSString *key;      // per preferenze e autosave
@property (readonly) NSString *title;

- (void)recordSample;                    // aggiunge il campione corrente allo storico
- (BOOL)hasData;                         // NO → icona nascosta (es. nessuna batteria)
- (NSImage *)statusImage;                // contenuto del pulsante in barra (template)

// soglia di comparsa in barra ("mostra solo sopra X")
- (double)thresholdValue;                          // valore corrente, stessa unità delle opzioni
- (NSArray<NSNumber *> *)thresholdOptions;
- (BOOL)thresholdInverse;                          // YES = compare SOTTO la soglia (batterie)
- (NSString *)thresholdLabel:(double)threshold;    // es. "sopra 50%", "sotto 20%"

// pannello
- (NSString *)headline;
- (NSString *)subtitle;
- (NSArray<NSArray<NSNumber *> *> *)graphSeries;   // nil = nessun grafico
- (NSArray<NSColor *> *)graphColors;
- (double)graphMax;                                // 0 = automatica
- (double)graphMinAutoMax;
- (NSString *(^)(double))graphFormatter;
- (NSArray<NSNumber *> *)bars;                     // nil = nessuna barra
- (NSArray<NSString *> *)barLabels;
- (NSArray<NSColor *> *)barColors;
- (NSAttributedString *)detailsForWidth:(CGFloat)width;
@end

NSString *SPFormatBytes(double bytes);
NSString *SPFormatRate(double bytesPerSec);
