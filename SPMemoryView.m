#import "SPMemoryView.h"
#import "SPModule.h"


@implementation SPMemorySnapshot

- (uint64_t)free { return self.total > self.used ? self.total - self.used : 0; }

#define GiB 1073741824.0
#define MB  1000000.0
static NSString *memGB(double b);

// Swap-in is the only reading that means "an app is waiting on the disk now".
// How much swap exists says nothing: it stays allocated until a restart.
- (double)swapInRate {
    NSArray<NSNumber *> *h = self.swapInHistory;
    if (!h.count) return 0;
    NSUInteger n = MIN(5, h.count); double sum = 0;
    for (NSUInteger i = h.count - n; i < h.count; i++) sum += h[i].doubleValue;
    return sum / n;
}

- (SPMemSlow)slowNow {
    double r = self.swapInRate;
    return r >= 20 * MB ? SPMemSlowHeavy : r >= 5 * MB ? SPMemSlowSome : SPMemSlowNone;
}

// A full RAM with normal pressure and no disk waits is macOS doing its job,
// so neither the percentage nor the swap size decides.
- (SPMemReason)reason {
    if (!self.total) return SPMemNoData;
    if (self.pressure >= 4) return SPMemQuit;          // critical wins even with no swap-in samples
    if (self.pressure == 2 && !self.swapInHistory.count) // kernel warning is independent of swap-in history
        return SPMemPressure;
    if (!self.swapInHistory.count) return SPMemNoData; // slowdown signal not read yet
    switch (self.slowNow) {
        case SPMemSlowHeavy: return SPMemSlowing;
        case SPMemSlowSome:  return SPMemSwapping;
        default: break;
    }
    if (self.pressure < 1 && self.slowNow == SPMemSlowNone) return SPMemNoData; // pressure missing, nothing waiting
    if (self.pressure == 2) return SPMemPressure;
    return SPMemFine;
}

- (SPMemState)state {
    switch (self.reason) {
        case SPMemQuit: case SPMemSlowing: return SPMemCritical;
        case SPMemPressure: case SPMemSwapping: return SPMemTight;
        case SPMemNoData: return SPMemUnknown;
        default: return SPMemOK;
    }
}

@end

NSColor *SPMemStateColor(SPMemState s) {
    switch (s) {
        case SPMemOK:       return NSColor.systemGreenColor;
        case SPMemTight:    return NSColor.systemOrangeColor;
        case SPMemCritical: return NSColor.systemRedColor;
        case SPMemUnknown:  return NSColor.secondaryLabelColor;
    }
    return NSColor.secondaryLabelColor;
}

NSString *SPMemStateEmoji(SPMemState s) {
    switch (s) {
        case SPMemOK:       return @"🧘";
        case SPMemTight:    return @"🔥";
        case SPMemCritical: return @"🛑";
        case SPMemUnknown:  return @"";
    }
    return @"";
}

NSString *SPMemPillText(SPMemorySnapshot *m) {
    switch (m.reason) {
        case SPMemNoData:   return NSLocalizedString(@"No reading", nil);
        case SPMemQuit:     return NSLocalizedString(@"Quit an app", nil);
        case SPMemSlowing:  return NSLocalizedString(@"Slowing down", nil);
        case SPMemSwapping: return NSLocalizedString(@"A bit slow", nil);
        case SPMemPressure: return NSLocalizedString(@"Under pressure", nil);
        case SPMemFine:     return NSLocalizedString(@"Running smooth", nil);
    }
    return @"";
}

// Same units as the capacity and as Activity Monitor (binary GB), so the parts add up to the header.
static NSString *memGB(double b) {
    if (b < 1024.0 * 1048576.0) return [NSString localizedStringWithFormat:@"%.0f MB", b / 1048576.0];
    return [NSString localizedStringWithFormat:@"%.1f GB", b / GiB];
}

// Folders of apps a person can quit. Safari on macOS 13+ is a Cryptex symlink:
// proc_pidpath and bundleURL.path both return the Preboot path. Callers keep that path as read.
BOOL SPIsUserAppPath(NSString *path) {
    return [path hasPrefix:@"/Applications/"] || [path hasPrefix:@"/System/Applications/"]
        || [path hasPrefix:@"/System/Volumes/Preboot/Cryptexes/App/System/Applications/"]
        || [path hasPrefix:[NSHomeDirectory() stringByAppendingString:@"/Applications/"]];
}

