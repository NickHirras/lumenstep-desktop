// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMCalcViews.h"
#include <math.h>

static const CGFloat kSidebarWidth    = 236.0;
static const CGFloat kHeaderDesktopH  = 59.0;
static const CGFloat kHeaderStandH    = 48.0;

typedef enum {
    LMKeyStyleDigit = 0,
    LMKeyStyleOp,
    LMKeyStyleEquals,
    LMKeyStyleFunc,
    LMKeyStyleDanger,
    LMKeyStyleToggle
} LMKeyStyle;

typedef struct {
    const char *label;
    const char *altLabel;
    const char *action;
    const char *altAction;
    LMKeyStyle style;
} LMKeySpec;

// 8 columns x 5 rows in Scientific mode (left 4 scientific, right 4 standard)
static const LMKeySpec kSciKeys[40] = {
    // Row 0
    { "2nd",  "2nd",  "2nd",      "2nd",      LMKeyStyleToggle },
    { "sin",  "asin", "fn:sin",   "fn:asin",  LMKeyStyleFunc   },
    { "cos",  "acos", "fn:cos",   "fn:acos",  LMKeyStyleFunc   },
    { "tan",  "atan", "fn:tan",   "fn:atan",  LMKeyStyleFunc   },
    { "AC",   "AC",   "clear",    "clear",    LMKeyStyleDanger },
    { "⌫",    "⌫",    "bksp",     "bksp",     LMKeyStyleFunc   },
    { "%",    "%",    "tok:%",    "tok:%",    LMKeyStyleOp     },
    { "÷",    "÷",    "tok:÷",    "tok:÷",    LMKeyStyleOp     },
    // Row 1
    { "x²",   "x³",   "tok:^2",   "tok:^3",   LMKeyStyleFunc   },
    { "xʸ",   "ʸ√x",  "tok:^",    "fn:xroot", LMKeyStyleFunc   },
    { "√x",   "∛x",   "fn:sqrt",  "fn:cbrt",  LMKeyStyleFunc   },
    { "ln",   "eˣ",   "fn:ln",    "fn:exp",   LMKeyStyleFunc   },
    { "7",    "7",    "tok:7",    "tok:7",    LMKeyStyleDigit  },
    { "8",    "8",    "tok:8",    "tok:8",    LMKeyStyleDigit  },
    { "9",    "9",    "tok:9",    "tok:9",    LMKeyStyleDigit  },
    { "×",    "×",    "tok:×",    "tok:×",    LMKeyStyleOp     },
    // Row 2
    { "log",  "10ˣ",  "fn:log",   "fn:pow10", LMKeyStyleFunc   },
    { "n!",   "n!",   "tok:!",    "tok:!",    LMKeyStyleFunc   },
    { "1/x",  "abs",  "fn:inv",   "fn:abs",   LMKeyStyleFunc   },
    { "mod",  "mod",  "tok: mod ","tok: mod ",LMKeyStyleFunc   },
    { "4",    "4",    "tok:4",    "tok:4",    LMKeyStyleDigit  },
    { "5",    "5",    "tok:5",    "tok:5",    LMKeyStyleDigit  },
    { "6",    "6",    "tok:6",    "tok:6",    LMKeyStyleDigit  },
    { "−",    "−",    "tok:-",    "tok:-",    LMKeyStyleOp     },
    // Row 3
    { "(",    "(",    "tok:(",    "tok:(",    LMKeyStyleFunc   },
    { ")",    ")",    "tok:)",    "tok:)",    LMKeyStyleFunc   },
    { "π",    "τ",    "tok:π",    "tok:tau",  LMKeyStyleFunc   },
    { "e",    "e",    "tok:e",    "tok:e",    LMKeyStyleFunc   },
    { "1",    "1",    "tok:1",    "tok:1",    LMKeyStyleDigit  },
    { "2",    "2",    "tok:2",    "tok:2",    LMKeyStyleDigit  },
    { "3",    "3",    "tok:3",    "tok:3",    LMKeyStyleDigit  },
    { "+",    "+",    "tok:+",    "tok:+",    LMKeyStyleOp     },
    // Row 4
    { "nPr",  "sinh", "fn:nPr",   "fn:sinh",  LMKeyStyleFunc   },
    { "nCr",  "cosh", "fn:nCr",   "fn:cosh",  LMKeyStyleFunc   },
    { "EE",   "tanh", "tok:e",    "fn:tanh",  LMKeyStyleFunc   },
    { "Ans",  "Rand", "tok:ans",  "fn:rand",  LMKeyStyleFunc   },
    { "±",    "±",    "sign",     "sign",     LMKeyStyleDigit  },
    { "0",    "0",    "tok:0",    "tok:0",    LMKeyStyleDigit  },
    { ".",    ".",    "tok:.",    "tok:.",    LMKeyStyleDigit  },
    { "=",    "=",    "eval",     "eval",     LMKeyStyleEquals }
};

// 4 columns x 5 rows in Standard mode
static const LMKeySpec kStdKeys[20] = {
    { "AC", "AC", "clear", "clear", LMKeyStyleDanger },
    { "⌫",  "⌫",  "bksp",  "bksp",  LMKeyStyleFunc   },
    { "%",  "%",  "tok:%", "tok:%", LMKeyStyleOp     },
    { "÷",  "÷",  "tok:÷", "tok:÷", LMKeyStyleOp     },
    { "7",  "7",  "tok:7", "tok:7", LMKeyStyleDigit  },
    { "8",  "8",  "tok:8", "tok:8", LMKeyStyleDigit  },
    { "9",  "9",  "tok:9", "tok:9", LMKeyStyleDigit  },
    { "×",  "×",  "tok:×", "tok:×", LMKeyStyleOp     },
    { "4",  "4",  "tok:4", "tok:4", LMKeyStyleDigit  },
    { "5",  "5",  "tok:5", "tok:5", LMKeyStyleDigit  },
    { "6",  "6",  "tok:6", "tok:6", LMKeyStyleDigit  },
    { "−",  "−",  "tok:-", "tok:-", LMKeyStyleOp     },
    { "1",  "1",  "tok:1", "tok:1", LMKeyStyleDigit  },
    { "2",  "2",  "tok:2", "tok:2", LMKeyStyleDigit  },
    { "3",  "3",  "tok:3", "tok:3", LMKeyStyleDigit  },
    { "+",  "+",  "tok:+", "tok:+", LMKeyStyleOp     },
    { "±",  "±",  "sign",  "sign",  LMKeyStyleDigit  },
    { "0",  "0",  "tok:0", "tok:0", LMKeyStyleDigit  },
    { ".",  ".",  "tok:.", "tok:.", LMKeyStyleDigit  },
    { "=",  "=",  "eval",  "eval",  LMKeyStyleEquals }
};

