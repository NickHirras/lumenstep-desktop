// SPDX-License-Identifier: GPL-2.0-or-later
// The bodies of the installer's pages. Each is one decision or one statement.
// Included once, by main.m, after the LumenKit implementations.

// Welcome: what the next few minutes hold, so nothing comes as a surprise.
@interface LISteps : LMSetupPane {
    NSTextField *heading;
    NSMutableArray *titles, *details;
}
@end
@implementation LISteps
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    titles = [NSMutableArray new];
    details = [NSMutableArray new];
    heading = [self label:LIText(@"welcome.steps") font:LMFont(LMTypeLabelSize, YES) role:LMSetupRoleMuted];
    for (int i = 1; i <= 3; i++) {
        [titles addObject:[self label:LIText([NSString stringWithFormat:@"welcome.step%d.title", i])
                                 font:LMFont(LMTypeBodySize, YES) role:LMSetupRoleInk]];
        [details addObject:[self label:LIText([NSString stringWithFormat:@"welcome.step%d.detail", i])
                                  font:LMFont(LMTypeLabelSize, NO) role:LMSetupRoleMuted]];
    }
    return self;
}
- (void)dealloc { [titles release]; [details release]; [super dealloc]; }
- (void)arrange {
    CGFloat width = NSWidth([self bounds]), x = LMSpace8 + LMSpace4;
    CGFloat y = [self place:heading x:0 y:0 width:width minimum:LMTypeLabelHeight] + LMSpace4;
    for (NSUInteger i = 0; i < [titles count]; i++) {
        y = [self place:[titles objectAtIndex:i] x:x y:y + LMSpace2 width:width - x minimum:LMTypeBodyHeight];
        y = [self place:[details objectAtIndex:i] x:x y:y width:width - x minimum:LMTypeLabelHeight] + LMSpace5;
    }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSDictionary *numeral = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeBodySize, YES), NSFontAttributeName,
        LMRawColor(p.dark ? p.accentText : p.accentFill), NSForegroundColorAttributeName, nil];
    unsigned plate = p.dark ? LMMixHex(p.controlBg, p.accentFill, 0.26) : p.accentSoft;
    for (NSUInteger i = 0; i < [titles count]; i++) {
        NSRect title = [[titles objectAtIndex:i] frame];
        NSRect disc = NSMakeRect(0, NSMinY(title) - LMSpace1, LMSpace8, LMSpace8);
        [LMRawColor(plate) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:disc] fill];
        NSString *digit = [NSString stringWithFormat:@"%lu", (unsigned long)i + 1];
        NSSize size = [digit sizeWithAttributes:numeral];
        [digit drawAtPoint:NSMakePoint(round(NSMidX(disc) - size.width / 2.0), round(NSMidY(disc) - size.height / 2.0))
            withAttributes:numeral];
    }
}
@end

// A place to try the chosen keyboard.
@interface LITryField : LMSetupPane {
    NSTextField *title, *help;
    LMLabeledField *field;
}
- (NSTextField *)field;
@end
@implementation LITryField
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    title = [self label:LIText(@"keyboard.try") font:LMFont(LMTypeLabelSize, NO) role:LMSetupRoleInk];
    help = [self label:LIText(@"keyboard.tryHelp") font:LMFont(LMTypeCaptionSize, NO) role:LMSetupRoleMuted];
    field = [[[LMLabeledField alloc] initWithFrame:NSZeroRect] autorelease];
    [field setFieldLabel:title];
    [field setFont:LMFont(LMTypeLabelSize, NO)];
    [self addSubview:field];
    [self recolor:nil];
    return self;
}
- (NSTextField *)field { return field; }
- (void)recolor:(NSNotification *)note {
    [super recolor:note];
    LMPalette p = LMPaletteCurrent();
    [field setTextColor:LMRawColor(p.ink)];
    [field setBackgroundColor:LMRawColor(p.controlBg)];
}
- (CGFloat)heightForWidth:(CGFloat)width {
    return LMTypeLabelHeight + LMSpace1 + LMSizeControl + LMSpace1
        + MAX(LMTypeCaptionHeight, LMSetupTextHeight([help stringValue], [help font], width));
}
- (void)arrange {
    CGFloat width = NSWidth([self bounds]);
    [title setFrame:NSMakeRect(0, 0, width, LMTypeLabelHeight)];
    [field setFrame:NSMakeRect(0, LMTypeLabelHeight + LMSpace1, width, LMSizeControl)];
    [self place:help x:0 y:NSMaxY([field frame]) + LMSpace1 width:width minimum:LMTypeCaptionHeight];
}
@end