// Only a running user app: never the system, the Finder, the Dock or SysPulse itself.
// /System/Applications holds user apps (Mail, Music, Notes). Finder lives under
// /System/Library and stays refused. The X needs @"running" from the host.
BOOL SPMemCanQuit(NSDictionary *app) {
    NSString *path = app[@"path"];
    if (![app[@"running"] boolValue] || !SPIsUserAppPath(path)) return NO;
    NSString *name = path.lastPathComponent.stringByDeletingPathExtension;
    if ([@[@"Finder", @"Dock", @"SysPulse", @"loginwindow"] containsObject:name]) return NO;
    return [path isEqualToString:NSBundle.mainBundle.bundlePath] ? NO : YES;
}

#pragma mark - drawing helpers

static NSDictionary *A(CGFloat size, NSFontWeight w, NSColor *c, BOOL tabular) {
    NSFont *f = tabular ? [NSFont monospacedDigitSystemFontOfSize:size weight:w] : [NSFont systemFontOfSize:size weight:w];
    return @{ NSFontAttributeName: f, NSForegroundColorAttributeName: c };
}

static NSSize sz(NSString *s, NSDictionary *a) { return s.length ? [s sizeWithAttributes:a] : NSZeroSize; }

// `top` is the top of the line (the view is flipped).
static void text(NSString *s, NSDictionary *a, CGFloat x, CGFloat top) {
    if (!s.length) return;
    NSSize z = sz(s, a);
    [s drawWithRect:NSMakeRect(x, top, ceil(z.width) + 2, ceil(z.height)) options:NSStringDrawingUsesLineFragmentOrigin attributes:a];
}

static void textRight(NSString *s, NSDictionary *a, CGFloat right, CGFloat top) { text(s, a, right - ceil(sz(s, a).width), top); }

static void fillRound(NSRect r, CGFloat rad, NSColor *c) {
    if (r.size.width <= 0 || r.size.height <= 0) return;
    [c setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad] fill];
}

static BOOL isDark(void) {
    return [[NSAppearance.currentDrawingAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]]
            isEqualToString:NSAppearanceNameDarkAqua];
}

static NSColor *secondary(void) { return isDark() ? [NSColor colorWithWhite:1 alpha:0.62] : NSColor.secondaryLabelColor; }
static NSColor *tertiary(void)  { return isDark() ? [NSColor colorWithWhite:1 alpha:0.38] : NSColor.tertiaryLabelColor; }
static NSColor *track(void)     { return [NSColor.labelColor colorWithAlphaComponent:0.08]; }

static void hairline(CGFloat y, CGFloat w) {
    [[NSColor.labelColor colorWithAlphaComponent:0.10] setFill];
    NSRectFillUsingOperation(NSMakeRect(0, y, w, 0.5), NSCompositingOperationSourceOver);
}

#pragma mark - view

@implementation SPMemoryView {
    NSRect _helpRect;   // the ? in the title row
    NSRect _gearRect, _activityRect;
    NSMutableArray<NSArray *> *_xHits;   // @[rect, app] for every X in the list
    NSString *_confirmPath;              // the row asking "Quit?", by app bundle
    NSRect _yesRect, _noRect;
}

- (BOOL)isFlipped { return YES; }
- (instancetype)initWithFrame:(NSRect)r { if ((self = [super initWithFrame:r])) (void)0; return self; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)viewDidChangeEffectiveAppearance { [self setNeedsDisplay:YES]; }

- (void)resetTransientState {
    _confirmPath = nil;
    _yesRect = _noRect = NSZeroRect;
}

- (CGFloat)heightForWidth:(CGFloat)w { return [self layout:w draw:NO]; }
- (void)drawRect:(NSRect)dirty { [self layout:NSWidth(self.bounds) draw:YES]; }

