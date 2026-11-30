#import <Cocoa/Cocoa.h>

// View with origin at the top left, for top-to-bottom layout.
@interface SPFlippedView : NSView @end

// History graph: one or more series (NSArray<NSNumber>), filled under the line.
// maxValue > 0 fixes the scale; 0 = automatic on the visible maximum.
@interface SPGraphView : NSView
@property (copy) NSArray<NSArray<NSNumber *> *> *series;
@property (copy) NSArray<NSColor *> *colors;
@property (assign) double maxValue;
@property (assign) double minAutoMax;          // automatic scale: not below this value
@property (copy) NSString *(^formatter)(double); // top-of-scale label
@end

// Vertical bars (e.g. one core per bar), values 0..1 with a label underneath.
@interface SPBarsView : NSView
@property (copy) NSArray<NSNumber *> *values;
@property (copy) NSArray<NSString *> *labels;
@property (copy) NSArray<NSColor *> *barColors;  // per bar; if nil, accentColor
@end
