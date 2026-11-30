#import "SPAppDelegate.h"
#import "SPSampler.h"
#import "SPModule.h"
#import "SPViews.h"
#import <ServiceManagement/ServiceManagement.h>

#define PANEL_W 300
#define MARGIN  14
// The memory panel follows Tokenmaxxing: 360 wide, 16 margins, its own header, no footer.
#define MEM_W   360
#define MEM_M   16

static NSString *const kIntervalKey = @"interval";
static NSString *const kLoginAskedKey = @"loginItemConfigured";
static NSString *enabledKey(SPModule *m) { return [@"enabled." stringByAppendingString:m.key]; }
// 0 (or missing) = always visible; otherwise it appears only past the threshold
static NSString *thresholdKey(SPModule *m) { return [@"threshold." stringByAppendingString:m.key]; }
// after the last crossing the icon stays this long: no flicker on the boundary
#define THRESHOLD_HOLD 10.0

@interface SPAppDelegate ()
@property (strong) SPSampler *sampler;
@property (strong) NSArray<SPModule *> *modules;
@property (strong) NSMutableDictionary<NSString *, NSStatusItem *> *items;
@property (strong) NSMutableDictionary<NSString *, NSNumber *> *lastAbove; // last threshold crossing (uptime)
@property (strong) NSStatusItem *fallbackItem;   // appears only when every module is hidden
@property (strong) NSTimer *timer;
@property (assign) NSUInteger tickCount;
// panel (a single one, reused for the clicked module)
@property (strong) NSPopover *popover;
@property (strong) SPModule *shown;
@property (strong) NSVisualEffectView *fx;
@property (strong) SPFlippedView *content;
@property (strong) NSTextField *titleLabel, *headlineLabel, *subtitleLabel;
@property (strong) SPGraphView *graph;
@property (strong) SPBarsView *barsView;
@property (strong) NSTextField *details;
@property (strong) SPMemoryView *memView;   // the memory module draws its own panel
@property (strong) NSBox *separator;
@property (strong) NSButton *gearButton, *activityButton;
@end

@implementation SPAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{ kIntervalKey: @1.0 }];
    self.sampler = [SPSampler new];
    [self.sampler sampleSlow];
    [self.sampler sampleSensors];
    [self.sampler sampleFast];

    NSMutableArray *mods = [NSMutableArray array];
    for (NSInteger k = 0; k < SPModuleCount; k++) [mods addObject:[[SPModule alloc] initWithKind:k sampler:self.sampler]];
    self.modules = mods;

    // The menu bar inserts new icons on the LEFT: create them in reverse so
    // CPU · GPU · RAM · Disk · Network · Sensors · Batteries run left to right.
    self.items = [NSMutableDictionary dictionary];
    self.lastAbove = [NSMutableDictionary dictionary];
    // Fallback icon (to the right of the group): when every module is under the
    // threshold or hidden, there is still a way to open settings.
    self.fallbackItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    self.fallbackItem.autosaveName = @"SysPulse.fallback";
    NSImage *glyph = [NSImage imageWithSystemSymbolName:@"waveform.path.ecg" accessibilityDescription:@"SysPulse"];
    glyph.template = YES;
    self.fallbackItem.button.image = glyph;
    self.fallbackItem.button.toolTip = @"SysPulse";
    self.fallbackItem.button.target = self;
    self.fallbackItem.button.action = @selector(statusClicked:);
    [self.fallbackItem.button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
    self.fallbackItem.visible = NO;
    for (SPModule *m in self.modules.reverseObjectEnumerator) {
        NSStatusItem *it = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
        it.autosaveName = [@"SysPulse." stringByAppendingString:m.key];
        it.button.target = self;
        it.button.action = @selector(statusClicked:);
        [it.button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
        it.button.imagePosition = NSImageOnly;
        it.button.toolTip = m.title;
        self.items[m.key] = it;
    }
    [self buildPanel];
    [self configureLoginItemOnce];
    [self restartTimer];
    [self tick];
}

#pragma mark - sampling

- (NSTimeInterval)interval {
    double v = [[NSUserDefaults standardUserDefaults] doubleForKey:kIntervalKey];
    return v >= 1 ? v : 1;
}

- (void)restartTimer {
    [self.timer invalidate];
    self.timer = [NSTimer timerWithTimeInterval:self.interval target:self selector:@selector(tick) userInfo:nil repeats:YES];
    self.timer.tolerance = 0.1;
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes]; // keeps updating while menus are open
}

