#import "SPModule.h"

#define HISTORY 90         // samples kept for the panel graph
#define STATUS_BARS 8      // samples shown as bars in the menu bar
#define COL_GAP 5          // gap between the disk columns in the menu bar

NSString *SPFormatBytes(double b) {
    if (b < 1e6)  return [NSString localizedStringWithFormat:@"%.0f KB", b / 1e3];
    if (b < 1e9)  return [NSString localizedStringWithFormat:@"%.0f MB", b / 1e6];
    if (b < 999.5e9) return [NSString localizedStringWithFormat:@"%.1f GB", b / 1e9];
    return [NSString localizedStringWithFormat:@"%.2f TB", b / 1e12];
}

NSString *SPFormatRate(double b) {
    if (b < 1e6)  return [NSString localizedStringWithFormat:@"%.0f KB/s", b / 1e3];
    if (b < 1e8)  return [NSString localizedStringWithFormat:@"%.1f MB/s", b / 1e6];
    if (b < 1e9)  return [NSString localizedStringWithFormat:@"%.0f MB/s", b / 1e6];
    return [NSString localizedStringWithFormat:@"%.2f GB/s", b / 1e9];
}

static NSString *pct(double v) { return isnan(v) ? @"—" : [NSString stringWithFormat:@"%.0f%%", v * 100]; }
static NSString *deg(double v) { return isnan(v) ? @"—" : [NSString localizedStringWithFormat:@"%.0f °C", v]; }

static NSString *duration(NSTimeInterval t) {
    long m = (long)(t / 60), d = m / 1440, h = (m % 1440) / 60;
    if (d) return [NSString stringWithFormat:NSLocalizedString(@"%ld d %ld h", nil), d, h];
    if (h) return [NSString stringWithFormat:@"%ld h %ld min", h, m % 60];
    return [NSString stringWithFormat:@"%ld min", m];
}

// Panel rows: @"#Title" = section header; @[label, value]
// or @[label, value, color] (colored dot, graph legend).
static NSAttributedString *detailRows(NSArray *items, CGFloat width) {
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    NSFont *labelFont = [NSFont systemFontOfSize:11], *valueFont = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    for (NSUInteger i = 0; i < items.count; i++) {
        id it = items[i];
        NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
        // the text field has ~2 pt of margin per side: tab slightly inside, or the line wraps/truncates
        ps.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentRight location:width - 6 options:@{}]];
        ps.lineBreakMode = NSLineBreakByTruncatingTail;
        ps.paragraphSpacing = 2.5;
        NSString *nl = i + 1 < items.count ? @"\n" : @"";
        if ([it isKindOfClass:NSString.class]) {
            ps.paragraphSpacingBefore = out.length ? 8 : 0;
            [out appendAttributedString:[[NSAttributedString alloc] initWithString:[[it substringFromIndex:1] stringByAppendingString:nl] attributes:@{
                NSFontAttributeName: [NSFont systemFontOfSize:10 weight:NSFontWeightSemibold],
                NSForegroundColorAttributeName: NSColor.secondaryLabelColor, NSParagraphStyleAttributeName: ps }]];
            continue;
        }
        NSArray *row = it;
        if (row.count > 2) {
            [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"● " attributes:@{
                NSFontAttributeName: [NSFont systemFontOfSize:9], NSForegroundColorAttributeName: row[2], NSParagraphStyleAttributeName: ps }]];
        }
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:row[0] attributes:@{
            NSFontAttributeName: labelFont, NSForegroundColorAttributeName: NSColor.labelColor, NSParagraphStyleAttributeName: ps }]];
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"\t%@%@", row[1], nl] attributes:@{
            NSFontAttributeName: valueFont, NSForegroundColorAttributeName: NSColor.labelColor, NSParagraphStyleAttributeName: ps }]];
    }
    return out;
}

// Short label under the bar: peripheral category, otherwise
// the last word of the name ("My Magic Trackpad" → "Trackpad").
static NSString *shortDevice(NSDictionary *b) {
    NSDictionary *cat = @{ @"Keyboard": @"Keyboard", @"Mouse": @"Mouse", @"Trackpad": @"Trackpad",
                           @"Headphones": @"Headphones", @"Headset": @"Headphones", @"InternalBattery": @"Mac" };
    NSString *c = cat[b[@"category"]];
    if (c) return NSLocalizedString(c, nil);
    NSString *last = [b[@"name"] componentsSeparatedByString:@" "].lastObject;
    return last.length ? last : b[@"name"];
}

