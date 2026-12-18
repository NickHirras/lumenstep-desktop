// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMCalcViews.h"
#include <math.h>

#import "../kit/LumenUtility.inc"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenLayout.h"
#import <objc/runtime.h>

typedef enum {
    LMKeyStyleDigit = 0,
    LMKeyStyleOp,
    LMKeyStyleEquals,
    LMKeyStyleFunc,
    LMKeyStyleClear,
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
    { "AC",   "AC",   "clear",    "clear",    LMKeyStyleClear },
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

enum {
    Standard = 40, Scientific, Degrees, Radians, Gradians, History, Swap,
    MC, MR, MPlus, MMinus, Undo, Copy, Paste, ClearTape, Back, EditRow, UseRow, ButtonCount
};

static const CGFloat ring = LMStrokeFocus + LMStrokeFocusGap;

static void paint(NSRect rect, CGFloat radius, unsigned fill, unsigned edge, CGFloat line) {
    NSRect box = NSInsetRect(rect, line / 2, line / 2);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:box xRadius:radius yRadius:radius];
    if (fill) {
        [LMRawColor(fill) setFill];
        [path fill];
    }
    if (line) {
        [LMRawColor(edge) setStroke];
        [path setLineWidth:line];
        [path stroke];
    }
}

static NSString *displayMath(NSString *source) {
    NSMutableString *text = [NSMutableString stringWithString:[LMCalcEngine prettyExpression:source]];
    for (NSString *op in [NSArray arrayWithObjects:@"+", @"×", @"÷", nil]) {
        [text replaceOccurrencesOfString:op withString:[NSString stringWithFormat:@" %@ ", op]
            options:0 range:NSMakeRange(0, [text length])];
    }
    [text replaceOccurrencesOfString:@"-" withString:@"−" options:0 range:NSMakeRange(0, [text length])];
    return text;
}

static void label(NSString *text, NSRect box, CGFloat size, BOOL bold, unsigned color, NSTextAlignment align) {
    if (![text length] || NSIsEmptyRect(box)) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, bold), NSFontAttributeName, LMRawColor(color), NSForegroundColorAttributeName, nil];
    NSSize extent = [text sizeWithAttributes:attrs];
    // Keep the editable end of long expressions in view.
    if (align == NSRightTextAlignment && extent.width > NSWidth(box)) {
        NSUInteger lo = 0, hi = [text length];
        while (lo < hi) {
            NSUInteger offset = (lo + hi) / 2;
            NSString *suffix = [@"…" stringByAppendingString:[text substringFromIndex:offset]];
            if ([suffix sizeWithAttributes:attrs].width <= NSWidth(box)) hi = offset;
            else lo = offset + 1;
        }
        text = [@"…" stringByAppendingString:[text substringFromIndex:lo]];
        extent = [text sizeWithAttributes:attrs];
    }
    CGFloat x = NSMinX(box);
    if (align == NSRightTextAlignment) x = NSMaxX(box) - extent.width;
    if (align == NSCenterTextAlignment) x = NSMidX(box) - extent.width / 2;
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(box);
    [text drawAtPoint:NSMakePoint(round(x), round(NSMidY(box) - extent.height / 2)) withAttributes:attrs];
    [NSGraphicsContext restoreGraphicsState];
}

@interface LMCalcSurfaceView : NSView <LMTransitionLayout> {
    LMCalcController *controller;
    NSButton *buttons[ButtonCount];
    NSScrollView *tape;
    NSTableView *table;
    NSArray *rows;
    NSArray *stops;
    NSRect display, sidebar, keypad;
    LMRevealView *bank, *numbers;
    NSView *modeMark;
    LMTransition *modeChange, *pageChange, *historyChange;
    CGFloat historyProgress;
    LMValueMotion resultMotion, historyMotion;
    NSString *arrivingValue;
    BOOL historyEnabled, historyPage, canSplit, compact, functions;
    BOOL visible[ButtonCount];
    NSInteger padFocus;
    NSString *preview;
}
- (id)initWithFrame:(NSRect)frame controller:(LMCalcController *)owner;
- (void)refresh;
- (void)showValue;
- (void)discardKeypad;
- (void)layoutContent;
- (void)announce:(NSString *)text;
- (BOOL)historyVisible;
- (void)toggleHistory;
- (BOOL)escape;
- (void)press:(NSButton *)sender;
- (BOOL)navigate:(NSEvent *)event;
@end

// Keep actual buttons in the responder chain. The outer inset belongs to
// keyboard focus and leaves an eight-point gap between adjacent key faces.
@interface LMCalcKey : NSButton {
    BOOL hover, held;
    LMControlMotion motion;
}
- (void)setHovered:(BOOL)over;
- (void)acknowledge;
@end

