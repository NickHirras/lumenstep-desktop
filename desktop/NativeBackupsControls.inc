// SPDX-License-Identifier: GPL-2.0-or-later
// Included inside desktop/LumenSettings.m.
// Implements System Settings -> Backups & Restore (page 22) per docs/hig/backups.md.

static unsigned long long backupBytes(NSDictionary *dict, NSString *key) {
    id raw = field(dict, key);
    if (!raw || ![raw respondsToSelector:@selector(unsignedLongLongValue)]) return 0ULL;
    long long signedVal = [raw respondsToSelector:@selector(longLongValue)] ? [raw longLongValue] : 0LL;
    return signedVal > 0 ? (unsigned long long)signedVal : 0ULL;
}

static NSString *backupFormatBytes(unsigned long long bytes) {
    if (bytes == 0) return @"0 MB";
    if (bytes >= 1000000000000ULL) return [NSString stringWithFormat:@"%.1f TB", (double)bytes / 1000000000000.0];
    if (bytes >= 1000000000ULL) return [NSString stringWithFormat:@"%.1f GB", (double)bytes / 1000000000.0];
    if (bytes >= 1000000ULL) return [NSString stringWithFormat:@"%.1f MB", (double)bytes / 1000000.0];
    unsigned long long kb = (bytes + 999ULL) / 1000ULL;
    return [NSString stringWithFormat:@"%llu KB", kb > 0 ? kb : 1ULL];
}

static NSString *backupHistoryNote(NSDictionary *info, BOOL personal) {
    if (!number(info, @"available")) {
        NSString *reason = text(info, @"reason");
        if ([reason length]) return reason;
        return personal ? @"File History is not available on this computer right now."
                        : @"File History is turned off in Preview.";
    }
    if (!number(info, @"local_enabled")) {
        return @"Paused · Existing earlier versions stay until removed.";
    }
    NSInteger count = number(info, @"snapshot_count");
    NSString *countStr = count == 1 ? @"1 snapshot" : [NSString stringWithFormat:@"%ld snapshots", (long)count];
    NSString *usedStr = backupFormatBytes(backupBytes(info, @"history_bytes"));
    NSMutableArray *parts = [NSMutableArray array];
    [parts addObject:@"Hourly for 24 hours, daily for 30 days"];
    NSString *oldest = text(info, @"oldest");
    NSString *latest = text(info, @"latest");
    if ([oldest length] && [latest length]) {
        [parts addObject:[NSString stringWithFormat:@"%@ to %@", oldest, latest]];
    } else if ([latest length]) {
        [parts addObject:[NSString stringWithFormat:@"Latest %@", latest]];
    }
    [parts addObject:countStr];
    [parts addObject:[NSString stringWithFormat:@"Using %@", usedStr]];
    return [parts componentsJoinedByString:@" · "];
}

static CGFloat backupTextHeight(NSString *str, NSFont *font, CGFloat width) {
    if (![str length]) return 0;
    return ceil([str boundingRectWithSize:NSMakeSize(MAX(1, width), CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin
        attributes:[NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName]].size.height);
}

static void backupDrawWrapped(NSString *str, NSRect rect, NSFont *font, NSColor *color, NSTextAlignment align) {
    if (![str length]) return;
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle new] autorelease];
    [para setAlignment:align];
    [para setLineBreakMode:NSLineBreakByWordWrapping];
    [str drawInRect:rect withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        color, NSForegroundColorAttributeName,
        para, NSParagraphStyleAttributeName, nil]];
}

static void backupDrawDriveGlyph(NSRect rect, unsigned int strokeHex, unsigned int fillHex) {
    [NSGraphicsContext saveGraphicsState];
    CGFloat x = NSMinX(rect), y = NSMinY(rect), w = NSWidth(rect), h = NSHeight(rect);
    NSRect body = NSMakeRect(x + w * 0.14, y + h * 0.24, w * 0.72, h * 0.52);
    NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:body xRadius:3 yRadius:3];
    [LMRawColor(fillHex) setFill];
    [box fill];
    [LMRawColor(strokeHex) setStroke];
    [box setLineWidth:1.6];
    [box stroke];
    CGFloat slotY = y + h * 0.58;
    NSBezierPath *line = [NSBezierPath bezierPath];
    [line moveToPoint:NSMakePoint(x + w * 0.22, slotY)];
    [line lineToPoint:NSMakePoint(x + w * 0.78, slotY)];
    [line setLineWidth:1.3];
    [line stroke];
    [LMRawColor(strokeHex) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x + w * 0.68, y + h * 0.635, w * 0.08, h * 0.08)] fill];
    [NSGraphicsContext restoreGraphicsState];
}

static void backupDrawLockGlyph(NSRect rect, unsigned int inkHex) {
    [NSGraphicsContext saveGraphicsState];
    CGFloat x = NSMinX(rect), y = NSMinY(rect), w = NSWidth(rect), h = NSHeight(rect);
    NSColor *ink = LMRawColor(inkHex);
    [ink setStroke];
    NSBezierPath *shackle = [NSBezierPath bezierPath];
    [shackle setLineWidth:1.4];
    [shackle appendBezierPathWithArcWithCenter:NSMakePoint(x + w * 0.5, y + h * 0.42)
                                        radius:w * 0.22 startAngle:180 endAngle:360 clockwise:NO];
    [shackle stroke];
    NSRect body = NSMakeRect(x + w * 0.2, y + h * 0.42, w * 0.6, h * 0.46);
    NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:body xRadius:2 yRadius:2];
    [box setLineWidth:1.4];
    [box stroke];
    [ink setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x + w * 0.43, y + h * 0.58, w * 0.14, h * 0.14)] fill];
    [NSGraphicsContext restoreGraphicsState];
}