enum {
    LMCtrlNone = -1,
    LMCtrlModeSci = 0,
    LMCtrlModeStd,
    LMCtrlAngleDeg,
    LMCtrlAngleRad,
    LMCtrlAngleGrad,
    LMCtrlHistoryToggle,
    LMCtrlCopy,
    LMCtrlPaste,
    LMCtrlMC,
    LMCtrlMR,
    LMCtrlMPlus,
    LMCtrlMMinus,
    LMCtrlClearHistory,
    LMCtrlCount
};

static void drawStrokeRect(NSRect r, int hex, CGFloat radius, CGFloat width) {
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5)
                                                         xRadius:radius
                                                         yRadius:radius];
    [path setLineWidth:width];
    [LMColor(hex) setStroke];
    [path stroke];
}

static void drawCenteredTextColor(NSString *text, NSRect r, CGFloat size, BOOL bold, NSColor *color) {
    if (![text length]) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, bold), NSFontAttributeName,
        color, NSForegroundColorAttributeName,
        nil];
    NSSize sz = [text sizeWithAttributes:attrs];
    CGFloat x = NSMidX(r) - sz.width * 0.5;
    CGFloat y = NSMidY(r) - sz.height * 0.5;
    [text drawAtPoint:NSMakePoint(floor(x), floor(y)) withAttributes:attrs];
}

static void drawCenteredText(NSString *text, NSRect r, CGFloat size, BOOL bold, int hex) {
    drawCenteredTextColor(text, r, size, bold, LMColor(hex));
}

static void drawRightText(NSString *text, NSRect r, CGFloat size, BOOL bold, int hex) {
    if (![text length]) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, bold), NSFontAttributeName,
        LMColor(hex), NSForegroundColorAttributeName,
        nil];
    NSString *fit = LMFit(text, NSWidth(r), attrs);
    NSSize sz = [fit sizeWithAttributes:attrs];
    CGFloat x = NSMaxX(r) - sz.width;
    CGFloat y = NSMidY(r) - sz.height * 0.5;
    [fit drawAtPoint:NSMakePoint(floor(x), floor(y)) withAttributes:attrs];
}

// ============================================================================
// LMCalcSurfaceView
// ============================================================================

@implementation LMCalcSurfaceView

