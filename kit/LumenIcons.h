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
    LMIconPlay, LMIconStop, LMIconMinus, LMIconInfo,
    LMIconSliders, LMIconDrive, LMIconEject, LMIconPrinter, LMIconHistory,
    LMIconStar, LMIconKeyboard, LMIconWifi, LMIconPerson, LMIconLock,
    LMIconClock, LMIconWarning, LMIconComputer, LMIconCast,
    LMIconGlobe, LMIconArrowUpLeft,
    LMIconMail, LMIconPhone, LMIconBuilding, LMIconEdit,
    LMIconCalendar, LMIconSend, LMIconTag, LMIconUpdates, LMIconChip,
    LMIconTerminal, LMIconArrowBack, LMIconArrowForward,
    LMIconSparkles, LMIconShield, LMIconBolt, LMIconPlug, LMIconGauge, LMIconSidebarLeading
} LMIcon;

static inline NSBezierPath *LMIconPath(LMIcon icon, NSRect rect, BOOL rtl) {
    NSBezierPath *path = [NSBezierPath bezierPath];
    if (NSIsEmptyRect(rect)) return path;
#define LM_MOVE(x,y) [path moveToPoint:NSMakePoint(x,y)]
#define LM_LINE(x,y) [path lineToPoint:NSMakePoint(x,y)]
#define LM_BOX(x,y,w,h,r) [path appendBezierPathWithRoundedRect:NSMakeRect(x,y,w,h) xRadius:r yRadius:r]
#define LM_OVAL(x,y,w,h) [path appendBezierPathWithOvalInRect:NSMakeRect(x,y,w,h)]
#define LM_CURVE(x,y,ax,ay,bx,by) [path curveToPoint:NSMakePoint(x,y) controlPoint1:NSMakePoint(ax,ay) controlPoint2:NSMakePoint(bx,by)]
    switch (icon) {
        case LMIconBack: LM_MOVE(13,4); LM_LINE(7,10); LM_LINE(13,16); break;
        case LMIconForward: case LMIconChevron:
            LM_MOVE(7,4); LM_LINE(13,10); LM_LINE(7,16); break;
        case LMIconArrowBack:
            LM_MOVE(9,4); LM_LINE(3,10); LM_LINE(9,16); LM_MOVE(3,10); LM_LINE(17,10); break;
        case LMIconArrowForward:
            LM_MOVE(11,4); LM_LINE(17,10); LM_LINE(11,16); LM_MOVE(17,10); LM_LINE(3,10); break;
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
        case LMIconSidebarLeading:
            rtl = !rtl;
            /* fall through */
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
        case LMIconUpdates:
            LM_MOVE(3,8); LM_CURVE(16.5,7, 5,1.5, 13,1.5);
            LM_MOVE(16.5,3); LM_LINE(16.5,7); LM_LINE(12.5,7);
            LM_MOVE(17,12); LM_CURVE(3.5,13, 15,18.5, 7,18.5);
            LM_MOVE(3.5,17); LM_LINE(3.5,13); LM_LINE(7.5,13); break;
        case LMIconTerminal:
            LM_BOX(2,3,16,14,2.5); LM_MOVE(6,7.5); LM_LINE(8.8,10); LM_LINE(6,12.5);
            LM_MOVE(11,13); LM_LINE(14,13); break;
        case LMIconSparkles:
            LM_MOVE(8,3); LM_CURVE(15,11, 9,9, 10,10); LM_CURVE(8,18, 10,12, 9,13);
            LM_CURVE(1.5,11, 7,13, 6,12); LM_CURVE(8,3, 6,10, 7,9); [path closePath];
            LM_MOVE(15.5,1.5); LM_LINE(15.5,6.5); LM_MOVE(13,4); LM_LINE(18,4); break;
        case LMIconShield:
            LM_MOVE(10,2); LM_LINE(17,5); LM_LINE(17,8);
            LM_CURVE(10,18, 17,13, 14,16); LM_CURVE(3,8, 6,16, 3,13);
            LM_LINE(3,5); [path closePath]; break;
        case LMIconBolt:
            LM_MOVE(11.5,1.5); LM_LINE(3,11.5); LM_LINE(9,11.5); LM_LINE(8.5,18.5);
            LM_LINE(17,8.5); LM_LINE(11,8.5); [path closePath]; break;
        case LMIconPlug:
            LM_MOVE(7,2); LM_LINE(7,6); LM_MOVE(13,2); LM_LINE(13,6);
            LM_MOVE(3,6); LM_LINE(17,6); LM_MOVE(5,6); LM_LINE(5,10);
            LM_CURVE(15,10, 5,16.5, 15,16.5); LM_LINE(15,6);
            LM_MOVE(10,15); LM_LINE(10,18); break;
        case LMIconGauge:
            LM_MOVE(3,15); LM_CURVE(10,3, 0,10, 3.5,3); LM_CURVE(17,15, 16.5,3, 20,10);
            [path closePath]; LM_MOVE(10,12); LM_LINE(14,7); break;
        case LMIconChip:
            LM_BOX(4,4,12,12,2); LM_BOX(7.5,7.5,5,5,0.8);
            for (int i = 7; i <= 13; i += 3) {
                LM_MOVE(i,2); LM_LINE(i,4); LM_MOVE(i,16); LM_LINE(i,18);
                LM_MOVE(2,i); LM_LINE(4,i); LM_MOVE(16,i); LM_LINE(18,i);
            }
            break;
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
        case LMIconSliders:
            LM_MOVE(3.0,6.5); LM_LINE(3.8,6.5); LM_MOVE(9.2,6.5); LM_LINE(17.0,6.5);
            LM_OVAL(4.35,4.35,4.3,4.3);
            LM_MOVE(3.0,13.5); LM_LINE(10.8,13.5); LM_MOVE(16.2,13.5); LM_LINE(17.0,13.5);
            LM_OVAL(11.35,11.35,4.3,4.3); break;
        case LMIconDrive:
            LM_MOVE(2,11); LM_LINE(5,4); LM_LINE(15,4); LM_LINE(18,11);
            LM_BOX(2,11,16,5.5,1.5); LM_OVAL(13.9,13.15,1.2,1.2); break;
        case LMIconEject:
            LM_MOVE(10,4); LM_LINE(16,11); LM_LINE(4,11); [path closePath];
            LM_MOVE(4,15.5); LM_LINE(16,15.5); break;
        case LMIconHistory:
            [path appendBezierPathWithArcWithCenter:NSMakePoint(10.5,10) radius:7.5 startAngle:213 endAngle:510 clockwise:NO];
            LM_MOVE(3,2.5); LM_LINE(3,6.5); LM_LINE(7,6.5);
            LM_MOVE(10.5,5.5); LM_LINE(10.5,10); LM_LINE(14,12); break;
        case LMIconPrinter:
            LM_MOVE(6,7); LM_LINE(6,3); LM_LINE(14,3); LM_LINE(14,7);
            LM_MOVE(6,14); LM_LINE(3.5,14); LM_LINE(2.5,13); LM_LINE(2.5,8);
            LM_LINE(3.5,7); LM_LINE(16.5,7); LM_LINE(17.5,8); LM_LINE(17.5,13);
            LM_LINE(16.5,14); LM_LINE(14,14);
            LM_BOX(6,11.5,8,5.5,1);
            LM_OVAL(14.2,9.1,1.2,1.2); break;
        case LMIconStar:
            // The four-point Lumen star.
            LM_MOVE(10,2);
            LM_CURVE(18,10, 10.7,7.2, 12.8,9.3); LM_CURVE(10,18, 12.8,10.7, 10.7,12.8);
            LM_CURVE(2,10, 9.3,12.8, 7.2,10.7); LM_CURVE(10,2, 7.2,9.3, 9.3,7.2);
            [path closePath]; break;
        case LMIconKeyboard:
            LM_BOX(2,5,16,10,2);
            for (int x=5; x<=14; x+=3) { LM_MOVE(x+0.45,8.4); LM_LINE(x+0.55,8.4); }
            LM_MOVE(6.5,11.8); LM_LINE(13.5,11.8); break;
        case LMIconWifi:
            for (int i=1; i<=3; i++) {
                CGFloat r = 3.6*i, d = r*0.7071;
                LM_MOVE(10-d,15.2-d);
                [path appendBezierPathWithArcWithCenter:NSMakePoint(10,15.2) radius:r
                    startAngle:225 endAngle:315 clockwise:NO];
            }
            LM_MOVE(9.95,15.2); LM_LINE(10.05,15.2); break;
        case LMIconPerson:
            LM_OVAL(6.9,2.8,6.2,6.2);
            LM_MOVE(3.5,17); LM_CURVE(16.5,17, 3.5,10.8, 16.5,10.8); break;
        case LMIconLock:
            LM_BOX(4,9,12,8.5,2);
            LM_MOVE(6.6,9); LM_LINE(6.6,6.4); LM_CURVE(13.4,6.4, 6.6,1.9, 13.4,1.9); LM_LINE(13.4,9);
            LM_MOVE(10,12.6); LM_LINE(10,13.9); break;
        case LMIconClock:
            LM_OVAL(2.5,2.5,15,15); LM_MOVE(10,5.8); LM_LINE(10,10); LM_LINE(13,12); break;
        case LMIconWarning:
            LM_MOVE(10,3); LM_LINE(17.6,16.4); LM_LINE(2.4,16.4); [path closePath];
            LM_MOVE(10,8); LM_LINE(10,11.6); LM_MOVE(10,14); LM_LINE(10,14.1); break;
        case LMIconComputer:
            LM_BOX(4,4,12,9,1.5); LM_MOVE(2,16); LM_LINE(18,16); break;
        case LMIconCast:
            LM_MOVE(2.5,6.0); LM_LINE(2.5,5.0);
            LM_CURVE(4.0,3.5, 2.5,4.17, 3.17,3.5);
            LM_LINE(16.0,3.5);
            LM_CURVE(17.5,5.0, 16.83,3.5, 17.5,4.17);
            LM_LINE(17.5,14.5);
            LM_CURVE(16.0,16.0, 17.5,15.33, 16.83,16.0);
            LM_LINE(13.0,16.0);
            LM_MOVE(3.0,7.9);
            [path appendBezierPathWithArcWithCenter:NSMakePoint(3.0,15.5) radius:7.6
                startAngle:270 endAngle:360 clockwise:NO];
            LM_MOVE(3.0,11.3);
            [path appendBezierPathWithArcWithCenter:NSMakePoint(3.0,15.5) radius:4.2
                startAngle:270 endAngle:360 clockwise:NO];
            LM_OVAL(2.5,14.5,1.4,1.4); break;
        case LMIconGlobe:
            LM_OVAL(2.5,2.5,15,15);
            LM_MOVE(2.5,10); LM_LINE(17.5,10);
            LM_MOVE(10,2.5); LM_CURVE(10,17.5, 5.2,6.2, 5.2,13.8);
            LM_MOVE(10,2.5); LM_CURVE(10,17.5, 14.8,6.2, 14.8,13.8); break;
        case LMIconArrowUpLeft:
            LM_MOVE(14.5,14.5); LM_LINE(5.5,5.5);
            LM_MOVE(5.5,12.5); LM_LINE(5.5,5.5); LM_LINE(12.5,5.5); break;
        case LMIconMail:
            LM_BOX(2.5,4.5,15,11,2);
            LM_MOVE(3.2,5.5); LM_LINE(10,10.8); LM_LINE(16.8,5.5); break;
        case LMIconPhone:
            LM_MOVE(5.5,3.5); LM_LINE(8.0,3.5); LM_LINE(9.2,6.8); LM_LINE(7.4,8.3);
            LM_CURVE(11.7,12.6, 8.2,10.1, 9.9,11.8);
            LM_LINE(13.2,10.8); LM_LINE(16.5,12.0); LM_LINE(16.5,14.5);
            LM_CURVE(5.5,3.5, 10.2,17.2, 2.8,9.8); break;
        case LMIconBuilding:
            LM_BOX(3.5,3.5,9,13.5,1.5);
            LM_MOVE(12.5,8.5); LM_LINE(16.5,8.5); LM_LINE(16.5,17.0); LM_LINE(3.5,17.0);
            LM_MOVE(6.5,6.8); LM_LINE(9.5,6.8); LM_MOVE(6.5,10.0); LM_LINE(9.5,10.0);
            LM_MOVE(8.0,13.5); LM_LINE(8.0,17.0); break;
        case LMIconEdit:
            LM_MOVE(13.2,3.3); LM_LINE(16.7,6.8); LM_LINE(7.4,16.1);
            LM_LINE(3.4,16.6); LM_LINE(3.9,12.6); [path closePath];
            LM_MOVE(11.5,5.0); LM_LINE(15.0,8.5); break;
        case LMIconCalendar:
            LM_BOX(3,4.5,14,12.5,2);
            LM_MOVE(6.5,2.8); LM_LINE(6.5,5.8); LM_MOVE(13.5,2.8); LM_LINE(13.5,5.8);
            LM_MOVE(3,8.5); LM_LINE(17,8.5);
            LM_OVAL(6.6,11.2,1.6,1.6); LM_OVAL(11.8,11.2,1.6,1.6); break;
        case LMIconSend:
            LM_MOVE(17,3); LM_LINE(2.8,9.2); LM_LINE(8.8,11.2);
            LM_LINE(10.8,17.2); [path closePath];
            LM_MOVE(8.8,11.2); LM_LINE(17,3); break;
        case LMIconTag:
            LM_MOVE(3.5,3.5); LM_LINE(10.2,3.5); LM_LINE(16.8,10.1);
            LM_LINE(10.1,16.8); LM_LINE(3.5,10.2); [path closePath];
            LM_OVAL(6.4,6.4,1.8,1.8); break;
    }
#undef LM_MOVE
#undef LM_LINE
#undef LM_BOX
#undef LM_OVAL
#undef LM_CURVE
    BOOL mirror = rtl && (icon == LMIconBack || icon == LMIconForward ||
        icon == LMIconArrowBack || icon == LMIconArrowForward ||
        icon == LMIconChevron || icon == LMIconSidebarLeading || icon == LMIconSidebarTrailing || icon == LMIconList ||
        icon == LMIconSliders || icon == LMIconSend);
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

static inline NSAffineTransform *lmIconTransform(NSRect rect, BOOL mirror, double radians) {
    CGFloat scale = MIN(NSWidth(rect), NSHeight(rect)) / LMSizeIcon;
    NSAffineTransform *transform = [NSAffineTransform transform];
    [transform translateXBy:NSMidX(rect) yBy:NSMidY(rect)];
    [transform scaleXBy:mirror ? -scale : scale yBy:scale];
    if (fabs(radians) > 1e-5) [transform rotateByRadians:radians];
    [transform translateXBy:-LMSizeIcon / 2.0 yBy:-LMSizeIcon / 2.0];
    return transform;
}

// Parametric stateful (0 <-> 1) and momentary (1 -> 0 decay) symbol articulation.
// At exact rest (0, 0), delegates to LMDrawIcon so resting geometry is unchanged.
static inline void LMDrawAnimatedIcon(LMIcon icon, NSRect rect, NSColor *ink,
                                      BOOL rtl, double stateProgress, double pulseProgress) {
    if (NSIsEmptyRect(rect) || !ink) return;
    if (fabs(stateProgress) < 1e-4 && fabs(pulseProgress) < 1e-4) {
        LMDrawIcon(icon, rect, ink, rtl);
        return;
    }
    CGFloat scale = MIN(NSWidth(rect), NSHeight(rect)) / LMSizeIcon;
    CGFloat strokeW = LMStrokeIcon * scale;
    BOOL mirror = rtl && (icon == LMIconBack || icon == LMIconForward ||
        icon == LMIconArrowBack || icon == LMIconArrowForward ||
        icon == LMIconChevron || icon == LMIconSidebarLeading || icon == LMIconSidebarTrailing || icon == LMIconList ||
        icon == LMIconSliders || icon == LMIconSend);

    [NSGraphicsContext saveGraphicsState];
    if (icon == LMIconSliders) {
        // Opposing tuning sliders travel smoothly across their tracks (Chrome site-info homage).
        double t = stateProgress;
        CGFloat kx1 = MAX(4.6, MIN(15.4, 6.5 + 7.0 * t));
        CGFloat kx2 = MAX(4.6, MIN(15.4, 13.5 - 7.0 * t));
        CGFloat kr = 2.15, kg = 2.7;
        NSBezierPath *path = [NSBezierPath bezierPath];
        if (kx1 - kg > 3.05) { [path moveToPoint:NSMakePoint(3.0, 6.5)]; [path lineToPoint:NSMakePoint(kx1 - kg, 6.5)]; }
        if (kx1 + kg < 16.95) { [path moveToPoint:NSMakePoint(kx1 + kg, 6.5)]; [path lineToPoint:NSMakePoint(17.0, 6.5)]; }
        [path appendBezierPathWithOvalInRect:NSMakeRect(kx1 - kr, 6.5 - kr, 2.0 * kr, 2.0 * kr)];
        if (kx2 - kg > 3.05) { [path moveToPoint:NSMakePoint(3.0, 13.5)]; [path lineToPoint:NSMakePoint(kx2 - kg, 13.5)]; }
        if (kx2 + kg < 16.95) { [path moveToPoint:NSMakePoint(kx2 + kg, 13.5)]; [path lineToPoint:NSMakePoint(17.0, 13.5)]; }
        [path appendBezierPathWithOvalInRect:NSMakeRect(kx2 - kr, 13.5 - kr, 2.0 * kr, 2.0 * kr)];
        [path transformUsingAffineTransform:lmIconTransform(rect, mirror, 0.0)];
        [path setLineWidth:strokeW];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [ink setStroke];
        [path stroke];
    } else if (icon == LMIconEllipsis && fabs(stateProgress) >= 1e-4) {
        // Three dots whirl 90 deg inward as the center dot unfurls into a 4-point Lumen star.
        double u = MAX(-0.16, MIN(1.18, stateProgress));
        double c = lmClamp01(u);
        double fade = lmClamp01(1.0 - c / 0.68);
        if (fade > 0.01) {
            double dist = 5.0 * fade * fade;
            double ang = u * (M_PI * 0.55);
            CGFloat dotR = (CGFloat)(2.06 * (0.35 + 0.65 * fade));
            NSBezierPath *dots = [NSBezierPath bezierPath];
            for (int sign = -1; sign <= 1; sign += 2) {
                CGFloat dx = 10.0 + (CGFloat)(sign * dist * cos(ang));
                CGFloat dy = 10.0 + (CGFloat)(sign * dist * sin(ang));
                [dots appendBezierPathWithOvalInRect:NSMakeRect(dx - dotR, dy - dotR, 2.0 * dotR, 2.0 * dotR)];
            }
            [dots transformUsingAffineTransform:lmIconTransform(rect, NO, 0.0)];
            [ink setFill];
            [dots fill];
        }
        // 4-quadrant cubic Bezier morph: circle (k = 0.5523, R = 2.08) -> 4-point star (0.125/0.25, R = 7.2).
        double r = MAX(1.4, 2.08 + (7.2 - 2.08) * u);
        double kA = 0.55228475 + (0.125 - 0.55228475) * c;
        double kB = 1.0 + (0.25 - 1.0) * c;
        NSBezierPath *star = [NSBezierPath bezierPath];
        [star moveToPoint:NSMakePoint(10.0, 10.0 - r)];
        [star curveToPoint:NSMakePoint(10.0 + r, 10.0)
             controlPoint1:NSMakePoint(10.0 + r * kA, 10.0 - r * kB)
             controlPoint2:NSMakePoint(10.0 + r * kB, 10.0 - r * kA)];
        [star curveToPoint:NSMakePoint(10.0, 10.0 + r)
             controlPoint1:NSMakePoint(10.0 + r * kB, 10.0 + r * kA)
             controlPoint2:NSMakePoint(10.0 + r * kA, 10.0 + r * kB)];
        [star curveToPoint:NSMakePoint(10.0 - r, 10.0)
             controlPoint1:NSMakePoint(10.0 - r * kA, 10.0 + r * kB)
             controlPoint2:NSMakePoint(10.0 - r * kB, 10.0 + r * kA)];
        [star curveToPoint:NSMakePoint(10.0, 10.0 - r)
             controlPoint1:NSMakePoint(10.0 - r * kB, 10.0 - r * kA)
             controlPoint2:NSMakePoint(10.0 - r * kA, 10.0 - r * kB)];
        [star closePath];
        [star transformUsingAffineTransform:lmIconTransform(rect, NO, u * (M_PI * 0.5))];
        [ink setFill];
        [star fill];
    } else if (icon == LMIconSidebarTrailing || icon == LMIconSidebarLeading) {
        if (icon == LMIconSidebarLeading) mirror = !mirror;
        double u = MAX(-0.15, MIN(1.18, stateProgress));
        double c = lmClamp01(u);
        CGFloat divX = 12.0 - 2.2 * u;
        NSAffineTransform *xf = lmIconTransform(rect, mirror, 0.0);
        if (c > 0.01) {
            NSBezierPath *pane = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(divX, 3.4, MAX(0.5, 17.6 - divX), 13.2)
                                                                 xRadius:1.4 yRadius:1.4];
            [pane transformUsingAffineTransform:xf];
            [[ink colorWithAlphaComponent:0.18 * c] setFill];
            [pane fill];
        }
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path appendBezierPathWithRoundedRect:NSMakeRect(2, 3, 16, 14) xRadius:2 yRadius:2];
        [path moveToPoint:NSMakePoint(divX, 3)];
        [path lineToPoint:NSMakePoint(divX, 17)];
        [path transformUsingAffineTransform:xf];
        [path setLineWidth:strokeW];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [ink setStroke];
        [path stroke];
    } else if (icon == LMIconChevronDown) {
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(4, 7)];
        [path lineToPoint:NSMakePoint(10, 13)];
        [path lineToPoint:NSMakePoint(16, 7)];
        [path transformUsingAffineTransform:lmIconTransform(rect, NO, stateProgress * M_PI)];
        [path setLineWidth:strokeW];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [ink setStroke];
        [path stroke];
    } else if (icon == LMIconPin) {
        double u = MAX(-0.15, MIN(1.18, stateProgress));
        double c = lmClamp01(u);
        NSAffineTransform *xf = lmIconTransform(rect, NO, -u * (M_PI * 22.0 / 180.0));
        if (c > 0.02) {
            NSBezierPath *body = [NSBezierPath bezierPath];
            [body moveToPoint:NSMakePoint(7, 3)];
            [body lineToPoint:NSMakePoint(13, 3)];
            [body lineToPoint:NSMakePoint(13, 9)];
            [body lineToPoint:NSMakePoint(16, 12)];
            [body lineToPoint:NSMakePoint(4, 12)];
            [body lineToPoint:NSMakePoint(7, 9)];
            [body closePath];
            [body transformUsingAffineTransform:xf];
            [[ink colorWithAlphaComponent:0.22 * c] setFill];
            [body fill];
        }
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(5, 3)]; [path lineToPoint:NSMakePoint(15, 3)];
        [path moveToPoint:NSMakePoint(7, 3)]; [path lineToPoint:NSMakePoint(7, 9)];
        [path lineToPoint:NSMakePoint(4, 12)]; [path lineToPoint:NSMakePoint(16, 12)];
        [path lineToPoint:NSMakePoint(13, 9)]; [path lineToPoint:NSMakePoint(13, 3)];
        [path moveToPoint:NSMakePoint(10, 12)]; [path lineToPoint:NSMakePoint(10, 18)];
        [path transformUsingAffineTransform:xf];
        [path setLineWidth:strokeW];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [ink setStroke];
        [path stroke];
    } else if (icon == LMIconFolder) {
        double u = MAX(-0.1, MIN(1.18, stateProgress));
        double c = lmClamp01(u);
        CGFloat lipDrop = 2.0 * u;
        NSAffineTransform *xf = lmIconTransform(rect, NO, 0.0);
        if (c > 0.02) {
            NSBezierPath *sheet = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(4.5, 6.2 - 1.4 * c, 11.0, 4.5)
                                                                  xRadius:1.0 yRadius:1.0];
            [sheet transformUsingAffineTransform:xf];
            [[ink colorWithAlphaComponent:0.20 * c] setFill];
            [sheet fill];
        }
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(2, 8)]; [path lineToPoint:NSMakePoint(2, 5)];
        [path lineToPoint:NSMakePoint(3, 4)]; [path lineToPoint:NSMakePoint(8, 4)];
        [path lineToPoint:NSMakePoint(10, 6)]; [path lineToPoint:NSMakePoint(17, 6)];
        [path lineToPoint:NSMakePoint(18, 7)]; [path lineToPoint:NSMakePoint(18, 15)];
        [path lineToPoint:NSMakePoint(17, 16)]; [path lineToPoint:NSMakePoint(3, 16)];
        [path lineToPoint:NSMakePoint(2, 15)]; [path closePath];
        [path moveToPoint:NSMakePoint(13.0, 6.0 + 0.5 * lipDrop)];
        [path lineToPoint:NSMakePoint(10.0, 9.0 + lipDrop)];
        [path lineToPoint:NSMakePoint(2.0, 9.0 + lipDrop)];
        [path transformUsingAffineTransform:xf];
        [path setLineWidth:strokeW];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [ink setStroke];
        [path stroke];
    } else if (icon == LMIconRefresh && fabs(pulseProgress) >= 1e-4) {
        // One full clockwise revolution with physical spring settle back onto 360 == 0 deg.
        double angle = (1.0 - pulseProgress) * (2.0 * M_PI);
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path appendBezierPathWithArcWithCenter:NSMakePoint(10, 10) radius:5.8 startAngle:25 endAngle:315 clockwise:NO];
        [path moveToPoint:NSMakePoint(14.1, 3.1)];
        [path lineToPoint:NSMakePoint(14.1, 6.0)];
        [path lineToPoint:NSMakePoint(11.2, 6.0)];
        [path transformUsingAffineTransform:lmIconTransform(rect, NO, angle)];
        [path setLineWidth:strokeW];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [ink setStroke];
        [path stroke];
    } else if (icon == LMIconCopy) {
        double m = MAX(lmClamp01(stateProgress), lmClamp01(pulseProgress));
        if (m < 0.62) {
            double fade = lmClamp01(1.0 - m / 0.60);
            CGFloat inset = (CGFloat)(0.22 * (1.0 - fade) * MIN(NSWidth(rect), NSHeight(rect)));
            LMDrawIcon(LMIconCopy, NSInsetRect(rect, inset, inset), [ink colorWithAlphaComponent:fade], rtl);
        }
        if (m > 0.22) {
            double drawFrac = lmClamp01((m - 0.22) / 0.78);
            // Total stroke length of (3,10)->(8,15) [7.07] + (8,15)->(17,5) [13.45] = 20.52.
            double seg1 = 7.071, seg2 = 13.454, targetLen = (seg1 + seg2) * drawFrac;
            NSBezierPath *chk = [NSBezierPath bezierPath];
            [chk moveToPoint:NSMakePoint(3.0, 10.0)];
            if (targetLen <= seg1) {
                double f1 = targetLen / seg1;
                [chk lineToPoint:NSMakePoint(3.0 + 5.0 * f1, 10.0 + 5.0 * f1)];
            } else {
                [chk lineToPoint:NSMakePoint(8.0, 15.0)];
                double f2 = lmClamp01((targetLen - seg1) / seg2);
                [chk lineToPoint:NSMakePoint(8.0 + 9.0 * f2, 15.0 - 10.0 * f2)];
            }
            [chk transformUsingAffineTransform:lmIconTransform(rect, NO, 0.0)];
            [chk setLineWidth:strokeW * 1.08];
            [chk setLineCapStyle:NSRoundLineCapStyle];
            [chk setLineJoinStyle:NSRoundLineJoinStyle];
            LMPalette p = LMPaletteCurrent();
            [[LMRawColor(p.success) colorWithAlphaComponent:lmClamp01((m - 0.18) / 0.35)] setStroke];
            [chk stroke];
        }
    } else if (icon == LMIconTrash) {
        double lift = MAX(stateProgress, sin(lmClamp01(pulseProgress) * M_PI));
        NSAffineTransform *xf = lmIconTransform(rect, NO, 0.0);
        NSBezierPath *can = [NSBezierPath bezierPath];
        [can moveToPoint:NSMakePoint(5, 6.2)]; [can lineToPoint:NSMakePoint(6, 17)];
        [can lineToPoint:NSMakePoint(14, 17)]; [can lineToPoint:NSMakePoint(15, 6.2)];
        [can moveToPoint:NSMakePoint(10, 9)]; [can lineToPoint:NSMakePoint(10, 14)];
        [can transformUsingAffineTransform:xf];
        [can setLineWidth:strokeW];
        [can setLineCapStyle:NSRoundLineCapStyle];
        [can setLineJoinStyle:NSRoundLineJoinStyle];
        [ink setStroke];
        [can stroke];

        NSBezierPath *lid = [NSBezierPath bezierPath];
        [lid moveToPoint:NSMakePoint(3, 6)]; [lid lineToPoint:NSMakePoint(17, 6)];
        [lid moveToPoint:NSMakePoint(8, 6)]; [lid lineToPoint:NSMakePoint(8, 3)];
        [lid lineToPoint:NSMakePoint(12, 3)]; [lid lineToPoint:NSMakePoint(12, 6)];
        NSAffineTransform *hinge = [NSAffineTransform transform];
        [hinge translateXBy:3.5 yBy:6.0 - 0.7 * lift];
        [hinge rotateByRadians:-lift * (M_PI * 18.0 / 180.0)];
        [hinge translateXBy:-3.5 yBy:-6.0];
        [lid transformUsingAffineTransform:hinge];
        [lid transformUsingAffineTransform:xf];
        [lid setLineWidth:strokeW];
        [lid setLineCapStyle:NSRoundLineCapStyle];
        [lid setLineJoinStyle:NSRoundLineJoinStyle];
        [lid stroke];
    } else if (icon == LMIconPlus && fabs(stateProgress) >= 1e-4) {
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(10, 4)]; [path lineToPoint:NSMakePoint(10, 16)];
        [path moveToPoint:NSMakePoint(4, 10)]; [path lineToPoint:NSMakePoint(16, 10)];
        [path transformUsingAffineTransform:lmIconTransform(rect, NO, stateProgress * (M_PI * 0.25))];
        [path setLineWidth:strokeW];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [ink setStroke];
        [path stroke];
    } else {
        LMDrawIcon(icon, rect, ink, rtl);
    }
    [NSGraphicsContext restoreGraphicsState];
}