- (void)resetCursorRects {
    if (!NSIsEmptyRect(_helpRect)) [self addCursorRect:_helpRect cursor:NSCursor.pointingHandCursor];
    for (NSArray *h in _xHits) [self addCursorRect:[h[0] rectValue] cursor:NSCursor.pointingHandCursor];
    if (!NSIsEmptyRect(_yesRect)) { [self addCursorRect:_yesRect cursor:NSCursor.pointingHandCursor]; [self addCursorRect:_noRect cursor:NSCursor.pointingHandCursor]; }
    if (!NSIsEmptyRect(_gearRect)) { [self addCursorRect:_gearRect cursor:NSCursor.pointingHandCursor]; [self addCursorRect:_activityRect cursor:NSCursor.pointingHandCursor]; }
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    // inline confirm: the row itself asks, nothing leaves the panel
    if (_confirmPath && !NSIsEmptyRect(_yesRect)) {
        if (NSPointInRect(p, _yesRect)) {
            for (NSDictionary *a in self.snapshot.processes) if ([a[@"path"] isEqualToString:_confirmPath] && self.onQuit) self.onQuit(a);
            _confirmPath = nil; [self setNeedsDisplay:YES]; return;
        }
        if (NSPointInRect(p, _noRect)) { _confirmPath = nil; [self setNeedsDisplay:YES]; return; }
    }
    for (NSArray *h in _xHits) if (NSPointInRect(p, [h[0] rectValue])) { _confirmPath = h[1][@"path"]; [self setNeedsDisplay:YES]; return; }
    if (NSPointInRect(p, _gearRect) && self.onGear) { self.onGear(_gearRect); return; }
    if (NSPointInRect(p, _activityRect) && self.onActivity) { self.onActivity(); return; }
    if (!NSPointInRect(p, _helpRect)) return;
    self.explained = !self.explained;
    if (self.onToggle) self.onToggle();
}

#pragma mark - card grammar (same as Tokenmaxxing: icon · name · plan, pill, fat bar, one meta line)

static const CGFloat kPadTop = 14, kPadBot = 12, kRowH = 18, kIcon = 14, kBarH = 20;

static void symbol(NSString *name, NSRect r, NSColor *c) {
    NSImage *img = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
    if (!img) return;
    NSImageSymbolConfiguration *cfg = [[NSImageSymbolConfiguration configurationWithPointSize:NSHeight(r) weight:NSFontWeightSemibold]
                                       configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[c]]];
    img = [img imageWithSymbolConfiguration:cfg];
    NSSize s = img.size;
    CGFloat k = fmin(NSWidth(r) / s.width, NSHeight(r) / s.height);
    NSRect d = NSMakeRect(NSMidX(r) - s.width * k / 2, NSMidY(r) - s.height * k / 2, s.width * k, s.height * k);
    [img drawInRect:d fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}

static NSColor *pillInk(NSColor *sc) { return isDark() ? sc : [sc blendedColorWithFraction:0.20 ofColor:NSColor.secondaryLabelColor]; }

// Header row of a card. pill may be nil. Returns the y under the row.
static CGFloat cardHead(NSString *icon, NSString *name, NSString *plan, NSString *pill, NSString *emoji, NSColor *sc, CGFloat y, CGFloat W, BOOL draw) {
    if (draw) {
        NSDictionary *nameA = A(13, NSFontWeightSemibold, NSColor.labelColor, NO), *planA = A(13, NSFontWeightRegular, secondary(), NO);
        symbol(icon, NSMakeRect(0, y + (kRowH - kIcon) / 2, kIcon, kIcon), NSColor.labelColor);
        CGFloat x = kIcon + 6;
        text(name, nameA, x, y + (kRowH - sz(name, nameA).height) / 2);
        x += ceil(sz(name, nameA).width) + 6;
        if (plan.length) text(plan, planA, x, y + (kRowH - sz(plan, planA).height) / 2);
        if (pill.length) {
            NSDictionary *pa = A(11, NSFontWeightRegular, pillInk(sc), YES), *ea = A(10, NSFontWeightRegular, NSColor.labelColor, NO);
            CGFloat ew = emoji.length ? ceil(sz(emoji, ea).width) + 3 : 0;
            CGFloat pw = 8 + ceil(sz(pill, pa).width) + ew + 8;
            NSRect pr = NSMakeRect(W - pw, y, pw, kRowH);
            fillRound(pr, 9, [sc colorWithAlphaComponent:isDark() ? 0.14 : 0.10]);
            text(pill, pa, NSMinX(pr) + 8, y + (kRowH - sz(pill, pa).height) / 2);
            if (emoji.length) textRight(emoji, ea, NSMaxX(pr) - 8, y + (kRowH - sz(emoji, ea).height) / 2);
        }
    }
    return y + kRowH;
}

#pragma mark - layout

