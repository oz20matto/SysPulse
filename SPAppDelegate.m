#import "SPAppDelegate.h"
#import "SPSampler.h"
#import "SPModule.h"
#import "SPViews.h"
#import <ServiceManagement/ServiceManagement.h>

#define PANEL_W 300
#define MARGIN  14

static NSString *const kIntervalKey = @"interval";
static NSString *const kLoginAskedKey = @"loginItemConfigured";
static NSString *enabledKey(SPModule *m) { return [@"enabled." stringByAppendingString:m.key]; }
// 0 (o assente) = sempre visibile; altrimenti compare solo oltre la soglia
static NSString *thresholdKey(SPModule *m) { return [@"threshold." stringByAppendingString:m.key]; }
// dopo l'ultimo superamento l'icona resta questo tempo: niente sfarfallio sul confine
#define THRESHOLD_HOLD 10.0

@interface SPAppDelegate ()
@property (strong) SPSampler *sampler;
@property (strong) NSArray<SPModule *> *modules;
@property (strong) NSMutableDictionary<NSString *, NSStatusItem *> *items;
@property (strong) NSMutableDictionary<NSString *, NSNumber *> *lastAbove; // ultimo superamento soglia (uptime)
@property (strong) NSStatusItem *fallbackItem;   // compare solo se tutti i moduli sono nascosti
@property (strong) NSTimer *timer;
@property (assign) NSUInteger tickCount;
// pannello (uno solo, riusato per il modulo cliccato)
@property (strong) NSPopover *popover;
@property (strong) SPModule *shown;
@property (strong) NSVisualEffectView *fx;
@property (strong) SPFlippedView *content;
@property (strong) NSTextField *titleLabel, *headlineLabel, *subtitleLabel;
@property (strong) SPGraphView *graph;
@property (strong) SPBarsView *barsView;
@property (strong) NSTextField *details;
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

    // La barra aggiunge le icone nuove a SINISTRA: si creano al contrario per
    // avere CPU · GPU · RAM · Disco · Rete · Sensori · Batterie da sinistra a destra.
    self.items = [NSMutableDictionary dictionary];
    self.lastAbove = [NSMutableDictionary dictionary];
    // Icona di riserva (a destra del gruppo): con tutti i moduli sotto soglia o
    // nascosti, resta comunque un modo per aprire le impostazioni.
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

#pragma mark - campionamento

- (NSTimeInterval)interval {
    double v = [[NSUserDefaults standardUserDefaults] doubleForKey:kIntervalKey];
    return v >= 1 ? v : 1;
}

- (void)restartTimer {
    [self.timer invalidate];
    self.timer = [NSTimer timerWithTimeInterval:self.interval target:self selector:@selector(tick) userInfo:nil repeats:YES];
    self.timer.tolerance = 0.1;
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes]; // aggiorna anche coi menu aperti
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
            // col pannello aperto l'icona resta: è il suo punto di ancoraggio
            if (self.popover.isShown && self.shown == m) want = YES;
        }
        if (it.visible != want) it.visible = want;
        if (want) it.button.image = [m statusImage];
        anyVisible |= want;
    }
    if (self.fallbackItem.visible == anyVisible) self.fallbackItem.visible = !anyVisible;
    if (self.popover.isShown) [self refreshPanel];
}

#pragma mark - pannello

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

    self.separator = [[NSBox alloc] initWithFrame:NSZeroRect];
    self.separator.boxType = NSBoxSeparator;
    [self.content addSubview:self.separator];

    self.gearButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"gearshape" accessibilityDescription:@"Impostazioni"]
                                         target:self action:@selector(gearClicked:)];
    self.gearButton.bordered = NO;
    [self.content addSubview:self.gearButton];
    self.activityButton = [NSButton buttonWithTitle:@"Monitoraggio Attività" target:self action:@selector(openActivityMonitor:)];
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
    // misura del campo stesso (include i suoi margini), non della sola stringa
    CGFloat h = ceil([self.details.cell cellSizeForBounds:NSMakeRect(0, 0, w, CGFLOAT_MAX)].height);
    self.details.frame = NSMakeRect(MARGIN, y, w, h);
    y += h + 14;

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
    [self refreshPanel];
    [self.popover showRelativeToRect:sender.bounds ofView:sender preferredEdge:NSRectEdgeMinY];
    [self.popover.contentViewController.view.window makeKeyWindow];
}

#pragma mark - impostazioni