// The time the new system's clock would show, large enough to check against a
// phone or a wall clock at a glance, with the name of its time zone. Where the
// computer's own clock cannot be trusted yet, the zone stands alone.
@interface LIClock : LMSetupPane {
    NSTextField *time, *zone;
}
- (void)setTime:(NSString *)clock zone:(NSString *)name;
@end
@implementation LIClock
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    time = [self label:@"" font:LMFont(LMTypeDisplaySize, YES) role:LMSetupRoleInk];
    zone = [self label:@"" font:LMFont(LMTypeHeadingSize, YES) role:LMSetupRoleInk];
    return self;
}
- (void)setTime:(NSString *)clock zone:(NSString *)name {
    if ([[time stringValue] isEqual:clock ?: @""] && [[zone stringValue] isEqual:name ?: @""]) return;
    [time setStringValue:clock ?: @""];
    [time setHidden:![clock length]];
    [zone setStringValue:name ?: @""];
    [zone setFont:LMFont([clock length] ? LMTypeHeadingSize : LMTypeTitleSize, YES)];
    [self arrange];
}
- (void)arrange {
    CGFloat width = NSWidth([self bounds]), y = 0;
    if (![time isHidden]) y = [self place:time x:0 y:y width:width minimum:LMTypeDisplayHeight] + LMSpace1;
    [self place:zone x:0 y:y width:width minimum:[time isHidden] ? LMTypeTitleHeight : LMTypeHeadingHeight];
}
@end

// The chosen drive, as a row in the list and as the subject of the
// confirmation. One view draws both, so it can travel from one to the other.
@interface LIDriveCard : NSView <LMSetupCarried> {
    LIDrive *drive;
    CGFloat progress;
    BOOL returning, bare, shared;
}
- (id)initWithDrive:(LIDrive *)value;
// The drive is kept and shared, not erased.
- (void)setShared:(BOOL)flag;
// Travels from the confirmation back to its row.
- (void)setReturning:(BOOL)flag;
// The row at the other end is too narrow to show its tile.
- (void)setBare:(BOOL)flag;
+ (CGFloat)heightFor:(LIDrive *)drive width:(CGFloat)width;
@end
@implementation LIDriveCard
- (id)initWithDrive:(LIDrive *)value {
    if ((self = [super initWithFrame:NSZeroRect])) {
        drive = [value retain];
        progress = 1;
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(repaint:)
            name:LMAppearanceDidChangeNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [drive release];
    [super dealloc];
}
- (void)repaint:(NSNotification *)note { [self setNeedsDisplay:YES]; }
- (BOOL)isFlipped { return YES; }
- (void)setReturning:(BOOL)flag { returning = flag; progress = flag ? 1 : 0; }
- (void)setBare:(BOOL)flag { bare = flag; }
- (void)setShared:(BOOL)flag { shared = flag; }
- (void)setCarryProgress:(CGFloat)value {
    progress = returning ? 1 - value : value;
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"%@: %@. %@", LIText(shared ? @"confirm.beside.card" : @"confirm.card"),
        drive->title, drive->contents];
}
+ (CGFloat)textStart:(CGFloat)pad { return pad + LMSpace8 + LMSpace3; }
// The name and size are never cut short here. A long one wraps.
+ (CGFloat)titleHeight:(LIDrive *)drive room:(CGFloat)room {
    return MAX(LMTypeBodyHeight, LMSetupTextHeight(drive->title, LMFont(LMTypeBodySize, YES), room));
}
+ (CGFloat)heightFor:(LIDrive *)drive width:(CGFloat)width {
    CGFloat pad = LMSpace5, room = width - [self textStart:pad] - pad;
    return MAX(LMSizeOptionRow + LMSpace4, pad + [self titleHeight:drive room:room]
        + LMSetupTextHeight(drive->contents, LMFont(LMTypeLabelSize, NO), room) + pad);
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    NSRect b = [self bounds];
    CGFloat t = MIN(1, MAX(0, progress));
    // From the selected row (tonal, 12) to a raised card (surface, 16).
    CGFloat radius = LMRadiusControlSelected + (LMRadiusDock - LMRadiusControlSelected) * progress;
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1) xRadius:radius yRadius:radius];
    [LMRawColor(LMMixHex(p.accentSoft, p.controlBg, t)) setFill]; [shape fill];
    [LMRawColor(LMMixHex(p.accentBorder, p.borderStrong, t)) setStroke];
    [shape setLineWidth:1.5 - 0.5 * t]; [shape stroke];
    CGFloat pad = LMSpace4 + (LMSpace5 - LMSpace4) * t;
    CGFloat inset = LMSpace3 + (LMSpace5 - LMSpace3) * t;
    NSRect tile = LMLogicalRect(b, NSMakeRect(pad, inset, LMSpace8, LMSpace8), rtl);
    CGFloat shown = bare ? t : 1;
    [[LMRawColor(LMMixHex(LMMixHex(p.accentSoft, p.accentFill, 0.14), p.surfaceAltBg, t)) colorWithAlphaComponent:shown] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:tile xRadius:LMRadiusControlSelected yRadius:LMRadiusControlSelected] fill];
    CGFloat glyph = (LMSpace8 - LMSizeIcon) / 2.0;
    LMDrawIcon(LMIconDrive, NSInsetRect(tile, glyph, glyph),
        [LMRawColor(LMMixHex(p.accentText, p.mutedStrong, t)) colorWithAlphaComponent:shown], rtl);
    CGFloat start = pad + (LMSpace8 + LMSpace3) * shown, room = NSWidth(b) - start - pad;
    CGFloat titleHeight = [LIDriveCard titleHeight:drive room:room];
    [drive->title drawInRect:LMLogicalRect(b, NSMakeRect(start, inset, room, titleHeight), rtl)
        withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeBodySize, YES), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName, nil]];
    NSDictionary *detail = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeLabelSize, NO), NSFontAttributeName, LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
    [drive->contents drawInRect:LMLogicalRect(b, NSMakeRect(start, inset + titleHeight, room,
        MAX(LMTypeLabelHeight, NSHeight(b) - inset - titleHeight - LMSpace2)), rtl) withAttributes:detail];
}
@end