// Base under an opaque dark fill, as Tokenmaxxing: an ancestor's solid layer, else the popover gray #2c2c2e.
- (NSColor *)panelBase {
    for (NSView *v = self.superview; v; v = v.superview) {
        if (!v.wantsLayer || !v.layer.backgroundColor) continue;
        NSColor *c = [[NSColor colorWithCGColor:v.layer.backgroundColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        if (c && c.alphaComponent > 0.99) return c;
    }
    return [NSColor colorWithSRGBRed:44 / 255.0 green:44 / 255.0 blue:46 / 255.0 alpha:1];
}

static NSColor *mixOpaque(NSColor *base, CGFloat f, NSColor *tint) {
    NSColor *b = [base colorUsingColorSpace:NSColorSpace.sRGBColorSpace], *t = [tint colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (!b || !t) return tint;
    CGFloat u = 1 - f;
    return [NSColor colorWithSRGBRed:u * b.redComponent + f * t.redComponent green:u * b.greenComponent + f * t.greenComponent
                                blue:u * b.blueComponent + f * t.blueComponent alpha:1];
}

// The four parts of the RAM bar. Light: the system color and two shades of it. Dark: muted mixes
// on the panel, the way Tokenmaxxing fills its dark bars. File cache is reclaimable, so neutral.
- (NSColor *)part:(int)i state:(NSColor *)sc {
    if (isDark()) {
        NSColor *base = [self panelBase];
        switch (i) {
            case 0: return mixOpaque(base, 0.34, sc);
            case 1: return mixOpaque(base, 0.60, sc);
            case 2: return mixOpaque(base, 0.18, sc);
            default: return [NSColor.labelColor colorWithAlphaComponent:0.12];
        }
    }
    switch (i) {
        case 0: return sc;
        case 1: return [sc blendedColorWithFraction:0.35 ofColor:NSColor.blackColor];
        case 2: return [sc blendedColorWithFraction:0.50 ofColor:NSColor.whiteColor];
        default: return [NSColor.labelColor colorWithAlphaComponent:0.16];
    }
}

// Tokenmaxxing's secondary-window ring: r 9.75, line 2.5, the number inside.
static void usageRing(NSRect box, double pct, NSColor *arcColor) {
    NSPoint c = NSMakePoint(NSMidX(box), NSMidY(box));
    NSBezierPath *t = [NSBezierPath bezierPath];
    [t appendBezierPathWithArcWithCenter:c radius:9.75 startAngle:0 endAngle:360 clockwise:NO];
    t.lineWidth = 2.5; [track() setStroke]; [t stroke];
    double v = fmin(100, fmax(0, isnan(pct) ? 0 : pct));
    if (v > 0) {
        NSBezierPath *arc = [NSBezierPath bezierPath];
        arc.lineWidth = 2.5;
        if (v >= 100) [arc appendBezierPathWithArcWithCenter:c radius:9.75 startAngle:0 endAngle:360 clockwise:NO];
        else [arc appendBezierPathWithArcWithCenter:c radius:9.75 startAngle:-90 endAngle:-90 + v / 100 * 360 clockwise:NO];
        [arcColor setStroke]; [arc stroke];
    }
    long n = lround(v);
    NSDictionary *a = A(n >= 100 ? 8 : 9, NSFontWeightSemibold, NSColor.labelColor, YES);
    NSString *num = [NSString stringWithFormat:@"%ld", n];
    NSSize z = sz(num, a);
    text(num, a, c.x - z.width / 2, c.y - z.height / 2);
}

// One routine measures and draws, so the height can never disagree with the drawing.
- (CGFloat)layout:(CGFloat)W draw:(BOOL)draw {
    SPMemorySnapshot *m = self.snapshot;
    if (!m) return 0;
    SPMemState st = m.state;
    NSColor *sc = SPMemStateColor(st);
    double total = m.total ? (double)m.total : 1;
    CGFloat y = 12;

    // ── header, as Tokenmaxxing: big title, quiet meta, icon buttons on the trailing edge
    // the app name as a watermark, Tokenmaxxing's title: rounded, spaced capitals, label at 16%
    NSFont *sys = [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold];
    NSFontDescriptor *rd = [sys.fontDescriptor fontDescriptorWithDesign:NSFontDescriptorSystemDesignRounded];
    NSDictionary *titleA = @{ NSFontAttributeName: (rd ? [NSFont fontWithDescriptor:rd size:12.5] : nil) ?: sys, NSKernAttributeName: @1.0,
                              NSForegroundColorAttributeName: [NSColor.labelColor colorWithAlphaComponent:0.16] };
    NSString *title = @"SYSPULSE";
    _gearRect = NSMakeRect(W - 26, y, 26, 24);
    _activityRect = NSMakeRect(NSMinX(_gearRect) - 5 - 26, y, 26, 24);
    _helpRect = NSMakeRect(NSMinX(_activityRect) - 5 - 26, y, 26, 24);
    if (draw) {
        text(title, titleA, 0, y + (24 - sz(title, titleA).height) / 2);
        // icon buttons: soft round plates, full-strength glyphs
        NSColor *ic = [NSColor.labelColor colorWithAlphaComponent:0.85];
        NSColor *plate = [NSColor.labelColor colorWithAlphaComponent:isDark() ? 0.10 : 0.06];
        for (int i = 0; i < 3; i++) fillRound(i == 0 ? _helpRect : i == 1 ? _activityRect : _gearRect, 7, plate);
        symbol(@"gearshape.fill", NSInsetRect(_gearRect, 5, 5), ic);
        symbol(@"chart.bar.xaxis", NSInsetRect(_activityRect, 5.5, 5.5), ic);
        symbol(self.explained ? @"questionmark.circle.fill" : @"questionmark", NSInsetRect(_helpRect, 6, 5), ic);
        // the chip, as a capsule with its glyph
        if (m.chip.length) {
            NSDictionary *chA = A(11.5, NSFontWeightSemibold, secondary(), NO);
            CGFloat cw = 7 + 13 + 4 + ceil(sz(m.chip, chA).width) + 9;
            NSRect cr = NSMakeRect(NSMinX(_helpRect) - 8 - cw, y + 2, cw, 20);
            fillRound(cr, 10, plate);
            symbol(@"cpu", NSMakeRect(NSMinX(cr) + 7, NSMinY(cr) + 3.5, 13, 13), secondary());
            text(m.chip, chA, NSMinX(cr) + 7 + 13 + 4, NSMinY(cr) + (20 - sz(m.chip, chA).height) / 2);
        }
        static NSString *const lvls[] = { @"—", @"normal", @"warning", @"—", @"critical" };
        int pl = m.pressure >= 0 && m.pressure <= 4 ? m.pressure : 0;
        NSString *tip = [NSString stringWithFormat:@"%@ %@ · %@ %@", NSLocalizedString(@"In use", nil), memGB(m.used),
                         NSLocalizedString(@"Pressure", nil).lowercaseString, NSLocalizedString(lvls[pl], nil)];
        if (![self.toolTip isEqualToString:tip]) self.toolTip = tip;
    }
    y += 24 + 8;
    if (draw) hairline(y, W);

    // ── glossary, only when asked (the ?)
    if (self.explained) {
        y += 12;
        for (NSAttributedString *s in [self glossary]) {
            CGFloat gh = ceil([s boundingRectWithSize:NSMakeSize(W, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin].size.height);
            if (draw) [s drawWithRect:NSMakeRect(0, y, W, gh) options:NSStringDrawingUsesLineFragmentOrigin];
            y += gh + 4;
        }
        y += 8;
        if (draw) hairline(y, W);
    }

    // ── the RAM card
    y += kPadTop;
    y = cardHead(@"memorychip", @"RAM", [NSString localizedStringWithFormat:@"%.0f GB", m.total / GiB], SPMemPillText(m), SPMemStateEmoji(st), sc, y, W, draw);
    y += 6;
    double vals[4] = { m.app / total, m.wired / total, m.compressed / total, m.cached / total };
    double usedFrac = fmin(1, (double)m.used / total);
    if (draw) {
        // main bar, exactly Tokenmaxxing's: one fill for what is used, the % on a chip where it ends
        NSRect tr = NSMakeRect(0, y + 3, W, kBarH);
        fillRound(tr, 7, track());
        CGFloat usedW = fmax(W * usedFrac, usedFrac > 0 ? W * 0.025 : 0);
        NSColor *fill = isDark() ? mixOpaque([self panelBase], 0.30, sc) : sc;
        NSRect fr = NSMakeRect(0, NSMinY(tr), fmin(W, usedW), kBarH);
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRoundedRect:tr xRadius:7 yRadius:7] addClip];
        NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:fr xRadius:7 yRadius:7];
        [fill setFill]; [fp fill];
        if (isDark()) { [NSGraphicsContext saveGraphicsState]; [fp addClip]; fp.lineWidth = 2; [[sc colorWithAlphaComponent:0.45] setStroke]; [fp stroke]; [NSGraphicsContext restoreGraphicsState]; }
        [NSGraphicsContext restoreGraphicsState];
        NSString *pct = [NSString stringWithFormat:@"%.0f%%", usedFrac * 100];
        NSDictionary *pctA = A(12, NSFontWeightBold, isDark() ? NSColor.labelColor : NSColor.whiteColor, YES);
        NSSize psz = sz(pct, pctA);
        if (usedFrac >= 0.16) {
            CGFloat bw = ceil(psz.width) + 10, bh = MIN(16, psz.height + 4);
            NSRect bg = NSMakeRect(fmax(2, NSMaxX(fr) - 2 - bw), NSMinY(tr) + (kBarH - bh) / 2, bw, bh);
            fillRound(bg, 4, fill);
            text(pct, pctA, NSMidX(bg) - psz.width / 2, NSMidY(bg) - psz.height / 2);
        } else {
            text(pct, A(12, NSFontWeightBold, sc, YES), NSMaxX(fr) + 7, NSMinY(tr) + (kBarH - psz.height) / 2);
        }

        // what fills it: a thin strip under the bar, same scale, read with the legend
        NSRect st2 = NSMakeRect(0, NSMaxY(tr) + 4, W, 4);
        fillRound(st2, 2, track());
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRoundedRect:st2 xRadius:2 yRadius:2] addClip];
        CGFloat x = 0;
        for (int i = 0; i < 4; i++) {
            CGFloat w = fmin(W - x, round(W * fmax(0, vals[i])));
            if (w <= 0) continue;
            [[self part:i state:sc] setFill];
            NSRectFillUsingOperation(NSMakeRect(x, NSMinY(st2), w, 4), NSCompositingOperationSourceOver);
            if (x > 0) { [[NSColor.windowBackgroundColor colorWithAlphaComponent:0.7] setFill]; NSRectFillUsingOperation(NSMakeRect(x, NSMinY(st2), 1, 4), NSCompositingOperationSourceOver); }
            x += w;
        }
        [NSGraphicsContext restoreGraphicsState];
    }
    y += 26 + 8 + 8;

    // legend: dot + value, the name small underneath
    NSString *names[4] = { NSLocalizedString(@"Apps", nil), @"Wired", NSLocalizedString(@"Compressed", nil), NSLocalizedString(@"File cache", nil) };
    uint64_t bytes[4] = { m.app, m.wired, m.compressed, m.cached };
    NSDictionary *valA = A(11.5, NSFontWeightMedium, secondary(), YES), *capA = A(10, NSFontWeightRegular, tertiary(), NO);
    if (draw) {
        CGFloat colW = W / 4;
        for (int i = 0; i < 4; i++) {
            CGFloat cx = i * colW;
            NSColor *dot = i == 3 ? [NSColor.labelColor colorWithAlphaComponent:isDark() ? 0.30 : 0.26] : [self part:i state:sc];
            fillRound(NSMakeRect(cx, y + 4.5, 7, 7), 2, dot);
            text(memGB(bytes[i]), valA, cx + 11, y);
            text(names[i], capA, cx + 11, y + 15);
        }
    }
    y += 30 + 6;

    // foot, as a Tokenmaxxing card: small gauges on the left, "label · value" on the right
    SPMemState sst = m.slowNow == SPMemSlowHeavy ? SPMemCritical : m.slowNow == SPMemSlowSome ? SPMemTight : SPMemOK;
    NSColor *hot = sst == SPMemOK ? nil : SPMemStateColor(sst);
    const CGFloat footH = 22;
    if (draw) {
        NSDictionary *labA = A(10.5, NSFontWeightRegular, secondary(), NO);
        CGFloat x = 0;
        // swap ring
        double swPct = m.swapTotal ? 100.0 * m.swapUsed / m.swapTotal : 0;
        usageRing(NSMakeRect(x, y, 22, 22), swPct, hot ?: [NSColor.labelColor colorWithAlphaComponent:0.70]);
        NSString *swL = [NSString stringWithFormat:@"Swap %@", m.swapUsed ? memGB(m.swapUsed) : @"0 GB"];
        text(swL, labA, x + 27, y + (footH - sz(swL, labA).height) / 2);
        x += 27 + ceil(sz(swL, labA).width) + 12;
        // disk waits strip: the last 90 readings (90 seconds at the default 1-second update) on a floor line
        NSRect sr = NSMakeRect(x, y + 3, 28, 16);
        fillRound(sr, 4, track());
        [[NSColor.labelColor colorWithAlphaComponent:0.28] setFill];
        NSRectFillUsingOperation(NSMakeRect(NSMinX(sr) + 2, NSMaxY(sr) - 2.5, NSWidth(sr) - 4, 1.5), NSCompositingOperationSourceOver);
        NSArray<NSNumber *> *sw = m.swapInHistory;
        NSUInteger n = sw.count;
        CGFloat step = NSWidth(sr) / 90.0;
        for (NSUInteger i = 0; i < n; i++) {
            double r = sw[i].doubleValue / MB;
            if (r < 1) continue;
            CGFloat bh = fmax(2, fmin(1, log10(1 + r) / log10(51)) * (NSHeight(sr) - 2));
            [(r >= 20 ? NSColor.systemRedColor : r >= 5 ? NSColor.systemOrangeColor : [NSColor.labelColor colorWithAlphaComponent:0.35]) setFill];
            NSRectFillUsingOperation(NSMakeRect(NSMaxX(sr) - step * (n - i), NSMaxY(sr) - 1 - bh, fmax(1, step), bh), NSCompositingOperationSourceOver);
        }
        NSTimeInterval ago = m.lastSlow ? -m.lastSlow.timeIntervalSinceNow : -1;
        NSString *dL = (ago >= 0 && ago < 30 * 60 && st == SPMemOK)
            ? (ago < 60 ? NSLocalizedString(@"slow just now", nil)
                        : [NSString localizedStringWithFormat:NSLocalizedString(@"slow %ld min ago", nil), (long)MAX(1, ago / 60)])
            : SPFormatRate(fmax(0, m.swapInRate));
        NSDictionary *dA = hot ? A(10.5, NSFontWeightSemibold, pillInk(hot), YES) : A(10.5, NSFontWeightRegular, secondary(), YES);
        text(dL, dA, NSMaxX(sr) + 5, y + (footH - sz(dL, dA).height) / 2);

        // right: in use
        NSDictionary *kA = A(11.5, NSFontWeightRegular, secondary(), NO), *vA = A(11.5, NSFontWeightMedium, NSColor.labelColor, YES);
        NSString *v = memGB(m.free), *k = [NSLocalizedString(@"Free", nil) stringByAppendingString:@" · "];
        textRight(v, vA, W, y + (footH - sz(v, vA).height) / 2);
        textRight(k, kA, W - ceil(sz(v, vA).width), y + (footH - sz(k, kA).height) / 2);
    }
    y += footH + kPadBot;

    // ── the heaviest apps: icon, name, memory, and an X that asks right in the row before quitting
    _xHits = [NSMutableArray array]; _yesRect = _noRect = NSZeroRect;
    if (m.processes.count) {
        if (draw) hairline(y, W);
        y += kPadTop;
        y = cardHead(@"square.stack.3d.up", NSLocalizedString(@"Heaviest apps", nil), nil, nil, nil, sc, y, W, draw);
        y += 9;
        NSDictionary *nameA = A(12.5, NSFontWeightRegular, NSColor.labelColor, NO), *valA2 = A(12, NSFontWeightMedium, secondary(), YES);
        const CGFloat ic = 16, xw = 20, rowH = 24;
        NSMutableParagraphStyle *trunc = [NSMutableParagraphStyle new]; trunc.lineBreakMode = NSLineBreakByTruncatingTail;
        BOOL flag = m.state != SPMemOK && m.state != SPMemUnknown && m.processes.count; // something is wrong: the heaviest row takes the state color
        NSColor *ink = pillInk(sc);
        BOOL confirmShown = NO;
        for (NSUInteger idx = 0; idx < m.processes.count; idx++) {
            NSDictionary *pr = m.processes[idx];
            double mem = [pr[@"mem"] doubleValue];
            BOOL mark = flag && idx == 0, canQuit = SPMemCanQuit(pr);
            BOOL asking = canQuit && _confirmPath && [pr[@"path"] isEqualToString:_confirmPath];
            if (asking) confirmShown = YES;
            NSRect xr = NSMakeRect(W - xw, y + (rowH - xw) / 2 - 2, xw, xw);
            if (canQuit && !asking) [_xHits addObject:@[[NSValue valueWithRect:NSInsetRect(xr, -3, -3)], pr]];
            if (draw) {
                NSString *path = pr[@"path"];
                NSImage *icon = path ? [NSWorkspace.sharedWorkspace iconForFile:path] : nil;
                if (icon) [icon drawInRect:NSMakeRect(0, y + 1, ic, ic) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
                else symbol(@"gearshape", NSMakeRect(2, y + 3, ic - 4, ic - 4), tertiary());
                if (asking) {
                    // "Quit <app>?"  [Quit] [Cancel]
                    NSDictionary *bA = A(11, NSFontWeightSemibold, pillInk(NSColor.systemRedColor), NO), *cA = A(11, NSFontWeightRegular, secondary(), NO);
                    NSString *yes = NSLocalizedString(@"Quit", nil), *no = NSLocalizedString(@"Cancel", nil);
                    CGFloat nw2 = ceil(sz(no, cA).width) + 16, yw = ceil(sz(yes, bA).width) + 16;
                    _noRect = NSMakeRect(W - nw2, y, nw2, 18);
                    _yesRect = NSMakeRect(NSMinX(_noRect) - 6 - yw, y, yw, 18);
                    fillRound(_yesRect, 9, [NSColor.systemRedColor colorWithAlphaComponent:isDark() ? 0.18 : 0.12]);
                    text(yes, bA, NSMidX(_yesRect) - ceil(sz(yes, bA).width) / 2, y + (18 - sz(yes, bA).height) / 2);
                    fillRound(_noRect, 9, [NSColor.labelColor colorWithAlphaComponent:isDark() ? 0.10 : 0.06]);
                    text(no, cA, NSMidX(_noRect) - ceil(sz(no, cA).width) / 2, y + (18 - sz(no, cA).height) / 2);
                    NSString *q = [NSString stringWithFormat:NSLocalizedString(@"Quit %@?", nil), pr[@"name"]];
                    NSMutableDictionary *qA = [A(12.5, NSFontWeightSemibold, NSColor.labelColor, NO) mutableCopy]; qA[NSParagraphStyleAttributeName] = trunc;
                    [q drawWithRect:NSMakeRect(ic + 7, y + 0.5, NSMinX(_yesRect) - ic - 13, 17) options:NSStringDrawingUsesLineFragmentOrigin attributes:qA];
                } else {
                    NSMutableDictionary *nA = [nameA mutableCopy]; nA[NSParagraphStyleAttributeName] = trunc;
                    if (mark) { nA[NSForegroundColorAttributeName] = ink; nA[NSFontAttributeName] = [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold]; }
                    NSString *v = memGB(mem);
                    NSDictionary *vA = mark ? A(12, NSFontWeightSemibold, ink, YES) : valA2;
                    CGFloat vRight = W - xw - 10;
                    textRight(v, vA, vRight, y + 0.5);
                    [pr[@"name"] drawWithRect:NSMakeRect(ic + 7, y + 0.5, vRight - ceil(sz(v, vA).width) - 12 - ic - 7, 17)
                                      options:NSStringDrawingUsesLineFragmentOrigin attributes:nA];
                    if (canQuit) {
                        fillRound(xr, xw / 2, mark ? [sc colorWithAlphaComponent:isDark() ? 0.18 : 0.12] : [NSColor.labelColor colorWithAlphaComponent:isDark() ? 0.10 : 0.06]);
                        symbol(@"xmark", NSInsetRect(xr, 6.5, 6.5), mark ? ink : secondary());
                    }
                }
            }
            y += rowH;
        }
        if (!confirmShown && draw) _confirmPath = nil;   // the app left the list: drop the question
        y += kPadBot - 6;
    }
    if (draw) [self.window invalidateCursorRectsForView:self];
    return ceil(y);
}