- (id)initWithFrame:(NSRect)frame controller:(LMCalcController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    hoveredKey = -1;
    pressedKey = -1;
    hoveredHistory = -1;
    hoveredControl = LMCtrlNone;
    historyScroll = 0.0;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (void)resetScroll {
    historyScroll = 0.0;
}

- (CGFloat)headerHeight {
    return LMHeaderClass() ? kHeaderDesktopH : kHeaderStandH;
}

- (CGFloat)sidebarW {
    return [controller showHistory] ? kSidebarWidth : 0.0;
}

- (NSRect)controlRect:(NSInteger)ctrl {
    NSRect b = [self bounds];
    CGFloat hh = [self headerHeight];
    CGFloat sw = [self sidebarW];
    CGFloat mainX = sw;
    CGFloat mainW = NSWidth(b) - mainX;
    CGFloat hy = floor((hh - 28.0) * 0.5);

    // Keep header controls clear of LumenHeader title/menu (x <= 236 when sidebar visible or 224 when hidden)
    CGFloat leftAnchor = MAX(mainX + 16.0, LMHeaderClass() ? 248.0 : 16.0);

    switch (ctrl) {
        case LMCtrlModeSci:
            return NSMakeRect(leftAnchor + 3.0, hy + 2.0, 78.0, 24.0);
        case LMCtrlModeStd:
            return NSMakeRect(leftAnchor + 83.0, hy + 2.0, 74.0, 24.0);
        case LMCtrlHistoryToggle:
            return NSMakeRect(NSWidth(b) - 44.0, hy, 28.0, 28.0);
        case LMCtrlAngleGrad:
            return NSMakeRect(NSWidth(b) - 102.0, hy + 2.0, 46.0, 24.0);
        case LMCtrlAngleRad:
            return NSMakeRect(NSWidth(b) - 144.0, hy + 2.0, 40.0, 24.0);
        case LMCtrlAngleDeg:
            return NSMakeRect(NSWidth(b) - 186.0, hy + 2.0, 40.0, 24.0);
        case LMCtrlClearHistory:
            if (![controller showHistory]) return NSZeroRect;
            return NSMakeRect(sw - 62.0, hh + 12.0, 48.0, 22.0);
        default:
            break;
    }

    // Memory & clipboard strip sits right below display card
    CGFloat displayY = hh + 14.0;
    CGFloat displayH = 114.0;
    CGFloat stripY = displayY + displayH + 10.0;
    CGFloat padX = mainX + 16.0;
    CGFloat availW = mainW - 32.0;
    CGFloat memW = 48.0;
    CGFloat gap = 6.0;

    switch (ctrl) {
        case LMCtrlMC:     return NSMakeRect(padX, stripY, memW, 28.0);
        case LMCtrlMR:     return NSMakeRect(padX + (memW + gap) * 1, stripY, memW, 28.0);
        case LMCtrlMPlus:  return NSMakeRect(padX + (memW + gap) * 2, stripY, memW, 28.0);
        case LMCtrlMMinus: return NSMakeRect(padX + (memW + gap) * 3, stripY, memW, 28.0);
        case LMCtrlCopy:   return NSMakeRect(padX + availW - 122.0, stripY, 58.0, 28.0);
        case LMCtrlPaste:  return NSMakeRect(padX + availW - 58.0, stripY, 58.0, 28.0);
        default:
            return NSZeroRect;
    }
}

- (NSRect)keypadRect {
    NSRect b = [self bounds];
    CGFloat hh = [self headerHeight];
    CGFloat sw = [self sidebarW];
    CGFloat top = hh + 14.0 + 114.0 + 10.0 + 28.0 + 10.0;
    return NSMakeRect(sw + 16.0, top, NSWidth(b) - sw - 32.0, MAX(120.0, NSHeight(b) - top - 16.0));
}

- (NSInteger)keyCount {
    return ([controller mode] == LMCalcModeScientific) ? 40 : 20;
}

- (NSInteger)keyCols {
    return ([controller mode] == LMCalcModeScientific) ? 8 : 4;
}

- (const LMKeySpec *)keySpecs {
    return ([controller mode] == LMCalcModeScientific) ? kSciKeys : kStdKeys;
}

- (NSRect)rectForKeyAtIndex:(NSInteger)idx {
    NSRect kp = [self keypadRect];
    NSInteger cols = [self keyCols];
    NSInteger rows = 5;
    CGFloat gap = 8.0;
    CGFloat extraGap = (cols == 8) ? 8.0 : 0.0; // visual gutter between scientific & numeric blocks
    CGFloat cellW = (NSWidth(kp) - gap * (cols - 1) - extraGap) / (CGFloat)cols;
    CGFloat cellH = (NSHeight(kp) - gap * (rows - 1)) / (CGFloat)rows;
    NSInteger r = idx / cols;
    NSInteger c = idx % cols;
    CGFloat x = NSMinX(kp) + c * (cellW + gap) + ((cols == 8 && c >= 4) ? extraGap : 0.0);
    CGFloat y = NSMinY(kp) + r * (cellH + gap);
    return NSMakeRect(floor(x), floor(y), floor(cellW), floor(cellH));
}

- (NSRect)historyListRect {
    if (![controller showHistory]) return NSZeroRect;
    NSRect b = [self bounds];
    CGFloat top = [self headerHeight] + 44.0;
    if ([[controller engine] hasMemory]) top += 44.0;
    return NSMakeRect(10.0, top, kSidebarWidth - 20.0, MAX(40.0, NSHeight(b) - top - 12.0));
}

- (BOOL)ownsHeaderPoint:(NSPoint)point {
    for (NSInteger c = LMCtrlModeSci; c <= LMCtrlHistoryToggle; c++) {
        if (NSPointInRect(point, [self controlRect:c])) return YES;
    }
    return NO;
}

- (NSInteger)hitControlAt:(NSPoint)p {
    for (NSInteger c = 0; c < LMCtrlCount; c++) {
        NSRect r = [self controlRect:c];
        if (!NSIsEmptyRect(r) && NSPointInRect(p, r)) return c;
    }
    return LMCtrlNone;
}

- (NSInteger)hitKeyAt:(NSPoint)p {
    NSInteger n = [self keyCount];
    for (NSInteger i = 0; i < n; i++) {
        if (NSPointInRect(p, [self rectForKeyAtIndex:i])) return i;
    }
    return -1;
}

- (NSInteger)hitHistoryAt:(NSPoint)p {
    NSRect hr = [self historyListRect];
    if (NSIsEmptyRect(hr) || !NSPointInRect(p, hr)) return -1;
    NSArray *items = [[controller engine] history];
    CGFloat cardH = 56.0;
    CGFloat gap = 8.0;
    CGFloat relY = p.y - NSMinY(hr) + historyScroll;
    if (relY < 0) return -1;
    NSInteger idx = (NSInteger)(relY / (cardH + gap));
    CGFloat inCard = fmod(relY, cardH + gap);
    if (inCard <= cardH && idx >= 0 && (NSUInteger)idx < [items count]) {
        return idx;
    }
    return -1;
}

- (void)drawPillButton:(NSRect)r label:(NSString *)label active:(BOOL)active hovered:(BOOL)hovered accent:(BOOL)accent {
    int fill = active ? (accent ? 0x4263eb : 0xffffff) : (hovered ? 0xe7ecf7 : 0xf1f4fa);
    int text = active ? (accent ? 0xffffff : 0x1e293b) : 0x475569;
    LMFill(r, fill, 7.0);
    if (active && !accent) {
        drawStrokeRect(r, 0xd4dce9, 7.0, 1.0);
    } else if (!active) {
        drawStrokeRect(r, hovered ? 0xcad4e4 : 0xe2e7f0, 7.0, 1.0);
    }
    drawCenteredText(label, r, 11.5, active || accent, text);
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = [self bounds];
    CGFloat hh = [self headerHeight];
    CGFloat sw = [self sidebarW];
    LMCalcEngine *eng = [controller engine];

    // Main canvas background
    LMFill(b, 0xf6f8fc, 0);

    // Left History Sidebar
    if ([controller showHistory]) {
        LMFill(NSMakeRect(0, 0, sw, NSHeight(b)), 0xf2f5fb, 0);
        LMLine(sw - 0.5, 0, sw - 0.5, NSHeight(b), 0xdfe5f0, 1.0);

        if (!LMHeaderClass()) {
            LMLabel(@"Calculator", 16.0, 14.0, sw - 32.0, 15.0, YES, 0x202b43);
        }

        CGFloat y = hh + 12.0;
        LMLabel(@"HISTORY", 16.0, y + 4.0, 120.0, 10.5, YES, 0x7b889c);

        if ([[eng history] count] > 0) {
            NSRect clr = [self controlRect:LMCtrlClearHistory];
            [self drawPillButton:clr label:@"Clear" active:NO hovered:(hoveredControl == LMCtrlClearHistory) accent:NO];
        }

        if ([eng hasMemory]) {
            NSRect mCard = NSMakeRect(12.0, hh + 42.0, sw - 24.0, 34.0);
            LMFill(mCard, 0xe8eeff, 8.0);
            drawStrokeRect(mCard, 0xc7d6fd, 8.0, 1.0);
            LMLabel(@"M", NSMinX(mCard) + 10.0, NSMinY(mCard) + 9.0, 20.0, 11.5, YES,
                    LMIsDark() ? 0xffffff : 0x3451c7);
            drawRightText([LMCalcEngine formatNumber:[eng memoryValue]],
                          NSMakeRect(NSMinX(mCard) + 28.0, NSMinY(mCard), NSWidth(mCard) - 38.0, NSHeight(mCard)),
                          12.5, YES, 0x1e293b);
        }

        NSRect hr = [self historyListRect];
        NSArray *items = [eng history];
        if ([items count] == 0) {
            LMLabel(@"No calculations yet", NSMinX(hr) + 6.0, NSMinY(hr) + 12.0, NSWidth(hr) - 12.0, 12.5, YES, 0x64748b);
            LMLabel(@"Type an expression or click keys to build your tape.", NSMinX(hr) + 6.0, NSMinY(hr) + 32.0, NSWidth(hr) - 12.0, 11.5, NO, 0x8b97ab);
        } else {
            [NSGraphicsContext saveGraphicsState];
            NSRectClip(hr);
            CGFloat cardH = 56.0;
            CGFloat gap = 8.0;
            for (NSUInteger i = 0; i < [items count]; i++) {
                CGFloat cy = NSMinY(hr) + i * (cardH + gap) - historyScroll;
                if (cy + cardH < NSMinY(hr)) continue;
                if (cy > NSMaxY(hr)) break;
                NSRect card = NSMakeRect(NSMinX(hr) + 2.0, cy, NSWidth(hr) - 4.0, cardH);
                BOOL hov = (hoveredHistory == (NSInteger)i);
                LMFill(card, hov ? 0xffffff : 0xfafbfe, 9.0);
                drawStrokeRect(card, hov ? 0xb5c5f6 : 0xe2e7f0, 9.0, 1.0);
                LMCalcHistoryItem *item = [items objectAtIndex:i];
                drawRightText([item expression],
                              NSMakeRect(NSMinX(card) + 10.0, NSMinY(card) + 7.0, NSWidth(card) - 20.0, 18.0),
                              11.5, NO, 0x64748b);
                drawRightText([NSString stringWithFormat:@"= %@", [item formattedResult]],
                              NSMakeRect(NSMinX(card) + 10.0, NSMinY(card) + 26.0, NSWidth(card) - 20.0, 24.0),
                              15.0, YES, 0x1e293b);
            }
            [NSGraphicsContext restoreGraphicsState];
        }
    }

    // Main Top Header Bar
    LMFill(NSMakeRect(sw, 0, NSWidth(b) - sw, hh), 0xffffff, 0);
    LMLine(sw, hh - 0.5, NSWidth(b), hh - 0.5, 0xe2e7f0, 1.0);

    // Mode Segmented Track
    NSRect sciR = [self controlRect:LMCtrlModeSci];
    NSRect stdR = [self controlRect:LMCtrlModeStd];
    NSRect modeTrack = NSMakeRect(NSMinX(sciR) - 3.0, NSMinY(sciR) - 2.0,
                                  NSMaxX(stdR) - NSMinX(sciR) + 6.0, NSHeight(sciR) + 4.0);
    LMFill(modeTrack, 0xedf1f8, 9.0);
    [self drawPillButton:sciR label:@"Scientific" active:([controller mode] == LMCalcModeScientific)
                 hovered:(hoveredControl == LMCtrlModeSci) accent:NO];
    [self drawPillButton:stdR label:@"Standard" active:([controller mode] == LMCalcModeStandard)
                 hovered:(hoveredControl == LMCtrlModeStd) accent:NO];

    // Angle Unit Track (DEG / RAD / GRAD)
    NSRect degR = [self controlRect:LMCtrlAngleDeg];
    NSRect radR = [self controlRect:LMCtrlAngleRad];
    NSRect grdR = [self controlRect:LMCtrlAngleGrad];
    NSRect angTrack = NSMakeRect(NSMinX(degR) - 3.0, NSMinY(degR) - 2.0,
                                 NSMaxX(grdR) - NSMinX(degR) + 6.0, NSHeight(degR) + 4.0);
    LMFill(angTrack, 0xedf1f8, 9.0);
    AngleType curAng = [eng angleType];
    [self drawPillButton:degR label:@"DEG" active:(curAng == DEGREE)
                 hovered:(hoveredControl == LMCtrlAngleDeg) accent:YES];
    [self drawPillButton:radR label:@"RAD" active:(curAng == RADIAN)
                 hovered:(hoveredControl == LMCtrlAngleRad) accent:YES];
    [self drawPillButton:grdR label:@"GRAD" active:(curAng == GRADIENT)
                 hovered:(hoveredControl == LMCtrlAngleGrad) accent:YES];

    // History Toggle Button (crisp vector sidebar icon — avoids missing Unicode glyphs)
    NSRect histBtn = [self controlRect:LMCtrlHistoryToggle];
    [self drawPillButton:histBtn label:@""
                  active:[controller showHistory]
                 hovered:(hoveredControl == LMCtrlHistoryToggle)
                  accent:NO];
    {
        NSRect icon = NSMakeRect(floor(NSMidX(histBtn) - 7.0), floor(NSMidY(histBtn) - 5.5), 14.0, 11.0);
        int strokeHex = [controller showHistory] ? 0x3451c7 : 0x52627e;
        if ([controller showHistory]) {
            LMFill(NSMakeRect(NSMinX(icon) + 1.0, NSMinY(icon) + 1.0, 4.5, NSHeight(icon) - 2.0), 0xdbe4ff, 1.0);
        }
        drawStrokeRect(icon, strokeHex, 2.5, 1.2);
        LMLine(NSMinX(icon) + 5.5, NSMinY(icon) + 1.0, NSMinX(icon) + 5.5, NSMaxY(icon) - 1.0, strokeHex, 1.2);
    }

    // Display Card
    NSRect disp = NSMakeRect(sw + 16.0, hh + 14.0, NSWidth(b) - sw - 32.0, 114.0);
    LMFill(disp, 0xffffff, 14.0);
    drawStrokeRect(disp, [controller errorText] ? 0xfca5a5 : 0xdbe2ee, 14.0, 1.0);

    // Top metadata line in Display Card
    NSString *ctxLeft = [NSString stringWithFormat:@"%@ · %@",
        [eng angleLabel],
        ([controller mode] == LMCalcModeScientific) ? @"Scientific" : @"Standard"];
    LMLabel(ctxLeft, NSMinX(disp) + 16.0, NSMinY(disp) + 10.0, 180.0, 11.0, YES, 0x8b97ab);

    NSString *lastExpr = [controller lastExpressionLabel];
    if ([lastExpr length]) {
        drawRightText(lastExpr,
                      NSMakeRect(NSMinX(disp) + 180.0, NSMinY(disp) + 8.0, NSWidth(disp) - 196.0, 20.0),
                      13.0, NO, 0x64748b);
    }

    // Main expression / value display with dynamic sizing so long input never clips
    NSString *exprText = [controller expression];
    if (![exprText length]) exprText = @"0";
    CGFloat fontSize = 34.0;
    CGFloat maxTextW = NSWidth(disp) - 36.0;
    while (fontSize > 18.0) {
        NSDictionary *a = [NSDictionary dictionaryWithObject:LMFont(fontSize, YES) forKey:NSFontAttributeName];
        if ([exprText sizeWithAttributes:a].width <= maxTextW) break;
        fontSize -= 2.0;
    }
    drawRightText(exprText,
                  NSMakeRect(NSMinX(disp) + 18.0, NSMinY(disp) + 34.0, maxTextW, 46.0),
                  fontSize, YES, 0x1e293b);

    // Bottom status / live preview / error row inside Display Card
    NSString *err = [controller errorText];
    NSString *toast = [controller statusToast];
    NSString *preview = [controller livePreview];
    if ([err length]) {
        NSRect errPill = NSMakeRect(NSMinX(disp) + 16.0, NSMaxY(disp) - 30.0, NSWidth(disp) - 32.0, 22.0);
        LMFill(errPill, 0xfef2f2, 6.0);
        LMLabel(err, NSMinX(errPill) + 10.0, NSMinY(errPill) + 3.0, NSWidth(errPill) - 20.0, 11.5, YES, 0xdc2626);
    } else {
        if ([toast length]) {
            NSRect pill = NSMakeRect(NSMinX(disp) + 16.0, NSMaxY(disp) - 28.0, 160.0, 20.0);
            LMFill(pill, 0xe8eeff, 6.0);
            LMLabel(toast, NSMinX(pill) + 10.0, NSMinY(pill) + 2.0, NSWidth(pill) - 20.0, 11.0, YES,
                    LMIsDark() ? 0xffffff : 0x3451c7);
        }
        if ([preview length]) {
            drawRightText([NSString stringWithFormat:@"= %@", preview],
                          NSMakeRect(NSMinX(disp) + 188.0, NSMaxY(disp) - 30.0, NSWidth(disp) - 206.0, 22.0),
                          14.0, YES, 0x4263eb);
        }
    }

    // Memory & Clipboard Strip
    [self drawPillButton:[self controlRect:LMCtrlMC] label:@"MC" active:NO
                 hovered:(hoveredControl == LMCtrlMC) accent:NO];
    [self drawPillButton:[self controlRect:LMCtrlMR] label:@"MR" active:[eng hasMemory]
                 hovered:(hoveredControl == LMCtrlMR) accent:NO];
    [self drawPillButton:[self controlRect:LMCtrlMPlus] label:@"M+" active:NO
                 hovered:(hoveredControl == LMCtrlMPlus) accent:NO];
    [self drawPillButton:[self controlRect:LMCtrlMMinus] label:@"M−" active:NO
                 hovered:(hoveredControl == LMCtrlMMinus) accent:NO];
    [self drawPillButton:[self controlRect:LMCtrlCopy] label:@"Copy" active:NO
                 hovered:(hoveredControl == LMCtrlCopy) accent:NO];
    [self drawPillButton:[self controlRect:LMCtrlPaste] label:@"Paste" active:NO
                 hovered:(hoveredControl == LMCtrlPaste) accent:NO];

    // Keypad Grid
    NSInteger nKeys = [self keyCount];
    const LMKeySpec *specs = [self keySpecs];
    BOOL sec = [controller secondActive];
    BOOL dark = LMIsDark();
    LMPalette pal = LMPaletteCurrent();
    // High-contrast crisp light-accent symbol color (>= 6.5:1) on dark-mode operator keys
    NSColor *darkOpFg = LMRawColor(LMMixHex(0xffffff, pal.accentText, 0.45));

    for (NSInteger i = 0; i < nKeys; i++) {
        NSRect r = [self rectForKeyAtIndex:i];
        const LMKeySpec *k = &specs[i];
        BOOL hov = (hoveredKey == i);
        BOOL down = (pressedKey == i);
        const char *lbl = sec ? k->altLabel : k->label;
        NSString *title = [NSString stringWithUTF8String:lbl];

        int bg = 0xffffff;
        int border = 0xdce2ee;
        int fg = 0x1e293b;
        NSColor *fgColor = nil;
        BOOL bold = NO;
        CGFloat fsz = (k->style == LMKeyStyleDigit || k->style == LMKeyStyleOp || k->style == LMKeyStyleEquals) ? 16.0 : 13.0;

        switch (k->style) {
            case LMKeyStyleDigit:
                bg = down ? 0xe5ebf7 : (hov ? 0xf8faff : 0xffffff);
                border = down ? 0xb5c5f6 : 0xdce2ee;
                fg = 0x1e293b;
                bold = YES;
                break;
            case LMKeyStyleOp:
                bg = down ? 0xcfdbfb : (hov ? 0xdde7ff : 0xe9efff);
                border = 0xcfdbfb;
                fg = 0x304cc6;
                if (dark) fgColor = darkOpFg;
                bold = YES;
                fsz = 17.0;
                break;
            case LMKeyStyleEquals:
                bg = down ? 0x2f48bd : (hov ? 0x3654d9 : 0x4263eb);
                border = 0;
                fg = 0xffffff;
                bold = YES;
                fsz = 19.0;
                break;
            case LMKeyStyleFunc:
                bg = down ? 0xdbe3f2 : (hov ? 0xe6ecf8 : 0xeef2f9);
                border = 0xdfe5f0;
                fg = 0x334155;
                bold = NO;
                break;
            case LMKeyStyleDanger:
                bg = down ? 0xfecaca : (hov ? 0xfee2e2 : 0xfff1f2);
                border = 0xfecdd3;
                fg = 0xc81e1e;
                bold = YES;
                fsz = 14.0;
                break;
            case LMKeyStyleToggle:
                bg = sec ? 0x4263eb : (down ? 0xdbe3f2 : (hov ? 0xe6ecf8 : 0xeef2f9));
                border = sec ? 0 : 0xdfe5f0;
                fg = sec ? 0xffffff : 0x334155;
                bold = YES;
                break;
        }

        LMFill(r, bg, 10.0);
        if (border) drawStrokeRect(r, border, 10.0, 1.0);
        drawCenteredTextColor(title, r, fsz, bold, fgColor ?: LMColor(fg));
    }
}

- (void)executeKeySpec:(const LMKeySpec *)k {
    const char *act = [controller secondActive] ? k->altAction : k->action;
    NSString *s = [NSString stringWithUTF8String:act];
    if ([s isEqualToString:@"2nd"]) {
        [controller toggleSecond];
    } else if ([s isEqualToString:@"clear"]) {
        [controller clearAll:self];
    } else if ([s isEqualToString:@"bksp"]) {
        [controller backspace:self];
    } else if ([s isEqualToString:@"sign"]) {
        [controller toggleSign];
    } else if ([s isEqualToString:@"eval"]) {
        [controller evaluate:self];
    } else if ([s hasPrefix:@"fn:"]) {
        [controller insertFunction:[s substringFromIndex:3]];
    } else if ([s hasPrefix:@"tok:"]) {
        [controller insertToken:[s substringFromIndex:4]];
    }
}

- (void)executeControl:(NSInteger)ctrl {
    switch (ctrl) {
        case LMCtrlModeSci:       [controller setMode:LMCalcModeScientific]; break;
        case LMCtrlModeStd:       [controller setMode:LMCalcModeStandard]; break;
        case LMCtrlAngleDeg:      [controller setAngleDegrees:self]; break;
        case LMCtrlAngleRad:      [controller setAngleRadians:self]; break;
        case LMCtrlAngleGrad:     [controller setAngleGradians:self]; break;
        case LMCtrlHistoryToggle: [controller toggleHistory:self]; break;
        case LMCtrlCopy:          [controller copyResult:self]; break;
        case LMCtrlPaste:         [controller pasteExpression:self]; break;
        case LMCtrlMC:            [controller memoryClear:self]; break;
        case LMCtrlMR:            [controller memoryRecall:self]; break;
        case LMCtrlMPlus:         [controller memoryAdd:self]; break;
        case LMCtrlMMinus:        [controller memorySubtract:self]; break;
        case LMCtrlClearHistory:  [controller clearHistory:self]; break;
        default: break;
    }
}

- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];

    NSInteger ctrl = [self hitControlAt:p];
    if (ctrl != LMCtrlNone) {
        [self executeControl:ctrl];
        [self setNeedsDisplay:YES];
        return;
    }

    NSInteger h = [self hitHistoryAt:p];
    if (h >= 0) {
        [controller recallHistoryAtIndex:(NSUInteger)h loadExpression:([event clickCount] >= 2)];
        [self setNeedsDisplay:YES];
        return;
    }

    pressedKey = [self hitKeyAt:p];
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger k = [self hitKeyAt:p];
    if (pressedKey >= 0 && pressedKey == k) {
        [self executeKeySpec:&[self keySpecs][k]];
    }
    pressedKey = -1;
    [self setNeedsDisplay:YES];
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger k = [self hitKeyAt:p];
    NSInteger h = [self hitHistoryAt:p];
    NSInteger c = [self hitControlAt:p];
    if (k != hoveredKey || h != hoveredHistory || c != hoveredControl) {
        hoveredKey = k;
        hoveredHistory = h;
        hoveredControl = c;
        [self setNeedsDisplay:YES];
    }
}

