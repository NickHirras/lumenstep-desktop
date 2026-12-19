// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"

// Symbol geometry uses a 20-unit, top-left coordinate system. Callers
// supply the foreground and the layout direction of the owning view.
typedef enum {
    LMIconBack, LMIconForward, LMIconUp, LMIconHome, LMIconFolder,
    LMIconImage, LMIconDocument, LMIconArchive, LMIconList, LMIconGrid,
    LMIconColumns, LMIconSearch, LMIconChevron, LMIconPlus,
    LMIconSidebarTrailing, LMIconClose, LMIconPin, LMIconPackage,
    LMIconVideo, LMIconAudio, LMIconCopy, LMIconTrash, LMIconCheck,
    LMIconDown, LMIconChevronDown, LMIconEllipsis,
    LMIconRefresh, LMIconUndo, LMIconRedo,
    LMIconPlay, LMIconStop, LMIconMinus, LMIconInfo
} LMIcon;

static inline NSBezierPath *LMIconPath(LMIcon icon, NSRect rect, BOOL rtl) {
    NSBezierPath *path = [NSBezierPath bezierPath];
    if (NSIsEmptyRect(rect)) return path;
#define LM_MOVE(x,y) [path moveToPoint:NSMakePoint(x,y)]
#define LM_LINE(x,y) [path lineToPoint:NSMakePoint(x,y)]
#define LM_BOX(x,y,w,h,r) [path appendBezierPathWithRoundedRect:NSMakeRect(x,y,w,h) xRadius:r yRadius:r]
#define LM_OVAL(x,y,w,h) [path appendBezierPathWithOvalInRect:NSMakeRect(x,y,w,h)]
    switch (icon) {
        case LMIconBack: LM_MOVE(13,4); LM_LINE(7,10); LM_LINE(13,16); break;
        case LMIconForward: case LMIconChevron:
            LM_MOVE(7,4); LM_LINE(13,10); LM_LINE(7,16); break;
        case LMIconUp:
            LM_MOVE(4,9); LM_LINE(10,3); LM_LINE(16,9); LM_MOVE(10,3); LM_LINE(10,17); break;
        case LMIconHome:
            LM_MOVE(2,9); LM_LINE(10,2.5); LM_LINE(18,9);
            LM_MOVE(4,8); LM_LINE(4,17); LM_LINE(8,17); LM_LINE(8,12);
            LM_LINE(12,12); LM_LINE(12,17); LM_LINE(16,17); LM_LINE(16,8); break;
        case LMIconFolder:
            LM_MOVE(2,8); LM_LINE(2,5); LM_LINE(3,4); LM_LINE(8,4); LM_LINE(10,6);
            LM_LINE(17,6); LM_LINE(18,7); LM_LINE(18,15); LM_LINE(17,16);
            LM_LINE(3,16); LM_LINE(2,15); [path closePath];
            LM_MOVE(13,6); LM_LINE(10,9); LM_LINE(2,9); break;
        case LMIconImage:
            LM_BOX(2,3,16,14,2.5); LM_OVAL(11.5,6,2,2);
            LM_MOVE(2,14); LM_LINE(7,9); LM_LINE(11,13); LM_LINE(14,11); LM_LINE(18,15); break;
        case LMIconDocument:
            LM_MOVE(4,2); LM_LINE(11,2); LM_LINE(16,7); LM_LINE(16,18); LM_LINE(4,18);
            [path closePath]; LM_MOVE(11,2); LM_LINE(11,7); LM_LINE(16,7);
            LM_MOVE(7,11); LM_LINE(13,11); LM_MOVE(7,14); LM_LINE(11,14); break;
        case LMIconArchive:
            LM_BOX(2,3,16,4,1); LM_MOVE(3.5,7); LM_LINE(3.5,17);
            LM_LINE(16.5,17); LM_LINE(16.5,7); LM_MOVE(8,11); LM_LINE(12,11); break;
        case LMIconList:
            for (int y=5; y<=15; y+=5) {
                LM_MOVE(3,y); LM_LINE(4,y); LM_MOVE(8,y); LM_LINE(17,y);
            }
            break;
        case LMIconGrid:
            for (int i=0; i<4; i++) LM_BOX(3+8.5*(i%2),3+8.5*(i/2),5.5,5.5,1.25);
            break;
        case LMIconColumns:
            LM_BOX(2,3,16,14,2); LM_MOVE(7.5,3); LM_LINE(7.5,17);
            LM_MOVE(12.5,3); LM_LINE(12.5,17); break;
        case LMIconSearch:
            LM_OVAL(3,3,10.5,10.5); LM_MOVE(12,12); LM_LINE(17,17); break;
        case LMIconPlus:
            LM_MOVE(10,4); LM_LINE(10,16); LM_MOVE(4,10); LM_LINE(16,10); break;
        case LMIconSidebarTrailing:
            LM_BOX(2,3,16,14,2); LM_MOVE(12,3); LM_LINE(12,17); break;
        case LMIconClose:
            LM_MOVE(5,5); LM_LINE(15,15); LM_MOVE(15,5); LM_LINE(5,15); break;
        case LMIconPin:
            LM_MOVE(5,3); LM_LINE(15,3); LM_MOVE(7,3); LM_LINE(7,9); LM_LINE(4,12);
            LM_LINE(16,12); LM_LINE(13,9); LM_LINE(13,3); LM_MOVE(10,12); LM_LINE(10,18); break;
        case LMIconPackage:
            LM_MOVE(10,2); LM_LINE(17,6); LM_LINE(17,14); LM_LINE(10,18);
            LM_LINE(3,14); LM_LINE(3,6); [path closePath]; LM_MOVE(3,6); LM_LINE(10,10);
            LM_LINE(17,6); LM_MOVE(10,10); LM_LINE(10,18); LM_MOVE(6.5,4); LM_LINE(13.5,8); break;
        case LMIconVideo:
            LM_BOX(2,4,16,12,2); LM_MOVE(8,7); LM_LINE(13,10); LM_LINE(8,13); [path closePath]; break;
        case LMIconAudio:
            LM_OVAL(2.5,13,4.5,3.5); LM_OVAL(12,11,4.5,3.5);
            LM_MOVE(7,14.5); LM_LINE(7,5); LM_LINE(16.5,3); LM_LINE(16.5,12.5); break;
        case LMIconCopy:
            LM_BOX(7,7,10,11,2); LM_MOVE(4,13); LM_LINE(3,12); LM_LINE(3,4);
            LM_LINE(4,3); LM_LINE(12,3); LM_LINE(13,4); break;
        case LMIconTrash:
            LM_MOVE(3,6); LM_LINE(17,6); LM_MOVE(8,6); LM_LINE(8,3); LM_LINE(12,3); LM_LINE(12,6);
            LM_MOVE(5,6); LM_LINE(6,17); LM_LINE(14,17); LM_LINE(15,6);
            LM_MOVE(10,9); LM_LINE(10,14); break;
        case LMIconCheck: LM_MOVE(3,10); LM_LINE(8,15); LM_LINE(17,5); break;
        case LMIconDown:
            LM_MOVE(4,11); LM_LINE(10,17); LM_LINE(16,11); LM_MOVE(10,3); LM_LINE(10,17); break;
        case LMIconChevronDown:
            LM_MOVE(4,7); LM_LINE(10,13); LM_LINE(16,7); break;
        case LMIconEllipsis:
            LM_OVAL(3.8,8.8,2.4,2.4); LM_OVAL(8.8,8.8,2.4,2.4); LM_OVAL(13.8,8.8,2.4,2.4); break;
        case LMIconRefresh:
            [path appendBezierPathWithArcWithCenter:NSMakePoint(10,10) radius:5.8 startAngle:25 endAngle:315 clockwise:NO];
            LM_MOVE(14.1,3.1); LM_LINE(14.1,6.0); LM_LINE(11.2,6.0); break;
        case LMIconUndo:
            LM_MOVE(7.5,5); LM_LINE(3.5,9); LM_LINE(7.5,13);
            LM_MOVE(3.5,9); LM_LINE(12,9);
            [path curveToPoint:NSMakePoint(12,16) controlPoint1:NSMakePoint(16.5,9) controlPoint2:NSMakePoint(16.5,16)];
            LM_LINE(8,16); break;
        case LMIconRedo:
            LM_MOVE(12.5,5); LM_LINE(16.5,9); LM_LINE(12.5,13);
            LM_MOVE(16.5,9); LM_LINE(8,9);
            [path curveToPoint:NSMakePoint(8,16) controlPoint1:NSMakePoint(3.5,9) controlPoint2:NSMakePoint(3.5,16)];
            LM_LINE(12,16); break;
        case LMIconPlay:
            LM_MOVE(6.5,4.5); LM_LINE(15.5,10); LM_LINE(6.5,15.5); [path closePath]; break;
        case LMIconStop:
            LM_BOX(5,5,10,10,2); break;
        case LMIconMinus:
            LM_MOVE(4,10); LM_LINE(16,10); break;
        case LMIconInfo:
            LM_OVAL(3,3,14,14); LM_MOVE(10,9.2); LM_LINE(10,14.2); LM_OVAL(9.4,6.0,1.2,1.2); break;
    }
#undef LM_MOVE
#undef LM_LINE
#undef LM_BOX
#undef LM_OVAL
    BOOL mirror = rtl && (icon == LMIconBack || icon == LMIconForward ||
        icon == LMIconChevron || icon == LMIconSidebarTrailing || icon == LMIconList);
    CGFloat scale = MIN(NSWidth(rect),NSHeight(rect)) / LMSizeIcon;
    NSAffineTransform *transform = [NSAffineTransform transform];
    [transform translateXBy:NSMidX(rect) yBy:NSMidY(rect)];
    [transform scaleXBy:mirror ? -scale : scale yBy:scale];
    [transform translateXBy:-LMSizeIcon/2.0 yBy:-LMSizeIcon/2.0];
    [path transformUsingAffineTransform:transform];
    [path setLineWidth:LMStrokeIcon * scale];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    [path setLineCapStyle:NSRoundLineCapStyle];
    return path;
}

