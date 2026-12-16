// SPDX-License-Identifier: GPL-2.0-or-later
// Original Staunton-inspired vector chess pieces crafted in AppKit NSBezierPath.
#import "LCPieceArt.h"
#import "../kit/LumenKit.h"
#include <math.h>

static NSColor *lcRGBA(int hex, CGFloat a) {
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 255) / 255.0
                                     green:((hex >> 8) & 255) / 255.0
                                      blue:(hex & 255) / 255.0
                                     alpha:a];
}

static void fillAndStrokeShape(NSBezierPath *path, LCColor color, CGFloat lineW, CGFloat alpha) {
    BOOL dark = LMIsDark();
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    [path setLineCapStyle:NSRoundLineCapStyle];

    // Subtle crisp light outer rim on black pieces so they pop cleanly on dark squares & Dark Mode surfaces
    if (color == LCColorBlack) {
        [path setLineWidth:lineW + (dark ? 2.6 : 1.2)];
        [lcRGBA(0xdce6f7, alpha * (dark ? 0.82 : 0.35)) setStroke];
        [path stroke];
    }

    NSGradient *grad = nil;
    if (color == LCColorWhite) {
        grad = [[[NSGradient alloc] initWithStartingColor:lcRGBA(0xfffefb, alpha)
                                              endingColor:lcRGBA(0xe2dac8, alpha)] autorelease];
    } else {
        grad = [[[NSGradient alloc] initWithStartingColor:lcRGBA(dark ? 0x52607a : 0x434f65, alpha)
                                              endingColor:lcRGBA(dark ? 0x1d2331 : 0x181d28, alpha)] autorelease];
    }
    [grad drawInBezierPath:path angle:315.0];

    [path setLineWidth:lineW];
    [(color == LCColorWhite ? lcRGBA(0x1f2633, alpha) : lcRGBA(0x0c1018, alpha)) setStroke];
    [path stroke];
}

static void strokeDetailPath(NSBezierPath *path, LCColor color, CGFloat lineW, CGFloat alpha) {
    [path setLineWidth:lineW];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    [path setLineCapStyle:NSRoundLineCapStyle];
    if (color == LCColorWhite) {
        [lcRGBA(0x2a3345, alpha * 0.72) setStroke];
    } else {
        [lcRGBA(0xb4c2d8, alpha * 0.80) setStroke];
    }
    [path stroke];
}

static void drawBasePlinth(CGFloat halfW, CGFloat topY, CGFloat botY, LCColor color, CGFloat lineW, CGFloat alpha) {
    NSBezierPath *base = [NSBezierPath bezierPath];
    CGFloat xL = 50.0 - halfW;
    CGFloat xR = 50.0 + halfW;
    CGFloat midY = topY + (botY - topY) * 0.44;
    [base moveToPoint:NSMakePoint(xL + 4.0, topY)];
    [base lineToPoint:NSMakePoint(xR - 4.0, topY)];
    [base curveToPoint:NSMakePoint(xR, midY)
         controlPoint1:NSMakePoint(xR - 0.5, topY)
         controlPoint2:NSMakePoint(xR, topY + 2.0)];
    [base lineToPoint:NSMakePoint(xR, botY - 2.5)];
    [base curveToPoint:NSMakePoint(xR - 3.0, botY)
         controlPoint1:NSMakePoint(xR, botY - 0.5)
         controlPoint2:NSMakePoint(xR - 1.2, botY)];
    [base lineToPoint:NSMakePoint(xL + 3.0, botY)];
    [base curveToPoint:NSMakePoint(xL, botY - 2.5)
         controlPoint1:NSMakePoint(xL + 1.2, botY)
         controlPoint2:NSMakePoint(xL, botY - 0.5)];
    [base lineToPoint:NSMakePoint(xL, midY)];
    [base curveToPoint:NSMakePoint(xL + 4.0, topY)
         controlPoint1:NSMakePoint(xL, topY + 2.0)
         controlPoint2:NSMakePoint(xL + 0.5, topY)];
    [base closePath];
    fillAndStrokeShape(base, color, lineW, alpha);

    NSBezierPath *trim = [NSBezierPath bezierPath];
    [trim moveToPoint:NSMakePoint(xL + 4.5, midY + 1.2)];
    [trim lineToPoint:NSMakePoint(xR - 4.5, midY + 1.2)];
    strokeDetailPath(trim, color, lineW * 0.65, alpha);
}

