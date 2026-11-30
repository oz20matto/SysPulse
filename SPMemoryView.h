#import <Cocoa/Cocoa.h>

// Memory state, from the swap-in rate and the kernel pressure level.
typedef NS_ENUM(NSInteger, SPMemState) { SPMemOK, SPMemTight, SPMemCritical, SPMemUnknown };
// Why: decides the pill sentence.
typedef NS_ENUM(NSInteger, SPMemReason) { SPMemNoData, SPMemFine, SPMemPressure, SPMemSwapping, SPMemSlowing, SPMemQuit };
// Is the Mac waiting on the disk right now? From the swap-in rate, not from how much swap exists.
typedef NS_ENUM(NSInteger, SPMemSlow) { SPMemSlowNone, SPMemSlowSome, SPMemSlowHeavy };

// Plain numbers the memory view draws: filled from SPSampler by the app,
// from sample data by the render script.
@interface SPMemorySnapshot : NSObject
@property uint64_t total, used, app, wired, compressed, cached, swapUsed, swapTotal;
@property int pressure;                              // 1 normal, 2 warning, 4 critical
@property (copy) NSArray<NSDictionary *> *processes; // @{ @"name", @"mem" } heaviest first
@property (copy) NSArray<NSNumber *> *swapInHistory; // swap-in bytes/s, oldest first
@property (copy) NSString *chip;                     // e.g. "Apple M1", shown in the header
@property (strong) NSDate *lastSlow;                 // last time slowNow was not None (nil: not since launch)
@property (readonly) double swapInRate;              // bytes/s, mean of the last 5 samples
@property (readonly) SPMemSlow slowNow;
@property (readonly) SPMemState state;
@property (readonly) SPMemReason reason;
@property (readonly) uint64_t free;                  // total − used (file cache counts as free, as in macOS)
@end

NSColor *SPMemStateColor(SPMemState s);
NSString *SPMemPillText(SPMemorySnapshot *m);        // e.g. "Running smooth"
NSString *SPMemStateEmoji(SPMemState s);
BOOL SPMemCanQuit(NSDictionary *app);                // a running user app (bundle in an app folder)
// YES if path is in a folder of apps the user can quit: /Applications,
// /System/Applications, the Cryptex copy of that folder (Safari on macOS 13+), ~/Applications.
BOOL SPIsUserAppPath(NSString *path);

// The whole memory panel above the footer: header with the verdict pill, the
// stacked bar, its legend, the heaviest apps and, on click, the glossary.
// Self-drawing, flipped, width set by the caller.
@interface SPMemoryView : NSView
@property (strong) SPMemorySnapshot *snapshot;
@property (assign) BOOL explained;                   // the sentences under the bar
@property (copy) void (^onToggle)(void);             // click on the ?: the host resizes
@property (copy) void (^onQuit)(NSDictionary *app);  // click on "quit": the host confirms, then quits
@property (copy) void (^onGear)(NSRect anchor);      // header ⚙︎: the host pops its settings menu at anchor
@property (copy) void (^onActivity)(void);           // header icon: open Activity Monitor
- (CGFloat)heightForWidth:(CGFloat)w;
- (void)resetTransientState;             // drop the in-row "Quit?" question
@end