@implementation SPModule {
    SPSampler *_s;
    NSMutableArray<NSMutableArray<NSNumber *> *> *_hist; // one or more series
    NSMutableArray<NSNumber *> *_swapHist;               // RAM: swap-in bytes/s, emptied when a read fails
    NSDate *_lastSlow;                                   // RAM: last moment the Mac was waiting on swap
}

- (instancetype)initWithKind:(SPModuleKind)kind sampler:(SPSampler *)sampler {
    if ((self = [super init])) {
        _kind = kind; _s = sampler;
        NSUInteger n = (kind == SPModuleNetwork || kind == SPModuleDisk || kind == SPModuleSensors) ? 2 : 1;
        _hist = [NSMutableArray array];
        for (NSUInteger i = 0; i < n; i++) [_hist addObject:[NSMutableArray array]];
    }
    return self;
}

- (NSString *)key {
    static NSString *const keys[] = { @"cpu", @"gpu", @"ram", @"disk", @"network", @"sensors", @"battery" };
    return keys[_kind];
}

- (NSString *)title {
    static NSString *const titles[] = { @"CPU", @"GPU", @"Memory", @"Disk", @"Network", @"Sensors", @"Batteries" };
    return NSLocalizedString(titles[_kind], nil);
}

- (NSDictionary *)rootVolume { return _s.volumes.firstObject; }

static double volumeUsed(NSDictionary *v) {
    double total = [v[@"total"] doubleValue];
    return total > 0 ? 1 - [v[@"free"] doubleValue] / total : NAN;
}

- (double)rootUsed { return volumeUsed([self rootVolume]); }

// The fullest disk drives the threshold, so a nearly full external disk shows the icon.
- (double)maxVolumeUsed {
    double m = NAN;
    for (NSDictionary *v in _s.volumes) { double u = volumeUsed(v); if (!isnan(u) && (isnan(m) || u > m)) m = u; }
    return m;
}

// Short volume label in the menu bar: "SSD" for the startup disk,
// otherwise the first word of the name, at most 4 letters ("Archive" → "ARCH").
static NSString *volumeLabel(NSDictionary *v) {
    if ([v[@"root"] boolValue]) return @"SSD";
    NSString *w = [[v[@"name"] componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" -_."]] firstObject];
    if (!w.length) w = v[@"name"];
    return [(w.length > 4 ? [w substringToIndex:4] : w) uppercaseString];
}

- (NSDictionary *)lowestBattery {
    NSDictionary *low = nil;
    for (NSDictionary *b in _s.batteries) if (!low || [b[@"percent"] intValue] < [low[@"percent"] intValue]) low = b;
    return low;
}

#pragma mark - history

- (void)push:(double)v into:(NSUInteger)i {
    NSMutableArray *h = _hist[i];
    [h addObject:@(isnan(v) ? 0 : v)];
    if (h.count > HISTORY) [h removeObjectAtIndex:0];
}

- (void)recordSample {
    switch (_kind) {
        case SPModuleCPU:     [self push:_s.cpuTotal into:0]; break;
        case SPModuleGPU:     [self push:_s.gpuUtil into:0]; break;
        case SPModuleRAM: {
            [self push:_s.memTotal ? (double)_s.memUsed / _s.memTotal : 0 into:0];
            if (isnan(_s.swapInRate)) [_swapHist removeAllObjects]; // a missing rate is not a real 0: drop the frozen history
            else {
                if (!_swapHist) _swapHist = [NSMutableArray array];
                [_swapHist addObject:@(_s.swapInRate)];
                if (_swapHist.count > HISTORY) [_swapHist removeObjectAtIndex:0];
                SPMemorySnapshot *m = [self memorySnapshot];
                if (m.slowNow != SPMemSlowNone) _lastSlow = [NSDate date];
            }
            break;
        }
        case SPModuleDisk:    [self push:_s.diskRead into:0]; [self push:_s.diskWrite into:1]; break;
        case SPModuleNetwork: [self push:_s.netIn into:0]; [self push:_s.netOut into:1]; break;
        case SPModuleSensors: [self push:_s.cpuTemp into:0]; [self push:_s.gpuTemp into:1]; break;
        default: break;
    }
}