static void backupDrawWarningTriangle(NSRect rect, unsigned int hex) {
    [NSGraphicsContext saveGraphicsState];
    CGFloat x = NSMinX(rect), y = NSMinY(rect), w = NSWidth(rect), h = NSHeight(rect);
    NSBezierPath *tri = [NSBezierPath bezierPath];
    [tri moveToPoint:NSMakePoint(x + w * 0.5, y + h * 0.1)];
    [tri lineToPoint:NSMakePoint(x + w * 0.92, y + h * 0.88)];
    [tri lineToPoint:NSMakePoint(x + w * 0.08, y + h * 0.88)];
    [tri closePath];
    [tri setLineWidth:1.5];
    [tri setLineJoinStyle:NSRoundLineJoinStyle];
    NSColor *ink = LMRawColor(hex);
    [ink setStroke];
    [tri stroke];
    [ink setFill];
    NSRectFill(NSMakeRect(x + w * 0.46, y + h * 0.36, MAX(1.5, w * 0.08), h * 0.28));
    NSRectFill(NSMakeRect(x + w * 0.46, y + h * 0.70, MAX(1.5, w * 0.08), MAX(1.5, h * 0.08)));
    [NSGraphicsContext restoreGraphicsState];
}

@interface BackupHealthView : NSView {
    NSString *scrubState;
    NSString *checkedDate;
    NSInteger errors;
    CGFloat textScale;
    BOOL rtl;
}
- (void)configure:(NSDictionary *)scrub scale:(CGFloat)s rtl:(BOOL)rightToLeft;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
@end