static void drawPawn(LCColor color, CGFloat lineW, CGFloat alpha) {
    // Tapered body
    NSBezierPath *body = [NSBezierPath bezierPath];
    [body moveToPoint:NSMakePoint(41.0, 46.5)];
    [body curveToPoint:NSMakePoint(27.5, 77.5)
         controlPoint1:NSMakePoint(40.5, 59.0)
         controlPoint2:NSMakePoint(31.0, 68.0)];
    [body lineToPoint:NSMakePoint(72.5, 77.5)];
    [body curveToPoint:NSMakePoint(59.0, 46.5)
         controlPoint1:NSMakePoint(69.0, 68.0)
         controlPoint2:NSMakePoint(59.5, 59.0)];
    [body closePath];
    fillAndStrokeShape(body, color, lineW, alpha);

    // Collar ring
    NSBezierPath *collar = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(36.0, 42.0, 28.0, 6.2)
                                                           xRadius:3.1 yRadius:3.1];
    fillAndStrokeShape(collar, color, lineW, alpha);

    // Head sphere
    NSBezierPath *head = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(37.5, 19.5, 25.0, 25.0)];
    fillAndStrokeShape(head, color, lineW, alpha);

    // Subtle specular highlight on head
    NSBezierPath *glint = [NSBezierPath bezierPath];
    [glint moveToPoint:NSMakePoint(43.5, 25.5)];
    [glint curveToPoint:NSMakePoint(49.5, 23.0)
          controlPoint1:NSMakePoint(45.0, 23.5)
          controlPoint2:NSMakePoint(47.2, 23.0)];
    strokeDetailPath(glint, color == LCColorWhite ? LCColorWhite : LCColorBlack, lineW * 0.55, alpha * 0.8);

    drawBasePlinth(25.5, 76.0, 88.5, color, lineW, alpha);
}

static void drawRook(LCColor color, CGFloat lineW, CGFloat alpha) {
    // Tower body + crenellated head as a clean single silhouette
    NSBezierPath *tower = [NSBezierPath bezierPath];
    [tower moveToPoint:NSMakePoint(26.5, 21.0)];
    [tower lineToPoint:NSMakePoint(35.0, 21.0)];
    [tower lineToPoint:NSMakePoint(35.0, 28.5)];
    [tower lineToPoint:NSMakePoint(44.5, 28.5)];
    [tower lineToPoint:NSMakePoint(44.5, 21.0)];
    [tower lineToPoint:NSMakePoint(55.5, 21.0)];
    [tower lineToPoint:NSMakePoint(55.5, 28.5)];
    [tower lineToPoint:NSMakePoint(65.0, 28.5)];
    [tower lineToPoint:NSMakePoint(65.0, 21.0)];
    [tower lineToPoint:NSMakePoint(73.5, 21.0)];
    [tower lineToPoint:NSMakePoint(73.5, 35.5)];
    [tower lineToPoint:NSMakePoint(66.0, 41.5)];
    [tower lineToPoint:NSMakePoint(69.5, 76.5)];
    [tower lineToPoint:NSMakePoint(30.5, 76.5)];
    [tower lineToPoint:NSMakePoint(34.0, 41.5)];
    [tower lineToPoint:NSMakePoint(26.5, 35.5)];
    [tower closePath];
    fillAndStrokeShape(tower, color, lineW, alpha);

    // Architectural masonry details
    NSBezierPath *details = [NSBezierPath bezierPath];
    [details moveToPoint:NSMakePoint(29.0, 35.5)];
    [details lineToPoint:NSMakePoint(71.0, 35.5)];
    [details moveToPoint:NSMakePoint(35.0, 41.5)];
    [details lineToPoint:NSMakePoint(65.0, 41.5)];
    [details moveToPoint:NSMakePoint(32.5, 69.5)];
    [details lineToPoint:NSMakePoint(67.5, 69.5)];
    strokeDetailPath(details, color, lineW * 0.68, alpha);

    drawBasePlinth(27.5, 75.5, 88.5, color, lineW, alpha);
}