// The last page before anything is written: the drive by name, what is on it,
// and exactly what will be erased.
@interface LIConfirm : LMSetupPane {
    LIDriveCard *card;
    LIDrive *drive;
    NSTextField *erase, *undo, *others;
}
// share is nil when the whole drive is erased.
- (id)initWithDrive:(LIDrive *)value share:(LIShare *)share;
- (NSRect)cardFrameForWidth:(CGFloat)width;
- (LIDriveCard *)card;
@end
@implementation LIConfirm
- (id)initWithDrive:(LIDrive *)value share:(LIShare *)share {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    drive = [value retain];
    card = [[[LIDriveCard alloc] initWithDrive:drive] autorelease];
    [card setShared:share != nil];
    [self addSubview:card];
    // What changes, what is lost or kept, and what else to know, in that order.
    NSString *change = share ? LIFormat(@"confirm.beside.change", share->system, LISize(share->size),
        LISize(share->keep), LISize([share room])) : [drive eraseStatement];
    NSString *weight = share ? LIFormat(@"confirm.beside.kept", share->system) : LIText(@"confirm.undo");
    erase = [self label:change font:LMFont(LMTypeBodySize, NO) role:LMSetupRoleInk];
    undo = [self label:weight font:LMFont(LMTypeBodySize, YES) role:LMSetupRoleInk];
    others = [self label:LIText(share ? @"confirm.beside.care" : @"confirm.others")
                    font:LMFont(LMTypeBodySize, NO) role:LMSetupRoleMuted];
    return self;
}
- (void)dealloc { [drive release]; [super dealloc]; }
- (LIDriveCard *)card { return card; }
- (NSRect)cardFrameForWidth:(CGFloat)width {
    return NSMakeRect(0, 0, width, [LIDriveCard heightFor:drive width:width]);
}
- (void)arrange {
    CGFloat width = NSWidth([self bounds]);
    NSRect frame = [self cardFrameForWidth:width];
    [card setFrame:frame];
    CGFloat y = [self place:erase x:0 y:NSMaxY(frame) + LMSpace5 width:width minimum:LMTypeBodyHeight];
    y = [self place:undo x:0 y:y + LMSpace2 width:width minimum:LMTypeBodyHeight];
    [self place:others x:0 y:y + LMSpace4 width:width minimum:LMTypeBodyHeight];
}
@end