@implementation BackupHealthView
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [scrubState release];
    [checkedDate release];
    [super dealloc];
}
- (void)configure:(NSDictionary *)scrub scale:(CGFloat)s rtl:(BOOL)rightToLeft {
    [scrubState release]; scrubState = [text(scrub, @"state") copy];
    [checkedDate release]; checkedDate = [text(scrub, @"checked") copy];
    errors = number(scrub, @"errors");
    textScale = MAX(1.0, s);
    rtl = rightToLeft;
    [self setNeedsDisplay:YES];
}
- (BOOL)hasWarning {
    return [scrubState isEqual:@"warning"] || errors > 0;
}
- (NSString *)displayLine {
    if ([self hasWarning]) {
        if (errors == 1) return @"Drive integrity check found 1 problem. Back up your files right away.";
        if (errors > 1) return [NSString stringWithFormat:@"Drive integrity check found %ld problems. Back up your files right away.", (long)errors];
        return @"Drive integrity check reported a problem. Back up your files right away.";
    }
    if ([scrubState isEqual:@"healthy"]) {
        if ([checkedDate length]) return [NSString stringWithFormat:@"Drive integrity verified %@", checkedDate];
        return @"Drive integrity verified";
    }
    return @"Drive integrity check runs automatically every month.";
}
- (NSString *)accessibilityLabel {
    return [self displayLine];
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s {
    CGFloat sc = MAX(1.0, s);
    CGFloat iconW = [self hasWarning] ? (18.0 + LMSpace2) : 0;
    CGFloat avail = MAX(60, width - iconW);
    return MAX(ceil(LMTypeLabelHeight * sc), backupTextHeight([self displayLine], LMFont(LMTypeCaptionSize * sc, [self hasWarning]), avail)) + LMSpace1;
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    BOOL warn = [self hasWarning];
    NSFont *font = LMFont(LMTypeCaptionSize * textScale, warn);
    NSString *line = [self displayLine];
    CGFloat iconSide = warn ? 16.0 : 0;
    CGFloat lead = warn ? (iconSide + LMSpace2) : 0;
    CGFloat textW = MAX(40, NSWidth(b) - lead);
    CGFloat th = backupTextHeight(line, font, textW);
    CGFloat y = floor((NSHeight(b) - th) / 2.0);
    if (warn) {
        NSRect iconRect = LMLogicalRect(b, NSMakeRect(0, floor((NSHeight(b) - iconSide) / 2.0), iconSide, iconSide), rtl);
        backupDrawWarningTriangle(iconRect, p.critical);
    }
    NSRect textRect = LMLogicalRect(b, NSMakeRect(lead, MAX(0, y), textW, th + 2), rtl);
    backupDrawWrapped(line, textRect, font, LMRawColor(warn ? p.critical : p.muted),
        rtl ? NSRightTextAlignment : NSLeftTextAlignment);
}
@end

@interface BackupDriveCard : NSView {
    NSString *driveName;
    NSString *lastBackup;
    NSString *jobStatus;
    BOOL connected;
    BOOL encrypted;
    BOOL locked;
    BOOL passwordSaved;
    BOOL busy;
    unsigned long long usedBytes;
    unsigned long long totalBytes;
    NSInteger jobCompleted;
    NSInteger jobTotal;
    NSButton *primaryBtn;
    NSButton *browseBtn;
    NSButton *forgetBtn;
    LMProgress *progressBar;
    CGFloat textScale;
    BOOL rtl;
}
- (void)configureDrive:(NSDictionary *)drive
                   job:(NSDictionary *)job
               primary:(NSButton *)primary
                browse:(NSButton *)browse
                forget:(NSButton *)forget
                 scale:(CGFloat)s
                   rtl:(BOOL)rightToLeft;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
- (void)layoutControls;
@end

@implementation BackupDriveCard
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    progressBar = [[LMProgress alloc] initWithFrame:NSZeroRect];
    [self addSubview:progressBar];
    textScale = 1.0;
    return self;
}
- (void)dealloc {
    [driveName release];
    [lastBackup release];
    [jobStatus release];
    [primaryBtn release];
    [browseBtn release];
    [forgetBtn release];
    [progressBar release];
    [super dealloc];
}
- (NSArray *)actionButtons {
    NSMutableArray *list = [NSMutableArray array];
    if (primaryBtn) [list addObject:primaryBtn];
    if (browseBtn) [list addObject:browseBtn];
    if (forgetBtn) [list addObject:forgetBtn];
    return list;
}
- (CGFloat)buttonWidth:(NSButton *)btn {
    if (!btn) return 0;
    NSFont *f = LMFont(LMTypeLabelSize * textScale, NO);
    CGFloat w = ceil([f widthOfString:[btn title] ?: @""]) + LMSpace6;
    return MAX(round(88.0 * textScale), w);
}
- (NSString *)statusSubtitle {
    if (busy && [jobStatus length]) return jobStatus;
    if (!connected) return [lastBackup length]
        ? [NSString stringWithFormat:@"Not connected · Backs up when plugged in · Last backup %@", lastBackup]
        : @"Not connected · Backs up automatically when plugged in";
    if (encrypted && locked && passwordSaved) return [lastBackup length]
        ? [NSString stringWithFormat:@"Connected · Automatic backups on · Last backup %@", lastBackup]
        : @"Connected · Automatic backups on";
    if (encrypted && locked) return [lastBackup length]
        ? [NSString stringWithFormat:@"Locked · Last backup %@", lastBackup]
        : @"Locked";
    if ([lastBackup length]) return [NSString stringWithFormat:@"Connected · Automatic backups on · Last backup %@", lastBackup];
    return @"Connected · Ready for first backup";
}
- (void)configureDrive:(NSDictionary *)drive
                   job:(NSDictionary *)job
               primary:(NSButton *)primary
                browse:(NSButton *)browse
                forget:(NSButton *)forget
                 scale:(CGFloat)s
                   rtl:(BOOL)rightToLeft {
    [driveName release]; driveName = [([text(drive, @"name") length] ? text(drive, @"name") : @"Backup Drive") copy];
    [lastBackup release]; lastBackup = [text(drive, @"last_backup") copy];
    connected = number(drive, @"connected");
    encrypted = number(drive, @"encrypted");
    locked = number(drive, @"locked");
    passwordSaved = number(drive, @"password_saved");
    usedBytes = backupBytes(drive, @"used_bytes");
    totalBytes = backupBytes(drive, @"total_bytes");
    busy = [job count] > 0;
    [jobStatus release]; jobStatus = [text(job, @"status") copy];
    jobCompleted = number(job, @"completed");
    jobTotal = number(job, @"total");
    textScale = MAX(1.0, s);
    rtl = rightToLeft;

    for (NSButton *old in [self actionButtons]) {
        if (old != primary && old != browse && old != forget) [old removeFromSuperview];
    }
    [primaryBtn release]; primaryBtn = [primary retain];
    [browseBtn release]; browseBtn = [browse retain];
    [forgetBtn release]; forgetBtn = [forget retain];
    for (NSButton *btn in [self actionButtons]) {
        if ([btn superview] != self) [self addSubview:btn];
    }
    [progressBar setHidden:!busy];
    if (busy) {
        [progressBar setCompleted:(NSUInteger)MAX(0, jobCompleted) total:(NSUInteger)MAX(0, jobTotal) label:jobStatus ?: @"Backing up…"];
        [progressBar setWorking:!number(job, @"stopping")];
        [progressBar setActive:YES];
    } else {
        [progressBar setActive:NO];
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    NSString *lock = encrypted ? (locked ? (passwordSaved ? @"Password-protected, saved for automatic backups" : @"Password-protected, locked") : @"Password-protected") : @"Not password-protected";
    return [NSString stringWithFormat:@"%@. %@. %@", driveName ?: @"Backup Drive", lock, [self statusSubtitle]];
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s {
    CGFloat sc = MAX(1.0, s);
    CGFloat pad = LMSpace4;
    CGFloat innerW = MAX(80, width - pad * 2);
    CGFloat iconSide = round(38.0 * MIN(sc, 1.3));
    CGFloat textX = iconSide + LMSpace3;
    CGFloat textW = MAX(60, innerW - textX);
    CGFloat titleH = backupTextHeight(driveName, LMFont(LMTypeBodySize * sc, YES), textW);
    CGFloat badgeH = encrypted ? (ceil(LMTypeCaptionHeight * sc) + LMSpace1) : 0;
    CGFloat subH = backupTextHeight([self statusSubtitle], LMFont(LMTypeCaptionSize * sc, NO), textW);
    CGFloat headH = MAX(iconSide, titleH + (badgeH ? LMSpace1 + badgeH : 0) + LMSpace1 + subH);
    CGFloat y = pad + headH;
    if (totalBytes > 0) {
        y += LMSpace3 + 8 + LMSpace2 + ceil(LMTypeCaptionHeight * sc);
    }
    if (busy) {
        y += LMSpace3 + LMSizeProgressHeight;
    }
    NSArray *btns = [self actionButtons];
    if ([btns count]) {
        CGFloat btnH = MAX(LMSizeTarget, ceil(LMTypeLabelHeight * sc) + LMSpace2);
        CGFloat rowX = 0;
        NSInteger rows = 1;
        for (NSButton *b in btns) {
            CGFloat bw = MIN(innerW, [self buttonWidth:b]);
            if (rowX > 0 && rowX + bw > innerW) {
                rows++;
                rowX = bw + LMSpace2;
            } else {
                rowX += bw + LMSpace2;
            }
        }
        y += LMSpace3 + rows * btnH + (rows - 1) * LMSpace2;
    }
    return ceil(y + pad);
}
- (void)layoutControls {
    NSRect b = [self bounds];
    CGFloat pad = LMSpace4;
    CGFloat innerW = MAX(80, NSWidth(b) - pad * 2);
    CGFloat iconSide = round(38.0 * MIN(textScale, 1.3));
    CGFloat textX = iconSide + LMSpace3;
    CGFloat textW = MAX(60, innerW - textX);
    CGFloat titleH = backupTextHeight(driveName, LMFont(LMTypeBodySize * textScale, YES), textW);
    CGFloat badgeH = encrypted ? (ceil(LMTypeCaptionHeight * textScale) + LMSpace1) : 0;
    CGFloat subH = backupTextHeight([self statusSubtitle], LMFont(LMTypeCaptionSize * textScale, NO), textW);
    CGFloat headH = MAX(iconSide, titleH + (badgeH ? LMSpace1 + badgeH : 0) + LMSpace1 + subH);
    CGFloat y = pad + headH;
    if (totalBytes > 0) {
        y += LMSpace3 + 8 + LMSpace2 + ceil(LMTypeCaptionHeight * textScale);
    }
    if (busy) {
        y += LMSpace3;
        [progressBar setFrame:NSMakeRect(pad, y, innerW, LMSizeProgressHeight)];
        y += LMSizeProgressHeight;
    }
    NSArray *btns = [self actionButtons];
    if ([btns count]) {
        y += LMSpace3;
        CGFloat btnH = MAX(LMSizeTarget, ceil(LMTypeLabelHeight * textScale) + LMSpace2);
        CGFloat rowX = 0;
        for (NSButton *btn in btns) {
            CGFloat bw = MIN(innerW, [self buttonWidth:btn]);
            if (rowX > 0 && rowX + bw > innerW) {
                rowX = 0;
                y += btnH + LMSpace2;
            }
            NSRect r = LMLogicalRect(b, NSMakeRect(pad + rowX, y, bw, btnH), rtl);
            [btn setFrame:r];
            rowX += bw + LMSpace2;
        }
    }
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self layoutControls];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    [self layoutControls];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self layoutControls];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    CGFloat pad = LMSpace4;
    CGFloat innerW = MAX(80, NSWidth(b) - pad * 2);
    CGFloat iconSide = round(38.0 * MIN(textScale, 1.3));
    NSRect chip = LMLogicalRect(b, NSMakeRect(pad, pad, iconSide, iconSide), rtl);
    unsigned int chipBg = LMMixHex(p.controlBg, connected ? p.accentFill : p.muted, p.dark ? 0.24 : 0.12);
    [LMRawColor(chipBg) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:chip xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    backupDrawDriveGlyph(NSInsetRect(chip, 5, 5), connected ? p.accentText : p.muted, p.controlBg);

    CGFloat textX = pad + iconSide + LMSpace3;
    CGFloat textW = MAX(60, innerW - iconSide - LMSpace3);
    NSTextAlignment align = rtl ? NSRightTextAlignment : NSLeftTextAlignment;
    NSFont *titleFont = LMFont(LMTypeBodySize * textScale, YES);
    NSFont *capFont = LMFont(LMTypeCaptionSize * textScale, NO);
    CGFloat curY = pad;
    CGFloat titleH = backupTextHeight(driveName, titleFont, textW);
    backupDrawWrapped(driveName, LMLogicalRect(b, NSMakeRect(textX, curY, textW, titleH + 2), rtl),
        titleFont, LMRawColor(p.ink), align);
    curY += titleH;
    if (encrypted) {
        curY += LMSpace1;
        NSString *badgeLabel = (locked && !passwordSaved) ? @"Locked · Password-protected" : @"Password-protected";
        CGFloat bh = ceil(LMTypeCaptionHeight * textScale) + LMSpace1;
        CGFloat iconS = round(12.0 * MIN(textScale, 1.3));
        CGFloat maxLabelW = MAX(1, textW - iconS - LMSpace3);
        if (ceil([capFont widthOfString:badgeLabel]) > maxLabelW) badgeLabel = @"Password-protected";
        if (ceil([capFont widthOfString:badgeLabel]) > maxLabelW) badgeLabel = @"Protected";
        CGFloat bw = MIN(textW, iconS + LMSpace1 + ceil([capFont widthOfString:badgeLabel]) + LMSpace3);
        NSRect pill = LMLogicalRect(b, NSMakeRect(textX, curY, bw, bh), rtl);
        unsigned int pillBg = LMMixHex(p.controlBg, p.accentFill, p.dark ? 0.2 : 0.1);
        [LMRawColor(pillBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:bh / 2.0 yRadius:bh / 2.0] fill];
        NSRect lockRect = LMLogicalRect(pill, NSMakeRect(NSMinX(pill) + LMSpace1 + 1, NSMinY(pill) + floor((bh - iconS) / 2.0), iconS, iconS), rtl);
        backupDrawLockGlyph(lockRect, p.accentText);
        NSRect labelRect = LMLogicalRect(pill, NSMakeRect(NSMinX(pill) + LMSpace1 + iconS + LMSpace1, NSMinY(pill) + 1,
            MAX(1, NSWidth(pill) - iconS - LMSpace3), bh), rtl);
        backupDrawWrapped(badgeLabel, labelRect, capFont, LMRawColor(p.accentText), align);
        curY += bh;
    }
    curY += LMSpace1;
    NSString *sub = [self statusSubtitle];
    CGFloat subH = backupTextHeight(sub, capFont, textW);
    backupDrawWrapped(sub, LMLogicalRect(b, NSMakeRect(textX, curY, textW, subH + 2), rtl),
        capFont, LMRawColor(p.muted), align);
    CGFloat headBottom = pad + MAX(iconSide, (curY + subH) - pad);

    if (totalBytes > 0) {
        CGFloat barY = headBottom + LMSpace3;
        NSRect track = NSMakeRect(pad, barY, innerW, 8);
        NSBezierPath *trackPath = [NSBezierPath bezierPathWithRoundedRect:track xRadius:4 yRadius:4];
        [LMRawColor(p.track) setFill];
        [trackPath fill];
        double ratio = (double)usedBytes / (double)totalBytes;
        if (ratio < 0) ratio = 0;
        if (ratio > 1) ratio = 1;
        CGFloat fillW = ratio > 0 ? MAX(8, round(innerW * ratio)) : 0;
        if (fillW > 0) {
            [NSGraphicsContext saveGraphicsState];
            [trackPath addClip];
            unsigned int fillHex = ratio >= 0.9 ? p.warning : p.accentFill;
            NSRect filled = LMLogicalRect(track, NSMakeRect(NSMinX(track), NSMinY(track), MIN(innerW, fillW), 8), rtl);
            [LMRawColor(fillHex) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:filled xRadius:4 yRadius:4] fill];
            [NSGraphicsContext restoreGraphicsState];
        }
        NSString *spaceText = [NSString stringWithFormat:@"%@ of %@ used",
            backupFormatBytes(usedBytes), backupFormatBytes(totalBytes)];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            capFont, NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        CGFloat textY = barY + 8 + LMSpace2;
        CGFloat tw = ceil([capFont widthOfString:spaceText]);
        CGFloat drawX = rtl ? (pad + innerW - MIN(innerW, tw)) : pad;
        LMDrawTabularString(spaceText, NSMakePoint(drawX, textY), attrs);
    }
}
@end

