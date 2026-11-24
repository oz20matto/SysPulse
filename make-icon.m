// Disegna l'icona dell'app (1024×1024 PNG): squircle scuro con un'onda "pulse".
// Uso: ./make-icon.sh
#import <Cocoa/Cocoa.h>

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc < 2) return 1;
        CGFloat S = 1024;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:S pixelsHigh:S bitsPerSample:8
            samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];

        NSRect box = NSMakeRect(100, 100, 824, 824);
        NSBezierPath *sq = [NSBezierPath bezierPathWithRoundedRect:box xRadius:185 yRadius:185];
        NSGradient *bg = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:0.10 green:0.12 blue:0.20 alpha:1]
                                                       endingColor:[NSColor colorWithSRGBRed:0.03 green:0.04 blue:0.08 alpha:1]];
        [bg drawInBezierPath:sq angle:-90];

        // barre di sfondo (istogramma CPU)
        CGFloat bw = 56, gap = 30, x0 = 200;
        CGFloat hs[] = { 180, 300, 230, 420, 340, 260, 380, 210 };
        for (int i = 0; i < 8; i++) {
            NSRect b = NSMakeRect(x0 + i * (bw + gap), 240, bw, hs[i]);
            [[NSColor colorWithSRGBRed:0.25 green:0.55 blue:1 alpha:0.28] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:b xRadius:14 yRadius:14] fill];
        }

        // linea "pulse"
        NSBezierPath *p = [NSBezierPath bezierPath];
        NSPoint pts[] = { {190, 520}, {380, 520}, {440, 380}, {530, 760}, {610, 300}, {670, 520}, {834, 520} };
        [p moveToPoint:pts[0]];
        for (int i = 1; i < 7; i++) [p lineToPoint:pts[i]];
        p.lineWidth = 46; p.lineJoinStyle = NSLineJoinStyleRound; p.lineCapStyle = NSLineCapStyleRound;
        NSShadow *glow = [NSShadow new];
        glow.shadowColor = [NSColor colorWithSRGBRed:0.2 green:1 blue:0.75 alpha:0.9];
        glow.shadowBlurRadius = 40;
        [glow set];
        [[NSColor colorWithSRGBRed:0.35 green:1 blue:0.78 alpha:1] setStroke];
        [p stroke];

        [NSGraphicsContext restoreGraphicsState];
        [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(argv[1]) atomically:YES];
    }
    return 0;
}
