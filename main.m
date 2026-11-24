// SysPulse — monitor di sistema per la barra dei menu: CPU, GPU, RAM, disco,
// rete, temperature/ventola/potenza e batterie delle periferiche, un'icona per modulo.
//
// Architettura:
//   main          → bootstrap NSApplication (accessory / menu-bar only)
//   SPAppDelegate → icone in barra, timer, pannello e menu impostazioni
//   SPModule      → cosa mostra ogni modulo (icona, grafico, dettagli)
//   SPSampler     → letture di sistema (mach, IOKit, sysctl, SystemConfiguration)
//   SPSMC         → sensori SMC in sola lettura
//   SPViews       → grafico storico e barre
//
// Build: vedi build.sh

#import <Cocoa/Cocoa.h>
#import "SPAppDelegate.h"

// NSApplication.delegate è weak: trattieni il delegate per tutta la vita dell'app.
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