@implementation LMCalcKey
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { held = NO; [self setNeedsDisplay:YES]; return YES; }
- (NSString *)accessibilityLabel { return [self toolTip] ?: [self title]; }
- (BOOL)accessibilitySelected {
    NSInteger i = [self tag];
    return (i == 0 || (i >= Standard && i <= History)) && [self state] == NSOnState;
}
- (BOOL)accessibilityPerformPress {
    if (![self isEnabled] || [self isHiddenOrHasHiddenAncestor]) return NO;
    [self acknowledge];
    [self sendAction:[self action] to:[self target]];
    return YES;
}
- (void)acknowledge { LMControlActivate(&motion, self); }
- (void)setHovered:(BOOL)over {
    if (over == hover) return;
    hover = over;
    [self setNeedsDisplay:YES];
}
- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:[self target]];
    [super mouseDown:event];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if ([s isEqual:@" "]) {
        held = YES;
        [self setNeedsDisplay:YES];
    } else if ([s isEqual:@"\r"] || [s isEqual:@"\n"] || [s isEqual:@"\003"]) {
        if (![event isARepeat]) [self accessibilityPerformPress];
    } else {
        [[self target] keyDown:event];
    }
}
- (void)keyUp:(NSEvent *)event {
    if (held && [[event charactersIgnoringModifiers] isEqual:@" "]) {
        held = NO;
        [self setNeedsDisplay:YES];
        [self accessibilityPerformPress];
    } else [super keyUp:event];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSInteger tag = [self tag];
    BOOL key = tag < Standard;
    LMKeyStyle style = key ? kSciKeys[tag].style : LMKeyStyleFunc;
    BOOL selected = [self accessibilitySelected];
    BOOL primary = style == LMKeyStyleEquals || tag == UseRow;
    BOOL digit = style == LMKeyStyleDigit;
    BOOL op = style == LMKeyStyleOp;
    BOOL segment = tag >= Standard && tag <= Gradians;
    BOOL toolbar = !key && !segment;
    BOOL down = held || [[self cell] isHighlighted];
    unsigned raised = p.dark ? LMPaletteDarkRaised : LMPaletteLightRaised;
    unsigned bg = digit || selected ? raised : p.segmentedBg;
    unsigned fg = key || selected ? p.ink : p.mutedStrong;
    if (toolbar) bg = p.windowBg;
    unsigned accent = p.accent == LMDefaultAccentHex ?
        (p.dark ? LMPaletteDarkAccentText : LMPaletteLightAccentText) : p.accentText;
    if (op || selected) { bg = p.accentSoft; fg = LMAccentForSurfaceText(accent, bg, p.dark); }
    if (key && !digit && !op && !selected) {
        bg = LMMixHex(p.segmentedBg, p.ink, LMOpacityHover);
        if (style == LMKeyStyleClear) fg = p.dark ? LMPaletteDarkDanger : LMPaletteLightDanger;
    }
    if (primary) { bg = LMAccentForSurfaceText(p.accentFill, p.onAccent, NO); fg = p.onAccent; }
    LMControlUpdate(&motion, self, [self isEnabled], hover, down, NO);
    // Departing functions lose activation immediately but keep their ink
    // until the clipping container carries them out of view.
    if (![self isEnabled] && !key) fg = p.disabledText;
    else bg = LMMixHex(bg, primary ? 0 : p.ink, motion.wash.value);

    NSRect box = NSInsetRect([self bounds], ring, ring);
    if (segment) {
        if (tag != Standard && tag != Degrees) { box.origin.x -= ring; box.size.width += ring; }
        if (tag != Scientific && tag != Gradians) box.size.width += ring;
    }
    BOOL mode = tag == Standard || tag == Scientific;
    if (segment && !mode) {
        // The track is continuous under the selected segment.
        NSRect join = box;
        if (tag == Degrees) {
            join.origin.x = NSMidX(box);
            join.size.width = NSMaxX(box) - join.origin.x;
        } else if (tag == Gradians) join.size.width /= 2;
        [LMRawColor(p.segmentedBg) set];
        NSRectFill(join);
    }
    if (key) {
        CGFloat inset = NSHeight(box) * LMSpringCompression * motion.press.value / 2;
        box = NSInsetRect(box, inset, inset);
    }
    if (mode && motion.wash.value) {
        [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    }
    CGFloat radius = key ? LMRadiusKey : LMRadiusControl;
    if (key && (op || primary)) radius = NSHeight(box)/2;
    if (!mode && (!toolbar || primary || motion.wash.value || selected))
        paint(box, radius, bg, selected ? accent : p.border,
              key || primary || toolbar || (segment && !selected) ? 0 : LMStrokeRule);
    if ([[self window] firstResponder] == self && [[self window] isKeyWindow])
        paint([self bounds], radius + ring, 0, p.accentText, LMStrokeFocus);

    if (tag == History || (tag == Undo && NSWidth(box) <= LMSizeControl)) {
        CGFloat x = NSMidX(box), y = NSMidY(box);
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path setLineWidth:LMStrokeIcon];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        [path setLineCapStyle:NSRoundLineCapStyle];
        if (tag == History) {
            [path appendBezierPathWithArcWithCenter:NSMakePoint(x, y) radius:LMSpace2
                                        startAngle:205 endAngle:514];
            [path lineToPoint:NSMakePoint(x - 3, y + 4)];
            [path moveToPoint:NSMakePoint(x - 7, y + 4)];
            [path lineToPoint:NSMakePoint(x - 9, y)];
            [path moveToPoint:NSMakePoint(x, y - 4)];
            [path lineToPoint:NSMakePoint(x, y)];
            [path lineToPoint:NSMakePoint(x + 3, y + 2)];
        } else {
            [path moveToPoint:NSMakePoint(x - 3, y - 7)];
            [path lineToPoint:NSMakePoint(x - 8, y - 2)];
            [path lineToPoint:NSMakePoint(x - 3, y + 3)];
            [path moveToPoint:NSMakePoint(x - 8, y - 2)];
            [path lineToPoint:NSMakePoint(x + 1, y - 2)];
            [path curveToPoint:NSMakePoint(x + 7, y + 5)
                 controlPoint1:NSMakePoint(x + 6, y - 2) controlPoint2:NSMakePoint(x + 7, y + 2)];
        }
        [LMRawColor(fg) setStroke];
        [path stroke];
        return;
    }
    CGFloat size = digit || style == LMKeyStyleEquals || op ? LMTypeTitleSize :
                   key ? LMTypeBodySize : LMTypeActionSize;
    if (tag >= MC && tag <= Paste && NSWidth(box) <= LMSpace8) size = LMTypeCaptionSize;
    label([self title], box, size, digit || primary || selected || toolbar || style == LMKeyStyleClear,
          fg, NSCenterTextAlignment);
}
@end

@interface LMCalcHistory : NSTableView
@end
@implementation LMCalcHistory
- (NSString *)accessibilityLabel { return @"Calculation history"; }
- (void)keyDown:(NSEvent *)event {
    if (![(LMCalcSurfaceView *)[self target] navigate:event]) [super keyDown:event];
}
- (void)highlightSelectionInClipRect:(NSRect)rect {
    if ([self selectedRow] < 0) return;
    NSRect row = NSInsetRect([self rectOfRow:[self selectedRow]], LMSpace1, LMSpace1);
    LMPalette p = LMPaletteCurrent();
    paint(row, LMRadiusSelection, p.accentSoft, p.accentText,
          [[self window] firstResponder] == self ? LMStrokeFocus : 0);
}
@end

@interface LMCalcRow : NSTextFieldCell
@end
@implementation LMCalcRow
- (void)drawWithFrame:(NSRect)frame inView:(NSView *)owner {
    NSArray *parts = [[self stringValue] componentsSeparatedByString:@"\n"];
    LMPalette p = LMPaletteCurrent();
    NSRect line = NSInsetRect(frame, LMSpace4, 0);
    line.origin.y += LMSpace2;
    line.size.height = LMTypeLabelHeight;
    label(displayMath([parts firstObject]), line, LMTypeLabelSize, NO, p.mutedStrong, NSRightTextAlignment);
    line.origin.y += LMTypeBodyHeight;
    line.size.height = LMTypeHeadingHeight;
    label([parts lastObject], line, LMTypeHeadingSize, YES, p.ink, NSRightTextAlignment);
}
@end

@implementation LMCalcSurfaceView