- (void)scrollWheel:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect hr = [self historyListRect];
    if (NSPointInRect(p, hr)) {
        CGFloat contentH = (CGFloat)[[[controller engine] history] count] * 64.0;
        CGFloat maxScroll = MAX(0.0, contentH - NSHeight(hr));
        historyScroll -= [event deltaY] * 24.0;
        if (historyScroll < 0.0) historyScroll = 0.0;
        if (historyScroll > maxScroll) historyScroll = maxScroll;
        [self setNeedsDisplay:YES];
    }
}

- (void)keyDown:(NSEvent *)event {
    if (![controller handleKeyEvent:event]) {
        [super keyDown:event];
    }
}

@end

// ============================================================================
// LMCalcController
// ============================================================================

@implementation LMCalcController

- (id)init {
    self = [super init];
    if (!self) return nil;
    engine = [[LMCalcEngine alloc] init];
    mode = LMCalcModeScientific;
    showHistory = YES;
    secondActive = NO;
    expression = [[NSMutableString alloc] init];
    lastExpressionLabel = nil;
    errorText = nil;
    statusToast = nil;
    justEvaluated = NO;
    historyCursor = -1;
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [toastTimer invalidate];
    [toastTimer release];
    [window release];
    [surface release];
    [engine release];
    [expression release];
    [lastExpressionLabel release];
    [errorText release];
    [statusToast release];
    [super dealloc];
}