static void backupCollectButtons(NSView *root, NSWindow *window, NSMutableArray *out) {
    if (!root || [root isHidden]) return;
    if ([root isKindOfClass:[NSButton class]]) {
        NSButton *btn = (NSButton *)root;
        CGFloat winH = NSHeight([[window contentView] bounds]);
        NSRect wr = [btn convertRect:[btn bounds] toView:nil];
        [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [btn title] ?: @"", @"title",
            [NSNumber numberWithBool:[btn isEnabled]], @"enabled",
            [NSNumber numberWithBool:[btn state] == NSOnState], @"checked",
            [NSNumber numberWithBool:[window firstResponder] == btn], @"focused",
            [NSArray arrayWithObjects:
                [NSNumber numberWithInt:(int)llround(NSMidX(wr))],
                [NSNumber numberWithInt:(int)llround(winH - NSMidY(wr))],
                [NSNumber numberWithInt:(int)llround(NSWidth(wr))],
                [NSNumber numberWithInt:(int)llround(NSHeight(wr))], nil], @"frame", nil]];
        return;
    }
    for (NSView *sub in [root subviews]) backupCollectButtons(sub, window, out);
}

static void backupCollectPopups(NSView *root, NSMutableArray *out) {
    if (!root || [root isHidden]) return;
    if ([root isKindOfClass:[NSPopUpButton class]]) {
        NSPopUpButton *pop = (NSPopUpButton *)root;
        [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [pop itemTitles] ?: [NSArray array], @"items",
            [pop titleOfSelectedItem] ?: @"", @"selected", nil]];
        return;
    }
    for (NSView *sub in [root subviews]) backupCollectPopups(sub, out);
}