static void drawKnight(LCColor color, CGFloat lineW, CGFloat alpha) {
    // Expressive sculpted Staunton horse profile facing left
    NSBezierPath *horse = [NSBezierPath bezierPath];
    // Start at bottom-left of neck above plinth
    [horse moveToPoint:NSMakePoint(29.5, 76.5)];
    // Chest rising up to throat
    [horse curveToPoint:NSMakePoint(37.5, 52.0)
          controlPoint1:NSMakePoint(30.0, 65.0)
          controlPoint2:NSMakePoint(42.0, 58.0)];
    // Jawline under chin to lower lip
    [horse curveToPoint:NSMakePoint(25.5, 53.0)
          controlPoint1:NSMakePoint(34.0, 52.5)
          controlPoint2:NSMakePoint(29.5, 54.5)];
    // Muzzle tip
    [horse curveToPoint:NSMakePoint(21.5, 45.5)
          controlPoint1:NSMakePoint(21.8, 51.5)
          controlPoint2:NSMakePoint(20.0, 48.5)];
    // Bridge of nose up to forehead
    [horse curveToPoint:NSMakePoint(37.0, 26.5)
          controlPoint1:NSMakePoint(24.5, 38.5)
          controlPoint2:NSMakePoint(30.0, 31.0)];
    // Pointed ear
    [horse lineToPoint:NSMakePoint(41.5, 16.5)];
    [horse curveToPoint:NSMakePoint(49.0, 23.0)
          controlPoint1:NSMakePoint(46.0, 17.5)
          controlPoint2:NSMakePoint(48.0, 20.5)];
    // Arched crest & sweeping mane down to back of base
    [horse curveToPoint:NSMakePoint(72.0, 45.0)
          controlPoint1:NSMakePoint(61.5, 22.5)
          controlPoint2:NSMakePoint(71.0, 32.5)];
    [horse curveToPoint:NSMakePoint(72.5, 76.5)
          controlPoint1:NSMakePoint(73.2, 57.5)
          controlPoint2:NSMakePoint(73.5, 67.5)];
    [horse closePath];
    fillAndStrokeShape(horse, color, lineW, alpha);

    // Eye, nostril, mouth cleft, and mane contour
    NSBezierPath *details = [NSBezierPath bezierPath];
    // Flowing mane inner arc
    [details moveToPoint:NSMakePoint(54.5, 27.5)];
    [details curveToPoint:NSMakePoint(65.5, 68.0)
            controlPoint1:NSMakePoint(65.5, 35.0)
            controlPoint2:NSMakePoint(66.5, 54.0)];
    // Mouth line
    [details moveToPoint:NSMakePoint(25.5, 49.0)];
    [details lineToPoint:NSMakePoint(31.5, 47.0)];
    strokeDetailPath(details, color, lineW * 0.65, alpha);

    // Eye & nostril dots
    NSColor *dotColor = (color == LCColorWhite) ? lcRGBA(0x1f2633, alpha) : lcRGBA(0xcad6ea, alpha * 0.9);
    [dotColor setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(36.0, 31.8, 4.4, 4.4)] fill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(24.0, 43.2, 3.0, 3.0)] fill];

    drawBasePlinth(27.0, 75.5, 88.5, color, lineW, alpha);
}

static void drawBishop(LCColor color, CGFloat lineW, CGFloat alpha) {
    // Graceful flared pedestal stem
    NSBezierPath *stem = [NSBezierPath bezierPath];
    [stem moveToPoint:NSMakePoint(38.0, 56.0)];
    [stem curveToPoint:NSMakePoint(28.5, 77.0)
         controlPoint1:NSMakePoint(37.5, 65.0)
         controlPoint2:NSMakePoint(31.0, 71.0)];
    [stem lineToPoint:NSMakePoint(71.5, 77.0)];
    [stem curveToPoint:NSMakePoint(62.0, 56.0)
         controlPoint1:NSMakePoint(69.0, 71.0)
         controlPoint2:NSMakePoint(62.5, 65.0)];
    [stem closePath];
    fillAndStrokeShape(stem, color, lineW, alpha);

    // Pointed mitre head
    NSBezierPath *mitre = [NSBezierPath bezierPath];
    [mitre moveToPoint:NSMakePoint(50.0, 21.0)];
    [mitre curveToPoint:NSMakePoint(65.0, 44.5)
          controlPoint1:NSMakePoint(60.5, 26.5)
          controlPoint2:NSMakePoint(66.5, 36.0)];
    [mitre curveToPoint:NSMakePoint(59.0, 54.0)
          controlPoint1:NSMakePoint(64.0, 49.5)
          controlPoint2:NSMakePoint(61.5, 52.5)];
    [mitre lineToPoint:NSMakePoint(41.0, 54.0)];
    [mitre curveToPoint:NSMakePoint(35.0, 44.5)
          controlPoint1:NSMakePoint(38.5, 52.5)
          controlPoint2:NSMakePoint(36.0, 49.5)];
    [mitre curveToPoint:NSMakePoint(50.0, 21.0)
          controlPoint1:NSMakePoint(33.5, 36.0)
          controlPoint2:NSMakePoint(39.5, 26.5)];
    [mitre closePath];
    fillAndStrokeShape(mitre, color, lineW, alpha);

    // Mitre cross + classic diagonal notch detail
    NSBezierPath *details = [NSBezierPath bezierPath];
    [details moveToPoint:NSMakePoint(50.0, 32.0)];
    [details lineToPoint:NSMakePoint(50.0, 45.5)];
    [details moveToPoint:NSMakePoint(44.2, 38.5)];
    [details lineToPoint:NSMakePoint(55.8, 38.5)];
    // Diagonal mitre slash on upper-right
    [details moveToPoint:NSMakePoint(54.5, 34.5)];
    [details lineToPoint:NSMakePoint(61.8, 28.5)];
    strokeDetailPath(details, color, lineW * 0.72, alpha);

    // Top finial orb
    NSBezierPath *orb = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(45.2, 13.0, 9.6, 9.6)];
    fillAndStrokeShape(orb, color, lineW, alpha);

    // Collar band
    NSBezierPath *collar = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(34.5, 52.0, 31.0, 6.0)
                                                           xRadius:3.0 yRadius:3.0];
    fillAndStrokeShape(collar, color, lineW, alpha);

    drawBasePlinth(26.5, 75.5, 88.5, color, lineW, alpha);
}