- (BOOL)hasData {
    switch (_kind) {
        case SPModuleGPU:     return !isnan(_s.gpuUtil);
        case SPModuleSensors: return !isnan(_s.cpuTemp) || _s.fans.count;
        case SPModuleBattery: return _s.batteries.count > 0;
        default: return YES;
    }
}

#pragma mark - menu bar

- (NSImage *)statusImage {
    CGFloat H = NSStatusBar.systemStatusBar.thickness;
    NSFont *labelFont = [NSFont systemFontOfSize:7 weight:NSFontWeightSemibold];
    NSFont *valueFont = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    NSFont *twoLineFont = [NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightMedium];
    NSDictionary *la = @{ NSFontAttributeName: labelFont, NSKernAttributeName: @0.4 };
    NSDictionary *va = @{ NSFontAttributeName: valueFont };
    NSDictionary *ta = @{ NSFontAttributeName: twoLineFont };

    NSString *label = nil, *value = nil, *ref = @"100%", *line1 = nil, *line2 = nil;
    NSArray<NSNumber *> *bars = nil;
    NSColor *valueColor = nil;   // set → the image is drawn in color, not as a template
    NSMutableArray<NSArray<NSString *> *> *cols = nil;   // several label/value columns (disks)
    switch (_kind) {
        case SPModuleCPU: label = @"CPU"; value = pct(_s.cpuTotal); bars = _hist[0]; break;
        case SPModuleGPU: label = @"GPU"; value = pct(_s.gpuUtil); bars = _hist[0]; break;
        case SPModuleRAM: {
            label = @"RAM"; value = pct(_s.memTotal ? (double)_s.memUsed / _s.memTotal : NAN);
            SPMemState ramState = self.memorySnapshot.state;   // unknown: template image, no verdict colour
            valueColor = ramState == SPMemUnknown ? nil : SPMemStateColor(ramState);
            break;
        }
        case SPModuleDisk:
            label = @"SSD"; value = pct([self rootUsed]);
            if (_s.volumes.count > 1) {
                cols = [NSMutableArray array];
                for (NSDictionary *v in _s.volumes) [cols addObject:@[volumeLabel(v), pct(volumeUsed(v))]];
            }
            break;
        case SPModuleSensors: label = @"TEMP"; value = isnan(_s.cpuTemp) ? @"—" : [NSString stringWithFormat:@"%.0f°", _s.cpuTemp]; ref = @"100°"; break;
        case SPModuleBattery: {
            NSDictionary *b = [self lowestBattery];
            label = @"BATT"; value = b ? [NSString stringWithFormat:@"%@%%", b[@"percent"]] : @"—";
            break;
        }
        case SPModuleNetwork:
            line1 = [@"↑ " stringByAppendingString:SPFormatRate(_s.netOut)];
            line2 = [@"↓ " stringByAppendingString:SPFormatRate(_s.netIn)];
            ref = @"↓ 99.9 MB/s";
            break;
        default: break;
    }

    // stable width (reference string) so the menu bar does not jump
    CGFloat barsW = bars ? STATUS_BARS * 3 + 2 : 0;
    CGFloat textW;
    NSMutableArray<NSNumber *> *colW = nil;
    if (cols) {
        colW = [NSMutableArray array]; textW = 0;
        for (NSArray<NSString *> *c in cols) {
            CGFloat w = ceil(fmax([ref sizeWithAttributes:va].width, [c[0] sizeWithAttributes:la].width));
            [colW addObject:@(w)]; textW += w;
        }
        textW += COL_GAP * (cols.count - 1);
    } else if (line1) textW = ceil([ref sizeWithAttributes:ta].width);
    else textW = ceil(fmax([ref sizeWithAttributes:va].width, [label sizeWithAttributes:la].width));
    CGFloat W = barsW + textW + 2;

    NSArray<NSNumber *> *barVals = bars ? [bars subarrayWithRange:NSMakeRange(bars.count > STATUS_BARS ? bars.count - STATUS_BARS : 0, MIN(bars.count, STATUS_BARS))] : nil;
    NSImage *img = [NSImage imageWithSize:NSMakeSize(W, H) flipped:NO drawingHandler:^BOOL(NSRect r) {
        CGFloat x = 1;
        if (barVals) {
            CGFloat bh = H - 8, by = 4;
            NSRect frame = NSMakeRect(x, by, STATUS_BARS * 3 - 1 + 2, bh);
            [[NSColor.blackColor colorWithAlphaComponent:0.18] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:frame xRadius:1.5 yRadius:1.5] fill];
            [NSColor.blackColor setFill];
            NSUInteger off = STATUS_BARS - barVals.count; // right-align the most recent samples
            for (NSUInteger i = 0; i < barVals.count; i++) {
                double v = fmax(0, fmin(1, barVals[i].doubleValue));
                NSRectFill(NSMakeRect(x + 1 + (off + i) * 3, by, 2, fmax(1, round(bh * v))));
            }
            x += barsW;
        }
        if (cols) {
            for (NSUInteger i = 0; i < cols.count; i++) {
                CGFloat cw = colW[i].doubleValue;
                NSSize ls = [cols[i][0] sizeWithAttributes:la], vs = [cols[i][1] sizeWithAttributes:va];
                [cols[i][0] drawAtPoint:NSMakePoint(x + (cw - ls.width) / 2, H / 2 + 2.5) withAttributes:la];
                [cols[i][1] drawAtPoint:NSMakePoint(x + (cw - vs.width) / 2, H / 2 - 11) withAttributes:va];
                x += cw + COL_GAP;
            }
        } else if (line1) {
            [line1 drawAtPoint:NSMakePoint(x, H / 2 - 0.5) withAttributes:ta];
            [line2 drawAtPoint:NSMakePoint(x, H / 2 - 11) withAttributes:ta];
        } else {
            NSDictionary *lla = la, *vva = va;
            if (valueColor) {
                NSMutableDictionary *l2 = [la mutableCopy]; l2[NSForegroundColorAttributeName] = NSColor.labelColor; lla = l2;
                NSMutableDictionary *v2 = [va mutableCopy]; v2[NSForegroundColorAttributeName] = valueColor;
                v2[NSFontAttributeName] = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightSemibold]; vva = v2;
            }
            NSSize ls = [label sizeWithAttributes:lla], vs = [value sizeWithAttributes:vva];
            [label drawAtPoint:NSMakePoint(x + (textW - ls.width) / 2, H / 2 + 2.5) withAttributes:lla];
            [value drawAtPoint:NSMakePoint(x + (textW - vs.width) / 2, H / 2 - 11) withAttributes:vva];
        }
        return YES;
    }];
    img.template = valueColor == nil;
    return img;
}