- (id)initWithFrame:(NSRect)frame controller:(LMCalcController *)owner {
    if (!(self = [super initWithFrame:frame])) return nil;
    controller = owner;
    historyEnabled = YES;
    padFocus = 12; // 7
    modeMark = [[[LMSelectionMark alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:modeMark];
    numbers = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:numbers];
    bank = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:bank];
    static NSString *titles[] = {
        @"Standard", @"Scientific", @"DEG", @"RAD", @"GRAD", @"History", @"Functions",
        @"MC", @"MR", @"M+", @"M−", @"Undo", @"Copy", @"Paste", @"Clear", @"Back", @"Edit expression", @"Use result"
    };
    static NSString *help[] = {
        @"Standard (Ctrl+1)", @"Scientific (Ctrl+2)", @"Degrees", @"Radians", @"Gradians",
        @"History (Ctrl+H)", nil, @"Clear memory", @"Recall memory", @"Add to memory",
        @"Subtract from memory", nil, @"Copy result (Ctrl+C)", @"Paste (Ctrl+V)",
        @"Clear history", @"Back to calculator (Escape)", @"Edit expression (Space)", @"Use result (Return)"
    };
    for (NSInteger i = 0; i < ButtonCount; i++) {
        NSButton *button = [[[LMCalcKey alloc] initWithFrame:NSZeroRect] autorelease];
        buttons[i] = button;
        [button setBordered:NO];
        [button setTag:i];
        [button setTarget:self];
        [button setAction:@selector(press:)];
        if (i >= Standard) {
            [button setTitle:titles[i - Standard]];
            [button setToolTip:help[i - Standard]];
        }
        NSView *parent = i < Standard ? (NSView *)(i % 8 < 4 ? bank : numbers) : self;
        [parent addSubview:button];
    }
    [buttons[0] setToolTip:@"Alternate functions"];
    [buttons[4] setToolTip:@"Clear calculation (Escape)"];
    [buttons[5] setToolTip:@"Backspace"];
    [buttons[6] setToolTip:@"Percent"];
    [buttons[7] setToolTip:@"Divide"];
    [buttons[15] setToolTip:@"Multiply"];
    [buttons[23] setToolTip:@"Subtract"];
    [buttons[31] setToolTip:@"Add"];
    [buttons[36] setToolTip:@"Change sign"];
    [buttons[39] setToolTip:@"Calculate (Return)"];
    table = [[[LMCalcHistory alloc] initWithFrame:frame] autorelease];
    NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier:@"History"] autorelease];
    [column setDataCell:[[[LMCalcRow alloc] initTextCell:@""] autorelease]];
    [column setEditable:NO];
    [table addTableColumn:column];
    [table setHeaderView:nil];
    [table setDrawsGrid:NO];
    [table setCornerView:nil];
    [table setIntercellSpacing:NSZeroSize];
    [table setRowHeight:LMSpace10];
    [table setDataSource:self];
    [table setTarget:self];
    [table setAction:@selector(recall:)];
    [table setDoubleAction:@selector(editRow:)];
    tape = [[[NSScrollView alloc] initWithFrame:frame] autorelease];
    [tape setBorderType:NSNoBorder];
    [tape setHasVerticalScroller:YES];
    [tape setAutohidesScrollers:YES];
    [tape setDocumentView:table];
    [self addSubview:tape];
    return self;
}

- (void)dealloc {
    [self discardKeypad];
    [historyChange setLayoutDelegate:nil];
    [historyChange stop];
    [historyChange release];
    [table setDataSource:nil];
    [rows release];
    [stops release];
    [preview release];
    [arrivingValue release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSString *)accessibilityLabel { return @"Calculator"; }
- (void)announce:(NSString *)text {
    NSAccessibilityPostNotificationWithUserInfo(self, NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:text forKey:NSAccessibilityAnnouncementKey]);
}
- (NSString *)accessibilityValue {
    return [NSString stringWithFormat:@"%@ %@ %@", [controller expression],
        [controller errorText] ?: preview ?: @"", [controller statusToast] ?: @""];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)sender { return [rows count]; }
- (id)tableView:(NSTableView *)sender objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)i {
    LMCalcHistoryItem *item = [rows objectAtIndex:i];
    return [NSString stringWithFormat:@"%@\n%@", [item expression], [item formattedResult]];
}

- (BOOL)historyVisible { return historyPage || (canSplit && historyEnabled); }

- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)progress {
    historyProgress = progress;
    [self layoutContent];
}

- (void)toggleHistory {
    [[self window] makeFirstResponder:self];
    if (canSplit) {
        if (!historyChange) {
            historyChange = [[LMTransition alloc] initWithMotion:LMMotionReorder];
            [historyChange setExpanded:historyEnabled animated:NO];
            [historyChange setLayoutDelegate:self];
        }
        historyEnabled = !historyEnabled;
        [historyChange setExpanded:historyEnabled animated:YES];
    } else {
        historyPage = !historyPage;
        [self refresh];
    }
    if (historyPage) [[self window] makeFirstResponder:[rows count] ? (NSView *)table : buttons[Back]];
    else [[self window] makeFirstResponder:self];
}

- (BOOL)escape {
    if (historyPage) { [self toggleHistory]; return YES; }
    if ([[self window] firstResponder] != self) {
        [[self window] makeFirstResponder:self];
        return YES;
    }
    if (compact && functions && [controller mode] == LMCalcModeScientific) { functions = NO; [self refresh]; return YES; }
    return NO;
}

- (void)loadRow:(BOOL)edit {
    NSInteger index = [table selectedRow];
    if (index < 0) return;
    if (historyPage) [self toggleHistory];
    [controller recallHistoryAtIndex:index loadExpression:edit];
    [[self window] makeFirstResponder:self];
}
// A compact page closes after activation. Let a click select there so the
// user can still choose between the original expression and its result.
- (void)recall:(id)sender { if (!historyPage) [self loadRow:NO]; }
- (void)editRow:(id)sender { [self loadRow:YES]; }

- (void)place:(NSInteger)i x:(CGFloat)x y:(CGFloat)y width:(CGFloat)w height:(CGFloat)h {
    [buttons[i] setFrame:NSInsetRect(NSMakeRect(x, y, w, h), -ring, -ring)];
    visible[i] = YES;
}

- (void)resizeSubviewsWithOldSize:(NSSize)size {
    [super resizeSubviewsWithOldSize:size];
    if (NSEqualSizes(size, [self bounds].size)) return;
    // A direct resize owns the geometry, including an interrupted drawer.
    [historyChange setLayoutDelegate:nil];
    [historyChange stop];
    [historyChange release];
    historyChange = nil;
    if (tape) [self layoutContent];
}

- (void)discardKeypad {
    [modeChange stop];
    [modeChange release];
    modeChange = nil;
    [pageChange stop];
    [pageChange release];
    pageChange = nil;
}

// Compute each endpoint once. Only the shared transition touches geometry
// during playback, including while the user continues to type.
- (void)layoutKeypad:(NSRect)rect scientific:(BOOL)sci {
    CGFloat gap = LMSpace2;
    if (!modeChange || !NSEqualRects(keypad, rect)) {
        [self discardKeypad];
        modeChange = [LMTransition new];
        keypad = rect;
        NSRect mark = NSInsetRect([buttons[Standard] frame], ring, ring);
        mark.size.width += ring;
        NSRect other = mark;
        other.origin.x = NSMinX([buttons[Scientific] frame]);
        [modeChange move:modeMark from:mark to:other];
        NSRect left = rect, right = rect;
        if (!compact) {
            left.size.width = round(NSWidth(rect)/2)-gap;
            right.origin.x = NSMaxX(left)+2*gap;
            right.size.width = NSMaxX(rect)-NSMinX(right);
        }
        NSRect panel = NSInsetRect(left, -ring, -ring);
        NSRect grid = NSInsetRect(rect, -ring, -ring);
        if (compact) {
            pageChange = [LMTransition new];
            [pageChange exchange:numbers with:bank frame:grid];
        } else {
            [numbers setFrame:grid];
            [numbers setBoundsOrigin:NSZeroPoint];
            [numbers setAcceptingInput:YES];
            [numbers setHidden:NO];
            [modeChange reveal:bank frame:panel edge:NSMinXEdge];
        }
        for (NSInteger slot = 0; slot < 20; slot++) {
            NSInteger i = (slot/4)*8 + slot%4;
            NSRect function = NSInsetRect(LMGridCell(left,4,5,slot,gap), -ring, -ring);
            [buttons[i] setFrame:NSOffsetRect(function, -NSMinX(panel), -NSMinY(panel))];
            NSRect full = NSInsetRect(LMGridCell(rect,4,5,slot,gap), -ring, -ring);
            NSRect split = NSInsetRect(LMGridCell(right,4,5,slot,gap), -ring, -ring);
            full = NSOffsetRect(full, -NSMinX(grid), -NSMinY(grid));
            split = NSOffsetRect(split, -NSMinX(grid), -NSMinY(grid));
            if (compact) [buttons[i+4] setFrame:full];
            else [modeChange move:buttons[i+4] from:full to:split];
        }
        [modeChange setExpanded:sci animated:NO];
    } else {
        [modeChange setExpanded:sci animated:YES];
    }
    [pageChange setExpanded:sci && functions animated:YES];
}

