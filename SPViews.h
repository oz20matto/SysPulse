#import <Cocoa/Cocoa.h>

// Vista con origine in alto a sinistra, per layout dall'alto verso il basso.
@interface SPFlippedView : NSView @end

// Grafico storico: una o più serie (NSArray<NSNumber>), riempite sotto la linea.
// maxValue > 0 fissa la scala; 0 = automatica sul massimo visibile.
@interface SPGraphView : NSView
@property (copy) NSArray<NSArray<NSNumber *> *> *series;
@property (copy) NSArray<NSColor *> *colors;
@property (assign) double maxValue;
@property (assign) double minAutoMax;          // scala automatica: non sotto questo valore
@property (copy) NSString *(^formatter)(double); // etichetta del fondo scala
@end

// Barre verticali (es. un core per barra), valori 0..1 con etichetta sotto.
@interface SPBarsView : NSView
@property (copy) NSArray<NSNumber *> *values;
@property (copy) NSArray<NSString *> *labels;
@property (copy) NSArray<NSColor *> *barColors;  // per barra; se nil, accentColor
@end