#pragma mark - threshold

- (double)thresholdValue {
    switch (_kind) {
        case SPModuleCPU: return _s.cpuTotal;
        case SPModuleGPU: return isnan(_s.gpuUtil) ? 0 : _s.gpuUtil;
        case SPModuleRAM: return _s.memTotal ? (double)_s.memUsed / _s.memTotal : 0;
        case SPModuleDisk: { double u = [self maxVolumeUsed]; return isnan(u) ? 0 : u; }
        case SPModuleNetwork: return fmax(_s.netIn, _s.netOut);
        case SPModuleSensors: return isnan(_s.cpuTemp) ? 0 : _s.cpuTemp;
        case SPModuleBattery: { NSDictionary *b = [self lowestBattery]; return b ? [b[@"percent"] doubleValue] / 100 : 1; }
        default: return 0;
    }
}

- (NSArray<NSNumber *> *)thresholdOptions {
    switch (_kind) {
        case SPModuleCPU: case SPModuleGPU: case SPModuleRAM: return @[@0.25, @0.5, @0.75, @0.9];
        case SPModuleDisk: return @[@0.7, @0.8, @0.9, @0.95];
        case SPModuleNetwork: return @[@1e6, @10e6, @50e6, @100e6];
        case SPModuleSensors: return @[@60, @70, @80, @90];
        case SPModuleBattery: return @[@0.5, @0.3, @0.2, @0.1];
        default: return @[];
    }
}

- (BOOL)thresholdInverse { return _kind == SPModuleBattery; }

- (NSString *)thresholdLabel:(double)t {
    NSString *v;
    switch (_kind) {
        case SPModuleNetwork: v = [NSString localizedStringWithFormat:@"%.0f MB/s", t / 1e6]; break;
        case SPModuleSensors: v = [NSString stringWithFormat:@"%.0f °C", t]; break;
        default: v = [NSString stringWithFormat:@"%.0f%%", t * 100]; break;
    }
    NSString *fmt = self.thresholdInverse ? NSLocalizedString(@"below %@", nil) : NSLocalizedString(@"above %@", nil);
    return [NSString stringWithFormat:fmt, v];
}