- (void)showValue {
    [arrivingValue release];
    arrivingValue = [[controller expression] copy];
    LMValueChanged(&resultMotion, self);
}

- (void)refresh {
    if (!tape) return;
    LMCalcEngine *engine = [controller engine];
    if (arrivingValue && ![arrivingValue isEqual:[controller expression]]) {
        [arrivingValue release];
        arrivingValue = nil;
        resultMotion = (LMValueMotion){0};
    }
    [preview release];
    preview = [[controller livePreview] copy];
    if (![rows isEqual:[engine history]]) {
        if (rows) LMValueChanged(&historyMotion, self);
        [rows release];
        rows = [[engine history] copy];
        [table reloadData];
        if ([rows count]) [table scrollRowToVisible:0];
    }
    [self layoutContent];
}

// The drawer can reflow the keypad without advancing the engine, reloading
// history, evaluating a preview or changing the document's undo state.
- (void)layoutContent {
    LMCalcEngine *engine = [controller engine];
    NSResponder *focus = [[self window] firstResponder];
    memset(visible, 0, sizeof(visible));
    BOOL sci = [controller mode] == LMCalcModeScientific;
    BOOL alt = [controller secondActive];
    CGFloat width = NSWidth([self bounds]), height = NSHeight([self bounds]);
    CGFloat top = LMHeaderClass() ? LMSizeHeader : 0;
    if (LMHeaderClass() && ![LMHeaderClass() respondsToSelector:@selector(attachTo:title:)]) {
        // The original header is taller. Keep its actual frame clear.
        for (NSView *view in [self subviews])
            if ([view isKindOfClass:LMHeaderClass()]) top = NSHeight([view frame]);
    }
    CGFloat gap = LMSpace2, control = LMSizeControl, inset = LMLayoutCompactInset;
    CGFloat splitMin = 8 * (LMSpace9 + gap) + 2 * inset;
    canSplit = LMUtilityCanDock(width);
    if (canSplit && historyPage) { historyPage = NO; historyEnabled = YES; }
    if (!canSplit && focus == table && [rows count]) historyPage = YES;
    BOOL show = [self historyVisible];
    CGFloat fraction = historyChange ? historyProgress : (show ? 1 : 0);
    NSRect content = NSMakeRect(0, top, width, height-top);
    LMUtilityLayout split = LMUtilitySplit(content, splitMin, historyEnabled, fraction);
    CGFloat mainWidth = NSWidth(split.work);
    compact = split.compact;
    if (!sci) functions = NO;
    if (compact && sci && [focus isKindOfClass:[LMCalcKey class]] && [(NSButton *)focus tag] < Standard)
        functions = [(NSButton *)focus tag] % 8 < 4;
    CGFloat area = MIN(mainWidth - 2 * inset, LMLayoutKeypadMax);
    CGFloat x = floor((mainWidth - area) / 2), y = top + inset;
    CGFloat toolsHeight = (compact ? 3 : 2) * (control + gap) + gap;
    CGFloat room = height - top - 2*inset - toolsHeight;
    CGFloat displayMax = 5*LMTypeBodyHeight + MIN(2*LMTypeBodyHeight,
        MAX(0, floor((room - 5*LMTypeBodyHeight - 5*LMSpace10 + gap)/3)));
    CGFloat spare = MAX(0, room - displayMax - 5*LMLayoutKeyRowMax + gap);
    y += floor(spare/2);
    NSMutableArray *order = [NSMutableArray array];
    if (!historyPage) {
        CGFloat segment = 3 * control;
        for (NSInteger i = Standard; i <= Scientific; i++) {
            [self place:i x:x + (i - Standard) * (segment + gap) y:y width:segment height:control];
            [buttons[i] setState:(i == Scientific) == sci];
        }
        [order addObject:buttons[sci ? Scientific : Standard]];
        [self place:History x:x + area - control y:y width:control height:control];
        [buttons[History] setState:show];
        [buttons[History] setToolTip:show ? @"Hide history (Ctrl+H)" : @"Show history (Ctrl+H)"];
        if (compact) { [order addObject:buttons[History]]; y += control + gap; }
        CGFloat unitWidth = LMSpace9 + gap;
        CGFloat unitGroup = 3 * unitWidth + 2 * gap;
        CGFloat angleX = compact ? x : x + area - control - 2 * gap - unitGroup;
        NSInteger unit = [engine angleType] == DEGREE ? Degrees : [engine angleType] == RADIAN ? Radians : Gradians;
        for (NSInteger i = Degrees; i <= Gradians; i++) {
            [self place:i x:angleX + (i - Degrees) * (unitWidth + gap) y:y width:unitWidth height:control];
            [buttons[i] setState:i == unit];
        }
        [order addObject:buttons[unit]];
        if (!compact) [order addObject:buttons[History]];
        if (compact && sci) {
            [self place:Swap x:x + area - 3 * control y:y width:3 * control height:control];
            [buttons[Swap] setTitle:functions ? @"Numbers" : @"Functions"];
            [order addObject:buttons[Swap]];
        }
        y += control + gap;
        CGFloat keypadMin = 5 * control + 4 * gap;
        CGFloat displayH = MIN(displayMax, height - y - 3 * gap - control - inset - keypadMin);
        display = NSMakeRect(x, y, area, displayH);
        y += displayH + gap;
        BOOL tight = area < LMLayoutDetailMin + gap;
        [buttons[Undo] setEnabled:[controller canUndo]];
        [buttons[Undo] setToolTip:[controller undoTitle]];
        [buttons[MC] setEnabled:[engine hasMemory]];
        [buttons[MR] setEnabled:[engine hasMemory]];
        for (NSInteger i = MC; i <= Paste; i++) {
            CGFloat w = i < Undo ? (tight ? control : LMSpace9) : (tight ? control : LMSpace9 + gap);
            CGFloat bx = i < Undo ? x + (i - MC) * (w + gap) : x + area - w - (Paste - i) * (w + gap);
            if (tight && i >= Copy) {
                bx -= gap;
                w += gap;
                if (i == Copy) bx -= gap;
            } else if (tight && i == Undo) bx -= 2 * gap;
            [self place:i x:bx y:y width:w height:control];
            if ([buttons[i] isEnabled]) [order addObject:buttons[i]];
        }
        y += control + 2 * gap;
        BOOL both = sci && !compact;
        CGFloat row = MIN(LMLayoutKeyRowMax, (height - y - inset + gap) / 5);
        [self layoutKeypad:NSMakeRect(x, y, area, 5*row-gap) scientific:sci];
        if (!both && (padFocus % 8 < 4) != (sci && functions)) padFocus ^= 4;
        for (NSInteger i = 0; i < Standard; i++) {
            BOOL function = i % 8 < 4;
            visible[i] = both || function == (sci && functions);
            [buttons[i] setEnabled:visible[i]];
            if (!visible[i]) continue;
            NSString *text = [NSString stringWithUTF8String:alt ? kSciKeys[i].altLabel : kSciKeys[i].label];
            [buttons[i] setTitle:text];
            [buttons[i] setState:i == 0 && alt];
        }
        [order addObject:buttons[padFocus]];
    }
    [modeMark setHidden:historyPage];
    if (historyPage) {
        [self discardKeypad];
        [bank setHidden:YES];
        [numbers setHidden:YES];
    }
    sidebar = historyPage ? content : split.pane;
    BOOL paintingHistory = show || fraction > 0;
    [tape setHidden:!paintingHistory || ![rows count]];
    if (paintingHistory) {
        y = top + inset;
        if (historyPage) {
            [self place:Back x:inset y:y width:LMSpace10 height:control];
            [order addObject:buttons[Back]];
        }
        [self place:ClearTape x:NSMaxX(sidebar) - inset - LMSpace10 y:y width:LMSpace10 height:control];
        [buttons[ClearTape] setEnabled:show && [rows count] > 0];
        if (show && [rows count]) {
            [order addObject:buttons[ClearTape]];
            [order addObject:table];
        } else if (historyPage && [controller canUndoHistoryClear]) {
            [self place:Undo x:floor((width - LMSpace10) / 2) y:NSMidY(sidebar) + LMSpace8
                      width:LMSpace10 height:control];
            [buttons[Undo] setEnabled:YES];
            [buttons[Undo] setToolTip:[controller undoTitle]];
            [order addObject:buttons[Undo]];
        }
        y += control + gap;
        CGFloat bottom = height - gap;
        if (historyPage && [rows count]) {
            if ([table selectedRow] < 0)
                [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
            CGFloat action = floor((width - 2 * inset - gap) / 2);
            bottom = height - inset - control;
            [self place:EditRow x:inset y:bottom width:action height:control];
            [self place:UseRow x:width - inset - action y:bottom width:action height:control];
            [order addObject:buttons[EditRow]];
            [order addObject:buttons[UseRow]];
            bottom -= gap;
        }
        [tape setFrame:NSMakeRect(NSMinX(sidebar) + gap, y, NSWidth(sidebar) - 2 * gap, bottom - y)];
        [table setBackgroundColor:LMColorSidebarBg()];
        [tape setBackgroundColor:LMColorSidebarBg()];
        [[[table tableColumns] firstObject] setWidth:[tape contentSize].width];
    }
    [stops release];
    stops = [order copy];
    for (NSInteger i = 0; i < ButtonCount; i++) {
        // The bank clips the outgoing faces. Retired commands are already disabled.
        BOOL painted = visible[i] || (i < Standard && !historyPage);
        if ([buttons[i] isHidden] == painted) [buttons[i] setHidden:!painted];
    }
    if ([focus isKindOfClass:[LMCalcKey class]]) {
        NSInteger tag = [(NSButton *)focus tag];
        if (tag < Standard && !visible[tag] && !historyPage) focus = buttons[padFocus];
        if (tag == Standard || tag == Scientific) focus = buttons[sci ? Scientific : Standard];
    }
    if ((focus == table && [tape isHidden]) ||
        ([focus isKindOfClass:[LMCalcKey class]] && ([(NSButton *)focus isHidden] || ![(NSButton *)focus isEnabled])))
        focus = historyPage ? buttons[Back] : (NSResponder *)self;
    if (focus && [[self window] firstResponder] != focus) [[self window] makeFirstResponder:focus];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.windowBg) set];
    NSRectFill([self bounds]);
    CGFloat arrival = LMValueOffset(&historyMotion, self);
    if ([self historyVisible] || NSMinX(sidebar) < NSWidth([self bounds])) {
        [LMRawColor(p.sidebarBg) set];
        NSRectFill(sidebar);
        [LMRawColor(p.border) set];
        NSRectFill(NSMakeRect(NSMinX(sidebar), NSMinY(sidebar), LMStrokeRule, NSHeight(sidebar)));
        NSRect heading = NSInsetRect(sidebar, LMSpace4, LMSpace4);
        heading.size.height = LMSizeControl;
        label(@"History", heading, LMTypeHeadingSize, YES, p.ink,
              historyPage ? NSCenterTextAlignment : NSLeftTextAlignment);
        if ([rows count] && arrival) {
            NSRect mark = NSMakeRect(NSMinX(sidebar)+LMSpace1, NSMinY([tape frame])+LMSpace4,
                                     LMStrokeFocus, LMSizeControl);
            paint(mark, LMStrokeRule, LMMixHex(p.sidebarBg,p.accentText,arrival/LMSpace2), 0, 0);
        }
        if (![rows count]) {
            heading.origin.y = NSMidY(sidebar) - LMTypeHeadingHeight + arrival;
            BOOL cleared = [controller canUndoHistoryClear];
            label(cleared ? @"History cleared" : @"No calculations yet", heading,
                  LMTypeBodySize, YES, p.ink, NSCenterTextAlignment);
            heading.origin.y += LMTypeBodyHeight;
            label(cleared ? @"Ctrl+Z restores your results." : @"Press = to save a result.",
                  heading, LMTypeLabelSize, NO, p.mutedStrong, NSCenterTextAlignment);
        }
    }
    if (historyPage) return;
    NSRect track = NSUnionRect([buttons[Standard] frame], [buttons[Scientific] frame]);
    paint(NSInsetRect(track, ring, ring), LMRadiusControl, p.segmentedBg, 0, 0);
    NSString *error = [controller errorText];
    unsigned danger = p.dark ? LMPaletteDarkDanger : LMPaletteLightDanger;
    if (error) paint(display, LMRadiusControl, 0, danger, LMStrokeRule);
    NSRect inner = NSInsetRect(display, LMSpace2, LMSpace1);
    NSRect line = inner;
    line.size.height = LMTypeBodyHeight;
    NSString *text = displayMath([controller expression]);
    NSString *context = displayMath([controller lastExpressionLabel]);
    if ([context length]) label([context stringByAppendingString:@" ="], line, LMTypeBodySize, NO, p.mutedStrong, NSRightTextAlignment);
    if (![text length]) text = @"0";
    BOOL answer = [context length] > 0;
    CGFloat size = MIN(LMTypeDisplaySize, NSHeight(inner) - LMTypeBodyHeight * 2);
    while (size > LMTypeHeadingSize &&
           [text sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(size, answer)
                forKey:NSFontAttributeName]].width > NSWidth(inner)) size -= 2;
    NSRect value = NSInsetRect(inner, 0, LMTypeBodyHeight);
    value.origin.y += LMValueOffset(&resultMotion, self);
    label(text, value, MAX(size, LMTypeHeadingSize), answer, answer ? p.accentText : p.ink, NSRightTextAlignment);
    line.origin.y = NSMaxY(inner) - LMTypeBodyHeight;
    NSString *status = [controller statusToast];
    if (!status && [[controller engine] hasMemory])
        status = [NSString stringWithFormat:@"M  %@", [LMCalcEngine formatNumber:[[controller engine] memoryValue]]];
    if (error) {
        NSString *remedy = @"Use a nonzero divisor";
        if ([error isEqual:@"Division by zero"] && NSWidth(line) > LMLayoutDetailMin)
            label(remedy, line, LMTypeLabelSize, NO, p.mutedStrong, NSLeftTextAlignment);
        label(error, line, LMTypeLabelSize, YES, danger, NSRightTextAlignment);
    }
    else {
        if (preview) {
            NSString *result = [NSString stringWithFormat:@"= %@", preview];
            label(result, line, LMTypeHeadingSize, YES, p.accentText, NSRightTextAlignment);
            line.size.width -= [result sizeWithAttributes:[NSDictionary dictionaryWithObject:
                LMFont(LMTypeHeadingSize, YES) forKey:NSFontAttributeName]].width + LMSpace2;
        }
        label(status, line, LMTypeLabelSize, NO, p.mutedStrong, NSLeftTextAlignment);
    }
}

- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    if (![self historyVisible] && (hit == tape || [hit isDescendantOf:tape])) return self;
    return hit;
}

- (void)mouseMoved:(NSEvent *)event {
    for (NSInteger i = 0; i < ButtonCount; i++) {
        NSPoint p = [buttons[i] convertPoint:[event locationInWindow] fromView:nil];
        [(LMCalcKey *)buttons[i] setHovered:visible[i] && NSPointInRect(p, [buttons[i] visibleRect])];
    }
}

- (void)mouseDown:(NSEvent *)event { [[self window] makeFirstResponder:self]; }

- (BOOL)navigate:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if (![s length]) return NO;
    unichar ch = [s characterAtIndex:0];
    NSResponder *focus = [[self window] firstResponder];
    if (ch == '\t' || ch == NSBackTabCharacter || ch == NSF6FunctionKey) {
        [controller endTyping];
        BOOL back = ([event modifierFlags] & NSShiftKeyMask) || ch == NSBackTabCharacter;
        NSArray *cycle = stops;
        if (ch == NSF6FunctionKey && !historyPage) {
            NSMutableArray *regions = [NSMutableArray arrayWithObjects:[stops firstObject], buttons[padFocus], nil];
            if ([self historyVisible] && ![tape isHidden]) [regions addObject:table];
            cycle = regions;
            if ([focus isKindOfClass:[LMCalcKey class]] && [(NSButton *)focus tag] >= Standard)
                focus = [(NSButton *)focus tag] == ClearTape ? table : [stops firstObject];
        }
        NSInteger n = [cycle count], i = [cycle indexOfObjectIdenticalTo:focus];
        if (i == NSNotFound) i = back ? 0 : -1;
        NSView *next = [cycle objectAtIndex:(i + n + (back ? -1 : 1)) % n];
        if (next == table && [table selectedRow] < 0)
            [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        [[self window] makeFirstResponder:next];
        return YES;
    }
    if (ch == 27 && [self escape]) return YES;
    if (focus == table) {
        if (ch == '\r' || ch == '\n' || ch == ' ') {
            if (![event isARepeat]) [self loadRow:ch == ' ' || ([event modifierFlags] & NSShiftKeyMask)];
            return YES;
        }
        if (ch == NSUpArrowFunctionKey || ch == NSDownArrowFunctionKey ||
            ch == NSHomeFunctionKey || ch == NSEndFunctionKey) return NO;
    }
    if ([focus isKindOfClass:[LMCalcKey class]] && ch >= NSUpArrowFunctionKey && ch <= NSRightArrowFunctionKey) {
        NSInteger i = [(NSButton *)focus tag];
        BOOL horizontal = ch == NSLeftArrowFunctionKey || ch == NSRightArrowFunctionKey;
        NSInteger dir = (ch == NSLeftArrowFunctionKey || ch == NSUpArrowFunctionKey) ? -1 : 1;
        if (i < Standard) {
            NSInteger next = i + dir * (horizontal ? 1 : 8);
            if (next >= 0 && next < Standard && visible[next] && (!horizontal || next / 8 == i / 8)) {
                padFocus = next;
                [self refresh];
                [[self window] makeFirstResponder:buttons[next]];
            }
            return YES;
        }
        if (horizontal && i <= Gradians) {
            NSInteger first = i < Degrees ? Standard : Degrees, count = i < Degrees ? 2 : 3;
            NSButton *button = buttons[first + (i - first + count + dir) % count];
            [self press:button];
            [[self window] makeFirstResponder:button];
            return YES;
        }
    }
    return NO;
}

