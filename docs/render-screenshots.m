// Renders the README images (docs/*.png) from SAMPLE data, never from the live Mac:
// no host name, no real processes, no paths, no addresses end up in the pictures.
// The menu-bar icons and the panels are drawn by the app's own SPModule / SPViews code;
// only the sampler is replaced by FakeSampler below.
// Usage: docs/render-screenshots.sh

#import <Cocoa/Cocoa.h>
#import "SPModule.h"
#import "SPViews.h"

#define PANEL_W 300
#define MARGIN  14

#pragma mark - sample data

// Same selectors as SPSampler: SPModule only sends messages, so this stands in for it.
@interface FakeSampler : NSObject
@property double cpuTotal, cpuUser, cpuSystem;
@property NSArray<NSNumber *> *coreLoads;
@property NSUInteger eCores, pCores;
@property double load1, load5, load15;
@property NSTimeInterval uptime;
@property (copy) NSString *chipName;
@property NSInteger gpuCores;
@property double gpuUtil, gpuRenderer, gpuTiler;
@property uint64_t memTotal, memUsed, memApp, memWired, memCompressed, memCached, swapUsed, swapTotal;
@property int memPressure;
@property double swapInRate;
@property double netIn, netOut;
@property uint64_t netSessionIn, netSessionOut;
@property (copy) NSString *netIface, *netIP, *netTunnel;
@property double diskRead, diskWrite;
@property NSArray<NSDictionary *> *volumes;
@property double cpuTemp, cpuTempMax, gpuTemp, ssdTemp, power;
@property NSArray<NSDictionary *> *fans;
@property NSArray<NSDictionary *> *batteries;
@end

@implementation FakeSampler
- (NSArray<NSDictionary *> *)topProcessesByCPU:(BOOL)byCPU count:(NSUInteger)n {
    NSArray *cpu = @[ @{ @"name": @"Xcode", @"cpu": @0.412, @"mem": @1.9e9 },
                      @{ @"name": @"Safari", @"cpu": @0.186, @"mem": @1.2e9 },
                      @{ @"name": @"Music", @"cpu": @0.071, @"mem": @3.1e8 },
                      @{ @"name": @"Mail", @"cpu": @0.034, @"mem": @2.4e8 },
                      @{ @"name": @"Finder", @"cpu": @0.012, @"mem": @1.6e8 } ];
    NSArray *mem = @[ @{ @"name": @"Xcode", @"cpu": @0.412, @"mem": @2.31e9 },
                      @{ @"name": @"Safari", @"cpu": @0.186, @"mem": @1.42e9 },
                      @{ @"name": @"Preview", @"cpu": @0.004, @"mem": @6.8e8 },
                      @{ @"name": @"Music", @"cpu": @0.071, @"mem": @3.1e8 },
                      @{ @"name": @"Mail", @"cpu": @0.034, @"mem": @2.4e8 } ];
    return [(byCPU ? cpu : mem) subarrayWithRange:NSMakeRange(0, MIN(n, 5))];
}
@end

// Smooth pseudo-random wave in 0..1, deterministic so the images are reproducible.
static double wave(int i, double phase, double base, double amp) {
    double v = base + amp * (0.55 * sin(i * 0.21 + phase) + 0.3 * sin(i * 0.53 + phase * 2.1) + 0.15 * sin(i * 1.7 + phase * 0.7));
    return fmax(0.02, fmin(0.98, v));
}

static void step(FakeSampler *s, int i) {
    s.cpuTotal = wave(i, 0.4, 0.34, 0.22);
    s.cpuUser = s.cpuTotal * 0.68; s.cpuSystem = s.cpuTotal * 0.32;
    NSMutableArray *cores = [NSMutableArray array];
    for (int c = 0; c < 14; c++) [cores addObject:@(wave(i + c * 7, c * 0.9, c < 4 ? 0.45 : 0.28, 0.3))];
    s.coreLoads = cores;
    s.gpuUtil = wave(i, 2.0, 0.42, 0.3); s.gpuRenderer = s.gpuUtil * 0.92; s.gpuTiler = s.gpuUtil * 0.61;
    s.memUsed = (uint64_t)(s.memTotal * wave(i, 1.1, 0.62, 0.04));
    s.netIn = 2.4e6 * wave(i, 0.2, 0.4, 0.5); s.netOut = 3.1e5 * wave(i, 1.4, 0.4, 0.5);
    s.diskRead = 4.2e7 * wave(i, 0.8, 0.25, 0.5); s.diskWrite = 1.3e7 * wave(i, 2.6, 0.25, 0.5);
    s.cpuTemp = 44 + 22 * wave(i, 0.4, 0.34, 0.22); s.gpuTemp = 40 + 18 * wave(i, 2.0, 0.42, 0.3);
}

