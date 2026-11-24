#import "SPViews.h"

@implementation SPFlippedView - (BOOL)isFlipped { return YES; } @end

@implementation SPGraphView

- (BOOL)isFlipped { return NO; }

- (void)drawRect:(NSRect)dirty {
    NSRect r = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *frame = [NSBezierPath bezierPathWithRoundedRect:r xRadius:6 yRadius:6];
    [[NSColor.labelColor colorWithAlphaComponent:0.05] setFill];
    [frame fill];
    [[NSColor.separatorColor colorWithAlphaComponent:0.5] setStroke];
    frame.lineWidth = 1; [frame stroke];

    double mx = self.maxValue;
    if (mx <= 0) {
        mx = self.minAutoMax;
        for (NSArray *s in self.series) for (NSNumber *v in s) mx = fmax(mx, v.doubleValue);
        if (mx <= 0) mx = 1;
    }
    [NSGraphicsContext saveGraphicsState];
    [frame addClip];

    // griglia orizzontale a metà
    NSBezierPath *grid = [NSBezierPath bezierPath];
    [grid moveToPoint:NSMakePoint(NSMinX(r), NSMidY(r))]; [grid lineToPoint:NSMakePoint(NSMaxX(r), NSMidY(r))];
    CGFloat dash[] = { 2, 3 }; [grid setLineDash:dash count:2 phase:0];
    [[NSColor.separatorColor colorWithAlphaComponent:0.6] setStroke]; [grid stroke];

    CGFloat h = NSHeight(r) - 6;
    for (NSUInteger si = 0; si < self.series.count; si++) {
        NSArray<NSNumber *> *s = self.series[si];
        if (s.count < 2) continue;
        NSColor *c = si < self.colors.count ? self.colors[si] : NSColor.controlAccentColor;
        CGFloat step = NSWidth(r) / (CGFloat)(s.count - 1);
        NSBezierPath *line = [NSBezierPath bezierPath];
        for (NSUInteger i = 0; i < s.count; i++) {
            CGFloat y = NSMinY(r) + 1 + fmin(1, s[i].doubleValue / mx) * h;
            NSPoint p = NSMakePoint(NSMinX(r) + i * step, y);
            if (i == 0) [line moveToPoint:p]; else [line lineToPoint:p];
        }
        NSBezierPath *fill = [line copy];
        [fill lineToPoint:NSMakePoint(NSMaxX(r), NSMinY(r))];
        [fill lineToPoint:NSMakePoint(NSMinX(r), NSMinY(r))];
        [fill closePath];
        [[c colorWithAlphaComponent:0.18] setFill]; [fill fill];
        [c setStroke]; line.lineWidth = 1.5; line.lineJoinStyle = NSLineJoinStyleRound; [line stroke];
    }
    [NSGraphicsContext restoreGraphicsState];

    if (self.formatter) {
        NSDictionary *a = @{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightRegular],
                             NSForegroundColorAttributeName: NSColor.secondaryLabelColor };
        [self.formatter(mx) drawAtPoint:NSMakePoint(NSMinX(r) + 5, NSMaxY(r) - 13) withAttributes:a];
    }
}

@end

@implementation SPBarsView

- (void)drawRect:(NSRect)dirty {
    NSUInteger n = self.values.count;
    if (!n) return;
    CGFloat labelH = self.labels.count ? 11 : 0, gap = 3;
    CGFloat w = fmin(56, (NSWidth(self.bounds) - gap * (n - 1)) / n); // poche barre: non a tutta larghezza
    CGFloat h = NSHeight(self.bounds) - labelH;
    NSDictionary *la = @{ NSFontAttributeName: [NSFont systemFontOfSize:8 weight:NSFontWeightMedium],
                          NSForegroundColorAttributeName: NSColor.secondaryLabelColor };
    for (NSUInteger i = 0; i < n; i++) {
        NSRect slot = NSMakeRect(i * (w + gap), labelH, w, h);
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:slot xRadius:2 yRadius:2];
        [[NSColor.labelColor colorWithAlphaComponent:0.07] setFill]; [bg fill];
        double v = fmax(0, fmin(1, self.values[i].doubleValue));
        NSRect bar = NSMakeRect(slot.origin.x, slot.origin.y, w, fmax(1, h * v));
        NSColor *c = i < self.barColors.count ? self.barColors[i] : NSColor.controlAccentColor;
        [c setFill];
        [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:2 yRadius:2] fill];
        if (i < self.labels.count) {
            NSSize s = [self.labels[i] sizeWithAttributes:la];
            [self.labels[i] drawAtPoint:NSMakePoint(NSMidX(slot) - s.width / 2, -1) withAttributes:la];
        }
    }
}

@end