- (void)appearanceChanged:(NSNotification *)note {
    [surface setNeedsDisplay:YES];
    [window setViewsNeedDisplay:YES];
}

- (void)showWindow {
    NSRect frame = NSMakeRect(120, 120, 820, 576);
    NSUInteger mask = NSTitledWindowMask | NSClosableWindowMask |
                      NSMiniaturizableWindowMask | NSResizableWindowMask;
    window = [[NSWindow alloc] initWithContentRect:frame
                                         styleMask:mask
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
    [window setTitle:@"Calculator"];
    [window setMinSize:NSMakeSize(640, 500)];
    [window setAcceptsMouseMovedEvents:YES];

    surface = [[LMCalcSurfaceView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)
                                            controller:self];
    [surface setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:surface];

    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:@"Calculator" menuX:216.0];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appearanceChanged:)
                                                 name:LMAppearanceDidChangeNotification
                                               object:nil];

    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:surface];
    NSLog(@"LumenCalculator ready (%@, %@)",
          [engine angleLabel],
          mode == LMCalcModeScientific ? @"Scientific" : @"Standard");
}

- (NSWindow *)window { return window; }
- (LMCalcEngine *)engine { return engine; }
- (LMCalcMode)mode { return mode; }
- (BOOL)showHistory { return showHistory; }
- (BOOL)secondActive { return secondActive; }
- (NSString *)expression { return expression; }
- (NSString *)lastExpressionLabel { return lastExpressionLabel; }
- (NSString *)errorText { return errorText; }
- (NSString *)statusToast { return statusToast; }