static FakeSampler *makeSampler(void) {
    FakeSampler *s = [FakeSampler new];
    s.chipName = @"Apple M4 Pro"; s.eCores = 4; s.pCores = 10; s.gpuCores = 20;
    s.load1 = 3.42; s.load5 = 2.87; s.load15 = 2.51; s.uptime = 3 * 86400 + 7 * 3600 + 12 * 60;
    s.memTotal = 48ULL << 30; s.memApp = 19.6e9; s.memWired = 3.9e9; s.memCompressed = 2.1e9; s.memCached = 12.4e9;
    s.swapUsed = 0; s.swapInRate = 0; s.swapTotal = 0; s.memPressure = 1;
    s.netSessionIn = 3.8e9; s.netSessionOut = 6.2e8; s.netIface = @""; s.netIP = @"";
    s.volumes = @[ @{ @"name": @"Macintosh HD", @"total": @994.7e9, @"free": @412.3e9, @"internal": @YES, @"root": @YES },
                   @{ @"name": @"Backup", @"total": @2.0e12, @"free": @0.62e12, @"internal": @NO, @"root": @NO } ];
    s.cpuTempMax = 71; s.ssdTemp = 38; s.power = 18.6;
    s.fans = @[ @{ @"rpm": @1840, @"min": @1000, @"max": @4900 } ];
    s.batteries = @[ @{ @"name": @"Magic Keyboard", @"percent": @72, @"charging": @NO, @"category": @"Keyboard" },
                     @{ @"name": @"Magic Mouse", @"percent": @38, @"charging": @NO, @"category": @"Mouse" },
                     @{ @"name": @"AirPods Pro", @"percent": @91, @"charging": @YES, @"category": @"Headphones" } ];
    s.gpuUtil = NAN;
    step(s, 0);
    return s;
}

#pragma mark - drawing helpers

// Same layout as -[SPAppDelegate refreshPanel], without the popover.
static NSView *panelFor(SPModule *m) {
    SPFlippedView *v = [[SPFlippedView alloc] initWithFrame:NSMakeRect(0, 0, PANEL_W, 600)];
    v.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    CGFloat w = PANEL_W - 2 * MARGIN, y = 12;
    NSTextField *(^label)(NSString *, NSFont *, BOOL) = ^NSTextField *(NSString *s, NSFont *f, BOOL sec) {
        NSTextField *l = [NSTextField labelWithString:s];
        l.font = f; if (sec) l.textColor = NSColor.secondaryLabelColor;
        l.lineBreakMode = NSLineBreakByTruncatingTail;
        [v addSubview:l];
        return l;
    };
    label(m.title, [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold], NO).frame = NSMakeRect(MARGIN, y, 110, 18);
    NSTextField *hl = label(m.headline, [NSFont monospacedDigitSystemFontOfSize:14 weight:NSFontWeightSemibold], NO);
    hl.alignment = NSTextAlignmentRight; hl.frame = NSMakeRect(MARGIN + 110, y, w - 110, 18);
    y += 20;
    label(m.subtitle, [NSFont systemFontOfSize:10], YES).frame = NSMakeRect(MARGIN, y, w, 14);
    y += 22;
    if (m.graphSeries) {
        SPGraphView *g = [[SPGraphView alloc] initWithFrame:NSMakeRect(MARGIN, y, w, 70)];
        g.series = m.graphSeries; g.colors = m.graphColors; g.maxValue = m.graphMax;
        g.minAutoMax = m.graphMinAutoMax; g.formatter = m.graphFormatter;
        [v addSubview:g]; y += 80;
    }
    if (m.bars.count) {
        SPBarsView *b = [[SPBarsView alloc] initWithFrame:NSMakeRect(MARGIN, y, w, 48)];
        b.values = m.bars; b.labels = m.barLabels; b.barColors = m.barColors;
        [v addSubview:b]; y += 58;
    }
    NSTextField *d = [NSTextField labelWithString:@""];
    d.maximumNumberOfLines = 0;
    d.attributedStringValue = [m detailsForWidth:w];
    CGFloat h = ceil([d.cell cellSizeForBounds:NSMakeRect(0, 0, w, CGFLOAT_MAX)].height);
    d.frame = NSMakeRect(MARGIN, y, w, h); [v addSubview:d];
    y += h + 14;
    NSBox *sep = [[NSBox alloc] initWithFrame:NSMakeRect(MARGIN, y, w, 1)]; sep.boxType = NSBoxSeparator; [v addSubview:sep];
    y += 9;
    NSButton *gear = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"gearshape" accessibilityDescription:nil] target:nil action:nil];
    gear.bordered = NO; gear.frame = NSMakeRect(MARGIN - 2, y, 22, 22); [v addSubview:gear];
    NSButton *am = [NSButton buttonWithTitle:NSLocalizedString(@"Activity Monitor", nil) target:nil action:nil];
    am.bezelStyle = NSBezelStyleRounded; am.controlSize = NSControlSizeSmall; am.font = [NSFont systemFontOfSize:11];
    [am sizeToFit];
    am.frame = NSMakeRect(PANEL_W - MARGIN - NSWidth(am.frame), y, NSWidth(am.frame), 22); [v addSubview:am];
    y += 32;
    [v setFrameSize:NSMakeSize(PANEL_W, y)];
    return v;
}