static inline void LMDrawIcon(LMIcon icon, NSRect rect, NSColor *ink, BOOL rtl) {
    [NSGraphicsContext saveGraphicsState];
    [ink setStroke];
    [LMIconPath(icon, rect, rtl) stroke];
    [NSGraphicsContext restoreGraphicsState];
}

// 5-point vector favorite star with a contrast-checked rim when filled.
static inline void LMDrawStar(NSRect rect, BOOL filled, LMPalette p, unsigned surfaceHex) {
    if (NSIsEmptyRect(rect)) return;
    CGFloat cx = NSMidX(rect), cy = NSMidY(rect);
    CGFloat outer = MIN(NSWidth(rect), NSHeight(rect)) * 0.46;
    CGFloat inner = outer * 0.42;
    NSBezierPath *star = [NSBezierPath bezierPath];
    for (int i = 0; i < 10; i++) {
        double angle = -M_PI / 2.0 + i * (M_PI / 5.0);
        CGFloat r = (i % 2 == 0) ? outer : inner;
        NSPoint pt = NSMakePoint(cx + cos(angle) * r, cy + sin(angle) * r);
        if (i == 0) [star moveToPoint:pt];
        else [star lineToPoint:pt];
    }
    [star closePath];
    [star setLineJoinStyle:NSRoundLineJoinStyle];
    if (filled) {
        [LMRawColor(p.star) setFill];
        [star fill];
        unsigned rim = LMEnsureContrast(p.star, surfaceHex, p.dark, 2.4);
        [LMRawColor(rim) setStroke];
        [star setLineWidth:1.1];
        [star stroke];
    } else {
        [LMRawColor(p.muted) setStroke];
        [star setLineWidth:1.35];
        [star stroke];
    }
}