static void drawQueen(LCColor color, CGFloat lineW, CGFloat alpha) {
    // 5-pointed flared coronet + body
    NSBezierPath *crown = [NSBezierPath bezierPath];
    [crown moveToPoint:NSMakePoint(27.0, 76.5)];
    [crown curveToPoint:NSMakePoint(31.5, 59.0)
          controlPoint1:NSMakePoint(28.0, 69.5)
          controlPoint2:NSMakePoint(30.5, 64.0)];
    [crown lineToPoint:NSMakePoint(19.5, 31.0)];
    [crown lineToPoint:NSMakePoint(34.0, 47.0)];
    [crown lineToPoint:NSMakePoint(34.5, 24.5)];
    [crown lineToPoint:NSMakePoint(44.0, 45.0)];
    [crown lineToPoint:NSMakePoint(50.0, 21.5)];
    [crown lineToPoint:NSMakePoint(56.0, 45.0)];
    [crown lineToPoint:NSMakePoint(65.5, 24.5)];
    [crown lineToPoint:NSMakePoint(66.0, 47.0)];
    [crown lineToPoint:NSMakePoint(80.5, 31.0)];
    [crown lineToPoint:NSMakePoint(68.5, 59.0)];
    [crown curveToPoint:NSMakePoint(73.0, 76.5)
          controlPoint1:NSMakePoint(69.5, 64.0)
          controlPoint2:NSMakePoint(72.0, 69.5)];
    [crown closePath];
    fillAndStrokeShape(crown, color, lineW, alpha);

    // Crown jewels (5 pearls atop the points)
    static const CGFloat pts[5][2] = {
        { 19.0, 28.5 }, { 34.5, 22.0 }, { 50.0, 18.8 }, { 65.5, 22.0 }, { 81.0, 28.5 }
    };
    for (int i = 0; i < 5; i++) {
        CGFloat r = (i == 2) ? 4.4 : 3.8;
        NSBezierPath *pearl = [NSBezierPath bezierPathWithOvalInRect:
            NSMakeRect(pts[i][0] - r, pts[i][1] - r, r * 2.0, r * 2.0)];
        fillAndStrokeShape(pearl, color, lineW * 0.85, alpha);
    }

    // Inner crown band details
    NSBezierPath *band = [NSBezierPath bezierPath];
    [band moveToPoint:NSMakePoint(31.5, 59.5)];
    [band curveToPoint:NSMakePoint(68.5, 59.5)
         controlPoint1:NSMakePoint(42.0, 55.8)
         controlPoint2:NSMakePoint(58.0, 55.8)];
    [band moveToPoint:NSMakePoint(29.5, 67.5)];
    [band curveToPoint:NSMakePoint(70.5, 67.5)
         controlPoint1:NSMakePoint(42.0, 64.5)
         controlPoint2:NSMakePoint(58.0, 64.5)];
    strokeDetailPath(band, color, lineW * 0.68, alpha);

    drawBasePlinth(28.0, 75.5, 88.5, color, lineW, alpha);
}