// Draws a view hierarchy into the current context at `origin` (bottom-left, in points).
static void drawView(NSView *v, NSPoint origin) {
    NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
    [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
    [rep drawInRect:NSMakeRect(origin.x, origin.y, NSWidth(v.bounds), NSHeight(v.bounds)) fromRect:NSZeroRect
          operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}

static NSImage *tinted(NSImage *template, NSColor *c) {
    return [NSImage imageWithSize:template.size flipped:NO drawingHandler:^BOOL(NSRect r) {
        [template drawInRect:r];
        [c set]; NSRectFillUsingOperation(r, NSCompositingOperationSourceAtop);
        return YES;
    }];
}

static void wallpaper(NSRect r) {
    NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:
        [NSColor colorWithSRGBRed:0.11 green:0.13 blue:0.30 alpha:1], 0.0,
        [NSColor colorWithSRGBRed:0.28 green:0.16 blue:0.42 alpha:1], 0.55,
        [NSColor colorWithSRGBRed:0.62 green:0.27 blue:0.42 alpha:1], 1.0, nil];
    [g drawInRect:r angle:-35];
}

// Popover chrome: rounded dark card with a small arrow at `arrowX` on top, then the panel inside.
static void popover(NSView *panel, NSPoint topLeft, CGFloat arrowX) {
    NSSize s = panel.bounds.size;
    NSRect card = NSMakeRect(topLeft.x, topLeft.y - s.height, s.width, s.height);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:card xRadius:11 yRadius:11];
    if (arrowX >= 0) {   // negative = no arrow
        [p moveToPoint:NSMakePoint(arrowX - 10, NSMaxY(card))];
        [p lineToPoint:NSMakePoint(arrowX, NSMaxY(card) + 9)];
        [p lineToPoint:NSMakePoint(arrowX + 10, NSMaxY(card))];
        [p closePath];
    }
    [NSGraphicsContext saveGraphicsState];
    NSShadow *sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.45]; sh.shadowBlurRadius = 24; sh.shadowOffset = NSMakeSize(0, -8);
    [sh set];
    [[NSColor colorWithSRGBRed:0.16 green:0.16 blue:0.18 alpha:0.97] setFill]; [p fill];
    [NSGraphicsContext restoreGraphicsState];
    [[NSColor colorWithWhite:1 alpha:0.12] setStroke]; p.lineWidth = 1; [p stroke];
    drawView(panel, card.origin);
}

static void writePNG(NSString *path, NSSize size, void (^draw)(NSRect)) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)size.width * 2
        pixelsHigh:(NSInteger)size.height * 2 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep.size = size;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua] performAsCurrentDrawingAppearance:^{ draw(NSMakeRect(0, 0, size.width, size.height)); }];
    [NSGraphicsContext restoreGraphicsState];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (![png writeToFile:path atomically:YES]) { fprintf(stderr, "cannot write %s\n", path.UTF8String); exit(1); }
    printf("wrote %s (%.0fx%.0f px)\n", path.UTF8String, size.width * 2, size.height * 2);
}