static void backupCollectFields(NSView *root, NSWindow *window, NSMutableArray *out) {
    if (!root || [root isHidden]) return;
    if ([root isKindOfClass:[NSTextField class]]) {
        NSTextField *tf = (NSTextField *)root;
        if ([tf isEditable]) {
            CGFloat winH = NSHeight([[window contentView] bounds]);
            NSRect wr = [tf convertRect:[tf bounds] toView:nil];
            [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:[tf isEnabled]], @"enabled",
                [NSArray arrayWithObjects:
                    [NSNumber numberWithInt:(int)llround(NSMidX(wr))],
                    [NSNumber numberWithInt:(int)llround(winH - NSMidY(wr))],
                    [NSNumber numberWithInt:(int)llround(NSWidth(wr))],
                    [NSNumber numberWithInt:(int)llround(NSHeight(wr))], nil], @"frame", nil]];
            return;
        }
    }
    for (NSView *sub in [root subviews]) backupCollectFields(sub, window, out);
}

static NSDictionary *backupsSheetTestInfo(NSWindow *window) {
    LMReview *active = [LMReview activeIn:window];
    if (!active) return nil;
    NSMutableArray *buttons = [NSMutableArray array];
    NSMutableArray *popups = [NSMutableArray array];
    NSMutableArray *fields = [NSMutableArray array];
    backupCollectButtons(active, window, buttons);
    backupCollectPopups(active, popups);
    backupCollectFields(active, window, fields);
    NSString *title = [active accessibilityLabel] ?: @"";
    NSString *body = [active accessibilityHelp] ?: @"";
    id resp = [window firstResponder];
    if ([resp isKindOfClass:[NSText class]]) resp = [(NSText *)resp delegate];
    NSString *focusedTitle = [resp isKindOfClass:[NSButton class]] ? ([resp title] ?: @"") : @"";
    return [NSDictionary dictionaryWithObjectsAndKeys:
        title, @"title",
        body, @"explanation",
        focusedTitle, @"focusedButton",
        [NSNumber numberWithBool:[active isKindOfClass:[LMFormSheet class]]], @"isForm",
        buttons, @"buttons",
        popups, @"popups",
        fields, @"fields", nil];
}

@interface SettingsView (BackupsRestoreInternal)
- (void)backupsOpenMilestoneSheet;
- (void)backupsOpenSetupSheet;
- (void)backupsOpenUnlockSheet;
- (void)backupsOpenForgetReview;
- (void)backupsOpenFreeSpaceReview;
@end

@implementation SettingsView (BackupsRestore)