static void drawKing(LCColor color, CGFloat lineW, CGFloat alpha) {
    // Cross finial at apex
    NSBezierPath *cross = [NSBezierPath bezierPath];
    [cross moveToPoint:NSMakePoint(47.2, 8.5)];
    [cross lineToPoint:NSMakePoint(52.8, 8.5)];
    [cross lineToPoint:NSMakePoint(52.8, 13.5)];
    [cross lineToPoint:NSMakePoint(58.5, 13.5)];
    [cross lineToPoint:NSMakePoint(58.5, 18.5)];
    [cross lineToPoint:NSMakePoint(52.8, 18.5)];
    [cross lineToPoint:NSMakePoint(52.8, 25.5)];
    [cross lineToPoint:NSMakePoint(47.2, 25.5)];
    [cross lineToPoint:NSMakePoint(47.2, 18.5)];
    [cross lineToPoint:NSMakePoint(41.5, 18.5)];
    [cross lineToPoint:NSMakePoint(41.5, 13.5)];
    [cross lineToPoint:NSMakePoint(47.2, 13.5)];
    [cross closePath];
    fillAndStrokeShape(cross, color, lineW * 0.85, alpha);

    // Regal imperial crown lobes + body
    NSBezierPath *crown = [NSBezierPath bezierPath];
    [crown moveToPoint:NSMakePoint(50.0, 26.5)];
    // Right lobe
    [crown curveToPoint:NSMakePoint(77.0, 39.0)
          controlPoint1:NSMakePoint(61.5, 24.0)
          controlPoint2:NSMakePoint(77.5, 29.0)];
    [crown curveToPoint:NSMakePoint(67.5, 60.5)
          controlPoint1:NSMakePoint(76.5, 48.5)
          controlPoint2:NSMakePoint(71.0, 55.5)];
    // Taper to plinth
    [crown lineToPoint:NSMakePoint(72.5, 76.5)];
    [crown lineToPoint:NSMakePoint(27.5, 76.5)];
    [crown lineToPoint:NSMakePoint(32.5, 60.5)];
    // Left lobe
    [crown curveToPoint:NSMakePoint(23.0, 39.0)
          controlPoint1:NSMakePoint(29.0, 55.5)
          controlPoint2:NSMakePoint(23.5, 48.5)];
    [crown curveToPoint:NSMakePoint(50.0, 26.5)
          controlPoint1:NSMakePoint(22.5, 29.0)
          controlPoint2:NSMakePoint(38.5, 24.0)];
    [crown closePath];
    fillAndStrokeShape(crown, color, lineW, alpha);

    // Center imperial rib and crown bands
    NSBezierPath *details = [NSBezierPath bezierPath];
    [details moveToPoint:NSMakePoint(50.0, 28.5)];
    [details lineToPoint:NSMakePoint(50.0, 58.0)];
    // Inner arched ribs
    [details moveToPoint:NSMakePoint(33.5, 59.5)];
    [details curveToPoint:NSMakePoint(66.5, 59.5)
            controlPoint1:NSMakePoint(42.5, 55.5)
            controlPoint2:NSMakePoint(57.5, 55.5)];
    [details moveToPoint:NSMakePoint(30.5, 67.5)];
    [details curveToPoint:NSMakePoint(69.5, 67.5)
            controlPoint1:NSMakePoint(42.5, 64.5)
            controlPoint2:NSMakePoint(57.5, 64.5)];
    strokeDetailPath(details, color, lineW * 0.72, alpha);

    drawBasePlinth(28.5, 75.5, 88.5, color, lineW, alpha);
}

void LCDrawChessPiece(LCPieceType type, LCColor color, NSRect rect, BOOL shadow, CGFloat alpha) {
    if (type == LCPieceNone || NSIsEmptyRect(rect)) return;

    CGFloat side = MIN(NSWidth(rect), NSHeight(rect));
    if (side < 4.0) return;

    CGFloat ox = NSMinX(rect) + (NSWidth(rect) - side) * 0.5;
    CGFloat oy = NSMinY(rect) + (NSHeight(rect) - side) * 0.5;
    CGFloat scale = side / 100.0;
    CGFloat lineW = (side < 26.0) ? 4.2 : 2.7;

    [NSGraphicsContext saveGraphicsState];

    NSAffineTransform *xf = [NSAffineTransform transform];
    [xf translateXBy:ox yBy:oy];
    [xf scaleBy:scale];
    [xf concat];

    if (shadow && side >= 24.0) {
        [lcRGBA(0x0c1322, 0.22 * alpha) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(20.0, 83.5, 60.0, 10.5)] fill];
    }

    switch (type) {
        case LCPiecePawn:   drawPawn(color, lineW, alpha); break;
        case LCPieceRook:   drawRook(color, lineW, alpha); break;
        case LCPieceKnight: drawKnight(color, lineW, alpha); break;
        case LCPieceBishop: drawBishop(color, lineW, alpha); break;
        case LCPieceQueen:  drawQueen(color, lineW, alpha); break;
        case LCPieceKing:   drawKing(color, lineW, alpha); break;
        default: break;
    }

    [NSGraphicsContext restoreGraphicsState];
}