- (void)keyDown:(NSEvent *)event {
    if ([self navigate:event]) return;
    if (historyPage) { [super keyDown:event]; return; }
    if ([controller handleKeyEvent:event]) {
        if (!([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask))) {
            [[self window] makeFirstResponder:self];
            NSString *key = [event characters];
            if ([key isEqual:@"*"]) key = @"×";
            if ([key isEqual:@"/"]) key = @"÷";
            if ([key isEqual:@"-"]) key = @"−";
            if ([key isEqual:@"\r"] || [key isEqual:@"\n"] || [key isEqual:@"\003"]) key = @"=";
            if ([key isEqual:@"\177"] || [key isEqual:@"\b"]) key = @"⌫";
            if ([key isEqual:@"\033"]) key = @"AC";
            for (NSInteger i = 0; i < Standard; i++)
                if (visible[i] && [key isEqual:[buttons[i] title]]) [(LMCalcKey *)buttons[i] acknowledge];
        }
    } else [super keyDown:event];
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

- (void)press:(NSButton *)sender {
    switch ([sender tag]) {
        case Standard: [controller switchToStandard:sender]; break;
        case Scientific: [controller switchToScientific:sender]; break;
        case Degrees: [controller setAngleDegrees:sender]; break;
        case Radians: [controller setAngleRadians:sender]; break;
        case Gradians: [controller setAngleGradians:sender]; break;
        case Back:
        case History: [controller toggleHistory:sender]; break;
        case Swap:
            functions = !functions;
            [self refresh];
            break;
        case Copy: [controller copyResult:sender]; break;
        case Paste: [controller pasteExpression:sender]; break;
        case Undo: [controller undo:sender]; break;
        case MC: [controller memoryClear:sender]; break;
        case MR: [controller memoryRecall:sender]; break;
        case MPlus: [controller memoryAdd:sender]; break;
        case MMinus: [controller memorySubtract:sender]; break;
        case ClearTape: [controller clearHistory:sender]; break;
        case UseRow: [self loadRow:NO]; break;
        case EditRow: [self loadRow:YES]; break;
        default: [self executeKeySpec:&kSciKeys[[sender tag]]]; break;
    }
}

@end

// Wayland may deliver a lowercase letter plus the Shift flag. GNUstep
// matches menu equivalents by case and would invoke the unshifted action.
@interface LMCalcWindow : LMUtilityWindow
@end
@implementation LMCalcWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask)) &&
        [(LMCalcController *)[self delegate] handleKeyEvent:event]) return YES;
    return [super performKeyEquivalent:event];
}
@end

@implementation LMCalcController

- (id)init {
    self = [super init];
    if (!self) return nil;
    engine = [[LMCalcEngine alloc] init];
    mode = LMCalcModeScientific;
    edits = [NSUndoManager new];
    [edits setGroupsByEvent:NO];
    [edits setLevelsOfUndo:100];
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
    [window setDelegate:nil];
    [window release];
    [surface release];
    [edits release];
    [engine release];
    [expression release];
    [lastExpressionLabel release];
    [errorText release];
    [statusToast release];
    [super dealloc];
}

- (void)appearanceChanged:(NSNotification *)note {
    [surface refresh];
    [window setViewsNeedDisplay:YES];
}