// 5-point vector favorite star with animated fill bloom and 72-deg symmetry snap.
static inline void LMDrawAnimatedStar(NSRect rect, double fillProgress, double pulseProgress,
                                      LMPalette p, unsigned surfaceHex) {
    if (NSIsEmptyRect(rect)) return;
    double fp = lmClamp01(fillProgress);
    double bloom = 1.0 + 0.16 * sin(lmClamp01(pulseProgress) * M_PI);
    double rot = (fabs(pulseProgress) >= 1e-4) ? ((1.0 - pulseProgress) * (2.0 * M_PI / 5.0)) : 0.0;
    CGFloat cx = NSMidX(rect), cy = NSMidY(rect);
    CGFloat outer = MIN(NSWidth(rect), NSHeight(rect)) * 0.46 * (CGFloat)bloom;
    CGFloat inner = outer * 0.42;
    NSBezierPath *star = [NSBezierPath bezierPath];
    for (int i = 0; i < 10; i++) {
        double angle = -M_PI / 2.0 + rot + i * (M_PI / 5.0);
        CGFloat r = (i % 2 == 0) ? outer : inner;
        NSPoint pt = NSMakePoint(cx + cos(angle) * r, cy + sin(angle) * r);
        if (i == 0) [star moveToPoint:pt];
        else [star lineToPoint:pt];
    }
    [star closePath];
    [star setLineJoinStyle:NSRoundLineJoinStyle];
    if (fp <= 0.01) {
        [LMRawColor(p.muted) setStroke];
        [star setLineWidth:1.35];
        [star stroke];
    } else {
        [[LMRawColor(p.star) colorWithAlphaComponent:fp] setFill];
        [star fill];
        unsigned rim = LMEnsureContrast(p.star, surfaceHex, p.dark, 2.4);
        [LMRawColor(LMMixHex(p.muted, rim, fp)) setStroke];
        [star setLineWidth:1.35 - 0.25 * fp];
        [star stroke];
    }
}

// 5-point vector favorite star with a contrast-checked rim when filled.
static inline void LMDrawStar(NSRect rect, BOOL filled, LMPalette p, unsigned surfaceHex) {
    LMDrawAnimatedStar(rect, filled ? 1.0 : 0.0, 0.0, p, surfaceHex);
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