#pragma mark - panel

- (NSString *)headline {
    switch (_kind) {
        case SPModuleCPU: return pct(_s.cpuTotal);
        case SPModuleGPU: return pct(_s.gpuUtil);
        case SPModuleRAM: return pct(_s.memTotal ? (double)_s.memUsed / _s.memTotal : NAN);
        case SPModuleDisk: return pct([self rootUsed]);
        case SPModuleNetwork: return [@"↓ " stringByAppendingString:SPFormatRate(_s.netIn)];
        case SPModuleSensors: return deg(_s.cpuTemp);
        case SPModuleBattery: { NSDictionary *b = [self lowestBattery]; return b ? [NSString stringWithFormat:@"%@%%", b[@"percent"]] : @"—"; }
        default: return @"";
    }
}

- (NSString *)subtitle {
    switch (_kind) {
        case SPModuleCPU:
            return [NSString stringWithFormat:NSLocalizedString(@"%@ · %lu cores (%lu E + %lu P)", nil), _s.chipName,
                    (unsigned long)_s.coreLoads.count, (unsigned long)_s.eCores, (unsigned long)_s.pCores];
        case SPModuleGPU:
            return _s.gpuCores > 0 ? [NSString stringWithFormat:NSLocalizedString(@"%@ · %ld GPU cores", nil), _s.chipName, (long)_s.gpuCores] : _s.chipName;
        case SPModuleRAM:
            return [NSString stringWithFormat:NSLocalizedString(@"%@ used of %@", nil), SPFormatBytes(_s.memUsed), SPFormatBytes(_s.memTotal)];
        case SPModuleDisk: {
            NSDictionary *v = [self rootVolume];
            return v ? [NSString stringWithFormat:NSLocalizedString(@"%@ · %@ free", nil), v[@"name"], SPFormatBytes([v[@"free"] doubleValue])] : @"";
        }
        case SPModuleNetwork:
            if (!_s.netIface.length) return NSLocalizedString(@"No connection", nil);
            return _s.netTunnel ? [NSString stringWithFormat:@"%@ · %@ · VPN %@", _s.netIface, _s.netIP, _s.netTunnel]
                                : [NSString stringWithFormat:@"%@ · %@", _s.netIface, _s.netIP];
        case SPModuleSensors: return [NSString stringWithFormat:NSLocalizedString(@"%@ · SMC sensors", nil), _s.chipName];
        case SPModuleBattery: {
            NSUInteger n = _s.batteries.count;
            return [NSString stringWithFormat:n == 1 ? NSLocalizedString(@"%lu device", nil) : NSLocalizedString(@"%lu devices", nil), (unsigned long)n];
        }
        default: return @"";
    }
}

- (NSArray<NSArray<NSNumber *> *> *)graphSeries {
    if (_kind == SPModuleBattery) return nil;
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:_hist.count];
    for (NSArray *h in _hist) [out addObject:[h copy]];
    return out;
}

- (NSArray<NSColor *> *)graphColors {
    switch (_kind) {
        case SPModuleCPU: return @[NSColor.systemBlueColor];
        case SPModuleGPU: return @[NSColor.systemPurpleColor];
        case SPModuleRAM: return @[NSColor.systemGreenColor];
        case SPModuleSensors: return @[NSColor.systemOrangeColor, NSColor.systemPurpleColor];
        default: return @[NSColor.systemBlueColor, NSColor.systemRedColor]; // in / out
    }
}

- (double)graphMax {
    switch (_kind) {
        case SPModuleCPU: case SPModuleGPU: case SPModuleRAM: return 1;
        case SPModuleSensors: return 100;
        default: return 0;
    }
}

- (double)graphMinAutoMax { return 100e3; } // network/disk: minimum scale 100 KB/s

- (NSString *(^)(double))graphFormatter {
    switch (_kind) {
        case SPModuleCPU: case SPModuleGPU: case SPModuleRAM: return ^NSString *(double m) { return @"100%"; };
        case SPModuleSensors: return ^NSString *(double m) { return @"100 °C"; };
        default: return ^NSString *(double m) { return SPFormatRate(m); };
    }
}

- (NSArray<NSNumber *> *)bars {
    if (_kind == SPModuleCPU) return _s.coreLoads;
    if (_kind == SPModuleBattery) {
        NSMutableArray *v = [NSMutableArray array];
        for (NSDictionary *b in _s.batteries) [v addObject:@([b[@"percent"] doubleValue] / 100)];
        return v;
    }
    return nil;
}

