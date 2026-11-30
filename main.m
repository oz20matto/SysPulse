// SysPulse — menu-bar system monitor: CPU, GPU, RAM, disk,
// network, temperature/fan/power and peripheral batteries, one icon per module.
//
// Architecture:
//   main          → NSApplication bootstrap (accessory / menu-bar only)
//   SPAppDelegate → menu-bar icons, timer, panel and settings menu
//   SPModule      → what each module shows (icon, graph, details)
//   SPSampler     → system readings (mach, IOKit, sysctl, SystemConfiguration)
//   SPSMC         → read-only SMC sensors
//   SPViews       → history graph and bars
//
// Build: see build.sh

#import <Cocoa/Cocoa.h>
#import "SPAppDelegate.h"

// NSApplication.delegate is weak: retain the delegate for the app's lifetime.
static SPAppDelegate *gDelegate;

int main(void) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        gDelegate = [SPAppDelegate new];
        app.delegate = gDelegate;
        [app run];
    }
    return 0;
}
