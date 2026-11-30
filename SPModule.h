#import <Cocoa/Cocoa.h>
#import "SPSampler.h"
#import "SPMemoryView.h"

typedef NS_ENUM(NSInteger, SPModuleKind) {
    SPModuleCPU, SPModuleGPU, SPModuleRAM, SPModuleDisk, SPModuleNetwork, SPModuleSensors, SPModuleBattery,
    SPModuleCount
};

// One module = one menu-bar icon plus its panel content. It reads from the
// shared sampler and keeps its own history for the graphs.
@interface SPModule : NSObject
- (instancetype)initWithKind:(SPModuleKind)kind sampler:(SPSampler *)sampler;
@property (readonly) SPModuleKind kind;
@property (readonly) NSString *key;      // for preferences and autosave
@property (readonly) NSString *title;

- (void)recordSample;                    // appends the current sample to the history
- (BOOL)hasData;                         // NO → icon hidden (e.g. no battery)
- (NSImage *)statusImage;                // contents of the menu-bar button (template)

// menu-bar appearance threshold ("show only above X")
- (double)thresholdValue;                          // current value, same unit as the options
- (NSArray<NSNumber *> *)thresholdOptions;
- (BOOL)thresholdInverse;                          // YES = appears BELOW the threshold (batteries)
- (NSString *)thresholdLabel:(double)threshold;    // e.g. "above 50%", "below 20%"

// panel
- (NSString *)headline;
- (NSString *)subtitle;
- (NSArray<NSArray<NSNumber *> *> *)graphSeries;   // nil = no graph
- (NSArray<NSColor *> *)graphColors;
- (double)graphMax;                                // 0 = automatic
- (double)graphMinAutoMax;
- (NSString *(^)(double))graphFormatter;
- (NSArray<NSNumber *> *)bars;                     // nil = no bars
- (NSArray<NSString *> *)barLabels;
- (NSArray<NSColor *> *)barColors;
- (NSAttributedString *)detailsForWidth:(CGFloat)width;
- (SPMemorySnapshot *)memorySnapshot;               // memory module: everything its panel draws
@end

NSString *SPFormatBytes(double bytes);
NSString *SPFormatRate(double bytesPerSec);
