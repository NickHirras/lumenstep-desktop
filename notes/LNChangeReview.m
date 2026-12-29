// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNChangeReview.h"
#import "../kit/LumenForm.h"
#import "../kit/LumenFormats.h"

@interface NSObject (LNChangeReviewOwner)
- (void)reviewIncludedChanges:(NSSet *)indexes;
@end

// Keep one scrolling body and the standard sheet actions. Form fields have
// a fixed height, but each change needs room for the whole label.
@interface LMFormSheet (LNChangeLayout)
- (CGFloat)measureBody:(CGFloat)width;
- (NSArray *)focusOrder;
- (void)refreshColors:(NSNotification *)note;
@end

// GNUstep's switch cell gives drawTitle: a single line even with wraps set.
// Keep its themed mark, hit testing and focus ring. Draw the title in the
// same column used to measure it, with an inset inside the focus ring.
@interface LNChangeCell : NSButtonCell
- (NSRect)labelForWidth:(CGFloat)width;
@end
@implementation LNChangeCell
- (NSRect)labelForWidth:(CGFloat)width {
    CGFloat lead = LMSizeChoiceMark + LMSpace2;
    CGFloat w = MAX(1, width - lead - 2 * LMSpace1);
    NSRect text = [[self attributedTitle] boundingRectWithSize:NSMakeSize(w, CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin];
    return NSMakeRect(LMSpace1 + ([self imagePosition] == NSImageRight ? 0 : lead), 0, w, ceil(NSHeight(text)));
}
- (void)drawInteriorWithFrame:(NSRect)frame inView:(NSView *)view {
    NSRect text = [self labelForWidth:NSWidth(frame)];
    text.origin.y = floor(NSMidY(frame) - NSHeight(text) / 2);
    CGFloat x = [self imagePosition] == NSImageRight ? NSMaxX(frame) - LMSpace1 - LMSizeChoiceMark : LMSpace1;
    CGFloat offset = floor(([[self font] defaultLineHeightForFont] - LMSizeChoiceMark) / 2);
    CGFloat y = [view isFlipped] ? NSMinY(text) + offset : NSMaxY(text) - offset - LMSizeChoiceMark;
    [self drawImage:[self image] withFrame:NSMakeRect(x, y, LMSizeChoiceMark, LMSizeChoiceMark) inView:view];
    [[self attributedTitle] drawWithRect:text options:NSStringDrawingUsesLineFragmentOrigin];
}
@end

@interface LNChangeButton : NSButton
@end
@implementation LNChangeButton
- (BOOL)acceptsFirstResponder { return YES; }
- (NSString *)accessibilityRole { return [self image] ? NSAccessibilityCheckBoxRole : NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel { return [self title]; }
- (id)accessibilityValue { return [self image] ? [NSNumber numberWithBool:[self state] == NSOnState] : nil; }
- (BOOL)accessibilityPerformPress {
    if (![self isEnabled] || ![self window]) return NO;
    [self performClick:nil];
    return YES;
}
- (void)keyDown:(NSEvent *)event {
    if ([[event charactersIgnoringModifiers] isEqual:@" "] &&
        !([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask))) {
        if (![event isARepeat]) [self highlight:YES];
    } else [[self target] keyDown:event];
}
- (void)keyUp:(NSEvent *)event {
    if ([[event charactersIgnoringModifiers] isEqual:@" "] && [[self cell] isHighlighted]) {
        [self highlight:NO];
        [self accessibilityPerformPress];
    }
}
- (BOOL)resignFirstResponder {
    [self highlight:NO];
    return [super resignFirstResponder];
}
@end

@interface LNChangeSheet : LMFormSheet {
    NSButton *all, *none;
    NSArray *rows;
}
- (void)showChanges:(NSArray *)changes included:(NSSet *)indexes;
- (void)applyPreferences;
- (NSSet *)included;
@end

@implementation LNChangeSheet
- (void)dealloc {
    [rows release];
    [super dealloc];
}
- (NSButton *)changeButton:(NSString *)title check:(BOOL)check {
    NSButton *button = [[[LNChangeButton alloc] initWithFrame:NSZeroRect] autorelease];
    if (check) {
        [button setCell:[[[LNChangeCell alloc] initTextCell:@""] autorelease]];
        [button setButtonType:NSSwitchButton];
    }
    [button setTitle:title];
    [[button cell] setWraps:YES];
    [button setTarget:self];
    [button setAction:@selector(changed:)];
    [[body documentView] addSubview:button];
    return button;
}
- (NSSet *)included {
    NSMutableSet *indexes = [NSMutableSet set];
    for (NSButton *row in rows)
        if ([row state] == NSOnState) [indexes addObject:[NSNumber numberWithInteger:[row tag]]];
    return [NSSet setWithSet:indexes];
}
- (void)changed:(NSButton *)sender {
    NSUInteger count = 0;
    for (NSButton *row in rows) {
        if (sender && (sender == all || sender == none)) [row setState:sender == all ? NSOnState : NSOffState];
        if ([row state] == NSOnState) count++;
    }
    NSString *summary = [NSString stringWithFormat:@"%@ of %@ included",
        LMFormatInteger(count), LMFormatInteger([rows count])];
    [explanation setStringValue:summary];
    // The owner closes the preview when nothing is included.
    NSString *verb = count ? @"Preview Changes" : @"Clear Preview";
    if (![[confirmButton title] isEqual:verb]) {
        [confirmButton setTitle:verb];
        [self resizeSubviewsWithOldSize:[self bounds].size];
    }
    if (sender) NSAccessibilityPostNotificationWithUserInfo(self, NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:summary forKey:NSAccessibilityAnnouncementKey]);
}
- (void)showChanges:(NSArray *)changes included:(NSSet *)indexes {
    if ([changes count] > 1) {
        all = [self changeButton:@"All" check:NO];
        none = [self changeButton:@"None" check:NO];
    }
    NSMutableArray *buttons = [NSMutableArray array];
    for (NSString *label in changes) {
        NSButton *row = [self changeButton:label check:YES];
        [row setTag:[buttons count]];
        [row setState:[indexes containsObject:[NSNumber numberWithInteger:[row tag]]] ? NSOnState : NSOffState];
        [buttons addObject:row];
    }
    rows = [buttons copy];
    [self changed:nil];
    [self applyPreferences];
    NSButton *first = [rows firstObject];
    [[self window] makeFirstResponder:first];
    if (NSMinY([first frame]) >= NSHeight([[body documentView] visibleRect]))
        [[body documentView] scrollPoint:[first frame].origin];
}
- (void)applyPreferences {
    CGFloat scale = [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"];
    [self setTextScale:MAX(1, MIN(2, scale)) touch:YES rightToLeft:LMViewIsRTL(self)];
}
- (void)refreshColors:(NSNotification *)note {
    if (note) { [self applyPreferences]; return; }
    [super refreshColors:note];
    NSFont *font = LMFont(LMTypeBodySize * textScale, NO);
    NSMutableParagraphStyle *style = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [style setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    NSDictionary *ink = [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName, style, NSParagraphStyleAttributeName,
        LMRawColor(LMPaletteCurrent().ink), NSForegroundColorAttributeName, nil];
    for (NSButton *row in rows) {
        [row setFont:font];
        [row setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
        [row setImagePosition:rtl ? NSImageRight : NSImageLeft];
        [row setAttributedTitle:[[[NSAttributedString alloc] initWithString:[row title] attributes:ink] autorelease]];
    }
    [all setFont:[cancelButton font]];
    [none setFont:[cancelButton font]];
}
- (CGFloat)measureBody:(CGFloat)width {
    CGFloat y = [super measureBody:width];
    if (all) {
        // Keep the rows still when the count grows from one digit to two.
        NSFont *font = [explanation font];
        NSString *total = LMFormatInteger([rows count]);
        NSString *suffix = [NSString stringWithFormat:@" of %@ included", total];
        CGFloat widest = [total length] * LMTabularDigitAdvance(font)
            + LMStableTextWidth(suffix, [font pointSize], LMTypeRegularWeight);
        if (widest > width - LMSpace2) {
            NSRect r = [explanation frame];
            r.size.height = MAX(NSHeight(r), 2 * ceil(LMTypeBodyHeight * textScale));
            [explanation setFrame:r];
            y = NSMaxY(r);
        }
        y += LMSpace3;
        CGFloat h = MAX(LMSizeTouchTarget, ceil(LMTypeActionHeight * textScale) + LMSpace3);
        CGFloat w = floor((width - LMSpace2) / 2);
        [all setFrame:NSMakeRect(rtl ? width - w : 0, y, w, h)];
        [none setFrame:NSMakeRect(rtl ? 0 : width - w, y, w, h)];
        y += h;
    }
    y += LMSpace2;
    for (NSButton *row in rows) {
        NSRect text = [[row cell] labelForWidth:width];
        CGFloat h = MAX(LMSizeTouchTarget, ceil(NSHeight(text)) + LMSpace3);
        [row setFrame:NSMakeRect(0, y, width, h)];
        y += h;
    }
    return y;
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    id focus = [[self window] firstResponder];
    if ([focus isKindOfClass:[LNChangeButton class]] && [focus superview] == [body documentView])
        [[body documentView] scrollRectToVisible:[focus frame]];
}
- (NSArray *)focusOrder {
    NSMutableArray *order = [NSMutableArray arrayWithObjects:all, none, nil];
    if (rows) [order addObjectsFromArray:rows];
    [order addObjectsFromArray:[super focusOrder]];
    return order;
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (dismissed || [event type] != NSKeyDown) return NO;
    NSString *key = [event charactersIgnoringModifiers];
    id focus = [[self window] firstResponder];
    if (all && (focus == all || focus == none) && ([key isEqual:@"\r"] || [key isEqual:@"\n"] || [key isEqual:@"\003"])) {
        if (![event isARepeat]) [focus performClick:self];
        return YES;
    }
    NSUInteger i = [rows indexOfObjectIdenticalTo:focus];
    if (i != NSNotFound && [key length]) {
        switch ([key characterAtIndex:0]) {
            case NSHomeFunctionKey: i = 0; break;
            case NSEndFunctionKey: i = [rows count] - 1; break;
            case NSUpArrowFunctionKey: if (i) i--; break;
            case NSDownArrowFunctionKey: if (i + 1 < [rows count]) i++; break;
            default: return [super performKeyEquivalent:event];
        }
        NSButton *row = [rows objectAtIndex:i];
        [[self window] makeFirstResponder:row];
        [[body documentView] scrollRectToVisible:[row frame]];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
@end

@implementation LNChangeReview
+ (BOOL)activeIn:(NSWindow *)window { return [LMReview activeIn:window] != nil; }
+ (BOOL)presentIn:(NSWindow *)window title:(NSString *)title changes:(NSArray *)changes
         included:(NSSet *)indexes owner:(id)delegate {
    if (![changes count] || LMWindowHasActiveSheet(window)) return NO;
    LNChangeReview *review = [[[self alloc] init] autorelease];
    review->owner = [delegate retain];
    LNChangeSheet *sheet = [LNChangeSheet presentFormIn:window header:LMHeaderClass() ? LMSizeHeader : 0
        title:title explanation:nil confirm:@"Preview Changes" target:review action:@selector(finished:)];
    [sheet showChanges:changes included:indexes];
    return sheet != nil;
}
- (void)dealloc {
    [owner release];
    [super dealloc];
}
- (void)finished:(LNChangeSheet *)sheet {
    [owner reviewIncludedChanges:[sheet confirmed] ? [sheet included] : nil];
}
@end