- (void)backupsPage {
    NSDictionary *info = field(state, @"backups");
    BOOL loaded = number(info, @"loaded");
    BOOL personal = number(state, @"personal");
    BOOL available = loaded && number(info, @"available");
    BOOL localOn = available && number(info, @"local_enabled");

    // 1. File History (On this computer)
    [self heading:@"File History"];
    NSSwitch *enabledSwitch = [self check:@"Keep file history on this computer"
                                   detail:@"On this computer · Protects against mistakes and deleted files"
                                      key:@"backups.enabled"
                                       on:localOn];
    [enabledSwitch setEnabled:available && !number(info, @"busy")];
    if (available) {
        NSButton *browseBtn = [self button:@"Browse File History…" key:@"backups.browseHistory"];
        NSButton *milestoneBtn = [self button:@"Save Milestone…" key:@"backups.milestone"];
        [milestoneBtn setEnabled:localOn && !number(info, @"busy")];
        [self buttons:[NSArray arrayWithObjects:browseBtn, milestoneBtn, nil]];
    }

    // 2. Backup Drive (Off this computer)
    [self heading:@"Backup Drive"];
    NSDictionary *drive = field(info, @"backup_drive");
    BOOL configured = number(drive, @"configured");
    if (!configured) {
        [self help:@"Local File History protects against mistakes, not a broken or lost computer. Pair a removable drive to keep encrypted copies off this computer."];
        NSButton *setupBtn = [self button:@"Set Up Backup Drive…" key:@"backups.setupDrive"];
        [setupBtn setEnabled:available && !number(info, @"busy")];
        [self buttons:[NSArray arrayWithObject:setupBtn]];
    } else {
        NSDictionary *job = field(info, @"job");
        BOOL jobRunning = [job count] > 0;
        NSButton *primaryBtn = [self button:jobRunning ? @"Cancel" : @"Back Up Now"
                                        key:jobRunning ? @"backups.cancelJob" : @"backups.runNow"];
        [primaryBtn setEnabled:jobRunning || (number(drive, @"connected") && !number(info, @"busy"))];
        NSButton *browseBtn = [self button:@"Browse Backup…" key:@"backups.browseDrive"];
        [browseBtn setEnabled:number(drive, @"connected") && !jobRunning];
        NSButton *forgetBtn = [self button:@"Forget Drive…" key:@"backups.forgetDrive"];
        [forgetBtn setEnabled:!jobRunning];

        if (!backupsCard) backupsCard = [BackupDriveCard new];
        [backupsCard configureDrive:drive job:job primary:primaryBtn browse:browseBtn forget:forgetBtn scale:scale rtl:rtl];
        LMPreferenceRow *cardRow = [form addRow:nil controls:[NSArray arrayWithObject:backupsCard]];
        cardRow->noteInside = YES;
        cardRow->gap = LMSpace4;
        [nextControls setObject:backupsCard forKey:@"backups.drive"];
        [cardRows addObject:cardRow];
    }

    // 3. Space and Excluded Folders
    [self heading:@"Space and Excluded Folders"];
    NSArray *excluded = field(info, @"excluded");
    if ([excluded count]) {
        for (NSString *path in excluded) {
            NSString *key = [@"backups.removeExcluded." stringByAppendingString:path];
            SettingsObjectButton *remove = [self control:[SettingsObjectButton class] key:key];
            [remove setTitle:@"Remove"];
            [remove setEnabled:available && !number(info, @"busy")];
            [remove setToolTip:[NSString stringWithFormat:@"Include %@ in File History again", path]];
            LMPreferenceRow *er = [form addRow:[path stringByAbbreviatingWithTildeInPath]
                                      controls:[NSArray arrayWithObject:remove]];
            er->hugControls = YES;
            er->gap = LMSpace3;
        }
    }
    NSArray *autoExcluded = field(info, @"auto_excluded");
    NSString *autoList = [autoExcluded count]
        ? [autoExcluded componentsJoinedByString:@", "]
        : @"Caches, Trash, Containers, Downloaded AI models, Virtual machines";
    [self help:[NSString stringWithFormat:@"Automatically excluded: %@", autoList]];
    NSButton *addBtn = [self button:@"Add Folder…" key:@"backups.addExcluded"];
    [addBtn setEnabled:available && !number(info, @"busy")];
    NSButton *freeBtn = [self button:@"Free Up Space…" key:@"backups.freeSpace"];
    [freeBtn setEnabled:available && !number(info, @"busy") && backupBytes(info, @"history_bytes") > 0];
    [self buttons:[NSArray arrayWithObjects:addBtn, freeBtn, nil]];

    // 4. System Restore and Drive Health
    [self heading:@"System Restore and Drive Health"];
    [self row:@"Saved copies of the system"
       detail:@"Roll back apps, updates, and system-wide settings without touching your personal files."];
    NSButton *restoreBtn = [self button:@"Open Restore LumenStep…" key:@"backups.openRestore"];
    [self buttons:[NSArray arrayWithObject:restoreBtn]];
    if (!backupsHealth) backupsHealth = [BackupHealthView new];
    [backupsHealth configure:field(info, @"scrub") scale:scale rtl:rtl];
    LMPreferenceRow *healthRow = [form addRow:nil controls:[NSArray arrayWithObject:backupsHealth]];
    healthRow->ungrouped = YES;
    healthRow->gap = LMSpace3;
    [nextControls setObject:backupsHealth forKey:@"backups.health"];
    backupsHealthRow = healthRow;
    (void)personal;
}

- (void)backupsPlaceNotes:(NSMutableSet *)now {
    NSDictionary *info = field(state, @"backups");
    BOOL loaded = number(info, @"loaded");
    BOOL personal = number(state, @"personal");
    NSString *summary = loaded ? backupHistoryNote(info, personal) : @"Checking File History…";
    [self say:summary error:NO under:@"backups.enabled" now:now];
    if (number(info, @"paused_battery_saver")) {
        [self say:@"Automatic backup paused while Battery Saver is active." error:NO under:@"backups.drive" now:now];
    }
    NSString *err = text(info, @"error");
    NSString *note = text(info, @"note");
    if ([err length]) {
        NSString *target = [nextControls objectForKey:@"backups.drive"] ? @"backups.drive" : @"backups.enabled";
        [self say:err error:YES under:target now:now];
    } else if ([note length]) {
        NSString *target = [nextControls objectForKey:@"backups.drive"] ? @"backups.drive" : @"backups.enabled";
        [self say:note error:NO under:target now:now];
    }
}

- (void)backupsAction:(NSString *)key sender:(NSControl *)sender {
    if ([key isEqual:@"backups.enabled"]) {
        BOOL on = [(NSSwitch *)sender state] == NSOnState;
        [self send:@"backups.setEnabled" value:[NSNumber numberWithBool:on] from:key];
        return;
    }
    if ([key isEqual:@"backups.browseHistory"]) {
        [self send:@"backups.browseHistory" value:[NSNull null] from:key];
        return;
    }
    if ([key isEqual:@"backups.milestone"]) {
        [self backupsOpenMilestoneSheet];
        return;
    }
    if ([key isEqual:@"backups.setupDrive"]) {
        [self backupsOpenSetupSheet];
        return;
    }
    if ([key isEqual:@"backups.runNow"]) {
        NSDictionary *drive = field(field(state, @"backups"), @"backup_drive");
        if (number(drive, @"encrypted") && number(drive, @"locked") && !number(drive, @"password_saved")) {
            [self backupsOpenUnlockSheet];
        } else {
            [self send:@"backups.runNow" value:[NSDictionary dictionary] from:key];
        }
        return;
    }
    if ([key isEqual:@"backups.cancelJob"]) {
        [self send:@"backups.cancelJob" value:[NSNull null] from:key];
        return;
    }
    if ([key isEqual:@"backups.browseDrive"]) {
        NSDictionary *drive = field(field(state, @"backups"), @"backup_drive");
        [self send:@"backups.browseDrive" value:text(drive, @"mount_path") from:key];
        return;
    }
    if ([key isEqual:@"backups.forgetDrive"]) {
        [self backupsOpenForgetReview];
        return;
    }
    if ([key isEqual:@"backups.addExcluded"]) {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        [panel setTitle:@"Exclude Folder from File History"];
        [panel setCanChooseDirectories:YES];
        [panel setCanChooseFiles:NO];
        [panel setAllowsMultipleSelection:NO];
        [panel setNameFieldStringValue:@""];
        [(NSButton *)[[panel contentView] viewWithTag:NSFileHandlingPanelOKButton] setTitle:@"Exclude Folder"];
        NSInteger res = [panel runModalForDirectory:NSHomeDirectory() file:nil types:nil relativeToWindow:[self window]];
        if (res == NSOKButton && [[panel filenames] count]) {
            [self send:@"backups.addExcluded" value:[[panel filenames] firstObject] from:key];
        }
        return;
    }
    if ([key hasPrefix:@"backups.removeExcluded."]) {
        NSString *path = [key substringFromIndex:[@"backups.removeExcluded." length]];
        [self send:@"backups.removeExcluded" value:path from:@"backups.addExcluded"];
        return;
    }
    if ([key isEqual:@"backups.freeSpace"]) {
        [self backupsOpenFreeSpaceReview];
        return;
    }
    if ([key isEqual:@"backups.openRestore"]) {
        [self send:@"backups.openRestore" value:[NSNull null] from:key];
        return;
    }
}

