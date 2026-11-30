// Renders the memory panel from SAMPLE data, light and dark, in the three states,
// with and without the explanation. Usage: tools/render-ram.sh <out folder>

#import <Cocoa/Cocoa.h>
#import "SPMemoryView.h"
#import "SPViews.h"

#define PANEL_W 360
#define MARGIN  16

static SPMemorySnapshot *sample(int kind) {
    SPMemorySnapshot *m = [SPMemorySnapshot new];
    m.total = 48ULL << 30;
    m.processes = @[ @{ @"name": @"Safari", @"path": @"/Applications/Safari.app", @"mem": @3.42e9, @"running": @YES }, @{ @"name": @"Mail", @"path": @"/System/Applications/Mail.app", @"mem": @1.86e9, @"running": @YES },
                     @{ @"name": @"Music", @"path": @"/System/Applications/Music.app", @"mem": @7.4e8, @"running": @YES }, @{ @"name": @"Photos", @"path": @"/System/Applications/Photos.app", @"mem": @6.1e8, @"running": @YES },
                     @{ @"name": @"Notes", @"path": @"/System/Applications/Notes.app", @"mem": @3.3e8, @"running": @YES } ];
    switch (kind) {
        case 0: m.app = 19.6e9; m.wired = 3.9e9; m.compressed = 2.1e9; m.cached = 12.4e9; m.pressure = 1; break;
        case 1: m.app = 33.8e9; m.wired = 5.2e9; m.compressed = 7.9e9; m.cached = 2.6e9; m.swapUsed = 1.3e9; m.swapTotal = 4.3e9; m.pressure = 2; break;
        case 3: m.total = 8ULL << 30; m.app = 3.9e9; m.wired = 1.8e9; m.compressed = 2.9e9; m.cached = 1.1e9; m.swapUsed = 6.9e9; m.swapTotal = 8.6e9; m.pressure = 1;
                m.processes = @[ @{ @"name": @"Safari", @"path": @"/Applications/Safari.app", @"mem": @1.42e9, @"running": @YES }, @{ @"name": @"Mail", @"path": @"/System/Applications/Mail.app", @"mem": @9.6e8, @"running": @YES }, @{ @"name": @"Music", @"path": @"/System/Applications/Music.app", @"mem": @3.4e8, @"running": @YES } ]; break;
        default: m.app = 35.1e9; m.wired = 5.9e9; m.compressed = 10.1e9; m.cached = 0.6e9; m.swapUsed = 6.4e9; m.swapTotal = 7.5e9; m.pressure = 2; break;
    }
    m.used = MIN(m.total, m.app + m.wired + m.compressed);
    // disk waits (swap-in bytes/s): none, a few bursts, sustained; "earlier" = the owner's 8 GB Mac
    NSMutableArray *sw = [NSMutableArray array];
    for (int i = 0; i < 90; i++) {
        double r = 0;
        if (kind == 1 && (i % 17 > 12 || i > 84)) r = 7e6 + 3e6 * sin(i);
        if (kind == 2) r = i > 40 ? 26e6 + 18e6 * fabs(sin(i * 0.7)) : (i % 9 == 0 ? 6e6 : 0);
        if (kind == 3) r = i % 23 == 0 ? 1.4e6 : 4e5;
        [sw addObject:@(r)];
    }
    m.swapInHistory = sw;
    if (kind == 3) m.lastSlow = [NSDate dateWithTimeIntervalSinceNow:-6 * 60 - 10];
    return m;
}

static NSView *panel(SPMemorySnapshot *m, BOOL explained, BOOL dark) {
    SPFlippedView *v = [[SPFlippedView alloc] initWithFrame:NSMakeRect(0, 0, PANEL_W, 900)];
    v.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    v.wantsLayer = YES;
    v.layer.backgroundColor = (dark ? [NSColor colorWithSRGBRed:0.17 green:0.17 blue:0.18 alpha:1]
                                    : [NSColor colorWithSRGBRed:0.95 green:0.95 blue:0.95 alpha:1]).CGColor;
    CGFloat w = PANEL_W - 2 * MARGIN;
    SPMemoryView *mv = [[SPMemoryView alloc] initWithFrame:NSZeroRect];
    mv.snapshot = m; mv.explained = explained;
    // the dark critical shot shows the in-row "Quit?" question
    if (dark && m.state == SPMemCritical) [mv setValue:@"/Applications/Safari.app" forKey:@"confirmPath"]; m.chip = m.total > (16ULL << 30) ? @"M4 Max" : @"M1";
    __block CGFloat h;
    [v.appearance performAsCurrentDrawingAppearance:^{ h = [mv heightForWidth:w]; }];
    mv.frame = NSMakeRect(MARGIN, 0, w, h);
    [v addSubview:mv];
    CGFloat y = h + 4;
    [v setFrameSize:NSMakeSize(PANEL_W, y)];
    return v;
}

static void writePNG(NSView *v, NSString *path) {
    NSSize s = v.bounds.size;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)s.width * 2
        pixelsHigh:(NSInteger)s.height * 2 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep.size = s;
    [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (![png writeToFile:path atomically:YES]) { fprintf(stderr, "cannot write %s\n", path.UTF8String); exit(1); }
    printf("%s\n", path.UTF8String);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSString *out = argc > 1 ? @(argv[1]) : @".";
        NSString *names[4] = { @"ok", @"tight", @"critical", @"earlier" };
        for (int k = 0; k < 4; k++)
            for (int d = 0; d < 2; d++)
                for (int e = 0; e < 2; e++) {
                    NSView *v = panel(sample(k), e, d);
                    writePNG(v, [out stringByAppendingPathComponent:[NSString stringWithFormat:@"ram-%@-%@%@.png", names[k], d ? @"dark" : @"light", e ? @"-explained" : @""]]);
                }
    }
    return 0;
}