- (NSArray<NSAttributedString *> *)glossary {
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineSpacing = 1.5;
    NSDictionary *body = @{ NSFontAttributeName: [NSFont systemFontOfSize:12], NSForegroundColorAttributeName: secondary(), NSParagraphStyleAttributeName: ps };
    NSDictionary *strong = @{ NSFontAttributeName: [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold], NSForegroundColorAttributeName: NSColor.labelColor, NSParagraphStyleAttributeName: ps };
    NSArray *items = @[ @[NSLocalizedString(@"Disk waits", nil), NSLocalizedString(@" — swap read back from the disk: this is the lag you feel. Under 1 MB/s you won't notice it.", nil)],
                        @[@"Swap", NSLocalizedString(@" — RAM moved to the disk. It stays there until a restart and slows things only when it is read back.", nil)],
                        @[NSLocalizedString(@"Pressure", nil), NSLocalizedString(@" — macOS's own verdict: normal, warning, critical.", nil)],
                        @[NSLocalizedString(@"Apps", nil), NSLocalizedString(@" — what the open apps use.", nil)],
                        @[@"Wired", NSLocalizedString(@" — reserved by the system, it can't be freed.", nil)],
                        @[NSLocalizedString(@"Compressed", nil), NSLocalizedString(@" — squeezed to make room: if it grows, memory is getting tight.", nil)],
                        @[NSLocalizedString(@"File cache", nil), NSLocalizedString(@" — kept for speed, freed as soon as an app needs it.", nil)] ];
    NSMutableArray *out = [NSMutableArray array];
    for (NSArray *it in items) {
        NSMutableAttributedString *s = [[NSMutableAttributedString alloc] initWithString:it[0] attributes:strong];
        [s appendAttributedString:[[NSAttributedString alloc] initWithString:it[1] attributes:body]];
        [out addObject:s];
    }
    return out;
}

@end