- (void)gearClicked:(NSButton *)sender { [self popSettingsMenuIn:sender]; }

- (void)popSettingsMenuIn:(NSView *)view {
    [[self settingsMenu] popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(view.bounds) + 4) inView:view];
}

- (NSMenu *)settingsMenu {
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    NSMenuItem *head = [menu addItemWithTitle:@"Mostra in barra" action:nil keyEquivalent:@""];
    head.enabled = NO;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    for (SPModule *m in self.modules) {
        BOOL on = [d objectForKey:enabledKey(m)] ? [d boolForKey:enabledKey(m)] : YES;
        double th = [d doubleForKey:thresholdKey(m)];
        NSString *mode = !on ? @"nascosto" : th > 0 ? [@"solo " stringByAppendingString:[m thresholdLabel:th]] : @"sempre";
        if (on && !m.hasData) mode = [mode stringByAppendingString:@", nessun dato"];
        NSMenuItem *it = [menu addItemWithTitle:[NSString stringWithFormat:@"%@ — %@", m.title, mode] action:nil keyEquivalent:@""];
        it.indentationLevel = 1;
        it.state = on ? (th > 0 ? NSControlStateValueMixed : NSControlStateValueOn) : NSControlStateValueOff;

        // sottomenu: tag = modo (-1 nascosto, 0 sempre, >0 indice soglia + 1)
        NSMenu *sub = [NSMenu new];
        sub.autoenablesItems = NO;
        NSMenuItem *always = [sub addItemWithTitle:@"Sempre" action:@selector(setModuleMode:) keyEquivalent:@""];
        always.tag = 0; always.state = on && th <= 0 ? NSControlStateValueOn : NSControlStateValueOff;
        [sub addItem:NSMenuItem.separatorItem];
        NSArray *opts = m.thresholdOptions;
        for (NSUInteger i = 0; i < opts.count; i++) {
            NSString *t = [@"Solo " stringByAppendingString:[m thresholdLabel:[opts[i] doubleValue]]];
            NSMenuItem *o = [sub addItemWithTitle:t action:@selector(setModuleMode:) keyEquivalent:@""];
            o.tag = (NSInteger)i + 1;
            o.state = on && fabs(th - [opts[i] doubleValue]) < 1e-9 ? NSControlStateValueOn : NSControlStateValueOff;
        }
        [sub addItem:NSMenuItem.separatorItem];
        NSMenuItem *hide = [sub addItemWithTitle:@"Nascosto" action:@selector(setModuleMode:) keyEquivalent:@""];
        hide.tag = -1; hide.state = on ? NSControlStateValueOff : NSControlStateValueOn;
        for (NSMenuItem *x in sub.itemArray) { x.target = self; x.representedObject = m; }
        it.submenu = sub;
    }
    [menu addItem:NSMenuItem.separatorItem];

    NSMenuItem *freq = [menu addItemWithTitle:@"Aggiorna ogni" action:nil keyEquivalent:@""];
    NSMenu *sub = [NSMenu new];
    for (NSNumber *s in @[@1, @2, @5]) {
        NSMenuItem *it = [sub addItemWithTitle:[NSString stringWithFormat:@"%@ s", s] action:@selector(setIntervalFromMenu:) keyEquivalent:@""];
        it.target = self; it.tag = s.integerValue;
        it.state = lround(self.interval) == s.integerValue ? NSControlStateValueOn : NSControlStateValueOff;
    }
    freq.submenu = sub;

    NSMenuItem *login = [menu addItemWithTitle:@"Avvia all'accesso" action:@selector(toggleLogin:) keyEquivalent:@""];
    login.target = self;
    login.state = SMAppService.mainAppService.status == SMAppServiceStatusEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:NSMenuItem.separatorItem];

    NSMenuItem *am = [menu addItemWithTitle:@"Apri Monitoraggio Attività" action:@selector(openActivityMonitor:) keyEquivalent:@""];
    am.target = self;
    NSMenuItem *quit = [menu addItemWithTitle:@"Esci da SysPulse" action:@selector(terminate:) keyEquivalent:@"q"];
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

// Prima esecuzione: un monitor di sistema serve sempre, quindi si attiva l'avvio
// all'accesso una volta sola. Se poi lo si spegne dal menu, resta spento.
- (void)configureLoginItemOnce {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d boolForKey:kLoginAskedKey]) return;
    // solo dalla copia installata: una build di prova non deve finire tra gli elementi di login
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

@end