- (void)tick {
    NSTimeInterval iv = self.interval;
    NSUInteger sensorsEvery = MAX(1, (NSUInteger)lround(2 / iv)), slowEvery = MAX(1, (NSUInteger)lround(10 / iv));
    self.tickCount++;
    [self.sampler sampleFast];
    if (self.tickCount % sensorsEvery == 0) [self.sampler sampleSensors];
    if (self.tickCount % slowEvery == 0) [self.sampler sampleSlow];

    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
    BOOL anyVisible = NO;
    for (SPModule *m in self.modules) {
        [m recordSample];
        NSStatusItem *it = self.items[m.key];
        BOOL want = ([d objectForKey:enabledKey(m)] ? [d boolForKey:enabledKey(m)] : YES) && m.hasData;
        double th = [d doubleForKey:thresholdKey(m)];
        if (want && th > 0) {
            double v = m.thresholdValue;
            if (m.thresholdInverse ? v <= th : v >= th) self.lastAbove[m.key] = @(now);
            NSNumber *last = self.lastAbove[m.key];
            want = last && now - last.doubleValue < THRESHOLD_HOLD;
            // with the panel open the icon stays: it is the anchor point
            if (self.popover.isShown && self.shown == m) want = YES;
        }
        if (it.visible != want) it.visible = want;
        if (want) it.button.image = [m statusImage];
        anyVisible |= want;
    }
    if (self.fallbackItem.visible == anyVisible) self.fallbackItem.visible = !anyVisible;
    if (self.popover.isShown) [self refreshPanel];
}

#pragma mark - panel

- (NSTextField *)label:(CGFloat)size weight:(NSFontWeight)w secondary:(BOOL)sec {
    NSTextField *l = [NSTextField labelWithString:@""];
    l.font = [NSFont monospacedDigitSystemFontOfSize:size weight:w];
    if (sec) l.textColor = NSColor.secondaryLabelColor;
    l.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.content addSubview:l];
    return l;
}

- (void)buildPanel {
    self.fx = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, PANEL_W, 300)];
    self.fx.material = NSVisualEffectMaterialPopover;
    self.fx.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    self.fx.state = NSVisualEffectStateActive;
    self.content = [[SPFlippedView alloc] initWithFrame:self.fx.bounds];
    self.content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.fx addSubview:self.content];

    self.titleLabel = [self label:14 weight:NSFontWeightSemibold secondary:NO];
    self.titleLabel.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    self.headlineLabel = [self label:14 weight:NSFontWeightSemibold secondary:NO];
    self.headlineLabel.alignment = NSTextAlignmentRight;
    self.subtitleLabel = [self label:10 weight:NSFontWeightRegular secondary:YES];
    self.subtitleLabel.font = [NSFont systemFontOfSize:10];

    self.graph = [[SPGraphView alloc] initWithFrame:NSZeroRect];
    [self.content addSubview:self.graph];
    self.barsView = [[SPBarsView alloc] initWithFrame:NSZeroRect];
    [self.content addSubview:self.barsView];

    self.details = [NSTextField labelWithString:@""];
    self.details.maximumNumberOfLines = 0;
    [self.content addSubview:self.details];

    self.memView = [[SPMemoryView alloc] initWithFrame:NSZeroRect];
    self.memView.explained = [[NSUserDefaults standardUserDefaults] boolForKey:@"ram.explained"];
    __weak typeof(self) weakSelf = self;
    self.memView.onToggle = ^{
        [[NSUserDefaults standardUserDefaults] setBool:weakSelf.memView.explained forKey:@"ram.explained"];
        [weakSelf refreshPanel];
    };
    self.memView.onQuit = ^(NSDictionary *app) { [weakSelf confirmQuit:app]; };
    self.memView.onGear = ^(NSRect r) {
        [[weakSelf settingsMenu] popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(r), NSMaxY(r) + 4) inView:weakSelf.memView];
    };
    self.memView.onActivity = ^{ [weakSelf openActivityMonitor:nil]; };
    [self.content addSubview:self.memView];

    self.separator = [[NSBox alloc] initWithFrame:NSZeroRect];
    self.separator.boxType = NSBoxSeparator;
    [self.content addSubview:self.separator];

    self.gearButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"gearshape" accessibilityDescription:NSLocalizedString(@"Settings", nil)]
                                         target:self action:@selector(gearClicked:)];
    self.gearButton.bordered = NO;
    [self.content addSubview:self.gearButton];
    self.activityButton = [NSButton buttonWithTitle:NSLocalizedString(@"Activity Monitor", nil) target:self action:@selector(openActivityMonitor:)];
    self.activityButton.bezelStyle = NSBezelStyleRounded;
    self.activityButton.controlSize = NSControlSizeSmall;
    self.activityButton.font = [NSFont systemFontOfSize:11];
    [self.content addSubview:self.activityButton];

    NSViewController *vc = [NSViewController new];
    vc.view = self.fx;
    self.popover = [NSPopover new];
    self.popover.contentViewController = vc;
    self.popover.behavior = NSPopoverBehaviorTransient;
    self.popover.animates = NO;
}