- (NSString *)livePreview {
    if (justEvaluated || [errorText length]) return nil;
    return [engine previewForExpression:expression];
}

- (void)setError:(NSString *)err {
    if (errorText != err) {
        [errorText release];
        errorText = [err copy];
    }
}

- (void)setLastExpression:(NSString *)lbl {
    if (lastExpressionLabel != lbl) {
        [lastExpressionLabel release];
        lastExpressionLabel = [lbl copy];
    }
}

- (void)flashToast:(NSString *)msg {
    [toastTimer invalidate];
    [toastTimer release];
    toastTimer = nil;
    [statusToast release];
    statusToast = [msg copy];
    toastTimer = [[NSTimer scheduledTimerWithTimeInterval:1.6
                                                   target:self
                                                 selector:@selector(clearToast:)
                                                 userInfo:nil
                                                  repeats:NO] retain];
    [surface setNeedsDisplay:YES];
}

- (void)clearToast:(NSTimer *)t {
    [toastTimer release];
    toastTimer = nil;
    [statusToast release];
    statusToast = nil;
    [surface setNeedsDisplay:YES];
}

- (void)setMode:(LMCalcMode)newMode {
    mode = newMode;
    secondActive = NO;
    NSLog(@"LumenCalculator mode: %@", mode == LMCalcModeScientific ? @"Scientific" : @"Standard");
    [surface setNeedsDisplay:YES];
}

- (void)switchToStandard:(id)sender { [self setMode:LMCalcModeStandard]; }
- (void)switchToScientific:(id)sender { [self setMode:LMCalcModeScientific]; }

- (void)toggleHistory:(id)sender {
    showHistory = !showHistory;
    [surface setNeedsDisplay:YES];
}

- (void)toggleSecond {
    secondActive = !secondActive;
    [surface setNeedsDisplay:YES];
}

static BOOL isBinaryOperatorPrefix(NSString *tok) {
    return [tok isEqualToString:@"+"] || [tok isEqualToString:@"-"] ||
           [tok isEqualToString:@"×"] || [tok isEqualToString:@"*"] ||
           [tok isEqualToString:@"÷"] || [tok isEqualToString:@"/"] ||
           [tok isEqualToString:@"^"] || [tok isEqualToString:@"^2"] ||
           [tok isEqualToString:@"^3"] || [tok isEqualToString:@"!"] ||
           [tok isEqualToString:@"%"] || [tok isEqualToString:@" mod "];
}