- (void)showWindow {
    NSRect frame = NSMakeRect(120, 120, 928, 608);
    NSUInteger mask = NSTitledWindowMask | NSClosableWindowMask |
                      NSMiniaturizableWindowMask | NSResizableWindowMask;
    window = [[LMCalcWindow alloc] initWithContentRect:frame styleMask:mask
        backing:NSBackingStoreBuffered defer:NO];
    [window setDelegate:self];
    [window setTitle:@"Calculator"];
    [window setReleasedWhenClosed:NO];
    [window setAcceptsMouseMovedEvents:YES];
    surface = [[LMCalcSurfaceView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)
                                            controller:self];
    [surface setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:surface];
    Class header = LMHeaderClass();
    // Attach before setting the minimum: the old bundle otherwise wraps the
    // whole app in a fixed-size viewport, including the title bar.
    if ([header respondsToSelector:@selector(attachTo:title:)]) {
        [header attachTo:surface title:@"Calculator"];
    } else if ([header respondsToSelector:@selector(attachTo:title:menuX:)]) {
        [header attachTo:surface title:@"Calculator" menuX:LMLayoutNavigationInitial];
    }
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, 504)];
    [surface refresh];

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
- (BOOL)secondActive { return secondActive; }
- (NSString *)expression { return expression; }
- (NSString *)lastExpressionLabel { return lastExpressionLabel; }
- (NSString *)errorText { return errorText; }
- (NSString *)statusToast { return statusToast; }

- (NSString *)livePreview {
    if (justEvaluated || [errorText length] ||
        [expression rangeOfString:@"rand" options:NSCaseInsensitiveSearch].location != NSNotFound) return nil;
    return [engine previewForExpression:expression];
}

- (void)setError:(NSString *)err {
    if (errorText != err) {
        if (err && ![err isEqual:errorText]) [surface announce:err];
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
    [surface announce:msg];
    toastTimer = [[NSTimer scheduledTimerWithTimeInterval:LMTimeToast / 1000.0
                                                   target:self
                                                 selector:@selector(clearToast:)
                                                 userInfo:nil
                                                  repeats:NO] retain];
    [surface refresh];
}

- (void)clearToast:(NSTimer *)t {
    [toastTimer release];
    toastTimer = nil;
    [statusToast release];
    statusToast = nil;
    [surface refresh];
}

- (void)setMode:(LMCalcMode)newMode {
    [self endTyping];
    mode = newMode;
    secondActive = NO;
    NSLog(@"LumenCalculator mode: %@", mode == LMCalcModeScientific ? @"Scientific" : @"Standard");
    [surface refresh];
}

- (void)switchToStandard:(id)sender { [self setMode:LMCalcModeStandard]; }
- (void)switchToScientific:(id)sender { [self setMode:LMCalcModeScientific]; }

- (void)toggleHistory:(id)sender {
    [self endTyping];
    [surface toggleHistory];
}

- (void)toggleSecond {
    [self endTyping];
    secondActive = !secondActive;
    [surface refresh];
}

// A step captures both sides of a calculation, including Ans, the bounded
// tape and memory. Redo restores the actual answer even for rand().
- (NSDictionary *)snapshot {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [engine snapshot], @"engine", [NSString stringWithString:expression], @"expression",
        [NSNumber numberWithBool:justEvaluated], @"evaluated",
        [NSNumber numberWithInteger:historyCursor], @"cursor",
        lastExpressionLabel ?: @"", @"label", errorText ?: @"", @"error", nil];
}

- (void)restore:(NSDictionary *)state {
    [edits registerUndoWithTarget:self selector:@selector(restore:) object:[self snapshot]];
    [engine restoreSnapshot:[state objectForKey:@"engine"]];
    [expression setString:[state objectForKey:@"expression"]];
    [self setLastExpression:[state objectForKey:@"label"]];
    NSString *err = [state objectForKey:@"error"];
    [self setError:[err length] ? err : nil];
    justEvaluated = [[state objectForKey:@"evaluated"] boolValue];
    historyCursor = [[state objectForKey:@"cursor"] integerValue];
}

- (void)record:(NSString *)name before:(NSDictionary *)state {
    [edits beginUndoGrouping];
    [edits registerUndoWithTarget:self selector:@selector(restore:) object:state];
    [edits setActionName:name];
    [edits endUndoGrouping];
    typing = NO;
    [statusToast release];
    statusToast = nil;
}

- (void)beginEdit:(NSString *)name { [self record:name before:[self snapshot]]; }
- (void)endTyping { typing = NO; }
- (BOOL)canUndo { return [edits canUndo]; }
- (BOOL)canUndoHistoryClear {
    return [edits canUndo] && [[edits undoActionName] hasPrefix:@"Clear History"];
}
- (NSString *)undoTitle { return [edits undoMenuItemTitle]; }

- (void)undo:(id)sender {
    if (![edits canUndo]) return;
    [self endTyping];
    [edits undo];
    [self flashToast:[NSString stringWithFormat:@"Undid %@", [edits redoActionName]]];
}

- (void)redo:(id)sender {
    if (![edits canRedo]) return;
    [self endTyping];
    [edits redo];
    [self flashToast:[NSString stringWithFormat:@"Redid %@", [edits undoActionName]]];
}

static BOOL isBinaryOperatorPrefix(NSString *tok) {
    return [tok isEqualToString:@"+"] || [tok isEqualToString:@"-"] ||
           [tok isEqualToString:@"×"] || [tok isEqualToString:@"*"] ||
           [tok isEqualToString:@"÷"] || [tok isEqualToString:@"/"] ||
           [tok isEqualToString:@"^"] || [tok isEqualToString:@"^2"] ||
           [tok isEqualToString:@"^3"] || [tok isEqualToString:@"!"] ||
           [tok isEqualToString:@"%"] || [tok isEqualToString:@" mod "];
}

- (void)appendToken:(NSString *)token {
    [self setLastExpression:nil];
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
    [surface refresh];
}

- (void)insertToken:(NSString *)token {
    if (![token length]) return;
    if (!typing) [self beginEdit:@"Typing"];
    typing = YES;
    [self appendToken:token];
}

- (void)insertFunction:(NSString *)fnName {
    if (![fnName length]) return;
    [self beginEdit:@"Insert Function"];
    [self setLastExpression:nil];
    [self setError:nil];
    historyCursor = -1;

    if ([fnName isEqualToString:@"rand"]) {
        if (justEvaluated) {
            [expression setString:@""];
            justEvaluated = NO;
        }
        [expression appendString:@"rand()"];
        [surface refresh];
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
        [surface refresh];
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
    [surface refresh];
}

- (void)toggleSign {
    [self beginEdit:@"Change Sign"];
    [self setLastExpression:nil];
    historyCursor = -1;
    [self setError:nil];
    if (![expression length]) {
        [expression appendString:@"-"];
    } else if ([expression hasPrefix:@"-"]) {
        [expression deleteCharactersInRange:NSMakeRange(0, 1)];
    } else {
        [expression insertString:@"-" atIndex:0];
    }
    justEvaluated = NO;
    [surface refresh];
}

- (void)backspace:(id)sender {
    if (![expression length]) return;
    [self beginEdit:@"Backspace"];
    [self setLastExpression:nil];
    historyCursor = -1;
    [self setError:nil];
    if (justEvaluated) {
        [expression setString:@""];
        justEvaluated = NO;
    } else {
        NSRange seq = [expression rangeOfComposedCharacterSequenceAtIndex:[expression length] - 1];
        [expression deleteCharactersInRange:seq];
    }
    [surface refresh];
}

- (void)clearAll:(id)sender {
    if (![expression length]) return;
    [self beginEdit:@"Clear Calculation"];
    [expression setString:@""];
    [self setLastExpression:nil];
    [self setError:nil];
    justEvaluated = NO;
    historyCursor = -1;
    [[engine responder] clear];
    [surface refresh];
}

- (void)evaluate:(id)sender {
    if (![expression length]) return;

    [self endTyping];
    NSDictionary *before = [self snapshot];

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
        [self record:@"Calculation" before:before];
        [self setLastExpression:[LMCalcEngine prettyExpression:candidate]];
        [expression setString:fmt];
        [self setError:nil];
        justEvaluated = YES;
        historyCursor = -1;
        [surface showValue];
        [surface announce:fmt];
    } else {
        [self setError:err ?: @"Invalid expression"];
    }
    [surface refresh];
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
    [self endTyping];
    [self flashToast:@"Copied"];
}