// File illustrations keep the silhouette legible from columns to previews.
// Type resolution, thumbnails and accessible names belong to the caller.
static inline void LMDrawFileIcon(LMIcon icon, NSRect rect) {
    if (NSIsEmptyRect(rect)) return;
    LMPalette p = LMPaletteCurrent();
    CGFloat side = MIN(NSWidth(rect), NSHeight(rect));
    BOOL folder = icon == LMIconFolder;
    NSBezierPath *path = LMIconPath(icon, rect, NO);
    [NSGraphicsContext saveGraphicsState];
    // A grid illustration needs a lighter outline than a magnified button.
    [path setLineWidth:LMStrokeIcon * MIN(side / LMSizeIcon, sqrt(side / LMSizeIcon))];
    if (folder) {
        // Accent tab, inset paper and overlapping front pocket. The same
        // contour survives at small sizes without relying on a tinted tile.
        [LMRawColor(p.accentText) setFill];
        [path fill];
        [path addClip];
        CGFloat u = side / LMSizeIcon;
        CGFloat x = NSMidX(rect) - side/2, y = NSMidY(rect) - side/2;
        [LMRawColor(p.canvas) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x+3*u,y+6*u,14*u,8*u)
                                        xRadius:u yRadius:u] fill];
        NSBezierPath *front = [NSBezierPath bezierPath];
        [front moveToPoint:NSMakePoint(x+u,y+9*u)];
        [front lineToPoint:NSMakePoint(x+10*u,y+9*u)];
        [front lineToPoint:NSMakePoint(x+12*u,y+7*u)];
        [front lineToPoint:NSMakePoint(x+19*u,y+7*u)];
        [front lineToPoint:NSMakePoint(x+19*u,y+17*u)];
        [front lineToPoint:NSMakePoint(x+u,y+17*u)];
        [front closePath];
        // The folder is foreground artwork, including on a dark surface
        // with a black user accent. Keep the pocket visible at list size.
        [LMRawColor(p.accentBorder) setFill];
        [front fill];
    } else {
        if (icon == LMIconDocument) {
            [LMRawColor(p.canvas) setFill];
            [path fill];
        }
        [LMRawColor(icon == LMIconDocument || icon == LMIconArchive
                    ? p.mutedStrong : p.accentText) setStroke];
        [path stroke];
    }
    [NSGraphicsContext restoreGraphicsState];
}