- (void)insertToken:(NSString *)token {
    if (![token length]) return;
    [self setError:nil];
    historyCursor = -1;

    if (justEvaluated) {
        if (isBinaryOperatorPrefix(token)) {
            // Continue chaining on the last answer
            justEvaluated = NO;
        } else {
            [expression setString:@""];
            justEvaluated = NO;
        }
    }

    if ([expression length] == 0 && [token isEqualToString:@"."]) {
        [expression appendString:@"0."];
    } else if ([expression length] == 0 && isBinaryOperatorPrefix(token) &&
               ![token isEqualToString:@"-"] && [engine hasAnswer]) {
        [expression appendString:[LMCalcEngine formatNumber:[engine lastAnswer]]];
        [expression appendString:token];
    } else {
        [expression appendString:token];
    }
    [surface setNeedsDisplay:YES];
}

- (void)insertFunction:(NSString *)fnName {
    if (![fnName length]) return;
    [self setError:nil];
    historyCursor = -1;

    if ([fnName isEqualToString:@"rand"]) {
        if (justEvaluated) {
            [expression setString:@""];
            justEvaluated = NO;
        }
        [expression appendString:@"rand()"];
        [surface setNeedsDisplay:YES];
        return;
    }

    // Two-arg functions: if user already typed a number, wrap it as first arg: nPr(5,
    if ([fnName isEqualToString:@"nPr"] || [fnName isEqualToString:@"nCr"] || [fnName isEqualToString:@"xroot"]) {
        if ([expression length] > 0) {
            NSString *existing = [NSString stringWithString:expression];
            [expression setString:[NSString stringWithFormat:@"%@(%@, ", fnName, existing]];
            justEvaluated = NO;
        } else {
            [expression appendFormat:@"%@(", fnName];
        }
        [surface setNeedsDisplay:YES];
        return;
    }

    // Single-arg functions: if we just evaluated a result, wrap it smoothly (e.g. sin(30))
    if (justEvaluated && [expression length] > 0) {
        NSString *existing = [NSString stringWithString:expression];
        [expression setString:[NSString stringWithFormat:@"%@(%@)", fnName, existing]];
        justEvaluated = NO;
    } else {
        [expression appendFormat:@"%@(", fnName];
    }
    [surface setNeedsDisplay:YES];
}

- (void)applyUnaryOperator:(NSString *)op {
    [self insertFunction:op];
}

- (void)toggleSign {
    [self setError:nil];
    if (![expression length]) {
        [expression appendString:@"-"];
    } else if ([expression hasPrefix:@"-"]) {
        [expression deleteCharactersInRange:NSMakeRange(0, 1)];
    } else {
        [expression insertString:@"-" atIndex:0];
    }
    justEvaluated = NO;
    [surface setNeedsDisplay:YES];
}

- (void)backspace:(id)sender {
    [self setError:nil];
    if (justEvaluated) {
        [expression setString:@""];
        justEvaluated = NO;
    } else if ([expression length] > 0) {
        NSRange seq = [expression rangeOfComposedCharacterSequenceAtIndex:[expression length] - 1];
        [expression deleteCharactersInRange:seq];
    }
    [surface setNeedsDisplay:YES];
}

- (void)clearAll:(id)sender {
    [expression setString:@""];
    [self setLastExpression:nil];
    [self setError:nil];
    justEvaluated = NO;
    historyCursor = -1;
    [[engine responder] clear];
    [surface setNeedsDisplay:YES];
}

- (void)evaluate:(id)sender {
    if (![expression length]) return;

    // Auto-close unbalanced open parens on Return for smooth UX
    NSMutableString *candidate = [NSMutableString stringWithString:expression];
    int openCount = 0;
    for (NSUInteger i = 0; i < [candidate length]; i++) {
        unichar ch = [candidate characterAtIndex:i];
        if (ch == '(') openCount++;
        else if (ch == ')') openCount--;
    }
    if (openCount > 0 && openCount <= 8) {
        for (int i = 0; i < openCount; i++) [candidate appendString:@")"];
    }

    double val = 0.0;
    NSString *fmt = nil;
    NSString *err = nil;
    if ([engine evaluateExpression:candidate result:&val formatted:&fmt error:&err recordHistory:YES]) {
        [self setLastExpression:[NSString stringWithFormat:@"%@ =", [LMCalcEngine prettyExpression:candidate]]];
        [expression setString:fmt];
        [self setError:nil];
        justEvaluated = YES;
        historyCursor = -1;
        [surface resetScroll];
        NSLog(@"LumenCalculator eval: %@ = %@", candidate, fmt);
    } else {
        [self setError:err ?: @"Invalid expression"];
        NSLog(@"LumenCalculator error: %@ (%@)", candidate, err ?: @"invalid");
    }
    [surface setNeedsDisplay:YES];
}

- (NSString *)currentNumericString {
    if ([expression length]) {
        double v = 0.0;
        NSString *fmt = nil;
        if ([engine evaluateExpression:expression result:&v formatted:&fmt error:NULL recordHistory:NO]) {
            return fmt;
        }
        return [NSString stringWithString:expression];
    }
    return [engine hasAnswer] ? [LMCalcEngine formatNumber:[engine lastAnswer]] : @"0";
}

- (void)copyResult:(id)sender {
    NSString *text = [self currentNumericString];
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:text forType:NSStringPboardType];
    NSLog(@"LumenCalculator copied: %@", text);
    [self flashToast:[NSString stringWithFormat:@"Copied %@", text]];
}

- (void)copyExpression:(id)sender {
    NSString *text = [expression length] ? [NSString stringWithString:expression]
                                         : (lastExpressionLabel ?: @"0");
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:text forType:NSStringPboardType];
    [self flashToast:@"Copied expression"];
}

- (void)pasteExpression:(id)sender {
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    NSString *raw = [pb stringForType:NSStringPboardType];
    NSString *clean = [LMCalcEngine sanitizePastedText:raw];
    if (![clean length]) {
        [self flashToast:@"Clipboard empty"];
        return;
    }
    [self setError:nil];
    if (justEvaluated) {
        [expression setString:@""];
        justEvaluated = NO;
    }
    [expression appendString:clean];
    NSLog(@"LumenCalculator pasted: %@", clean);
    [surface setNeedsDisplay:YES];
}

- (void)recallHistoryAtIndex:(NSUInteger)idx loadExpression:(BOOL)loadExpr {
    NSArray *items = [engine history];
    if (idx >= [items count]) return;
    LMCalcHistoryItem *item = [items objectAtIndex:idx];
    [self setError:nil];
    if (loadExpr) {
        [expression setString:[item expression]];
        justEvaluated = NO;
    } else {
        if (justEvaluated || ![expression length]) {
            [expression setString:[item formattedResult]];
            justEvaluated = NO;
        } else {
            [expression appendString:[item formattedResult]];
        }
    }
    [surface setNeedsDisplay:YES];
}