- (void)backupsOpenMilestoneSheet {
    if (decision || sheet || pairingSheet || [LMReview activeIn:[self window]]) return;
    LMFormSheet *asked = [LMFormSheet presentFormIn:[self window] header:0
        title:@"Save Milestone"
        explanation:@"Manual milestones stay until you remove them or free up space."
        confirm:@"Save Milestone"
        target:self action:@selector(backupsMilestoneAnswered:)];
    if (!asked) return;
    [asked setConstructive:YES];
    [asked addField:@"label" label:@"Milestone label" required:YES value:@""
               help:@"For example, “Before tax filing” or “Finished draft”."
             remedy:@"Enter a short label for this milestone."];
    [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    [asked focusFieldForKey:@"label" selectingRange:NSMakeRange(0, 0)];
    [self layoutPanes];
}

- (void)backupsMilestoneAnswered:(LMFormSheet *)asked {
    if (![asked confirmed]) {
        [self layoutPanes];
        return;
    }
    NSString *label = [[asked stringForKey:@"label"] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([label length]) [self send:@"backups.createMilestone" value:label from:@"backups.milestone"];
    [self layoutPanes];
}

- (void)backupsOpenSetupSheet {
    if (decision || sheet || pairingSheet || [LMReview activeIn:[self window]]) return;
    NSArray *drives = field(field(state, @"backups"), @"removable_drives");
    if (![drives count]) {
        LMReview *none = [LMReview presentIn:[self window] header:0
            title:@"No Removable Drive Connected"
            explanation:@"Plug in a removable drive to set it up as a Backup Drive. Internal drives are never listed here."
            confirm:nil target:self action:@selector(backupsNoopReview:)];
        [none setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
        [self layoutPanes];
        return;
    }
    LMFormSheet *asked = [LMFormSheet presentFormIn:[self window] header:0
        title:@"Set Up Backup Drive"
        explanation:@"Only removable drives are shown. Choosing a drive here prepares a review before anything is erased."
        confirm:@"Continue…"
        target:self action:@selector(backupsSetupFormAnswered:)];
    if (!asked) return;
    [asked setConstructive:YES];
    [asked setValidator:self];
    NSPopUpButton *driveMenu = [[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    for (NSDictionary *d in drives) {
        NSString *name = text(d, @"name");
        NSString *sizeStr = backupFormatBytes(backupBytes(d, @"size_bytes"));
        NSString *title = [sizeStr length] ? [NSString stringWithFormat:@"%@ (%@)", name, sizeStr] : name;
        [driveMenu addItemWithTitle:title];
        [[driveMenu lastItem] setRepresentedObject:d];
    }
    if ([driveMenu numberOfItems] > 0) [driveMenu selectItemAtIndex:0];
    [asked addControl:@"device" label:@"Removable drive" control:driveMenu
                 help:@"Internal drives and the drive running LumenStep are never shown."];
    [asked addField:@"name" label:@"Backup name" required:YES value:@"LumenStep Backup"
               help:@"Shown in Files and Backups & Restore when this drive is plugged in."
             remedy:@"Enter a name for this backup drive."];
    NSButton *lockCheck = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [lockCheck setButtonType:NSSwitchButton];
    [lockCheck setTitle:@"Lock backup drive with a password"];
    [lockCheck setState:NSOnState];
    [lockCheck setTarget:self];
    [lockCheck setAction:@selector(backupsEncryptToggled:)];
    [asked addControl:@"encrypt" label:@"Protection" control:lockCheck
                 help:@"Recommended. The password is kept with your saved passwords for automatic plug-in backups."];
    [asked addSecureField:@"password" label:@"Password"
                     help:@"Choose a password you can remember if you move this drive to another computer."
                   remedy:@"Enter a password to lock this backup drive."];
    [asked offerReveal:@"Show password"];
    [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    [backupsSetupForm release];
    backupsSetupForm = [asked retain];
    [self layoutPanes];
}

- (void)backupsNoopReview:(LMReview *)review {
    (void)review;
    [self layoutPanes];
}

- (void)backupsEncryptToggled:(NSButton *)sender {
    if (!backupsSetupForm) return;
    BOOL on = [sender state] == NSOnState;
    NSTextField *pw = [backupsSetupForm fieldForKey:@"password"];
    [pw setEnabled:on];
    if (!on) [backupsSetupForm clearSecret:@"password"];
}

- (void)backupsSetupFormAnswered:(LMFormSheet *)asked {
    BOOL confirmed = [asked confirmed];
    NSPopUpButton *driveMenu = (NSPopUpButton *)[asked controlForKey:@"device"];
    NSDictionary *chosen = [[driveMenu selectedItem] representedObject];
    NSString *name = [[asked stringForKey:@"name"] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL encrypt = [(NSButton *)[asked controlForKey:@"encrypt"] state] == NSOnState;
    NSString *pw = encrypt ? ([asked stringForKey:@"password"] ?: @"") : @"";
    [backupsSetupForm release]; backupsSetupForm = nil;
    if (!confirmed || !chosen) {
        [self layoutPanes];
        return;
    }
    if (![name length]) name = @"LumenStep Backup";

    [backupsPendingSetup release];
    backupsPendingSetup = [[NSDictionary alloc] initWithObjectsAndKeys:
        text(chosen, @"device"), @"device",
        name, @"name",
        [NSNumber numberWithBool:encrypt], @"encrypt",
        pw, @"password",
        [chosen objectForKey:@"volumes"] ?: [NSArray array], @"volumes",
        [NSNumber numberWithUnsignedLongLong:backupBytes(chosen, @"size_bytes")], @"size_bytes",
        text(chosen, @"name"), @"drive_name", nil];

    NSArray *vols = [backupsPendingSetup objectForKey:@"volumes"];
    NSString *lost = [vols count] ? [vols componentsJoinedByString:@", "] : @"all files currently on the drive";
    NSString *lockLine = encrypt
        ? @"The backup drive will be locked with your password, which is kept with your saved passwords for automatic plug-in backups."
        : @"The backup drive will not be locked with a password.";
    NSString *explanation = [NSString stringWithFormat:@"This erases “%@” (%@), including: %@. %@ This cannot be undone.",
        text(chosen, @"name"),
        backupFormatBytes(backupBytes(chosen, @"size_bytes")),
        lost,
        lockLine];
    LMReview *review = [LMReview presentIn:[self window] header:0
        title:[NSString stringWithFormat:@"Erase and set up “%@”?", name]
        explanation:explanation
        confirm:@"Erase and Set Up Backup"
        target:self action:@selector(backupsSetupConfirmed:)];
    if (!review) {
        [backupsPendingSetup release]; backupsPendingSetup = nil;
        return;
    }
    [review setConstructive:NO];
    [review setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    [self layoutPanes];
}

- (void)backupsSetupConfirmed:(LMReview *)review {
    NSDictionary *setupData = [backupsPendingSetup autorelease];
    backupsPendingSetup = nil;
    if (![review confirmed] || !setupData) {
        [self layoutPanes];
        return;
    }
    NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
        text(setupData, @"device"), @"device",
        text(setupData, @"name"), @"name",
        [setupData objectForKey:@"encrypt"] ?: [NSNumber numberWithBool:YES], @"encrypt",
        text(setupData, @"password"), @"password", nil];
    [self send:@"backups.setupDrive" value:payload from:@"backups.setupDrive"];
    [self layoutPanes];
}

- (void)backupsOpenUnlockSheet {
    if (decision || sheet || pairingSheet || [LMReview activeIn:[self window]]) return;
    NSString *name = text(field(field(state, @"backups"), @"backup_drive"), @"name");
    LMFormSheet *asked = [LMFormSheet presentFormIn:[self window] header:0
        title:@"Unlock Backup Drive"
        explanation:[NSString stringWithFormat:@"Enter the password for “%@” to start this backup.", [name length] ? name : @"Backup Drive"]
        confirm:@"Unlock and Back Up"
        target:self action:@selector(backupsUnlockAnswered:)];
    if (!asked) return;
    [asked setConstructive:YES];
    [asked addSecureField:@"password" label:@"Password"
                     help:@"Your password is only sent to unlock this drive."
                   remedy:@"Enter the backup drive password."];
    NSButton *rememberCheck = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [rememberCheck setButtonType:NSSwitchButton];
    [rememberCheck setTitle:@"Keep with your saved passwords for automatic plug-in backups"];
    [rememberCheck setState:NSOnState];
    [asked addControl:@"remember" label:@"Automatic backups" control:rememberCheck
                 help:@"Unlocks and backs up automatically whenever this drive is plugged in."];
    [asked offerReveal:@"Show password"];
    [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    [asked focusFieldForKey:@"password" selectingRange:NSMakeRange(0, 0)];
    [self layoutPanes];
}

- (void)backupsUnlockAnswered:(LMFormSheet *)asked {
    if (![asked confirmed]) {
        [self layoutPanes];
        return;
    }
    NSString *pw = [asked stringForKey:@"password"] ?: @"";
    NSButton *rememberCheck = (NSButton *)[asked controlForKey:@"remember"];
    BOOL remember = rememberCheck ? ([rememberCheck state] == NSOnState) : YES;
    if ([pw length]) {
        NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
            pw, @"password",
            [NSNumber numberWithBool:remember], @"remember", nil];
        [self send:@"backups.runNow" value:payload from:@"backups.runNow"];
    }
    [self layoutPanes];
}

- (void)backupsOpenForgetReview {
    if (decision || sheet || pairingSheet || [LMReview activeIn:[self window]]) return;
    NSString *name = text(field(field(state, @"backups"), @"backup_drive"), @"name");
    LMReview *review = [LMReview presentIn:[self window] header:0
        title:[NSString stringWithFormat:@"Forget “%@”?", [name length] ? name : @"Backup Drive"]
        explanation:@"This stops using the drive for backups on this computer. Files already stored on the drive are not erased."
        confirm:@"Forget Drive"
        target:self action:@selector(backupsForgetConfirmed:)];
    [review setConstructive:NO];
    [review setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    [self layoutPanes];
}

- (void)backupsForgetConfirmed:(LMReview *)review {
    if (![review confirmed]) {
        [self layoutPanes];
        return;
    }
    [self send:@"backups.forgetDrive" value:[NSNull null] from:@"backups.drive"];
    [self layoutPanes];
}

- (void)backupsOpenFreeSpaceReview {
    if (decision || sheet || pairingSheet || [LMReview activeIn:[self window]]) return;
    NSDictionary *info = field(state, @"backups");
    NSString *used = backupFormatBytes(backupBytes(info, @"history_bytes"));
    NSString *explanation = [NSString stringWithFormat:
        @"Local File History is using %@. Removing older automatic copies frees space while keeping all named milestones intact.", used];
    LMReview *review = [LMReview presentIn:[self window] header:0
        title:@"Free Up Space"
        explanation:explanation
        confirm:@"Keep Past 24 Hours"
        target:self action:@selector(backupsFreeSpaceConfirmed:)];
    if (!review) return;
    [review setConstructive:NO];
    [review offerAlternative:@"Keep Past 7 Days"];
    [review setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    [self layoutPanes];
}

- (void)backupsFreeSpaceConfirmed:(LMReview *)review {
    if ([review choseAlternative]) {
        [self send:@"backups.thin" value:[NSNumber numberWithInt:168] from:@"backups.freeSpace"];
        [self layoutPanes];
        return;
    }
    if ([review confirmed]) {
        [self send:@"backups.thin" value:[NSNumber numberWithInt:24] from:@"backups.freeSpace"];
    }
    [self layoutPanes];
}

@end