- (void)refreshPanel {
    SPModule *m = self.shown;
    if (!m) return;
    CGFloat w = PANEL_W - 2 * MARGIN, y = 12;

    BOOL mem = m.kind == SPModuleRAM;
    for (NSView *v in @[self.titleLabel, self.headlineLabel, self.subtitleLabel, self.details]) v.hidden = mem;
    self.memView.hidden = !mem;
    if (mem) {
        self.graph.hidden = self.barsView.hidden = YES;
        SPMemorySnapshot *snap = m.memorySnapshot;
        NSArray *apps = [self.sampler topAppsByMemory:5];
        // The X is only for a bundle that is open. Path stays as the sampler read it.
        NSMutableSet<NSString *> *running = [NSMutableSet set];
        for (NSRunningApplication *ra in NSWorkspace.sharedWorkspace.runningApplications) {
            NSString *p = ra.bundleURL.path;
            if (p) [running addObject:p];
        }
        NSMutableArray *marked = [NSMutableArray arrayWithCapacity:apps.count];
        for (NSDictionary *a in apps) {
            NSString *p = a[@"path"];
            if (p && [running containsObject:p]) {
                NSMutableDictionary *c = [a mutableCopy];
                c[@"running"] = @YES;
                [marked addObject:c];
            } else [marked addObject:a];
        }
        snap.processes = marked;
        snap.chip = [self.sampler.chipName stringByReplacingOccurrencesOfString:@"Apple " withString:@""];
        self.memView.snapshot = snap;
        CGFloat mw = MEM_W - 2 * MEM_M;
        CGFloat h = [self.memView heightForWidth:mw];
        self.memView.frame = NSMakeRect(MEM_M, 0, mw, h);
        [self.memView setNeedsDisplay:YES];
        for (NSView *v in @[self.separator, self.gearButton, self.activityButton]) v.hidden = YES;
        NSSize size = NSMakeSize(MEM_W, h + 4);
        if (!NSEqualSizes(self.popover.contentSize, size)) self.popover.contentSize = size;
        return;
    }

    self.titleLabel.stringValue = m.title;
    self.headlineLabel.stringValue = m.headline;
    self.titleLabel.frame = NSMakeRect(MARGIN, y, 110, 18);
    self.headlineLabel.frame = NSMakeRect(MARGIN + 110, y, w - 110, 18);
    y += 20;
    self.subtitleLabel.stringValue = m.subtitle;
    self.subtitleLabel.frame = NSMakeRect(MARGIN, y, w, 14);
    y += 22;

    NSArray *series = m.graphSeries;
    self.graph.hidden = series == nil;
    if (series) {
        self.graph.series = series;
        self.graph.colors = m.graphColors;
        self.graph.maxValue = m.graphMax;
        self.graph.minAutoMax = m.graphMinAutoMax;
        self.graph.formatter = m.graphFormatter;
        self.graph.frame = NSMakeRect(MARGIN, y, w, 70);
        [self.graph setNeedsDisplay:YES];
        y += 80;
    }

    NSArray *bars = m.bars;
    self.barsView.hidden = bars.count == 0;
    if (bars.count) {
        self.barsView.values = bars;
        self.barsView.labels = m.barLabels;
        self.barsView.barColors = m.barColors;
        self.barsView.frame = NSMakeRect(MARGIN, y, w, 48);
        [self.barsView setNeedsDisplay:YES];
        y += 58;
    }

    NSAttributedString *txt = [m detailsForWidth:w];
    self.details.attributedStringValue = txt;
    // size of the field itself (includes its margins), not of the string alone
    CGFloat h = ceil([self.details.cell cellSizeForBounds:NSMakeRect(0, 0, w, CGFLOAT_MAX)].height);
    self.details.frame = NSMakeRect(MARGIN, y, w, h);
    y += h + 14;
    [self layoutFooterFrom:y];
}