// A bar segment whose two ends have different corners. In right-to-left
// layouts the ends swap with the segment.
static NSBezierPath *LISplitShape(NSRect r, CGFloat leading, CGFloat trailing, BOOL rtl) {
    CGFloat west = rtl ? trailing : leading, east = rtl ? leading : trailing;
    west = MIN(west, NSWidth(r) / 2.0); east = MIN(east, NSWidth(r) / 2.0);
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(NSMinX(r) + west, NSMinY(r))];
    [path lineToPoint:NSMakePoint(NSMaxX(r) - east, NSMinY(r))];
    [path appendBezierPathWithArcFromPoint:NSMakePoint(NSMaxX(r), NSMinY(r))
        toPoint:NSMakePoint(NSMaxX(r), NSMinY(r) + east) radius:east];
    [path lineToPoint:NSMakePoint(NSMaxX(r), NSMaxY(r) - east)];
    [path appendBezierPathWithArcFromPoint:NSMakePoint(NSMaxX(r), NSMaxY(r))
        toPoint:NSMakePoint(NSMaxX(r) - east, NSMaxY(r)) radius:east];
    [path lineToPoint:NSMakePoint(NSMinX(r) + west, NSMaxY(r))];
    [path appendBezierPathWithArcFromPoint:NSMakePoint(NSMinX(r), NSMaxY(r))
        toPoint:NSMakePoint(NSMinX(r), NSMaxY(r) - west) radius:west];
    [path lineToPoint:NSMakePoint(NSMinX(r), NSMinY(r) + west)];
    [path appendBezierPathWithArcFromPoint:NSMakePoint(NSMinX(r), NSMinY(r))
        toPoint:NSMakePoint(NSMinX(r) + west, NSMinY(r)) radius:west];
    [path closePath];
    return path;
}

// A shared drive drawn to scale: what the other system uses, the room it
// keeps, and LumenStep's part. It follows the chosen way of sharing.
@interface LISplit : LMSetupPane {
    LIShare *share;
    NSTextField *theirs, *ours, *usage;
    LMSpring divide;   // The other system's part of the whole, 0 to 1.
    NSTimeInterval requested;
}
- (id)initWithShare:(LIShare *)value;
// The choice changed.
- (void)follow;
@end
@implementation LISplit
static const CGFloat LISplitBar = LMSpace5, LISplitGap = LMSpace1, LISplitSwatch = LMSpace3;
- (id)initWithShare:(LIShare *)value {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    share = [value retain];
    theirs = [self label:share->system font:LMFont(LMTypeLabelSize, YES) role:LMSetupRoleInk];
    ours = [self label:LIText(@"app.product") font:LMFont(LMTypeLabelSize, YES) role:LMSetupRoleInk];
    usage = [self label:LISentence(LIFormat(@"share.inUse", share->system, LISize(share->used)))
                   font:LMFont(LMTypeLabelSize, NO) role:LMSetupRoleMuted];
    double part = share->size ? (double)share->keep / (double)share->size : 1;
    divide = (LMSpring){.value = part, .destination = part};
    return self;
}
- (void)dealloc { [share release]; [super dealloc]; }
- (void)follow {
    double part = share->size ? (double)share->keep / (double)share->size : 1;
    LMSpringTargetSpatial(&divide, part, LMMotionNow(), LMSpringSpatialDefault, 0.0005, LMReducedMotion());
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    return LIFormat(@"share.bar", share->system, LISize(share->keep), LISize([share room]));
}
- (CGFloat)heightForWidth:(CGFloat)width {
    return LISplitBar + LMSpace2 + LMTypeLabelHeight + LMSpace1
        + MAX(LMTypeLabelHeight, LMSetupTextHeight([usage stringValue], [usage font], width));
}
- (void)arrange {
    CGFloat width = NSWidth([self bounds]), y = LISplitBar + LMSpace2, inset = LISplitSwatch + LMSpace2;
    CGFloat half = floor(width / 2.0);
    BOOL rtl = LMViewIsRTL(self);
    [theirs setFrame:LMLogicalRect([self bounds], NSMakeRect(inset, y, half - inset, LMTypeLabelHeight), rtl)];
    [ours setFrame:LMLogicalRect([self bounds], NSMakeRect(half + inset, y, width - half - inset, LMTypeLabelHeight), rtl)];
    [self place:usage x:0 y:y + LMTypeLabelHeight + LMSpace1 width:width minimum:LMTypeLabelHeight];
}
- (void)drawRect:(NSRect)dirty {
    if (LMSpringAdvance(&divide, LMMotionNow())) LMRequestFrame(self, &requested);
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    NSRect b = [self bounds];
    CGFloat width = NSWidth(b), cap = LISplitBar / 2.0, inner = LMRadiusGroupInner;
    // Neither part may vanish, however the drive is divided.
    CGFloat edge = MIN(width - LISplitBar - LISplitGap, MAX(LISplitBar, round(width * divide.value)));
    CGFloat used = share->size ? MIN(edge, MAX(0, round(width * (double)share->used / (double)share->size))) : 0;
    unsigned kept = p.dark ? LMMixHex(p.controlBg, p.ink, 0.22) : LMMixHex(p.controlBg, p.ink, 0.14);
    unsigned filled = LMMixHex(kept, p.ink, p.dark ? 0.30 : 0.34);

    // The other system's part: outer end round, the end at the divide nearly square.
    NSRect left = LMLogicalRect(b, NSMakeRect(0, 0, edge, LISplitBar), rtl);
    NSBezierPath *shape = LISplitShape(left, cap, inner, rtl);
    [LMRawColor(kept) setFill]; [shape fill];
    if (used > 0) {
        [NSGraphicsContext saveGraphicsState];
        [shape addClip];
        [LMRawColor(filled) setFill];
        NSRectFill(LMLogicalRect(b, NSMakeRect(0, 0, used, LISplitBar), rtl));
        [NSGraphicsContext restoreGraphicsState];
    }
    NSRect right = LMLogicalRect(b, NSMakeRect(edge + LISplitGap, 0, width - edge - LISplitGap, LISplitBar), rtl);
    [LMRawColor(p.accentFill) setFill];
    [LISplitShape(right, inner, cap, rtl) fill];

    // A swatch beside each name, so the picture reads without its colors too.
    CGFloat y = LISplitBar + LMSpace2 + (LMTypeLabelHeight - LISplitSwatch) / 2.0, half = floor(width / 2.0);
    NSRect first = LMLogicalRect(b, NSMakeRect(0, y, LISplitSwatch, LISplitSwatch), rtl);
    NSRect second = LMLogicalRect(b, NSMakeRect(half, y, LISplitSwatch, LISplitSwatch), rtl);
    [LMRawColor(filled) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:first xRadius:LMRadiusGroupInner yRadius:LMRadiusGroupInner] fill];
    [LMRawColor(p.accentFill) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:second] fill];
}
@end

