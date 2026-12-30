#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#include <stdio.h>

extern CGContextRef CGIOSurfaceContextCreate(IOSurfaceRef, size_t, size_t, size_t, size_t, CGColorSpaceRef, CGBitmapInfo);

enum { WIDTH = 900, HEIGHT = 600, SCENES = 8 };

static double wobble(int i, int scale) { return (i * 7919 % 1009) / 1009.0 * scale; }

static void draw_text(CGContextRef c, int i) {
    CTFontRef font = CTFontCreateWithName(CFSTR("Menlo"), 9 + i % 20, NULL);
    NSDictionary *style = @{ (id)kCTFontAttributeName: (__bridge id)font, (id)kCTForegroundColorFromContextAttributeName: @YES };
    NSAttributedString *text = [[NSAttributedString alloc] initWithString:@"fi overlap WAVA 0123" attributes:style];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)text);
    CGContextSetTextPosition(c, wobble(i, WIDTH), wobble(i * 3 + 1, HEIGHT));
    CTLineDraw(line, c);
    CFRelease(line);
    CFRelease(font);
}

static void draw_scene(CGContextRef c, int scene) {
    CGContextSaveGState(c);
    CGContextClearRect(c, CGRectMake(0, 0, WIDTH, HEIGHT));
    if (scene == 4) CGContextRotateCTM(c, 0.13);
    if (scene == 5) CGContextScaleCTM(c, 1.37, 0.71);
    if (scene == 6) CGContextSetBlendMode(c, kCGBlendModeMultiply);
    if (scene == 7) CGContextSetShadow(c, CGSizeMake(3, -4), 5);
    const int items = scene == 7 ? 40 : 400;
    for (int i = 0; i < items; i++) {
        const double x = wobble(i, WIDTH), y = wobble(i * 3 + 1, HEIGHT), w = 2 + wobble(i * 5 + 2, 60), h = 2 + wobble(i * 11 + 3, 40);
        const CGRect r = CGRectMake(x, y, w, h);
        CGContextSetRGBFillColor(c, wobble(i, 1), wobble(i + 9, 1), 0.6, 0.35 + 0.1 * (i % 6));
        CGContextSetRGBStrokeColor(c, 0.2, wobble(i, 1), 0.9, 0.5);
        switch (scene == 0 ? 0 : scene == 1 ? 1 : scene == 2 ? 2 : i % 5) {
            case 0: CGContextFillEllipseInRect(c, r); break;
            case 1: draw_text(c, i); break;
            case 2: CGContextFillRect(c, r); break;
            case 3: CGContextStrokeEllipseInRect(c, r); break;
            case 4: {
                CGPathRef path = CGPathCreateWithRoundedRect(r, fmin(w, h) / 3, fmin(w, h) / 3, NULL);
                CGContextAddPath(c, path);
                CGContextFillPath(c);
                CGPathRelease(path);
                break;
            }
        }
    }
    CGContextRestoreGState(c);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        FILE *out = fopen(argv[1], "wb");
        IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{ (id)kIOSurfaceWidth: @(WIDTH), (id)kIOSurfaceHeight: @(HEIGHT),
            (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA') });
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef c = CGIOSurfaceContextCreate(surface, WIDTH, HEIGHT, 8, 32, space,
                                                  (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
        if (!out || !c) return 2;
        for (int scene = 0; scene < SCENES; scene++) {
            draw_scene(c, scene);
            CGContextFlush(c);
            IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
            size_t painted = 0;
            for (int y = 0; y < HEIGHT; y++) {
                const uint32_t *row = (const uint32_t *)((const char *)IOSurfaceGetBaseAddress(surface) + y * IOSurfaceGetBytesPerRow(surface));
                for (int x = 0; x < WIDTH; x++) painted += row[x] != 0;
                fwrite(row, 4, WIDTH, out);
            }
            IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
            printf("scene %d: %zu painted pixels\n", scene, painted);
            if (!painted) return 1;
        }
        return fclose(out) ? 1 : 0;
    }
}