- (NSArray<NSString *> *)barLabels {
    NSMutableArray *l = [NSMutableArray array];
    if (_kind == SPModuleCPU)
        for (NSUInteger i = 0; i < _s.coreLoads.count; i++) [l addObject:i < _s.eCores ? @"E" : @"P"];
    if (_kind == SPModuleBattery)
        for (NSDictionary *b in _s.batteries) [l addObject:shortDevice(b)];
    return l;
}

- (NSArray<NSColor *> *)barColors {
    NSMutableArray *c = [NSMutableArray array];
    if (_kind == SPModuleCPU)
        for (NSUInteger i = 0; i < _s.coreLoads.count; i++) [c addObject:i < _s.eCores ? NSColor.systemTealColor : NSColor.systemBlueColor];
    if (_kind == SPModuleBattery)
        for (NSDictionary *b in _s.batteries) {
            int p = [b[@"percent"] intValue];
            [c addObject:p <= 10 ? NSColor.systemRedColor : p <= 25 ? NSColor.systemOrangeColor : NSColor.systemGreenColor];
        }
    return c;
}

- (NSArray *)processRows:(BOOL)byCPU {
    NSString *header = byCPU ? NSLocalizedString(@"PROCESSES (CPU)", nil) : NSLocalizedString(@"PROCESSES (MEMORY)", nil);
    NSMutableArray *rows = [NSMutableArray arrayWithObject:[@"#" stringByAppendingString:header]];
    for (NSDictionary *p in [_s topProcessesByCPU:byCPU count:5])
        [rows addObject:@[p[@"name"], byCPU ? [NSString stringWithFormat:@"%.1f%%", [p[@"cpu"] doubleValue] * 100] : SPFormatBytes([p[@"mem"] doubleValue])]];
    return rows;
}

- (SPMemorySnapshot *)memorySnapshot {
    SPMemorySnapshot *m = [SPMemorySnapshot new];
    m.total = _s.memTotal; m.used = _s.memUsed; m.app = _s.memApp; m.wired = _s.memWired;
    m.compressed = _s.memCompressed; m.cached = _s.memCached; m.swapUsed = _s.swapUsed; m.swapTotal = _s.swapTotal;
    m.pressure = _s.memPressure;
    m.swapInHistory = _kind == SPModuleRAM ? [_swapHist copy] : @[];
    m.lastSlow = _lastSlow;
    return m;
}