// Measured progress, named by what is happening.
@interface LIProgress : LMSetupPane {
    LMProgress *bar;
    NSTextField *stage, *amount;
}
- (void)setStage:(NSString *)text fraction:(double)fraction;
@end
@implementation LIProgress
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    stage = [self label:@"" font:LMFont(LMTypeHeadingSize, YES) role:LMSetupRoleInk];
    amount = [self label:@"" font:LMFont(LMTypeLabelSize, NO) role:LMSetupRoleMuted];
    bar = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [bar setWavy:YES];
    [self addSubview:bar];
    return self;
}
- (void)setStage:(NSString *)text fraction:(double)fraction {
    NSUInteger percent = (NSUInteger)MIN(100, MAX(0, floor(fraction * 100 + 0.0001)));
    BOOL milestone = ![[stage stringValue] isEqual:text];
    [stage setStringValue:text];
    [amount setStringValue:[NSString stringWithFormat:@"%lu%%", (unsigned long)percent]];
    [bar setCompleted:percent total:100 label:text];
    [bar setActive:YES];
    [bar setWorking:YES];
    // Speak each stage once. The percentage stays quiet.
    if (milestone) LMSetupAnnounce(stage, text);
}
- (void)arrange {
    CGFloat width = NSWidth([self bounds]);
    [stage setFrame:NSMakeRect(0, 0, width, LMTypeHeadingHeight)];
    [bar setFrame:NSMakeRect(0, LMTypeHeadingHeight + LMSpace4, width, LMSizeProgressHeight)];
    [amount setFrame:NSMakeRect(0, NSMaxY([bar frame]) + LMSpace2, width, LMTypeLabelHeight)];
}
@end

// A short form with a line under it for what is happening to the answer.
@interface LIFormPane : LMSetupPane {
    LMForm *form;
    LMSetupWaiting *waiting;
}
- (id)initWithForm:(LMForm *)value;
- (LMForm *)form;
- (void)setWaiting:(NSString *)reason;
@end
@implementation LIFormPane
- (id)initWithForm:(LMForm *)value {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    form = value;
    [self addSubview:form];
    waiting = [[[LMSetupWaiting alloc] initWithFrame:NSZeroRect] autorelease];
    [waiting setHidden:YES];
    [self addSubview:waiting];
    return self;
}
- (LMForm *)form { return form; }
- (void)setWaiting:(NSString *)reason {
    [waiting setReason:reason working:reason != nil];
    [waiting setHidden:reason == nil];
}
- (void)arrange {
    NSRect b = [self bounds];
    CGFloat line = LMSizeLoadingContainer + LMSpace2;
    [form setFrame:NSMakeRect(0, 0, NSWidth(b), MAX(1, NSHeight(b) - line))];
    [waiting setFrame:NSMakeRect(0, NSHeight(b) - LMSizeLoadingContainer, NSWidth(b), LMSizeLoadingContainer)];
}
@end