#pragma mark - images

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "usage: %s <output dir>\n", argv[0]); return 2; }
        NSString *out = @(argv[1]);
        [NSApplication sharedApplication];
        NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

        FakeSampler *s = makeSampler();
        NSMutableArray<SPModule *> *mods = [NSMutableArray array];
        for (NSInteger k = 0; k < SPModuleCount; k++) [mods addObject:[[SPModule alloc] initWithKind:k sampler:(SPSampler *)(id)s]];
        for (int i = 0; i < 90; i++) { step(s, i); for (SPModule *m in mods) [m recordSample]; }

        // 1) hero: menu bar with every module, CPU panel open
        NSView *cpuPanel = panelFor(mods[SPModuleCPU]);
        NSSize heroSize = NSMakeSize(880, NSStatusBar.systemStatusBar.thickness + 12 + NSHeight(cpuPanel.bounds) + 44);
        writePNG([out stringByAppendingPathComponent:@"hero.png"], heroSize, ^(NSRect r) {
            NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:r xRadius:14 yRadius:14];
            [clip addClip];
            wallpaper(r);
            CGFloat barH = NSStatusBar.systemStatusBar.thickness, top = NSMaxY(r);
            [[NSColor colorWithWhite:0 alpha:0.32] setFill];
            NSRectFillUsingOperation(NSMakeRect(0, top - barH, NSWidth(r), barH), NSCompositingOperationSourceOver);
            // right to left: system glyphs, then the modules (CPU leftmost, like the app)
            CGFloat x = NSWidth(r) - 14;
            for (NSString *sym in @[@"switch.2", @"wifi"]) {
                NSImage *g = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:nil];
                g = [g imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightRegular]];
                x -= g.size.width;
                [tinted(g, NSColor.whiteColor) drawAtPoint:NSMakePoint(x, top - barH + (barH - g.size.height) / 2) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
                x -= 16;
            }
            x -= 4;
            CGFloat cpuX = 0, cpuW = 0;
            for (SPModule *m in mods.reverseObjectEnumerator) {
                NSImage *img = tinted(m.statusImage, NSColor.whiteColor);
                x -= img.size.width;
                if (m.kind == SPModuleCPU) {
                    cpuX = x; cpuW = img.size.width;
                    [[NSColor colorWithWhite:1 alpha:0.18] setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x - 5, top - barH + 2, img.size.width + 10, barH - 4) xRadius:5 yRadius:5] fill];
                }
                [img drawAtPoint:NSMakePoint(x, top - barH) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
                x -= 14;
            }
            NSView *panel = cpuPanel;
            CGFloat arrow = cpuX + cpuW / 2;
            popover(panel, NSMakePoint(fmax(24, arrow - PANEL_W / 2), top - barH - 12), arrow);
        });

        // 2) three more panels side by side: GPU, disk, sensors
        NSArray *kinds = @[@(SPModuleGPU), @(SPModuleDisk), @(SPModuleSensors)];
        NSMutableArray<NSView *> *panels = [NSMutableArray array];
        CGFloat maxH = 0;
        for (NSNumber *k in kinds) { NSView *p = panelFor(mods[k.integerValue]); [panels addObject:p]; maxH = fmax(maxH, NSHeight(p.bounds)); }
        CGFloat gap = 26, pad = 30;
        NSSize gridSize = NSMakeSize(pad * 2 + PANEL_W * panels.count + gap * (panels.count - 1), maxH + pad * 2 + 10);
        writePNG([out stringByAppendingPathComponent:@"panels.png"], gridSize, ^(NSRect r) {
            [[NSBezierPath bezierPathWithRoundedRect:r xRadius:14 yRadius:14] addClip];
            wallpaper(r);
            for (NSUInteger i = 0; i < panels.count; i++) {
                CGFloat px = pad + i * (PANEL_W + gap);
                popover(panels[i], NSMakePoint(px, NSMaxY(r) - pad - 10), -100);
            }
        });
    }
    return 0;
}