- (NSAttributedString *)detailsForWidth:(CGFloat)w {
    NSMutableArray *r = [NSMutableArray array];
    SPSampler *s = _s;
    switch (_kind) {
        case SPModuleCPU:
            [r addObjectsFromArray:@[ @[NSLocalizedString(@"User", nil), pct(s.cpuUser)], @[NSLocalizedString(@"System", nil), pct(s.cpuSystem)], @[NSLocalizedString(@"Idle", nil), pct(1 - s.cpuTotal)],
                                      @[NSLocalizedString(@"Load average", nil), [NSString localizedStringWithFormat:@"%.2f · %.2f · %.2f", s.load1, s.load5, s.load15]],
                                      @[NSLocalizedString(@"Temperature", nil), deg(s.cpuTemp)], @[NSLocalizedString(@"Uptime", nil), duration(s.uptime)] ]];
            [r addObjectsFromArray:[self processRows:YES]];
            break;
        case SPModuleGPU:
            [r addObjectsFromArray:@[ @[NSLocalizedString(@"Utilization", nil), pct(s.gpuUtil), NSColor.systemPurpleColor], @[@"Renderer", pct(s.gpuRenderer)],
                                      @[@"Tiler", pct(s.gpuTiler)], @[NSLocalizedString(@"Temperature", nil), deg(s.gpuTemp)] ]];
            break;
        case SPModuleRAM: {
            static NSString *const levels[] = { @"—", @"Normal", @"Warning", @"—", @"Critical" };
            int lv = s.memPressure >= 0 && s.memPressure <= 4 ? s.memPressure : 0;
            [r addObjectsFromArray:@[ @[NSLocalizedString(@"Used", nil), SPFormatBytes(s.memUsed), NSColor.systemGreenColor], @[@"App", SPFormatBytes(s.memApp)],
                                      @[@"Wired", SPFormatBytes(s.memWired)], @[NSLocalizedString(@"Compressed", nil), SPFormatBytes(s.memCompressed)],
                                      @[NSLocalizedString(@"File cache", nil), SPFormatBytes(s.memCached)],
                                      @[@"Swap", s.swapTotal ? [NSString stringWithFormat:NSLocalizedString(@"%@ of %@", nil), SPFormatBytes(s.swapUsed), SPFormatBytes(s.swapTotal)] : @"0"],
                                      @[NSLocalizedString(@"Pressure", nil), NSLocalizedString(levels[lv], nil)] ]];
            [r addObjectsFromArray:[self processRows:NO]];
            break;
        }
        case SPModuleDisk:
            [r addObjectsFromArray:@[ @[NSLocalizedString(@"Read", nil), SPFormatRate(s.diskRead), NSColor.systemBlueColor],
                                      @[NSLocalizedString(@"Write", nil), SPFormatRate(s.diskWrite), NSColor.systemRedColor],
                                      @[NSLocalizedString(@"SSD temperature", nil), deg(s.ssdTemp)], [@"#" stringByAppendingString:NSLocalizedString(@"VOLUMES", nil)] ]];
            for (NSDictionary *v in s.volumes) {
                double total = [v[@"total"] doubleValue], free = [v[@"free"] doubleValue];
                [r addObject:@[v[@"name"], [NSString stringWithFormat:NSLocalizedString(@"%@ free of %@ · %.0f%%", nil), SPFormatBytes(free), SPFormatBytes(total), (1 - free / total) * 100]]];
            }
            break;
        case SPModuleNetwork:
            [r addObjectsFromArray:@[ @[@"Download", SPFormatRate(s.netIn), NSColor.systemBlueColor],
                                      @[@"Upload", SPFormatRate(s.netOut), NSColor.systemRedColor],
                                      [@"#" stringByAppendingString:NSLocalizedString(@"SINCE SYSPULSE STARTED", nil)],
                                      @[NSLocalizedString(@"Downloaded", nil), SPFormatBytes(s.netSessionIn)], @[NSLocalizedString(@"Uploaded", nil), SPFormatBytes(s.netSessionOut)],
                                      [@"#" stringByAppendingString:NSLocalizedString(@"CONNECTION", nil)],
                                      @[NSLocalizedString(@"Interface", nil), s.netIface.length ? s.netIface : @"—"], @[NSLocalizedString(@"Local IP", nil), s.netIP.length ? s.netIP : @"—"] ]];
            if (s.netTunnel) [r addObject:@[@"VPN / tunnel", s.netTunnel]];
            break;
        case SPModuleSensors:
            [r addObjectsFromArray:@[ @[NSLocalizedString(@"CPU (average)", nil), deg(s.cpuTemp), NSColor.systemOrangeColor], @[NSLocalizedString(@"CPU (peak)", nil), deg(s.cpuTempMax)],
                                      @[@"GPU", deg(s.gpuTemp), NSColor.systemPurpleColor], @[@"SSD", deg(s.ssdTemp)] ]];
            for (NSUInteger i = 0; i < s.fans.count; i++) {
                NSDictionary *f = s.fans[i];
                NSString *name = s.fans.count > 1 ? [NSString stringWithFormat:NSLocalizedString(@"Fan %lu", nil), (unsigned long)i + 1] : NSLocalizedString(@"Fan", nil);
                [r addObject:@[name, [NSString localizedStringWithFormat:@"%.0f rpm (%.0f–%.0f)", [f[@"rpm"] doubleValue], [f[@"min"] doubleValue], [f[@"max"] doubleValue]]]];
            }
            [r addObject:@[NSLocalizedString(@"System power", nil), isnan(s.power) ? @"—" : [NSString localizedStringWithFormat:@"%.1f W", s.power]]];
            break;
        case SPModuleBattery:
            for (NSDictionary *b in s.batteries)
                [r addObject:@[b[@"name"], [b[@"charging"] boolValue]
                    ? [NSString stringWithFormat:NSLocalizedString(@"%@%% · charging", nil), b[@"percent"]]
                    : [NSString stringWithFormat:@"%@%%", b[@"percent"]]]];
            if (!s.batteries.count) [r addObject:@[NSLocalizedString(@"No battery-powered devices", nil), @""]];
            break;
        default: break;
    }
    return detailRows(r, w);
}

@end