- (void)copyExpression:(id)sender {
    [self endTyping];
    NSString *text = justEvaluated ? lastExpressionLabel : expression;
    if (![text length]) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:text forType:NSStringPboardType];
    [self flashToast:@"Expression copied"];
}

- (void)pasteExpression:(id)sender {
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    NSString *raw = [pb stringForType:NSStringPboardType];
    NSString *clean = [LMCalcEngine sanitizePastedText:raw];
    if (![clean length]) {
        [self flashToast:@"No expression to paste"];
        return;
    }
    [self beginEdit:@"Paste"];
    [self setLastExpression:nil];
    historyCursor = -1;
    [self setError:nil];
    if (justEvaluated) {
        [expression setString:@""];
        justEvaluated = NO;
    }
    [expression appendString:clean];
    [surface refresh];
}

- (void)recallHistoryAtIndex:(NSUInteger)idx loadExpression:(BOOL)loadExpr {
    NSArray *items = [engine history];
    if (idx >= [items count]) return;
    [self beginEdit:loadExpr ? @"Recall Expression" : @"Recall Result"];
    [self setLastExpression:nil];
    historyCursor = -1;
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
    [surface showValue];
    [surface refresh];
}

- (void)stepHistory:(NSInteger)delta {
    NSArray *items = [engine history];
    if (![items count]) return;
    NSInteger next = historyCursor + delta;
    if ((next < 0 && historyCursor < 0) || next >= (NSInteger)[items count]) return;
    [self beginEdit:@"Recall Expression"];
    [self setLastExpression:nil];
    if (next < 0) {
        historyCursor = -1;
        [expression setString:@""];
    } else {
        historyCursor = next;
        LMCalcHistoryItem *item = [items objectAtIndex:(NSUInteger)historyCursor];
        [expression setString:[item expression]];
        justEvaluated = NO;
    }
    [self setError:nil];
    [surface showValue];
    [surface refresh];
}

- (void)clearHistory:(id)sender {
    NSUInteger count = [[engine history] count];
    if (!count) return;
    [self beginEdit:[NSString stringWithFormat:@"Clear History (%lu Calculation%@)",
        (unsigned long)count, count == 1 ? @"" : @"s"]];
    [engine clearHistory];
    historyCursor = -1;
    [surface announce:@"History cleared"];
    [surface refresh];
}

- (void)setAngle:(AngleType)angle {
    if (angle == [engine angleType]) return;
    [self beginEdit:@"Change Angle Unit"];
    [engine setAngleType:angle];
    [self setError:nil];
    [surface refresh];
}
- (void)setAngleDegrees:(id)sender { [self setAngle:DEGREE]; }
- (void)setAngleRadians:(id)sender { [self setAngle:RADIAN]; }
- (void)setAngleGradians:(id)sender { [self setAngle:GRADIENT]; }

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
    if (![engine hasMemory]) return;
    [self beginEdit:@"Clear Memory"];
    [engine memoryClear];
    [self flashToast:@"Memory cleared"];
}

- (void)memoryRecall:(id)sender {
    if (![engine hasMemory]) {
        [self flashToast:@"Memory empty"];
        return;
    }
    [self beginEdit:@"Recall Memory"];
    [self appendToken:[LMCalcEngine formatNumber:[engine memoryValue]]];
}

- (void)changeMemory:(BOOL)add {
    double value;
    if (![self currentValueForMemory:&value]) {
        [self setError:@"Complete the expression first"];
        [surface refresh];
        return;
    }
    double next = [engine memoryValue] + (add ? value : -value);
    if (!isfinite(next)) {
        [self setError:@"Memory overflow"];
        [surface refresh];
        return;
    }
    [self beginEdit:add ? @"Add to Memory" : @"Subtract from Memory"];
    [engine memoryStore:next];
    [self setError:nil];
    [surface refresh];
}
- (void)memoryAdd:(id)sender { [self changeMemory:YES]; }
- (void)memorySubtract:(id)sender { [self changeMemory:NO]; }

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
    if (sel_isEqual(act, @selector(undo:))) {
        [item setTitle:[self undoTitle]];
        return [edits canUndo];
    }
    if (sel_isEqual(act, @selector(redo:))) {
        [item setTitle:[edits redoMenuItemTitle]];
        return [edits canRedo];
    }
    if (sel_isEqual(act, @selector(memoryClear:)) || sel_isEqual(act, @selector(memoryRecall:)))
        return [engine hasMemory];
    if (sel_isEqual(act, @selector(clearHistory:))) return [[engine history] count] > 0;
    if (sel_isEqual(act, @selector(backspace:)) || sel_isEqual(act, @selector(clearAll:)) ||
        sel_isEqual(act, @selector(copyExpression:))) return [expression length] > 0;
    if (sel_isEqual(act, @selector(switchToStandard:)))
        [item setState:(mode == LMCalcModeStandard) ? NSOnState : NSOffState];
    else if (sel_isEqual(act, @selector(switchToScientific:)))
        [item setState:(mode == LMCalcModeScientific) ? NSOnState : NSOffState];
    else if (sel_isEqual(act, @selector(toggleHistory:)))
        [item setState:[surface historyVisible] ? NSOnState : NSOffState];
    else if (sel_isEqual(act, @selector(setAngleDegrees:)))
        [item setState:([engine angleType] == DEGREE) ? NSOnState : NSOffState];
    else if (sel_isEqual(act, @selector(setAngleRadians:)))
        [item setState:([engine angleType] == RADIAN) ? NSOnState : NSOffState];
    else if (sel_isEqual(act, @selector(setAngleGradians:)))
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
        if (flags & NSAlternateKeyMask) return NO;
        if (ch == 'z' || ch == 'Z') {
            if (flags & NSShiftKeyMask) [self redo:self];
            else [self undo:self];
            return YES;
        }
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

    if (ch == '\r' || ch == '\n' || ch == 3 || [[event characters] isEqual:@"="]) {
        if (![event isARepeat]) [self evaluate:self];
        return YES;
    }
    if (ch == 127 || ch == 8 || ch == NSBackspaceCharacter || ch == NSDeleteCharacter) {
        [self backspace:self];
        return YES;
    }
    if (ch == 27 || ch == NSDeleteFunctionKey) {
        if (![surface escape]) [self clearAll:self];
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