- (void)stepHistory:(NSInteger)delta {
    NSArray *items = [engine history];
    if (![items count]) return;
    NSInteger next = historyCursor + delta;
    if (next < 0) {
        historyCursor = -1;
        [expression setString:@""];
    } else {
        if ((NSUInteger)next >= [items count]) next = (NSInteger)[items count] - 1;
        historyCursor = next;
        LMCalcHistoryItem *item = [items objectAtIndex:(NSUInteger)historyCursor];
        [expression setString:[item expression]];
        justEvaluated = NO;
    }
    [self setError:nil];
    [surface setNeedsDisplay:YES];
}

- (void)clearHistory:(id)sender {
    [engine clearHistory];
    historyCursor = -1;
    [surface resetScroll];
    [self flashToast:@"History cleared"];
}

- (void)setAngleDegrees:(id)sender {
    [engine setAngleType:DEGREE];
    NSLog(@"LumenCalculator angle: DEG");
    [surface setNeedsDisplay:YES];
}

- (void)setAngleRadians:(id)sender {
    [engine setAngleType:RADIAN];
    NSLog(@"LumenCalculator angle: RAD");
    [surface setNeedsDisplay:YES];
}

- (void)setAngleGradians:(id)sender {
    [engine setAngleType:GRADIENT];
    NSLog(@"LumenCalculator angle: GRAD");
    [surface setNeedsDisplay:YES];
}

- (BOOL)currentValueForMemory:(double *)outVal {
    if ([expression length]) {
        return [engine evaluateExpression:expression result:outVal formatted:NULL error:NULL recordHistory:NO];
    }
    if ([engine hasAnswer]) {
        *outVal = [engine lastAnswer];
        return YES;
    }
    *outVal = 0.0;
    return YES;
}

- (void)memoryClear:(id)sender {
    [engine memoryClear];
    [self flashToast:@"Memory cleared"];
}

- (void)memoryRecall:(id)sender {
    if (![engine hasMemory]) {
        [self flashToast:@"Memory empty"];
        return;
    }
    [self insertToken:[LMCalcEngine formatNumber:[engine memoryValue]]];
}

- (void)memoryAdd:(id)sender {
    double v = 0.0;
    if ([self currentValueForMemory:&v]) {
        [engine memoryAdd:v];
        [self flashToast:[NSString stringWithFormat:@"M = %@", [LMCalcEngine formatNumber:[engine memoryValue]]]];
    }
}

- (void)memorySubtract:(id)sender {
    double v = 0.0;
    if ([self currentValueForMemory:&v]) {
        [engine memorySubtract:v];
        [self flashToast:[NSString stringWithFormat:@"M = %@", [LMCalcEngine formatNumber:[engine memoryValue]]]];
    }
}

- (void)showAbout:(id)sender {
    NSRunInformationalAlertPanel(
        @"Lumen Calculator",
        @"Scientific calculator for LumenStep, modernizing GNUstep EdenMath.\n\n"
        @"Safe expression evaluation, DEG/RAD/GRAD trigonometry, combinatorics, "
        @"memory registers, calculation history, and native Wayland clipboard.\n\n"
        @"Licensed under GPL-2.0-or-later.",
        @"OK", nil, nil);
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL act = [item action];
    if (act == @selector(switchToStandard:))
        [item setState:(mode == LMCalcModeStandard) ? NSOnState : NSOffState];
    else if (act == @selector(switchToScientific:))
        [item setState:(mode == LMCalcModeScientific) ? NSOnState : NSOffState];
    else if (act == @selector(toggleHistory:))
        [item setState:showHistory ? NSOnState : NSOffState];
    else if (act == @selector(setAngleDegrees:))
        [item setState:([engine angleType] == DEGREE) ? NSOnState : NSOffState];
    else if (act == @selector(setAngleRadians:))
        [item setState:([engine angleType] == RADIAN) ? NSOnState : NSOffState];
    else if (act == @selector(setAngleGradians:))
        [item setState:([engine angleType] == GRADIENT) ? NSOnState : NSOffState];
    return YES;
}

- (BOOL)handleKeyEvent:(NSEvent *)event {
    NSUInteger flags = [event modifierFlags];
    BOOL mod = ((flags & NSCommandKeyMask) || (flags & NSControlKeyMask));
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) return NO;
    unichar ch = [chars characterAtIndex:0];

    if (mod) {
        if (ch == 'c' || ch == 'C') {
            if (flags & NSShiftKeyMask) [self copyExpression:self];
            else [self copyResult:self];
            return YES;
        }
        if (ch == 'v' || ch == 'V') { [self pasteExpression:self]; return YES; }
        if (ch == 'n' || ch == 'N') { [self clearAll:self]; return YES; }
        if (ch == 'h' || ch == 'H') { [self toggleHistory:self]; return YES; }
        if (ch == '1') { [self setMode:LMCalcModeStandard]; return YES; }
        if (ch == '2') { [self setMode:LMCalcModeScientific]; return YES; }
        if (ch == 'q' || ch == 'Q') { [NSApp terminate:self]; return YES; }
        return NO;
    }

    if (ch == '\r' || ch == '\n' || ch == 3 || ch == '=') {
        [self evaluate:self];
        return YES;
    }
    if (ch == 127 || ch == 8 || ch == NSBackspaceCharacter || ch == NSDeleteCharacter) {
        [self backspace:self];
        return YES;
    }
    if (ch == 27 || ch == NSDeleteFunctionKey) {
        [self clearAll:self];
        return YES;
    }
    if (ch == NSUpArrowFunctionKey) {
        [self stepHistory:1];
        return YES;
    }
    if (ch == NSDownArrowFunctionKey) {
        [self stepHistory:-1];
        return YES;
    }

    NSString *typed = [event characters];
    if (![typed length]) return NO;
    unichar t = [typed characterAtIndex:0];
    if (t == '*') { [self insertToken:@"×"]; return YES; }
    if (t == '/') { [self insertToken:@"÷"]; return YES; }
    if ((t >= '0' && t <= '9') || (t >= 'a' && t <= 'z') || (t >= 'A' && t <= 'Z') ||
        t == '.' || t == '+' || t == '-' || t == '^' || t == '(' || t == ')' ||
        t == '%' || t == '!' || t == ',' || t == ' ') {
        [self insertToken:[NSString stringWithCharacters:&t length:1]];
        return YES;
    }
    return NO;
}

@end