- (void)layoutFooterFrom:(CGFloat)y {
    for (NSView *v in @[self.separator, self.gearButton, self.activityButton]) v.hidden = NO;
    CGFloat w = PANEL_W - 2 * MARGIN;
    self.separator.frame = NSMakeRect(MARGIN, y, w, 1);
    y += 9;
    self.gearButton.frame = NSMakeRect(MARGIN - 2, y, 22, 22);
    [self.activityButton sizeToFit];
    NSRect ab = self.activityButton.frame;
    self.activityButton.frame = NSMakeRect(PANEL_W - MARGIN - ab.size.width, y, ab.size.width, 22);
    y += 32;

    NSSize size = NSMakeSize(PANEL_W, y);
    if (!NSEqualSizes(self.popover.contentSize, size)) self.popover.contentSize = size;
}

- (void)statusClicked:(NSStatusBarButton *)sender {
    if (sender == self.fallbackItem.button) { [self popSettingsMenuIn:sender]; return; }
    SPModule *m = nil;
    for (SPModule *x in self.modules) if (self.items[x.key].button == sender) m = x;
    if (!m) return;
    if (NSApp.currentEvent.type == NSEventTypeRightMouseUp) { [self popSettingsMenuIn:sender]; return; }
    if (self.popover.isShown) {
        BOOL same = self.shown == m;
        [self.popover close];
        if (same) return;
    }
    self.shown = m;
    [self.memView resetTransientState];
    [self refreshPanel];
    [self.popover showRelativeToRect:sender.bounds ofView:sender preferredEdge:NSRectEdgeMinY];
    [self.popover.contentViewController.view.window makeKeyWindow];
}

#pragma mark - settings

- (void)gearClicked:(NSButton *)sender { [self popSettingsMenuIn:sender]; }

- (void)popSettingsMenuIn:(NSView *)view {
    [[self settingsMenu] popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(view.bounds) + 4) inView:view];
}

- (NSMenu *)settingsMenu {
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    NSMenuItem *head = [menu addItemWithTitle:NSLocalizedString(@"Show in menu bar", nil) action:nil keyEquivalent:@""];
    head.enabled = NO;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    for (SPModule *m in self.modules) {
        BOOL on = [d objectForKey:enabledKey(m)] ? [d boolForKey:enabledKey(m)] : YES;
        double th = [d doubleForKey:thresholdKey(m)];
        NSString *mode = !on ? NSLocalizedString(@"hidden", nil) : th > 0 ? [NSString stringWithFormat:NSLocalizedString(@"only %@", nil), [m thresholdLabel:th]] : NSLocalizedString(@"always", nil);
        if (on && !m.hasData) mode = [NSString stringWithFormat:NSLocalizedString(@"%@, no data", nil), mode];
        NSMenuItem *it = [menu addItemWithTitle:[NSString stringWithFormat:@"%@ — %@", m.title, mode] action:nil keyEquivalent:@""];
        it.indentationLevel = 1;
        it.state = on ? (th > 0 ? NSControlStateValueMixed : NSControlStateValueOn) : NSControlStateValueOff;

        // submenu: tag = mode (-1 hidden, 0 always, >0 threshold index + 1)
        NSMenu *sub = [NSMenu new];
        sub.autoenablesItems = NO;
        NSMenuItem *always = [sub addItemWithTitle:NSLocalizedString(@"Always", nil) action:@selector(setModuleMode:) keyEquivalent:@""];
        always.tag = 0; always.state = on && th <= 0 ? NSControlStateValueOn : NSControlStateValueOff;
        [sub addItem:NSMenuItem.separatorItem];
        NSArray *opts = m.thresholdOptions;
        for (NSUInteger i = 0; i < opts.count; i++) {
            NSString *t = [NSString stringWithFormat:NSLocalizedString(@"Only %@", nil), [m thresholdLabel:[opts[i] doubleValue]]];
            NSMenuItem *o = [sub addItemWithTitle:t action:@selector(setModuleMode:) keyEquivalent:@""];
            o.tag = (NSInteger)i + 1;
            o.state = on && fabs(th - [opts[i] doubleValue]) < 1e-9 ? NSControlStateValueOn : NSControlStateValueOff;
        }
        [sub addItem:NSMenuItem.separatorItem];
        NSMenuItem *hide = [sub addItemWithTitle:NSLocalizedString(@"Hidden", nil) action:@selector(setModuleMode:) keyEquivalent:@""];
        hide.tag = -1; hide.state = on ? NSControlStateValueOff : NSControlStateValueOn;
        for (NSMenuItem *x in sub.itemArray) { x.target = self; x.representedObject = m; }
        it.submenu = sub;
    }
    [menu addItem:NSMenuItem.separatorItem];

    NSMenuItem *freq = [menu addItemWithTitle:NSLocalizedString(@"Update every", nil) action:nil keyEquivalent:@""];
    NSMenu *sub = [NSMenu new];
    for (NSNumber *s in @[@1, @2, @5]) {
        NSMenuItem *it = [sub addItemWithTitle:[NSString stringWithFormat:@"%@ s", s] action:@selector(setIntervalFromMenu:) keyEquivalent:@""];
        it.target = self; it.tag = s.integerValue;
        it.state = lround(self.interval) == s.integerValue ? NSControlStateValueOn : NSControlStateValueOff;
    }
    freq.submenu = sub;

    NSMenuItem *login = [menu addItemWithTitle:NSLocalizedString(@"Launch at login", nil) action:@selector(toggleLogin:) keyEquivalent:@""];
    login.target = self;
    login.state = SMAppService.mainAppService.status == SMAppServiceStatusEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:NSMenuItem.separatorItem];

    NSMenuItem *am = [menu addItemWithTitle:NSLocalizedString(@"Open Activity Monitor", nil) action:@selector(openActivityMonitor:) keyEquivalent:@""];
    am.target = self;
    NSMenuItem *quit = [menu addItemWithTitle:NSLocalizedString(@"Quit SysPulse", nil) action:@selector(terminate:) keyEquivalent:@"q"];
    quit.target = NSApp;

    return menu;
}

- (void)setModuleMode:(NSMenuItem *)item {
    SPModule *m = item.representedObject;
    if (![m isKindOfClass:SPModule.class]) return;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:item.tag >= 0 forKey:enabledKey(m)];
    double th = item.tag > 0 ? [m.thresholdOptions[item.tag - 1] doubleValue] : 0;
    [d setDouble:th forKey:thresholdKey(m)];
    [self.lastAbove removeObjectForKey:m.key];
    if (item.tag < 0 && self.shown == m) [self.popover close];
    [self tick];
}

- (void)setIntervalFromMenu:(NSMenuItem *)item {
    [[NSUserDefaults standardUserDefaults] setDouble:item.tag forKey:kIntervalKey];
    [self restartTimer];
}

- (void)toggleLogin:(NSMenuItem *)item {
    SMAppService *svc = SMAppService.mainAppService;
    NSError *err = nil;
    if (svc.status == SMAppServiceStatusEnabled) [svc unregisterAndReturnError:&err];
    else [svc registerAndReturnError:&err];
    if (svc.status == SMAppServiceStatusRequiresApproval) [SMAppService openSystemSettingsLoginItems];
    if (err) NSLog(@"SysPulse: login item: %@", err);
}

// First launch: a system monitor is always useful, so enable launch
// at login once. If it is later turned off from the menu, it stays off.
- (void)configureLoginItemOnce {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d boolForKey:kLoginAskedKey]) return;
    // only from the installed copy: a test build must not end up in login items
    if (![NSBundle.mainBundle.bundlePath hasPrefix:@"/Applications/"]) return;
    NSError *err = nil;
    if ([SMAppService.mainAppService registerAndReturnError:&err]) [d setBool:YES forKey:kLoginAskedKey];
    else NSLog(@"SysPulse: login item: %@", err);
}

- (void)openActivityMonitor:(id)sender {
    [self.popover close];
    NSURL *u = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.ActivityMonitor"];
    if (u) [NSWorkspace.sharedWorkspace openApplicationAtURL:u configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
}

#pragma mark - quit an app (memory panel)

// The panel already asked, in the row. Quit the normal way (like ⌘Q): the app can still ask to save. Never forced.
- (void)confirmQuit:(NSDictionary *)app {
    if (!SPMemCanQuit(app)) return;
    for (NSRunningApplication *ra in NSWorkspace.sharedWorkspace.runningApplications)
        if ([ra.bundleURL.path isEqualToString:app[@"path"]]) [ra terminate];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self refreshPanel]; });
}

@end
