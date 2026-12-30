// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenForm.h"
#import "LumenScroll.inc"
#import "LumenField.inc"
#import "LumenIcons.h"
#import "LumenClipboard.h"

// A password's cell. It hides what is typed until it is revealed, and even then
// it stays a secure cell: never copied, undone, checked, learned or read out.
@interface LMSecretCell : NSSecureTextFieldCell {
    BOOL revealed;
}
- (void)setRevealed:(BOOL)flag;
@end
@interface NSTextFieldCell (LMSecretDrawing)
- (NSAttributedString *)_drawAttributedString;
@end
@implementation LMSecretCell
- (void)setRevealed:(BOOL)flag { revealed = flag; }
// GNUstep draws a dot for each character here. Shown, or with nothing to
// hide, the text is drawn as any field's.
- (NSAttributedString *)_drawAttributedString {
    if (!revealed && [[self stringValue] length]) return [super _drawAttributedString];
    IMP plain = [NSTextFieldCell instanceMethodForSelector:_cmd];
    return ((NSAttributedString *(*)(id, SEL))plain)(self, _cmd);
}
- (NSText *)setUpFieldEditorAttributes:(NSText *)text {
    NSText *editor = [super setUpFieldEditorAttributes:text];
    if (revealed) [[(NSTextView *)editor layoutManager] setGlyphGenerator:[NSGlyphGenerator sharedGlyphGenerator]];
    return editor;
}
@end

@interface LMFormPage : NSView
@end
@implementation LMFormPage
- (BOOL)isFlipped { return YES; }
@end

@interface LMFormInput : LMLabeledField {
@public
    NSString *key, *help, *remedy, *pairedWithKey;
    NSTextField *hint;
    BOOL required, changed, invalid, secret, code;
    NSUInteger digits;
}
@end

@implementation LMFormInput
// Spaces alone are no answer, except in a password.
- (BOOL)isBlank {
    NSString *value = [self currentValue] ?: @"";
    return ![value length] || (!secret && ![[value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] length]);
}
// PIN in the text-input protocol. The field editor's own purpose comes from here.
- (int)lumenTextInputPurpose { return code ? LMInputPIN : [super lumenTextInputPurpose]; }
// The digits of any script and any spaces between them, as plain digits.
- (void)keepDigits {
    NSText *editor = [self currentEditor];
    NSString *typed = editor ? [editor string] : [self stringValue];
    NSMutableString *kept = [NSMutableString string];
    for (NSUInteger i = 0; i < [typed length] && [kept length] < digits; i++) {
        unichar c = [typed characterAtIndex:i];
        for (int zero = 0; zero < 4; zero++) {
            unichar base = (unichar[]){'0', 0x0660, 0x06F0, 0xFF10}[zero];
            if (c >= base && c < base + 10) [kept appendFormat:@"%d", c - base];
        }
    }
    if ([kept isEqualToString:typed]) return;
    if (!editor) { [self setStringValue:kept]; return; }
    [editor setString:kept];
    [editor setSelectedRange:NSMakeRange([kept length], 0)];
}
- (void)hideTyping {
    LMSecretCell *cell = [[[LMSecretCell alloc] initTextCell:@""] autorelease];
    [cell setEditable:YES]; [cell setSelectable:YES]; [cell setBezeled:YES]; [cell setEchosBullets:YES];
    [cell setScrollable:YES]; [cell setFont:[self font]];
    [cell setDrawsBackground:[self drawsBackground]];   // or the text stands on a gray bar in dark
    [self setCell:cell];
    secret = YES;
}
- (void)setRevealed:(BOOL)flag {
    NSWindow *owner = [self window];
    NSText *editor = [self currentEditor];
    NSRange chosen = editor ? [editor selectedRange] : NSMakeRange(0, 0);
    // The editor learns how to draw when it starts, so editing starts again.
    id delegate = [self delegate];
    [self setDelegate:nil];
    if (editor) [owner makeFirstResponder:nil];
    [(LMSecretCell *)[self cell] setRevealed:flag];
    if (editor && [owner makeFirstResponder:self]) {
        LMSyncTextFieldEditor(self);
        [[self currentEditor] setSelectedRange:chosen];
    }
    [self setDelegate:delegate];
    [self setNeedsDisplay:YES];
}
// Writes over the characters before letting go of them. Copies the text system
// made on the way are beyond reach.
- (void)wipe {
    NSText *editor = [self currentEditor];
    if ([editor isKindOfClass:[NSTextView class]]) {
        NSTextStorage *held = [(NSTextView *)editor textStorage];
        NSUInteger length = [held length];
        if (length) [held replaceCharactersInRange:NSMakeRange(0, length)
            withString:[@"" stringByPaddingToLength:length withString:@" " startingAtIndex:0]];
    }
    [self setStringValue:@""];
    changed = NO;
}
- (void)dealloc {
    [key release]; [help release]; [remedy release]; [pairedWithKey release];
    [hint release];
    [super dealloc];
}
- (NSString *)accessibilityHelp { return [hint stringValue]; }
- (BOOL)accessibilityRequired { return required; }
@end

@interface LMFormControlEntry : NSObject {
@public
    NSString *key, *help, *pairedWithKey;
    NSTextField *fieldLabel, *hint;
    NSControl *control;
    BOOL inlineLabel;
}
@end

@implementation LMFormControlEntry
- (void)dealloc {
    [key release]; [help release]; [pairedWithKey release];
    [fieldLabel release]; [hint release]; [control release];
    [super dealloc];
}
@end

static NSString *lmFormEntryKey(id entry) {
    if ([entry isKindOfClass:[LMFormInput class]]) return ((LMFormInput *)entry)->key;
    if ([entry isKindOfClass:[LMFormControlEntry class]]) return ((LMFormControlEntry *)entry)->key;
    return nil;
}

static NSString *lmFormEntryPair(id entry) {
    if ([entry isKindOfClass:[LMFormInput class]]) return ((LMFormInput *)entry)->pairedWithKey;
    if ([entry isKindOfClass:[LMFormControlEntry class]]) return ((LMFormControlEntry *)entry)->pairedWithKey;
    return nil;
}

static void lmFormEntrySetPair(id entry, NSString *pairKey) {
    if ([entry isKindOfClass:[LMFormInput class]]) {
        LMFormInput *in = (LMFormInput *)entry;
        [in->pairedWithKey release];
        in->pairedWithKey = [pairKey copy];
    } else if ([entry isKindOfClass:[LMFormControlEntry class]]) {
        LMFormControlEntry *ce = (LMFormControlEntry *)entry;
        [ce->pairedWithKey release];
        ce->pairedWithKey = [pairKey copy];
    }
}

static NSControl *lmFormEntryControl(id entry) {
    if ([entry isKindOfClass:[LMFormInput class]]) return (NSControl *)entry;
    if ([entry isKindOfClass:[LMFormControlEntry class]]) return ((LMFormControlEntry *)entry)->control;
    return nil;
}

static NSTextField *LMFormLabel(NSView *page, NSString *text) {
    NSTextField *field = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [field setEditable:NO];
    [field setSelectable:NO];
    [field setBordered:NO];
    [field setBezeled:NO];
    [field setDrawsBackground:NO];
    [[field cell] setWraps:YES];
    [field setStringValue:text];
    [page addSubview:field];
    return field;
}

static CGFloat LMTextHeight(NSString *text, NSFont *font, CGFloat width) {
    NSDictionary *attributes = [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
    NSRect rect = [text boundingRectWithSize:NSMakeSize(MAX(1, width - LMSpace2), CGFLOAT_MAX)
                                     options:NSStringDrawingUsesLineFragmentOrigin attributes:attributes];
    return ceil(NSHeight(rect));
}

static CGFloat LMPlaceLabel(NSTextField *label, CGFloat x, CGFloat y, CGFloat width,
                            CGFloat line, NSString *alternate) {
    CGFloat h = MAX(ceil(line), LMTextHeight([label stringValue], [label font], width));
    if (alternate) h = MAX(h, LMTextHeight(alternate, [label font], width));
    [label setFrame:NSMakeRect(x, y, width, h)];
    return y + h;
}

static void LMAnnounce(NSView *view, NSString *text) {
    if ([text length]) NSAccessibilityPostNotificationWithUserInfo(view,
        NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:text forKey:NSAccessibilityAnnouncementKey]);
}

@implementation LMForm
- (void)refreshColors:(NSNotification *)note {
    LMPalette p = LMPaletteCurrent();
    NSColor *ink = LMRawColor(p.ink);
    NSColor *canvas = LMRawColor(p.dark ? LMPaletteDarkCanvas : LMPaletteLightCanvas);
    [self setBackgroundColor:canvas];
    [[self contentView] setBackgroundColor:canvas];
    [heading setTextColor:ink];
    [accessoryHelp setTextColor:LMRawColor(p.dark ? LMPaletteDarkSecondary : LMPaletteLightSecondary)];
    [result setTextColor:ink];
    for (id entry in inputs) {
        if ([entry isKindOfClass:[LMFormInput class]]) {
            LMFormInput *input = (LMFormInput *)entry;
            [input->fieldLabel setTextColor:ink];
            [input setTextColor:ink];
            BOOL editing = [input currentEditor] != nil;
            [input setBackgroundColor:LMRawColor(editing ? p.canvas : p.fieldBg)];
            [[input currentEditor] setBackgroundColor:[input backgroundColor]];
            [[input currentEditor] setTextColor:ink];
            [input setNeedsDisplay:YES];
            [input->hint setTextColor:LMRawColor(input->invalid ?
                (p.dark ? LMPaletteDarkDanger : LMPaletteLightDanger) :
                (p.dark ? LMPaletteDarkSecondary : LMPaletteLightSecondary))];
        } else if ([entry isKindOfClass:[LMFormControlEntry class]]) {
            LMFormControlEntry *ce = (LMFormControlEntry *)entry;
            [ce->fieldLabel setTextColor:ink];
            [ce->hint setTextColor:LMRawColor(p.dark ? LMPaletteDarkSecondary : LMPaletteLightSecondary)];
            [ce->control setNeedsDisplay:YES];
        }
    }
    [self setNeedsDisplay:YES];
}

- (id)initWithFrame:(NSRect)frame title:(NSString *)title action:(NSString *)verb
      resultExample:(NSString *)example delegate:(id<LMFormDelegate>)delegate {
    if (!(self = [super initWithFrame:frame])) return nil;
    inputs = [NSMutableArray new];
    formDelegate = delegate;
    resultExample = [example copy];
    textScale = 1;
    [self setBorderType:NSNoBorder];
    [self setDrawsBackground:YES];
    LMFormPage *page = [[[LMFormPage alloc] initWithFrame:[self bounds]] autorelease];
    [page setAutoresizesSubviews:NO];
    [self setDocumentView:page];
    heading = LMFormLabel(page, title);
    result = LMFormLabel(page, @"");
    submitButton = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [submitButton setTitle:verb];
    [submitButton setTarget:self];
    [submitButton setAction:@selector(submit:)];
    [submitButton setKeyEquivalent:@"\r"];
    [submitButton setImagePosition:NSNoImage];
    [page addSubview:submitButton];
    buttons = [[NSMutableArray alloc] initWithObjects:submitButton, nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refreshColors:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self refreshColors:nil];
    [self setTextScale:1 touch:NO];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    for (id entry in inputs) {
        if ([entry isKindOfClass:[LMFormInput class]]) [(LMFormInput *)entry setDelegate:nil];
    }
    [buttons release]; [inputs release]; [resultExample release];
    [super dealloc];
}

- (id)entryForKey:(NSString *)key {
    for (id entry in inputs) if ([lmFormEntryKey(entry) isEqual:key]) return entry;
    return nil;
}

- (NSTextField *)fieldForKey:(NSString *)key {
    id entry = [self entryForKey:key];
    return [entry isKindOfClass:[LMFormInput class]] ? (NSTextField *)entry : nil;
}

- (NSControl *)controlForKey:(NSString *)key {
    return lmFormEntryControl([self entryForKey:key]);
}

- (NSString *)stringForKey:(NSString *)key {
    id entry = [self entryForKey:key];
    if ([entry isKindOfClass:[LMFormInput class]]) return [(LMFormInput *)entry currentValue];
    if ([entry isKindOfClass:[LMFormControlEntry class]]) {
        NSControl *ctrl = ((LMFormControlEntry *)entry)->control;
        if ([ctrl respondsToSelector:@selector(stringValue)]) return [ctrl stringValue];
    }
    return nil;
}

- (void)linkControls {
    NSView *previous = accessory;
    NSView *firstView = accessory;
    for (id entry in inputs) {
        NSView *ctrl = lmFormEntryControl(entry);
        if (!ctrl) continue;
        if (!firstView) firstView = ctrl;
        [previous setNextKeyView:ctrl];
        previous = ctrl;
    }
    for (NSView *button in buttons) {
        if (!firstView) firstView = button;
        [previous setNextKeyView:button];
        previous = button;
    }
    // A hosted form is one stretch of its host's loop, not a loop of its own.
    if (!hosted && firstView) [previous setNextKeyView:firstView];
}

- (void)setHosted:(BOOL)flag {
    hosted = flag;
    [heading setHidden:flag];
    [submitButton setHidden:flag];
    [submitButton setKeyEquivalent:flag ? @"" : @"\r"];
    [self setDrawsBackground:!flag];
    [self linkControls];
    [self setTextScale:textScale touch:touch];
}

- (void)setHelp:(NSString *)help forKey:(NSString *)key {
    id entry = [self entryForKey:key];
    if ([entry isKindOfClass:[LMFormInput class]]) {
        LMFormInput *input = (LMFormInput *)entry;
        if ([input->help isEqual:help]) return;
        [input->help autorelease];
        input->help = [help copy];
        if (!input->invalid) [input->hint setStringValue:help ?: @""];
        [self setTextScale:textScale touch:touch];
    } else if ([entry isKindOfClass:[LMFormControlEntry class]]) {
        LMFormControlEntry *ce = (LMFormControlEntry *)entry;
        if ([ce->help isEqual:help]) return;
        [ce->help autorelease];
        ce->help = [help copy];
        [ce->hint setStringValue:help ?: @""];
        [self setTextScale:textScale touch:touch];
    }
}

- (void)setLeadingControl:(NSControl *)control help:(NSString *)help {
    if (accessory != control) {
        [accessory removeFromSuperview];
        accessory = control;
        [[self documentView] addSubview:control];
    }
    if (!accessoryHelp) accessoryHelp = LMFormLabel([self documentView], help);
    [accessoryHelp setStringValue:help];
    [self linkControls];
    [self refreshColors:nil];
    [self setTextScale:textScale touch:touch];
}

- (NSButton *)addAction:(NSString *)title target:(id)target selector:(SEL)action {
    NSButton *button = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button setTitle:title];
    [button setTarget:target];
    [button setAction:action];
    [[self documentView] addSubview:button];
    [buttons addObject:button];
    [self linkControls];
    [self setTextScale:textScale touch:touch];
    return button;
}

- (NSTextField *)addField:(NSString *)key label:(NSString *)label required:(BOOL)required
                    value:(NSString *)value help:(NSString *)help remedy:(NSString *)remedy {
    return [self addField:key label:label icon:-1 required:required value:value help:help remedy:remedy];
}

- (NSTextField *)addField:(NSString *)key label:(NSString *)label icon:(NSInteger)symbol required:(BOOL)required
                    value:(NSString *)value help:(NSString *)help remedy:(NSString *)remedy {
    NSParameterAssert([key length] && ![self fieldForKey:key] && [remedy length]);
    LMFormInput *input = [[[LMFormInput alloc] initWithFrame:NSZeroRect] autorelease];
    input->key = [key copy];
    input->help = [help copy];
    input->remedy = [remedy copy];
    input->required = required;
    if (symbol >= 0) [input setLeadingIcon:symbol];
    NSView *page = [self documentView];
    [input setFieldLabel:LMFormLabel(page, required ?
        [label stringByAppendingString:NSLocalizedString(@" (required)", nil)] : label)];
    [input setStringValue:value];
    [input setDelegate:self];
    [page addSubview:input];
    input->hint = [LMFormLabel(page, help) retain];
    [inputs addObject:input];
    [self linkControls];
    [self refreshColors:nil];
    [self setTextScale:textScale touch:touch];
    return input;
}

- (void)addControl:(NSString *)key label:(NSString *)label control:(NSControl *)control help:(NSString *)help {
    NSParameterAssert([key length] && ![self controlForKey:key] && control != nil);
    NSView *page = [self documentView];
    LMFormControlEntry *ce = [[[LMFormControlEntry alloc] init] autorelease];
    ce->key = [key copy];
    ce->help = [(help ?: @"") copy];
    ce->control = [control retain];
    BOOL isSwitch = [control isKindOfClass:[NSButton class]] && ![control isKindOfClass:[NSPopUpButton class]];
    NSString *curTitle = isSwitch ? [(NSButton *)control title] : nil;
    if (isSwitch && [label length] && (![curTitle length] || [curTitle isEqualToString:@"Button"])) {
        [(NSButton *)control setTitle:label];
    }
    ce->inlineLabel = isSwitch && [[(NSButton *)control title] length] > 0;
    ce->fieldLabel = [LMFormLabel(page, ce->inlineLabel ? @"" : (label ?: @"")) retain];
    [ce->fieldLabel setHidden:ce->inlineLabel];
    [page addSubview:control];
    ce->hint = [LMFormLabel(page, help ?: @"") retain];
    [inputs addObject:ce];
    [self linkControls];
    [self refreshColors:nil];
    [self setTextScale:textScale touch:touch];
}

- (void)pairField:(NSString *)firstKey withField:(NSString *)secondKey {
    id first = [self entryForKey:firstKey];
    id second = [self entryForKey:secondKey];
    if (!first || !second || first == second) return;
    lmFormEntrySetPair(first, secondKey);
    [self resizeSubviewsWithOldSize:NSZeroSize];
}

- (void)setConnectedFields:(NSArray *)keys {
    NSUInteger n = [keys count];
    if (n < 2) return;
    for (NSUInteger i = 0; i < n; i++) {
        LMFormInput *input = (LMFormInput *)[self fieldForKey:[keys objectAtIndex:i]];
        if (!input) continue;
        [input setConnectedTop:(i > 0) bottom:(i + 1 < n)];
    }
    [self resizeSubviewsWithOldSize:NSZeroSize];
}

- (NSTextField *)addSecureField:(NSString *)key label:(NSString *)label
                          help:(NSString *)help remedy:(NSString *)remedy {
    NSTextField *field=[self addField:key label:label required:YES value:@"" help:help remedy:remedy];
    [(LMFormInput *)field hideTyping];
    [self refreshColors:nil];
    return field;
}

- (CGFloat)arrangeWithWidth:(CGFloat)available {
    CGFloat inset = hosted ? 0 : LMPageInset(NSWidth([self bounds]));
    CGFloat width = LMFormWidth(available, inset);
    CGFloat x = floor((available - width) / 2);
    CGFloat target = touch ? LMSizeTouchTarget : LMSizeControl;
    CGFloat control = MAX(target, ceil(LMTypeLabelHeight * textScale) + LMSpace3);
    // The focus ring of the first field needs room inside the clip view.
    CGFloat y = hosted ? LMStrokeFocus
        : LMPlaceLabel(heading, x, inset, width, LMTypeTitleHeight * textScale, nil) + LMSpace6;
    if (accessoryHelp) {
        if (accessory) {
            [accessory setFrame:NSMakeRect(x, y, width, control)];
            y += control + LMSpace1;
        }
        y = LMPlaceLabel(accessoryHelp, x, y, width,
                         LMTypeCaptionHeight * textScale, nil) + LMSpace4;
    }
    BOOL rtl = LMViewIsRTL(self);
    for (NSUInteger i = 0; i < [inputs count]; i++) {
        id entry = [inputs objectAtIndex:i];
        NSString *pairKey = lmFormEntryPair(entry);
        id partner = (i + 1 < [inputs count] && [pairKey length] &&
            [lmFormEntryKey([inputs objectAtIndex:i + 1]) isEqualToString:pairKey])
            ? [inputs objectAtIndex:i + 1] : nil;
        if (partner && width >= 420.0) {
            CGFloat gutter = LMSpace3;
            CGFloat colW = floor((width - gutter) * 0.5);
            CGFloat col2W = width - gutter - colW;
            CGFloat x1 = rtl ? (x + width - colW) : x;
            CGFloat x2 = rtl ? x : (x + colW + gutter);
            NSTextField *lbl1 = [entry isKindOfClass:[LMFormInput class]] ? ((LMFormInput *)entry)->fieldLabel : ((LMFormControlEntry *)entry)->fieldLabel;
            NSTextField *lbl2 = [partner isKindOfClass:[LMFormInput class]] ? ((LMFormInput *)partner)->fieldLabel : ((LMFormControlEntry *)partner)->fieldLabel;
            BOOL hide1 = [entry isKindOfClass:[LMFormControlEntry class]] && ((LMFormControlEntry *)entry)->inlineLabel;
            BOOL hide2 = [partner isKindOfClass:[LMFormControlEntry class]] && ((LMFormControlEntry *)partner)->inlineLabel;
            CGFloat y1 = hide1 ? y : LMPlaceLabel(lbl1, x1, y, colW, LMTypeLabelHeight * textScale, nil) + LMSpace1;
            CGFloat y2 = hide2 ? y : LMPlaceLabel(lbl2, x2, y, col2W, LMTypeLabelHeight * textScale, nil) + LMSpace1;
            CGFloat fieldY = MAX(y1, y2);
            [lmFormEntryControl(entry) setFrame:NSMakeRect(x1, fieldY, colW, control)];
            [lmFormEntryControl(partner) setFrame:NSMakeRect(x2, fieldY, col2W, control)];
            CGFloat hy = fieldY + control + LMSpace1;
            CGFloat end1 = hy;
            if ([entry isKindOfClass:[LMFormInput class]]) {
                LMFormInput *in1 = (LMFormInput *)entry;
                end1 = LMPlaceLabel(in1->hint, x1, hy, colW, LMTypeCaptionHeight * textScale,
                                    in1->invalid ? in1->help : in1->remedy);
            } else {
                LMFormControlEntry *ce1 = (LMFormControlEntry *)entry;
                if ([ce1->help length]) end1 = LMPlaceLabel(ce1->hint, x1, hy, colW, LMTypeCaptionHeight * textScale, nil);
                else [ce1->hint setFrame:NSMakeRect(x1, hy, colW, 0)];
            }
            CGFloat end2 = hy;
            if ([partner isKindOfClass:[LMFormInput class]]) {
                LMFormInput *in2 = (LMFormInput *)partner;
                end2 = LMPlaceLabel(in2->hint, x2, hy, col2W, LMTypeCaptionHeight * textScale,
                                    in2->invalid ? in2->help : in2->remedy);
            } else {
                LMFormControlEntry *ce2 = (LMFormControlEntry *)partner;
                if ([ce2->help length]) end2 = LMPlaceLabel(ce2->hint, x2, hy, col2W, LMTypeCaptionHeight * textScale, nil);
                else [ce2->hint setFrame:NSMakeRect(x2, hy, col2W, 0)];
            }
            y = MAX(end1, end2) + LMSpace4;
            i++;
            continue;
        }
        if ([entry isKindOfClass:[LMFormInput class]]) {
            LMFormInput *input = (LMFormInput *)entry;
            y = LMPlaceLabel(input->fieldLabel, x, y, width, LMTypeLabelHeight * textScale, nil) + LMSpace1;
            [input setFrame:NSMakeRect(x, y, width, control)];
            y += control + LMSpace1;
            BOOL hasHint = [input->help length] > 0 || input->invalid;
            if ([input isConnectedBottom] && !hasHint) {
                [input->hint setFrame:NSMakeRect(x, y, width, 0)];
                y += LMSpace1;
            } else {
                // Reserve the larger of the help and remedy even when the error is hidden.
                y = LMPlaceLabel(input->hint, x, y, width, LMTypeCaptionHeight * textScale,
                                 input->invalid ? input->help : input->remedy) + LMSpace4;
            }
        } else if ([entry isKindOfClass:[LMFormControlEntry class]]) {
            LMFormControlEntry *ce = (LMFormControlEntry *)entry;
            if (!ce->inlineLabel) {
                y = LMPlaceLabel(ce->fieldLabel, x, y, width, LMTypeLabelHeight * textScale, nil) + LMSpace1;
            }
            [ce->control setFrame:NSMakeRect(x, y, width, control)];
            y += control + LMSpace1;
            if ([ce->help length]) {
                y = LMPlaceLabel(ce->hint, x, y, width, LMTypeCaptionHeight * textScale, nil) + LMSpace4;
            } else {
                [ce->hint setFrame:NSMakeRect(x, y, width, 0)];
                y += LMSpace3;
            }
        }
    }
    CGFloat next = x;
    BOOL actions = NO;
    for (NSButton *button in buttons) {
        if ([button isHidden]) continue;
        actions = YES;
        CGFloat measured = ceil([[button cell] cellSize].width) + 2 * LMSpace3;
        CGFloat extent = MIN(width, MAX(MAX(target, (CGFloat)LMSizeButtonMinWidth), measured));
        if (next + extent > x + width) { next = x; y += control + LMSpace2; }
        [button setFrame:NSMakeRect(next, y, extent, control)];
        next += extent + LMSpace2;
    }
    if (!actions) return y + inset;
    if (![resultExample length] && ![[result stringValue] length]) return y + control + inset;
    return LMPlaceLabel(result, x, y + control + LMSpace4, width,
                        LMTypeHeadingHeight * textScale, resultExample) + inset;
}

- (CGFloat)contentHeightForWidth:(CGFloat)width { return [self arrangeWithWidth:width]; }
- (CGFloat)contentHeight { return [self arrangeWithWidth:[self contentSize].width]; }

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (layingOut) return;
    layingOut = YES;
    [super resizeSubviewsWithOldSize:old];
    if (submitButton) {
        NSSize size = [self bounds].size;
        BOOL scroll = [self arrangeWithWidth:size.width] > size.height;
        [self setHasVerticalScroller:scroll];
        [self tile];
        size = [self contentSize];
        CGFloat height = [self arrangeWithWidth:size.width];
        [[self documentView] setFrameSize:NSMakeSize(size.width, MAX(size.height, height))];
    }
    layingOut = NO;
}

- (void)setTextScale:(CGFloat)scale touch:(BOOL)coarse {
    textScale = scale > 0 ? scale : 1;
    [self setScrollTextScale:textScale];
    touch = coarse;
    [heading setFont:LMFont(LMTypeTitleSize * textScale, YES)];
    [result setFont:LMFont(LMTypeHeadingSize * textScale, YES)];
    [accessory setFont:LMFont(LMTypeLabelSize * textScale, NO)];
    [accessoryHelp setFont:LMFont(LMTypeCaptionSize * textScale, NO)];
    for (NSButton *button in buttons)
        [button setFont:LMFont(LMTypeActionSize * textScale, button == submitButton)];
    for (id entry in inputs) {
        if ([entry isKindOfClass:[LMFormInput class]]) {
            LMFormInput *input = (LMFormInput *)entry;
            [input setFont:LMFont(LMTypeLabelSize * textScale, NO)];
            // A secure field reports its own font, which is not the label's.
            [input->fieldLabel setFont:LMFont(LMTypeLabelSize * textScale, NO)];
            [input->hint setFont:LMFont(LMTypeCaptionSize * textScale, NO)];
        } else if ([entry isKindOfClass:[LMFormControlEntry class]]) {
            LMFormControlEntry *ce = (LMFormControlEntry *)entry;
            [ce->control setFont:LMFont(LMTypeLabelSize * textScale, NO)];
            [ce->fieldLabel setFont:LMFont(LMTypeLabelSize * textScale, NO)];
            [ce->hint setFont:LMFont(LMTypeCaptionSize * textScale, NO)];
        }
    }
    [self resizeSubviewsWithOldSize:NSZeroSize];
}

- (BOOL)validateInput:(LMFormInput *)input {
    NSString *value = [input currentValue];
    BOOL valid = [input isBlank] ? !input->required : (![formDelegate respondsToSelector:@selector(form:acceptsValue:forKey:)] ||
        [formDelegate form:self acceptsValue:value forKey:input->key]);
    input->changed = NO;
    NSString *remedy = input->remedy;
    if (!valid && [formDelegate respondsToSelector:@selector(form:remedyForKey:value:)]) {
        NSString *own = [formDelegate form:self remedyForKey:input->key value:value];
        if ([own length]) remedy = own;
    }
    NSString *hint = (valid ? input->help : remedy) ?: @"", *shown = [input->hint stringValue];
    BOOL reworded = ![shown isEqual:hint];
    if (input->invalid != !valid || reworded) {
        input->invalid = !valid;
        [input->hint setStringValue:hint];
        [self refreshColors:nil];
        // Room is kept for the help and the field's own remedy. Other words are measured when they come and go.
        if (reworded && (remedy != input->remedy || !([shown isEqual:input->help ?: @""] || [shown isEqual:input->remedy])))
            [self resizeSubviewsWithOldSize:NSZeroSize];
        if (!valid) LMAnnounce(input, remedy);
    }
    return valid;
}

- (void)controlTextDidBeginEditing:(NSNotification *)note {
    LMFormInput *input = [note object];
    LMPalette p = LMPaletteCurrent();
    [input setBackgroundColor:LMRawColor(p.canvas)];
    [[input currentEditor] setBackgroundColor:LMRawColor(p.canvas)];
    [input scrollRectToVisible:[input bounds]];
}
- (void)controlTextDidChange:(NSNotification *)note {
    LMFormInput *input = [note object];
    // A correction clears its error at once. A new error waits for the field to be left.
    if (input->invalid) {
        NSString *value = [input currentValue];
        if ([input isBlank] ? !input->required : (![formDelegate respondsToSelector:@selector(form:acceptsValue:forKey:)] ||
                [formDelegate form:self acceptsValue:value forKey:input->key]))
            [self validateInput:input];
    }
    input->changed = YES;
    [result setStringValue:@""];
    [input scrollRectToVisible:[input bounds]];
    if ([formDelegate respondsToSelector:@selector(form:didChangeValueForKey:)])
        [formDelegate form:self didChangeValueForKey:input->key];
}
- (void)controlTextDidEndEditing:(NSNotification *)note {
    LMFormInput *input = [note object];
    LMPalette p = LMPaletteCurrent();
    [input setBackgroundColor:LMRawColor(p.fieldBg)];
    if (input->changed) [self validateInput:input];
    [input setNeedsDisplay:YES];
}
// An in-window picker owns Return and Escape while it borrows focus.
// AppKit visits the form's default buttons before the picker's keyDown:.
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    LMReview *review = [LMReview activeIn:[self window]];
    if (review) return [review performKeyEquivalent:event];
    NSResponder *focus = [[self window] firstResponder];
    if ([focus isKindOfClass:[NSView class]] && ![(NSView *)focus isDescendantOf:self])
        return NO;
    return [super performKeyEquivalent:event];
}
- (NSButton *)primaryButton { return submitButton; }
- (void)submit:(id)sender {
    if (submitting || [LMReview activeIn:[self window]]) return;
    if ([[NSApp currentEvent] type] == NSKeyDown && [[NSApp currentEvent] isARepeat]) return;
    submitting = YES;
    LMFormInput *first = nil;
    for (id entry in inputs) {
        if ([entry isKindOfClass:[LMFormInput class]] && ![self validateInput:(LMFormInput *)entry] && !first) {
            first = (LMFormInput *)entry;
        }
    }
    if (first) {
        [[self window] makeFirstResponder:first];
        [[self documentView] scrollRectToVisible:NSUnionRect([first->fieldLabel frame], [first->hint frame])];
    } else {
        [formDelegate submitForm:self];
    }
    submitting = NO;
}
- (void)showResult:(NSString *)message {
    [result setStringValue:message];
    if ([message length]) [[self documentView] scrollRectToVisible:[result frame]];
    LMAnnounce(result, message);
}
@end

// The overlay clips the sheet at the header. Keep the text scrollable
// independently of the buttons, and leave the owner's layout untouched.
@interface LMReviewPanel : LMFormPage {
@public
    BOOL flat; // All of a window of the question's own, edge to edge.
}
@end
@implementation LMReviewPanel
- (void)drawRect:(NSRect)dirty {
    BOOL dark = LMIsDark();
    if (flat) {
        [LMRawColor(dark ? LMPaletteDarkRaised : LMPaletteLightRaised) set];
        NSRectFill([self bounds]);
        return;
    }
    NSRect box = NSInsetRect([self bounds], LMStrokeRule / 2., LMStrokeRule / 2.);
    // Extend the upper corners past the clip for a square header join.
    box.origin.y -= LMRadiusOverlay;
    box.size.height += LMRadiusOverlay;
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:box
        xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [LMRawColor(dark ? LMPaletteDarkRaised : LMPaletteLightRaised) set];
    [path fill];
    [LMRawColor(dark ? LMPaletteDarkRule : LMPaletteLightRule) set];
    [path setLineWidth:LMStrokeRule];
    [path stroke];
}
@end

// GNUstep may deliver a key directly to the button instead of consulting
// performKeyEquivalent:. Never let the focused destructive button own Return.
// The theme paints the button by its role, so Cancel can be the window's
// default button without being the filled one.
@interface LMReviewButton : NSButton {
@public
    LMButtonRole role;
    BOOL pressing;
}
@end
@implementation LMReviewButton
- (LMButtonRole)lmButtonRole { return role; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)keyDown:(NSEvent *)event {
    if ([[event charactersIgnoringModifiers] isEqual:@" "] &&
        !([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask))) {
        if (![event isARepeat]) { pressing = YES; [self highlight:YES]; }
    } else [[self target] keyDown:event];
}
- (void)keyUp:(NSEvent *)event {
    if (pressing && [[event charactersIgnoringModifiers] isEqual:@" "]) {
        pressing = NO;
        [self highlight:NO];
        if ([[self window] firstResponder] == self) [self sendAction:[self action] to:[self target]];
    }
}
- (BOOL)resignFirstResponder {
    if (pressing) { pressing = NO; [self highlight:NO]; }
    return [super resignFirstResponder];
}
@end

@interface LMReview ()
- (void)assignRoles;
- (NSArray *)bodyControls;
- (CGFloat)placeCodeAt:(CGFloat)y width:(CGFloat)width;
+ (instancetype)presentIn:(NSWindow *)owner header:(CGFloat)inset title:(NSString *)title
    explanation:(NSString *)message confirm:(NSString *)verb target:(id)receiver action:(SEL)selector
    detached:(BOOL)alone;
@end

// The plate under a document, which shows where the keyboard is while the text has it.
@interface LMReviewPlate : NSView
@end
@implementation LMReviewPlate
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSView *text = [[self subviews] lastObject];
    BOOL focused = text && [[self window] firstResponder] == text;
    CGFloat stroke = focused ? LMStrokeFocus : LMStrokeRule;
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], stroke / 2.0, stroke / 2.0)
        xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.controlBg) setFill]; [shape fill];
    [LMRawColor(focused ? p.accentFocus : p.border) setStroke]; [shape setLineWidth:stroke]; [shape stroke];
}
@end

// A code large enough to compare across a room. Never mirrored, never cut: it
// takes a smaller size where the sheet is too narrow.
@interface LMReviewCode : NSView {
@public
    NSString *code;
    CGFloat textScale;
}
@end
@implementation LMReviewCode
- (void)dealloc { [code release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilityStaticTextRole; }
- (NSString *)accessibilityLabel { return code; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect box = NSInsetRect([self bounds], LMStrokeRule / 2., LMStrokeRule / 2.);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.surfaceAltBg) setFill]; [shape fill];
    [LMRawColor(p.border) setStroke]; [shape setLineWidth:LMStrokeRule]; [shape stroke];
    CGFloat size = LMTypeTitleSize * textScale;
    NSDictionary *face;
    NSSize taken;
    do {
        face = [NSDictionary dictionaryWithObjectsAndKeys:LMFontWeight(size, LMTypeTitleWeight), NSFontAttributeName,
            LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
        taken = LMMeasureTabularString(code, face);
    } while (taken.width > NSWidth(box) - 2 * LMSpace3 && --size > LMTypeCaptionSize);
    LMDrawTabularString(code, NSMakePoint(round(NSMidX(box) - taken.width / 2), round(NSMidY(box) - taken.height / 2)), face);
}
@end

// A document's text. Its keys are the sheet's, so the arrows scroll the sheet
// and Return and Escape still answer it.
@interface LMReviewText : NSTextView
@end
@implementation LMReviewText
- (LMReview *)lmSheet {
    for (NSView *view = [self superview]; view; view = [view superview])
        if ([view isKindOfClass:[LMReview class]]) return (LMReview *)view;
    return nil;
}
- (void)keyDown:(NSEvent *)event { [[self lmSheet] keyDown:event]; }
- (BOOL)becomeFirstResponder {
    [[self superview] setNeedsDisplay:YES];
    return [super becomeFirstResponder];
}
- (BOOL)resignFirstResponder {
    [[self superview] setNeedsDisplay:YES];
    return [super resignFirstResponder];
}
@end

@implementation LMReview
+ (instancetype)activeIn:(NSWindow *)owner {
    for (NSView *view in [[owner contentView] subviews])
        if ([view isKindOfClass:self] && !((LMReview *)view)->dismissed) return (LMReview *)view;
    return nil;
}

+ (BOOL)cancelActiveIn:(NSWindow *)owner {
    LMReview *sheet = [self activeIn:owner];
    if (!sheet) return NO;
    [sheet cancel:owner];
    return YES;
}

+ (instancetype)presentCheckpointFailureIn:(NSWindow *)owner header:(CGFloat)inset
    explanation:(NSString *)message target:(id)receiver action:(SEL)selector {
    return [self presentIn:owner header:inset
        title:NSLocalizedString(@"Close without saving?", nil)
        explanation:[message length] ? message :
            NSLocalizedString(@"Your latest changes could not be saved to local recovery storage. Cancel to keep working.", nil)
        confirm:NSLocalizedString(@"Close Without Saving", nil)
        target:receiver action:selector];
}

- (NSButton *)button:(NSString *)title action:(SEL)selector {
    NSButton *button = [[[LMReviewButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button setImagePosition:NSNoImage];
    [button setTitle:title];
    [button setTarget:self];
    [button setAction:selector];
    [[button cell] setWraps:YES];
    [panel addSubview:button];
    return button;
}

// One filled button per sheet, at the trailing edge: the safe alternative when
// one is offered, otherwise the verb, red when it confirms a permanent loss.
// Beside a safe alternative a losing verb is red ink at the leading edge.
- (void)assignRoles {
    LMButtonRole verb = saveButton ? (constructive ? LMButtonRoleSecondary : LMButtonRoleDestructiveAlternative)
        : constructive ? LMButtonRolePrimary : LMButtonRoleDestructiveConfirm;
    for (LMReviewButton *button in [NSArray arrayWithObjects:cancelButton, confirmButton, saveButton, nil]) {
        button->role = button == saveButton ? LMButtonRolePrimary : button == confirmButton ? verb
            : confirmButton ? LMButtonRoleSecondary : LMButtonRolePrimary;
        [button setNeedsDisplay:YES];
    }
    if (alternativeButton) ((LMReviewButton *)alternativeButton)->role = LMButtonRoleSecondary;
    [alternativeButton setNeedsDisplay:YES];
}

- (void)refreshColors:(NSNotification *)note {
    BOOL dark = LMIsDark();
    [heading setTextColor:LMRawColor(dark ? LMPaletteDarkInk : LMPaletteLightInk)];
    [explanation setTextColor:LMRawColor(dark ? LMPaletteDarkSecondary : LMPaletteLightSecondary)];
    [reader setTextColor:LMRawColor(dark ? LMPaletteDarkInk : LMPaletteLightInk)];
    [plate setNeedsDisplay:YES];
    if (optionButton) {
        NSDictionary *ink = [NSDictionary dictionaryWithObjectsAndKeys:[optionButton font], NSFontAttributeName,
            LMRawColor(dark ? LMPaletteDarkInk : LMPaletteLightInk), NSForegroundColorAttributeName, nil];
        [optionButton setAttributedTitle:[[[NSAttributedString alloc] initWithString:[optionButton title]
            attributes:ink] autorelease]];
    }
    [self assignRoles];
    [self setNeedsDisplay:YES];
    [panel setNeedsDisplay:YES];
}

// What a subclass put in the body that takes the keyboard, in reading order. Tab goes through it after the actions.
- (NSArray *)bodyControls { return nil; }

- (CGFloat)measureBody:(CGFloat)width {
    CGFloat y = LMPlaceLabel(heading, 0, 0, width, LMTypeHeadingHeight * textScale, nil);
    if ([[explanation stringValue] length])
        y = LMPlaceLabel(explanation, 0, y + LMSpace2, width, LMTypeBodyHeight * textScale, nil);
    y = [self placeCodeAt:y width:width];
    if (reader) {
        // The text is shown whole. The sheet scrolls when it is taller than the window.
        CGFloat inner = MAX(1, width - 2 * LMSpace3);
        [reader setMinSize:NSMakeSize(inner, 0)];
        [reader setMaxSize:NSMakeSize(inner, CGFLOAT_MAX)];
        [reader setFrame:NSMakeRect(LMSpace3, LMSpace3, inner, NSHeight([reader frame]))];
        [reader sizeToFit];
        CGFloat h = MAX(ceil(LMTypeLabelHeight * textScale), ceil(NSHeight([reader frame])));
        [plate setFrame:NSMakeRect(0, y + LMSpace3, width, h + 2 * LMSpace3)];
        y += LMSpace3 + h + 2 * LMSpace3;
    }
    if (optionButton) {
        // The whole label is the target, wrapped beside the mark.
        CGFloat h = MAX(touch ? LMSizeTouchTarget : LMSizeTarget,
            LMTextHeight([optionButton title], [optionButton font], MAX(1, width - LMSizeTarget)) + LMSpace2);
        [optionButton setFrame:NSMakeRect(0, y + LMSpace3, width, h)];
        y += LMSpace3 + h;
    }
    return y;
}

// Cancel and the filled button share the trailing edge, the filled one outermost.
// A verb beside a safe alternative takes the leading edge, and so does a plain
// alternative, which moves to a row of its own above when the row is full.
// Too narrow even then, they all stack full width in the same reading order.
- (CGFloat)arrangeActionsAt:(NSPoint)origin width:(CGFloat)width {
    CGFloat minimum = touch ? LMSizeTouchTarget : LMSizeTarget;
    NSButton *filled = saveButton ?: confirmButton ?: cancelButton;
    NSMutableArray *leading = [NSMutableArray arrayWithObjects:saveButton ? confirmButton : nil, nil];
    NSArray *trailing = filled == cancelButton ? [NSArray arrayWithObject:cancelButton]
        : [NSArray arrayWithObjects:cancelButton, filled, nil];
    CGFloat control = MAX(minimum, ceil(LMTypeActionHeight * textScale) + LMSpace3);
    if ([trailing count] == 1 && !alternativeButton) {
        CGFloat w = MIN(width, MAX(minimum, ceil([[cancelButton cell] cellSize].width) + 2 * LMSpace3));
        control = MAX(minimum, LMTextHeight([cancelButton title], [cancelButton font], MAX(1, w - 2 * LMSpace3)) + LMSpace3);
        [cancelButton setFrame:NSMakeRect(rtl ? origin.x : origin.x + width - w, origin.y, w, control)];
        return control;
    }
    NSMutableArray *order = [NSMutableArray arrayWithArray:leading];
    if (alternativeButton) [order addObject:alternativeButton];
    [order addObjectsFromArray:trailing];
    CGFloat total = -LMSpace2, widths[4], extra = 0;
    for (NSUInteger i = 0; i < [order count]; i++) {
        widths[i] = MAX(minimum, ceil([[[order objectAtIndex:i] cell] cellSize].width) + 2 * LMSpace3);
        total += widths[i] + LMSpace2;
        if ([order objectAtIndex:i] == alternativeButton) extra = widths[i];
    }
    CGFloat y = origin.y;
    if (alternativeButton && total <= width) [leading addObject:alternativeButton];
    else if (alternativeButton && total - extra - LMSpace2 <= width && extra <= width) {
        [alternativeButton setFrame:NSMakeRect(rtl ? origin.x + width - extra : origin.x, y, extra, control)];
        y += control + LMSpace2;
        total -= extra + LMSpace2;
    }
    if (total > width) {
        for (NSButton *button in order)
            control = MAX(control, LMTextHeight([button title], [button font], MAX(1, width - 2 * LMSpace3)) + LMSpace3);
        for (NSButton *button in order) {
            [button setFrame:NSMakeRect(origin.x, y, width, control)];
            y += control + LMSpace2;
        }
        return y - LMSpace2 - origin.y;
    }
    // Lay the trailing group out from the outer edge inward, the leading one
    // from the other edge.
    CGFloat edge = rtl ? origin.x : origin.x + width;
    for (NSButton *button in [trailing reverseObjectEnumerator]) {
        CGFloat w = widths[[order indexOfObjectIdenticalTo:button]];
        [button setFrame:NSMakeRect(rtl ? edge : edge - w, y, w, control)];
        edge += rtl ? w + LMSpace2 : -(w + LMSpace2);
    }
    edge = rtl ? origin.x + width : origin.x;
    for (NSButton *button in leading) {
        CGFloat w = widths[[order indexOfObjectIdenticalTo:button]];
        [button setFrame:NSMakeRect(rtl ? edge - w : edge, y, w, control)];
        edge += rtl ? -(w + LMSpace2) : w + LMSpace2;
    }
    return y + control - origin.y;
}

- (BOOL)ownsAction:(id)view {
    return view && (view == cancelButton || view == confirmButton || view == saveButton || view == alternativeButton);
}

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (!body || dismissed) return;
    NSRect bounds = [self bounds];
    // Detached, the question is all there is: nothing of the window shows around it.
    CGFloat width = detached ? MAX(1, NSWidth(bounds)) : MAX(1, MIN(LMSizeSheet, NSWidth(bounds) - 2 * LMSpace4));
    CGFloat height = MAX(1, NSHeight(bounds) - (detached ? 0 : LMSpace4));
    CGFloat inset = LMPageInset(NSWidth(bounds));
    CGFloat inner = MAX(1, width - 2 * inset);
    CGFloat actions = [self arrangeActionsAt:NSZeroPoint width:inner];
    CGFloat available = height - actions - 2 * inset - LMSpace6;
    // If even one line and the buttons cannot coexist, scroll the whole
    // decision. Keep the same buttons, key loop and focused action.
    BOOL compact = available < LMTypeBodyHeight * textScale;
    if (compact) available = MAX(1, height - 2 * inset);
    NSView *page = [body documentView];
    NSView *container = compact ? page : panel;
    NSResponder *focus = [[self window] firstResponder];
    if ([cancelButton superview] != container) {
        if (saveButton) [container addSubview:saveButton];
        if (confirmButton) [container addSubview:confirmButton];
        if (alternativeButton) [container addSubview:alternativeButton];
        [container addSubview:cancelButton];
        if ([self ownsAction:focus]) [[self window] makeFirstResponder:focus];
    }
    CGFloat content = [self measureBody:inner];
    CGFloat visible = compact ? available : MIN(content, available);
    [body setFrame:NSMakeRect(inset, inset, inner, visible)];
    [body setHasVerticalScroller:compact || content > visible];
    [body tile];
    CGFloat column = [body contentSize].width;
    content = [self measureBody:column];
    if (compact) {
        content += LMSpace6;
        content += [self arrangeActionsAt:NSMakePoint(0, content) width:column];
    } else if (detached) {
        // The answers keep to the lower edge of a window that was made taller.
        [self arrangeActionsAt:NSMakePoint(inset, height - inset - actions) width:inner];
    } else {
        [self arrangeActionsAt:NSMakePoint(inset, inset + visible + LMSpace6) width:inner];
        height = 2 * inset + visible + LMSpace6 + actions;
    }
    [page setFrameSize:NSMakeSize(column, MAX(content, visible))];
    [panel setFrame:detached ? NSMakeRect(0, 0, width, height) : NSMakeRect(floor((NSWidth(bounds) - width) / 2),
        MIN(0, round((travel.value - 1.0) * LMSpace5)), width, height)];
    if (compact && [self ownsAction:focus]) [page scrollRectToVisible:[(NSView *)focus frame]];
    [self setNeedsDisplay:YES];
}

// Detached, the window is the question: exactly as tall, up to the height of
// the screen, where the text scrolls above the answers as in any sheet.
- (void)fitOwner {
    NSWindow *owner = [self window];
    if (!detached || fitting || dismissed || !owner) return;
    CGFloat width = MAX(1, NSWidth([self bounds])), inset = LMPageInset(width), inner = MAX(1, width - 2 * inset);
    CGFloat wanted = headerInset + 2 * inset + [self measureBody:inner] + LMSpace6
        + [self arrangeActionsAt:NSZeroPoint width:inner];
    NSRect content = [owner contentRectForFrameRect:[owner frame]];
    NSScreen *screen = [owner screen] ?: [NSScreen mainScreen];
    CGFloat room = screen ? NSHeight([owner contentRectForFrameRect:[screen visibleFrame]]) : 0;
    wanted = ceil(room > 0 ? MIN(wanted, room) : wanted);
    if (fabs(NSHeight(content) - wanted) < 0.5) return;
    // The header stays where it is.
    content.origin.y = NSMaxY(content) - wanted;
    content.size.height = wanted;
    fitting = YES;
    [owner setFrame:[owner frameRectForContentRect:content] display:[owner isVisible]];
    fitting = NO;
}

- (void)setTextScale:(CGFloat)scale touch:(BOOL)coarse rightToLeft:(BOOL)rightToLeft {
    textScale = scale > 0 ? scale : 1;
    touch = coarse;
    rtl = rightToLeft;
    [body setScrollTextScale:textScale];
    [heading setFont:LMFont(LMTypeHeadingSize * textScale, YES)];
    [explanation setFont:LMFont(LMTypeBodySize * textScale, NO)];
    [heading setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [explanation setAlignment:[heading alignment]];
    [cancelButton setFont:LMFont(LMTypeActionSize * textScale, YES)];
    [confirmButton setFont:LMFont(LMTypeActionSize * textScale, YES)];
    [saveButton setFont:[confirmButton font]];
    [alternativeButton setFont:[cancelButton font]];
    [optionButton setFont:LMFont(LMTypeBodySize * textScale, NO)];
    [reader setFont:LMFont(LMTypeLabelSize * textScale, NO)];
    [self refreshColors:nil];
    [self fitOwner];
    [self resizeSubviewsWithOldSize:NSZeroSize];
    if (codeView) [[body documentView] scrollRectToVisible:[codeView frame]]; // what there is to compare or copy
}

- (void)stopMotion {
    [timer invalidate];
    timer = nil;
}

- (void)advance:(NSTimer *)sender {
    NSTimeInterval now = LMMotionNow();
    if (LMReducedMotion()) {
        LMSpringTargetSpec(&travel, travel.destination, now, travel.spec, YES);
        LMSpringTargetSpec(&scrim, scrim.destination, now, scrim.spec, YES);
    }
    BOOL running = LMSpringAdvance(&travel, now) | LMSpringAdvance(&scrim, now);
    [panel setFrameOrigin:NSMakePoint(NSMinX([panel frame]), MIN(0, round((travel.value - 1.0) * LMSpace5)))];
    [self setNeedsDisplay:YES];
    if (!running) {
        if (dismissed) [self removeFromSuperview];
        [self stopMotion];
    }
    if (sender) [[self window] displayIfNeeded];
}

- (void)animate:(BOOL)show {
    [self stopMotion];
    NSTimeInterval now = LMMotionNow();
    BOOL instant = detached || LMReducedMotion() || ![[self window] isVisible];
    if (show) {
        LMSpringTargetSpec(&travel, 1.0, now, LMSpringSpatialDefault, instant);
        LMSpringTargetSpec(&scrim, 1.0, now, LMSpringEffectsDefault, instant);
    } else {
        departFrom = MAX(0.01, scrim.value);
        if (!instant && scrim.value > 0) {
            // GNUstep ignores view alpha. Fade a single cached image of the
            // departing panel so no controls or callbacks stay interactive.
            NSRect rect = [panel visibleRect];
            NSBitmapImageRep *rep = NSIsEmptyRect(rect) ? nil : [panel bitmapImageRepForCachingDisplayInRect:rect];
            if (rep) {
                [panel cacheDisplayInRect:rect toBitmapImageRep:rep];
                departure = [[NSImage alloc] initWithSize:rect.size];
                [departure addRepresentation:rep];
                [panel setHidden:YES];
            }
        }
        LMSpringTargetSpec(&travel, 0.0, now, LMSpringEffectsFast, instant);
        LMSpringTargetSpec(&scrim, 0.0, now, LMSpringEffectsFast, instant);
    }
    if (travel.end || scrim.end)
        timer = [NSTimer scheduledTimerWithTimeInterval:1./60 target:self
            selector:@selector(advance:) userInfo:nil repeats:YES];
    [self advance:nil];
}

+ (instancetype)presentIn:(NSWindow *)owner header:(CGFloat)inset title:(NSString *)title
    explanation:(NSString *)message confirm:(NSString *)verb target:(id)receiver action:(SEL)selector {
    return [self presentIn:owner header:inset title:title explanation:message confirm:verb
        target:receiver action:selector detached:NO];
}

+ (instancetype)presentAsContentOf:(NSWindow *)owner header:(CGFloat)inset title:(NSString *)title
    explanation:(NSString *)message confirm:(NSString *)verb target:(id)receiver action:(SEL)selector {
    return [self presentIn:owner header:inset title:title explanation:message confirm:verb
        target:receiver action:selector detached:YES];
}

+ (instancetype)presentIn:(NSWindow *)owner header:(CGFloat)inset title:(NSString *)title
    explanation:(NSString *)message confirm:(NSString *)verb target:(id)receiver action:(SEL)selector
    detached:(BOOL)alone {
    NSView *root = [owner contentView];
    if (!root || [self activeIn:owner]) return nil;
    Class printCls = NSClassFromString(@"LMPrintSheet");
    if (printCls && [printCls respondsToSelector:@selector(activeIn:)] && [printCls performSelector:@selector(activeIn:) withObject:owner])
        return nil;
    NSRect frame = [root bounds];
    inset = MAX(0, MIN(inset, NSHeight(frame)));
    if ([root isFlipped]) frame.origin.y += inset;
    frame.size.height -= inset;
    LMReview *sheet = [[[self alloc] initWithFrame:frame] autorelease];
    sheet->detached = alone;
    sheet->headerInset = inset;
    // A new decision can arrive synchronously from the completion action.
    for (NSView *view in [[[root subviews] copy] autorelease]) {
        if (![view isKindOfClass:self]) continue;
        LMReview *old = (LMReview *)view;
        sheet->travel.value = old->travel.value;
        sheet->scrim.value = old->scrim.value;
        [old stopMotion];
        [old removeFromSuperview];
    }
    sheet->target = [receiver retain];
    sheet->action = selector;
    NSResponder *focus = [owner firstResponder];
    sheet->selection = NSMakeRange(NSNotFound, 0);
    if ([focus isKindOfClass:[NSText class]] && [(NSText *)focus isFieldEditor]) {
        sheet->selection = [(NSText *)focus selectedRange];
        focus = [(NSText *)focus delegate];
    }
    if ([focus isKindOfClass:[NSView class]]) sheet->previous = [(NSView *)focus retain];
    sheet->previousDefault = [[owner defaultButtonCell] retain];
    [sheet setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    LMReviewPanel *surface = [[[LMReviewPanel alloc] initWithFrame:NSZeroRect] autorelease];
    sheet->panel = surface;
    surface->flat = alone;
    [surface setAutoresizesSubviews:NO];
    [sheet addSubview:surface];
    LMScrollView *scroll = [[[LMScrollView alloc] initWithFrame:frame] autorelease];
    sheet->body = scroll;
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:NO];
    LMFormPage *page = [[[LMFormPage alloc] initWithFrame:NSZeroRect] autorelease];
    [page setAutoresizesSubviews:NO];
    [scroll setDocumentView:page];
    [surface addSubview:scroll];
    sheet->heading = LMFormLabel(page, title);
    sheet->explanation = LMFormLabel(page, message);
    NSString *dismiss = verb ? NSLocalizedString(@"Cancel", nil) : NSLocalizedString(@"Done", nil);
    NSButton *cancel = [sheet button:dismiss action:@selector(cancel:)];
    sheet->cancelButton = cancel;
    if (verb) sheet->confirmButton = [sheet button:verb action:@selector(confirm:)];
    [cancel setNextKeyView:sheet->confirmButton];
    [sheet->confirmButton setNextKeyView:cancel];
    [root addSubview:sheet];
    LMWindowRefreshOccludedTracking(owner);
    // GNUstep leaves the previous cell's Return equivalent active when
    // replacing a window default. Suppress it until the decision is over.
    sheet->previousKey = [[sheet->previousDefault keyEquivalent] copy];
    [sheet->previousDefault setKeyEquivalent:@""];
    [owner setDefaultButtonCell:[cancel cell]];
    [cancel setKeyEquivalent:@"\r"];
    [sheet setTextScale:1 touch:NO rightToLeft:NO];
    if (![owner makeFirstResponder:cancel]) {
        [owner setDefaultButtonCell:sheet->previousDefault];
        [sheet->previousDefault setKeyEquivalent:sheet->previousKey];
        [sheet removeFromSuperview];
        return nil;
    }
    if ([cancel superview] == page) [page scrollRectToVisible:[cancel frame]];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:sheet selector:@selector(ownerClosed:) name:NSWindowWillCloseNotification object:owner];
    [center addObserver:sheet selector:@selector(refreshColors:) name:LMAppearanceDidChangeNotification object:nil];
    [sheet animate:YES];
    LMAnnounce(sheet, title);
    return sheet;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [previous release];
    [optionalDetails release];
    [highlightView release];
    [previousDefault release];
    [previousKey release];
    [departure release];
    [target release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
// Return and the keyboard move to one answer together. Escape always cancels.
- (void)makeDefault:(NSButton *)chosen {
    for (NSButton *button in [NSArray arrayWithObjects:cancelButton, confirmButton, saveButton, nil])
        [button setKeyEquivalent:button == chosen ? @"\r" : @""];
    [[self window] setDefaultButtonCell:[chosen cell]];
    [[self window] makeFirstResponder:chosen];
    if ([chosen superview] == [body documentView]) [[body documentView] scrollRectToVisible:[chosen frame]];
}
- (void)offerSave:(NSString *)title {
    if (dismissed || !confirmButton || saveButton || ![title length]) return;
    [self setConfirmsOnReturn:NO];
    saveButton = [self button:title action:@selector(selectSave:)];
    if ([saveButton superview] != [cancelButton superview]) [[cancelButton superview] addSubview:saveButton];
    [cancelButton setNextKeyView:saveButton];
    [saveButton setNextKeyView:confirmButton];
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
}
- (void)offerSafeDefault:(NSString *)title {
    if (dismissed || !confirmButton || saveButton || ![title length]) return;
    [self offerSave:title];
    safeDefault = YES;
    [self refreshColors:nil];
    [self makeDefault:saveButton];
}
- (void)setConstructive:(BOOL)flag {
    constructive = flag;
    if (!flag) [self setConfirmsOnReturn:NO];
    [self refreshColors:nil];
}
// Never a default that loses, sends or changes something.
- (void)setConfirmsOnReturn:(BOOL)flag {
    flag = flag && constructive && confirmButton && !saveButton;
    if (dismissed || flag == forwardDefault) return;
    forwardDefault = flag;
    [self makeDefault:flag ? confirmButton : cancelButton];
}
- (void)offerAlternative:(NSString *)title {
    if (dismissed || !confirmButton || alternativeButton || ![title length]) return;
    alternativeButton = [self button:title action:@selector(selectAlternative:)];
    if ([alternativeButton superview] != [cancelButton superview]) [[cancelButton superview] addSubview:alternativeButton];
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
}
- (void)offerDetails:(NSString *)text {
    if (dismissed || alternativeButton || reader || ![text length]) return;
    optionalDetails = [text copy];
    alternativeButton = [self button:NSLocalizedString(@"Show Details", nil) action:@selector(toggleReviewDetails:)];
    if ([alternativeButton superview] != [cancelButton superview]) [[cancelButton superview] addSubview:alternativeButton];
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
}
- (void)toggleReviewDetails:(id)sender {
    if (dismissed || !optionalDetails) return;
    [[self window] makeFirstResponder:alternativeButton];
    if (reader) {
        [plate removeFromSuperview];
        plate = nil;
        reader = nil;
        [alternativeButton setTitle:NSLocalizedString(@"Show Details", nil)];
        [self setTextScale:textScale touch:touch rightToLeft:rtl];
    } else {
        [alternativeButton setTitle:NSLocalizedString(@"Hide Details", nil)];
        [self setDocument:optionalDetails];
    }
    [[body documentView] scrollPoint:NSZeroPoint];
    if ([alternativeButton superview] == [body documentView])
        [[body documentView] scrollRectToVisible:[alternativeButton frame]];
    LMAnnounce(self, reader ? NSLocalizedString(@"Details shown", nil) : NSLocalizedString(@"Details hidden", nil));
}
- (void)offerOption:(NSString *)title {
    if (dismissed || optionButton || ![title length]) return;
    optionButton = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [optionButton setButtonType:NSSwitchButton];
    [optionButton setTitle:title];
    [[optionButton cell] setWraps:YES];
    [[body documentView] addSubview:optionButton];
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
}
- (BOOL)choseAlternative { return choseAlternative; }
- (BOOL)optionChecked { return [optionButton state] == NSOnState; }
- (void)setDocument:(NSString *)text {
    if (dismissed) return;
    if (!reader) {
        plate = [[[LMReviewPlate alloc] initWithFrame:NSZeroRect] autorelease];
        [plate setAutoresizesSubviews:NO];
        reader = [[[LMReviewText alloc] initWithFrame:NSZeroRect] autorelease];
        [reader setRichText:NO];
        [reader setEditable:NO];
        [reader setSelectable:YES];
        [reader setDrawsBackground:NO];
        [reader setTextContainerInset:NSZeroSize];
        [reader setVerticallyResizable:YES];
        [reader setHorizontallyResizable:NO];
        [[reader textContainer] setWidthTracksTextView:YES];
        [plate addSubview:reader];
        [[body documentView] addSubview:plate];
    }
    [reader setString:text ?: @""];
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
}
- (NSString *)document { return reader ? [[[reader string] copy] autorelease] : nil; }
- (CGFloat)placeCodeAt:(CGFloat)y width:(CGFloat)width {
    if (!codeView) return y;
    ((LMReviewCode *)codeView)->textScale = textScale;
    CGFloat h = ceil(LMTypeTitleHeight * textScale) + 2 * LMSpace3;
    [codeView setFrame:NSMakeRect(0, y + LMSpace4, width, h)];
    [codeView setNeedsDisplay:YES];
    return y + LMSpace4 + h;
}
- (void)setCode:(NSString *)code {
    if (dismissed || (![code length] && !codeView)) return;
    if (![code length]) { [codeView removeFromSuperview]; codeView = nil; }
    else {
        if (!codeView) {
            codeView = [[[LMReviewCode alloc] initWithFrame:NSZeroRect] autorelease];
            [[body documentView] addSubview:codeView];
        }
        [((LMReviewCode *)codeView)->code autorelease];
        ((LMReviewCode *)codeView)->code = [code copy];
    }
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
}
- (NSString *)code { return codeView ? ((LMReviewCode *)codeView)->code : nil; }
- (void)setDismissTitle:(NSString *)title {
    if (dismissed || ![title length]) return;
    [cancelButton setTitle:title];
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
}
- (void)setHighlightView:(NSView *)view {
    if (highlightView == view) return;
    [highlightView release];
    highlightView = [view retain];
    [self setNeedsDisplay:YES];
}
- (NSView *)highlightView { return highlightView; }
- (BOOL)choseSave { return choseSave; }
- (BOOL)confirmed { return confirmed; }
- (BOOL)closedWithWindow { return ownerWent; }
- (NSString *)accessibilityRole { return NSAccessibilitySheetRole; }
- (NSString *)accessibilityLabel { return [heading stringValue]; }
- (NSString *)accessibilityHelp {
    return codeView ? [NSString stringWithFormat:@"%@ %@", [explanation stringValue], [self code]] : [explanation stringValue];
}
- (void)drawRect:(NSRect)dirty {
    if (detached) return;
    BOOL dark = LMIsDark();
    CGFloat alpha = dark ? LMOpacityScrimDark : LMOpacityScrimLight;
    CGFloat fade = MIN(1.0, MAX(0.0, scrim.value));
    NSRect full = [self bounds];
    NSRect spot = NSZeroRect;
    if (highlightView && [highlightView window] == [self window] && ![highlightView isHiddenOrHasHiddenAncestor]) {
        spot = NSIntersectionRect(full, [self convertRect:[highlightView bounds] fromView:highlightView]);
    }
    if (!NSIsEmptyRect(spot) && !NSEqualRects(spot, full)) {
        CGFloat outer = fade * alpha;
        [[NSColor colorWithCalibratedWhite:0 alpha:outer] set];
        if (NSMinY(spot) > NSMinY(full))
            NSRectFillUsingOperation(NSMakeRect(NSMinX(full), NSMinY(full), NSWidth(full), NSMinY(spot) - NSMinY(full)), NSCompositeSourceOver);
        if (NSMaxY(spot) < NSMaxY(full))
            NSRectFillUsingOperation(NSMakeRect(NSMinX(full), NSMaxY(spot), NSWidth(full), NSMaxY(full) - NSMaxY(spot)), NSCompositeSourceOver);
        if (NSMinX(spot) > NSMinX(full))
            NSRectFillUsingOperation(NSMakeRect(NSMinX(full), NSMinY(spot), NSMinX(spot) - NSMinX(full), NSHeight(spot)), NSCompositeSourceOver);
        if (NSMaxX(spot) < NSMaxX(full))
            NSRectFillUsingOperation(NSMakeRect(NSMaxX(spot), NSMinY(spot), NSMaxX(full) - NSMaxX(spot), NSHeight(spot)), NSCompositeSourceOver);
        [[NSColor colorWithCalibratedWhite:0 alpha:outer * 0.22] set];
        NSRectFillUsingOperation(spot, NSCompositeSourceOver);
        LMPalette pal = LMPaletteCurrent();
        unsigned base = dark ? LMPaletteDarkCanvas : LMPaletteLightCanvas;
        unsigned accent = LMEnsureContrast(pal.accent, base, dark, 4.5);
        [[LMRawColor(accent) colorWithAlphaComponent:fade * 0.9] setStroke];
        NSBezierPath *ring = [NSBezierPath bezierPathWithRect:NSInsetRect(spot, 1.0, 1.0)];
        [ring setLineWidth:2.0];
        [ring stroke];
    } else {
        [[NSColor colorWithCalibratedWhite:0 alpha:fade * alpha] set];
        NSRectFillUsingOperation(full, NSCompositeSourceOver);
    }
    if (departure) {
        NSRect rect = [panel frame];
        rect.origin.y += NSHeight(rect) - [departure size].height;
        rect.size = [departure size];
        [departure drawInRect:rect fromRect:NSZeroRect operation:NSCompositeSourceOver
            fraction:MIN(1.0, MAX(0.0, scrim.value / MAX(0.01, departFrom))) respectFlipped:YES hints:nil];
    }
}
- (NSView *)hitTest:(NSPoint)point { return dismissed ? nil : [super hitTest:point]; }
- (BOOL)lumenBlocksScrollMomentum { return YES; }
- (void)mouseDown:(NSEvent *)event {}
- (void)rightMouseDown:(NSEvent *)event {}
- (void)otherMouseDown:(NSEvent *)event {}
- (void)scrollWheel:(NSEvent *)event {}
- (void)mouseMoved:(NSEvent *)event { (void)event; }

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (dismissed || [event type] != NSKeyDown) return NO;
    NSString *key = [event charactersIgnoringModifiers];
    if ([key isEqual:@"\033"] || [key isEqual:@"\r"] || [key isEqual:@"\n"] || [key isEqual:@"\003"]) {
        if (![event isARepeat]) {
            if (safeDefault && ![key isEqual:@"\033"]) [saveButton performClick:self];
            else if (forwardDefault && ![key isEqual:@"\033"]) [confirmButton performClick:self];
            else [self cancel:self];
        }
        return YES;
    }
    if ([key isEqual:@"\t"] || [key isEqual:@"\031"]) {
        NSWindow *owner = [self window];
        BOOL reverse = ([event modifierFlags] & NSShiftKeyMask) || [key isEqual:@"\031"];
        NSMutableArray *actions = [NSMutableArray arrayWithObjects:cancelButton, saveButton ?: confirmButton, saveButton ? confirmButton : nil, nil];
        if (alternativeButton) [actions addObject:alternativeButton];
        // After the actions Tab wraps to the top of the sheet: the text, then the checkbox under it.
        if (reader) [actions addObject:reader];
        [actions addObjectsFromArray:[self bodyControls]];
        if (optionButton) [actions addObject:optionButton];
        NSUInteger i = [actions indexOfObjectIdenticalTo:[owner firstResponder]];
        if (i == NSNotFound) i = 0;
        NSView *next = [actions objectAtIndex:(i + (reverse ? [actions count]-1 : 1)) % [actions count]];
        [owner makeFirstResponder:next];
        if (next == reader) [[body documentView] scrollPoint:NSMakePoint(0, NSMinY([plate frame]) - LMSpace3)];
        else if ([next isDescendantOf:[body documentView]])
            [next scrollRectToVisible:NSInsetRect([next bounds], -LMSpace1, -LMSpace1)];
        return YES;
    }
    // A text that can be selected can be copied. The owner's menu is behind the sheet.
    if (reader && [[self window] firstResponder] == reader
        && ([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask))) {
        if ([[key lowercaseString] isEqual:@"a"]) { [reader selectAll:nil]; return YES; }
        if ([[key lowercaseString] isEqual:@"c"]) {
            NSRange chosen = [reader selectedRange];
            if (chosen.length) LMCopyPlainText([[reader string] substringWithRange:chosen], reader, NSZeroRect);
            return YES;
        }
    }
    return NO;
}
- (void)keyDown:(NSEvent *)event {
    if ([self performKeyEquivalent:event]) return;
    NSString *key = [event charactersIgnoringModifiers];
    if (![key length]) return;
    CGFloat line = LMTypeBodyHeight * textScale;
    NSView *page = [body documentView];
    NSRect visible = [page visibleRect];
    CGFloat top = NSMinY(visible), step = LMScrollPageFraction * NSHeight(visible);
    switch ([key characterAtIndex:0]) {
        case NSPageUpFunctionKey: top -= step; break;
        case NSPageDownFunctionKey: top += step; break;
        case NSUpArrowFunctionKey: top -= line; break;
        case NSDownArrowFunctionKey: top += line; break;
        case NSHomeFunctionKey: top = NSMinY([page bounds]); break;
        case NSEndFunctionKey: top = NSMaxY([page bounds]) - NSHeight(visible); break;
        default: return;
    }
    [page scrollPoint:NSMakePoint(0, top)];
}

- (void)finish:(BOOL)accepted closing:(BOOL)closing {
    if (dismissed || ![self superview]) return;
    [[self retain] autorelease];
    dismissed = YES;
    ownerWent = closing;
    confirmed = accepted && confirmButton != nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    NSWindow *owner = [[[self window] retain] autorelease];
    [owner setDefaultButtonCell:previousDefault];
    [previousDefault setKeyEquivalent:previousKey];
    [cancelButton setNextKeyView:nil];
    [confirmButton setNextKeyView:nil];
    [saveButton setNextKeyView:nil];
    [highlightView release];
    highlightView = nil;
    if (!closing && previous && [previous window] == owner && ![previous isHiddenOrHasHiddenAncestor]
        && [owner makeFirstResponder:previous]) {
        if (selection.location != NSNotFound && [previous isKindOfClass:[NSControl class]]) {
            NSText *editor = [(NSControl *)previous currentEditor];
            if (NSMaxRange(selection) <= [[editor string] length]) [editor setSelectedRange:selection];
        }
    } else [owner makeFirstResponder:nil];
    // Detached, the answered question stays as it is until the window goes
    // or the next question takes its place. An empty window is never shown.
    if (closing) {
        [self stopMotion];
        [self removeFromSuperview];
    } else if (!detached) [self animate:NO];
    if (!withdrawn) [NSApp sendAction:action to:target from:self];
    [target release];
    target = nil;
    if (detached && !closing && [owner isVisible] && ![[self class] activeIn:owner]) [owner close];
}
- (void)selectSave:(id)sender {
    if (dismissed) return;
    choseSave = YES;
    [self finish:NO closing:NO];
}
- (void)selectAlternative:(id)sender {
    if (dismissed) return;
    choseAlternative = YES;
    [self finish:NO closing:NO];
}
- (void)ownerClosed:(NSNotification *)note { [self finish:NO closing:YES]; }
- (void)cancelOperation:(id)sender { [self cancel:sender]; }
- (void)cancel:(id)sender { [self finish:NO closing:NO]; }
- (void)withdraw {
    withdrawn = YES;
    [self finish:NO closing:NO];
}
- (void)confirm:(id)sender { [self finish:YES closing:NO]; }
@end

@interface LMFormSheetRow : NSObject {
@public
    NSString *key;
    NSTextField *labelView;
    NSControl *control;
    LMFormInput *textInput;
    NSTextField *helpView;
    NSString *helpText;
}
@end

@implementation LMFormSheetRow
- (void)dealloc {
    [key release];
    [labelView release];
    [control release];
    [textInput release];
    [helpView release];
    [helpText release];
    [super dealloc];
}
@end

@interface LMFormDisclosure : NSButton
@end
@implementation LMFormDisclosure
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    BOOL rtl = LMViewIsRTL(self);
    CGFloat gap = LMSizeIcon+LMSpace2;
    if ([[self window] firstResponder] == self) {
        [LMColorAccentText() setStroke];
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,1,1)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [ring setLineWidth:LMStrokeFocus]; [ring stroke];
    }
    NSRect r = NSMakeRect(LMSpace1,NSMidY(b)-LMSizeIcon/2,LMSizeIcon,LMSizeIcon);
    LMDrawIcon([self state]==NSOnState ? LMIconChevronDown : LMIconChevron,LMLogicalRect(b,r,rtl),LMColorAccentText(),rtl);
    NSRect text = NSMakeRect(gap,NSMidY(b)-ceil([[self font] pointSize]*.7),NSWidth(b)-gap-LMSpace1,NSHeight(b));
    LMDrawLabel([self title],LMLogicalRect(b,text,rtl),[self font],LMColorAccentText());
}
- (BOOL)accessibilityExpanded { return [self state] == NSOnState; }
- (NSString *)accessibilityLabel { return [self toolTip]; }
@end

@interface LMFormSheet ()
- (void)sayOutcome:(NSString *)words;
- (void)tellWindow;
@end
@implementation LMFormSheet

+ (instancetype)presentFormIn:(NSWindow *)owner header:(CGFloat)inset title:(NSString *)title
    explanation:(NSString *)message confirm:(NSString *)verb target:(id)receiver action:(SEL)selector {
    NSString *actionVerb = [verb length] ? verb : NSLocalizedString(@"Apply", nil);
    LMFormSheet *sheet = [super presentIn:owner header:inset title:title
                              explanation:message ?: @"" confirm:actionVerb
                                   target:receiver action:selector];
    if (!sheet) return nil;
    sheet->entries = [[NSMutableArray alloc] init];
    sheet->constructive = YES;
    [sheet->confirmButton setAction:@selector(submitSheet:)];
    [sheet->confirmButton setTitle:actionVerb];
    [sheet->cancelButton setKeyEquivalent:@""];
    [owner setDefaultButtonCell:[sheet->confirmButton cell]];
    [sheet->confirmButton setKeyEquivalent:@"\r"];
    [sheet refreshColors:nil];
    [sheet resizeSubviewsWithOldSize:NSZeroSize];
    return sheet;
}

- (void)dealloc {
    for (LMFormSheetRow *row in entries) {
        if (row->textInput) [row->textInput setDelegate:nil];
    }
    [entries release];
    [super dealloc];
}

- (void)setValidator:(id<LMFormSheetValidator>)delegate {
    validator = delegate;
    if (outcome || ![delegate respondsToSelector:@selector(formSheetMayClose:)]) return;
    outcome = LMFormLabel([body documentView], @"");
    // Drawn where the app has LumenProgress.inc. The words say the same.
    Class mark = NSClassFromString(@"LMLoadingIndicator");
    if (mark) {
        activity = [[[mark alloc] initWithFrame:NSZeroRect] autorelease];
        [activity setHidden:YES];
        [[body documentView] addSubview:activity];
    }
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
}
- (id<LMFormSheetValidator>)validator { return validator; }

- (void)refreshColors:(NSNotification *)note {
    LMPalette p = LMPaletteCurrent();
    BOOL dark = p.dark;
    NSColor *ink = LMRawColor(p.ink);
    NSColor *secondary = LMRawColor(dark ? LMPaletteDarkSecondary : LMPaletteLightSecondary);
    NSColor *danger = LMRawColor(dark ? LMPaletteDarkDanger : LMPaletteLightDanger);
    [heading setTextColor:ink];
    [explanation setTextColor:secondary];
    [self assignRoles];
    for (LMFormSheetRow *row in entries) {
        [row->labelView setTextColor:ink];
        if (row->textInput) {
            [row->textInput setTextColor:ink];
            [row->textInput setBackgroundColor:LMRawColor(p.controlBg)];
            LMSyncTextFieldEditor(row->textInput);
            [row->textInput setNeedsDisplay:YES];
            [row->textInput->hint setTextColor:(row->textInput->invalid ? danger : secondary)];
        } else {
            if (row->helpView) [row->helpView setTextColor:secondary];
            [row->control setNeedsDisplay:YES];
        }
    }
    [outcome setTextColor:working ? secondary : danger];
    if (revealButton) [revealButton setAttributedTitle:[[[NSAttributedString alloc] initWithString:[revealButton title]
        attributes:[NSDictionary dictionaryWithObjectsAndKeys:[revealButton font], NSFontAttributeName,
            ink, NSForegroundColorAttributeName, nil]] autorelease]];
    [self setNeedsDisplay:YES];
    [panel setNeedsDisplay:YES];
    (void)note;
}

- (CGFloat)measureBody:(CGFloat)width {
    CGFloat y = [super measureBody:width];
    if (![entries count]) return y;
    BOOL collapsed = NO;
    CGFloat minTarget = touch ? LMSizeTouchTarget : LMSizeControl;
    CGFloat controlH = MAX(minTarget, ceil(LMTypeLabelHeight * textScale) + LMSpace3);
    for (NSUInteger i = 0; i < [entries count]; i++) {
        LMFormSheetRow *row = [entries objectAtIndex:i];
        [row->control setHidden:collapsed];
        [row->labelView setHidden:collapsed || row->control == disclosure];
        [row->helpView setHidden:collapsed];
        if (row->textInput) [row->textInput->hint setHidden:collapsed];
        if (collapsed) continue;
        if (row->control == revealButton) {
            [row->labelView setHidden:YES];
            CGFloat h = MAX(minTarget, LMTextHeight([revealButton title], [revealButton font],
                MAX(1, width - LMSizeTarget)) + LMSpace2);
            [revealButton setFrame:NSMakeRect(0, y + LMSpace3, width, h)];
            y += LMSpace3 + h;
            continue;
        }
        y += LMSpace4;
        if (row->control == disclosure) {
            collapsed = [disclosure state] != NSOnState;
        } else {
            y = LMPlaceLabel(row->labelView, 0, y, width, LMTypeLabelHeight * textScale, nil) + LMSpace1;
        }
        [row->control setFrame:NSMakeRect(0, y, width, controlH)];
        y += controlH;
        if (row->textInput) {
            y += LMSpace1;
            NSString *alt = row->textInput->invalid ? row->textInput->help : row->textInput->remedy;
            y = LMPlaceLabel(row->textInput->hint, 0, y, width, LMTypeCaptionHeight * textScale, alt);
        } else if (row->helpView && [row->helpText length]) {
            y += LMSpace1;
            y = LMPlaceLabel(row->helpView, 0, y, width, LMTypeCaptionHeight * textScale, nil);
        }
    }
    if (outcome) {
        // Its line is kept from the start, so the actions stay put when the work begins.
        CGFloat line = LMTypeBodyHeight * textScale, mark = activity && ![activity isHidden] ? line + LMSpace2 : 0;
        y += LMSpace3;
        [activity setFrame:NSMakeRect(rtl ? width - line : 0, y, line, line)];
        y = LMPlaceLabel(outcome, rtl ? 0 : mark, y, MAX(1, width - mark), line, nil);
    }
    return y;
}

- (void)setTextScale:(CGFloat)scale touch:(BOOL)coarse rightToLeft:(BOOL)rightToLeft {
    for (LMFormSheetRow *row in entries) {
        CGFloat sc = scale > 0 ? scale : 1;
        [row->labelView setFont:LMFont(LMTypeLabelSize * sc, NO)];
        [row->labelView setAlignment:rightToLeft ? NSRightTextAlignment : NSLeftTextAlignment];
        [row->control setFont:LMFont(LMTypeLabelSize * sc, NO)];
        if (row->textInput) {
            [row->textInput setAlignment:rightToLeft ? NSRightTextAlignment : NSLeftTextAlignment];
            [row->textInput->hint setFont:LMFont(LMTypeCaptionSize * sc, NO)];
            [row->textInput->hint setAlignment:[row->labelView alignment]];
        } else if (row->helpView) {
            [row->helpView setFont:LMFont(LMTypeCaptionSize * sc, NO)];
            [row->helpView setAlignment:[row->labelView alignment]];
        }
    }
    [outcome setFont:LMFont(LMTypeBodySize * (scale > 0 ? scale : 1), NO)];
    [outcome setAlignment:rightToLeft ? NSRightTextAlignment : NSLeftTextAlignment];
    [super setTextScale:scale touch:coarse rightToLeft:rightToLeft];
}

- (NSArray *)focusOrder {
    NSMutableArray *order = [NSMutableArray array];
    if (reader) [order addObject:reader];
    for (LMFormSheetRow *row in entries) {
        if (row->control && ![row->control isHidden] && [row->control isEnabled]) {
            [order addObject:row->control];
        }
    }
    if (alternativeButton) [order addObject:alternativeButton];
    if (cancelButton && [cancelButton isEnabled]) [order addObject:cancelButton];
    if (confirmButton && [confirmButton isEnabled]) [order addObject:confirmButton];
    return order;
}

- (void)rebuildFocusRing {
    NSArray *order = [self focusOrder];
    NSUInteger n = [order count];
    for (NSUInteger i = 0; i < n; i++) {
        NSView *cur = [order objectAtIndex:i];
        NSView *nxt = [order objectAtIndex:(i + 1) % n];
        [cur setNextKeyView:nxt];
    }
}

- (NSTextField *)fieldForKey:(NSString *)key {
    for (LMFormSheetRow *row in entries) {
        if ([row->key isEqualToString:key] && row->textInput) return row->textInput;
    }
    return nil;
}

- (NSControl *)controlForKey:(NSString *)key {
    for (LMFormSheetRow *row in entries) {
        if ([row->key isEqualToString:key]) return row->control;
    }
    return nil;
}

- (NSString *)stringForKey:(NSString *)key {
    LMFormInput *input = (LMFormInput *)[self fieldForKey:key];
    return input ? [input currentValue] : nil;
}

- (NSTextField *)addField:(NSString *)key label:(NSString *)label required:(BOOL)required
                    value:(NSString *)value help:(NSString *)help remedy:(NSString *)remedy {
    NSParameterAssert([key length] && ![self controlForKey:key] && [remedy length]);
    NSView *page = [body documentView];
    LMFormInput *input = [[[LMFormInput alloc] initWithFrame:NSZeroRect] autorelease];
    input->key = [key copy];
    input->help = [(help ?: @"") copy];
    input->remedy = [remedy copy];
    input->required = required;
    NSTextField *lbl = LMFormLabel(page, label ?: @"");
    [input setFieldLabel:lbl];
    [input setStringValue:value ?: @""];
    [input setDelegate:self];
    [page addSubview:input];
    input->hint = [LMFormLabel(page, help ?: @"") retain];

    LMFormSheetRow *row = [[[LMFormSheetRow alloc] init] autorelease];
    row->key = [key copy];
    row->labelView = [lbl retain];
    row->control = [input retain];
    row->textInput = [input retain];
    [entries addObject:row];

    [self rebuildFocusRing];
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
    if ([entries count] == 1 && [self window]) {
        [[self window] makeFirstResponder:input];
        LMSyncTextFieldEditor(input);
    }
    return input;
}

- (NSTextField *)addSecureField:(NSString *)key label:(NSString *)label
                          help:(NSString *)help remedy:(NSString *)remedy {
    NSTextField *field = [self addField:key label:label required:YES value:@"" help:help remedy:remedy];
    [(LMFormInput *)field hideTyping];
    [self refreshColors:nil];
    return field;
}

- (NSTextField *)addCodeField:(NSString *)key label:(NSString *)label digits:(NSUInteger)most
                         help:(NSString *)help remedy:(NSString *)remedy {
    LMFormInput *field = (LMFormInput *)[self addField:key label:label required:YES value:@"" help:help remedy:remedy];
    field->code = YES;
    field->digits = most;
    return field;
}

- (void)addControl:(NSString *)key label:(NSString *)label control:(NSControl *)control help:(NSString *)help {
    NSParameterAssert([key length] && ![self controlForKey:key] && control != nil);
    NSView *page = [body documentView];
    NSTextField *lbl = LMFormLabel(page, label ?: @"");
    [page addSubview:control];
    NSTextField *hlp = [help length] ? LMFormLabel(page, help) : nil;

    LMFormSheetRow *row = [[[LMFormSheetRow alloc] init] autorelease];
    row->key = [key copy];
    row->labelView = [lbl retain];
    row->control = [control retain];
    row->helpView = [hlp retain];
    row->helpText = [help copy];
    [entries addObject:row];

    [self rebuildFocusRing];
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
    // As with a field, the keyboard starts on what there is to choose, so Return takes the choice shown.
    if ([entries count] == 1 && !explicitConfirmation && [control acceptsFirstResponder])
        [[self window] makeFirstResponder:control];
}

- (void)setHelp:(NSString *)help forKey:(NSString *)key {
    for (LMFormSheetRow *row in entries) {
        if (![row->key isEqual:key] || row->textInput || [row->helpText ?: @"" isEqual:help ?: @""]) continue;
        [row->helpText autorelease];
        row->helpText = [help copy];
        if (!row->helpView && [help length]) row->helpView = [LMFormLabel([body documentView], help) retain];
        [row->helpView setStringValue:help ?: @""];
        [self setTextScale:textScale touch:touch rightToLeft:rtl];
        [self refreshColors:nil];
        [self resizeSubviewsWithOldSize:NSZeroSize];
        if ([help length]) LMAnnounce(row->control, help);
    }
}

- (NSButton *)offerReveal:(NSString *)title {
    NSParameterAssert(!revealButton && [title length]);
    revealButton = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [revealButton setButtonType:NSSwitchButton];
    [revealButton setTitle:title];
    [[revealButton cell] setWraps:YES];
    [revealButton setTarget:self];
    [revealButton setAction:@selector(reveal:)];
    [self addControl:@"LMFormReveal" label:nil control:revealButton help:nil];
    [self refreshColors:nil];
    return revealButton;
}
- (void)reveal:(id)sender {
    (void)sender;
    for (LMFormSheetRow *row in entries)
        if (row->textInput && row->textInput->secret)
            [row->textInput setRevealed:[revealButton state] == NSOnState && !working];
}
- (void)clearSecret:(NSString *)key {
    LMFormInput *input = (LMFormInput *)[self fieldForKey:key];
    if (input && (input->secret || input->code)) [input wipe];
}
- (void)clearSecrets {
    for (LMFormSheetRow *row in entries) if (row->textInput) [self clearSecret:row->key];
}

- (BOOL)isWorking { return working; }
- (void)setCancelable:(BOOL)flag {
    if (!flag && [[self window] firstResponder] == cancelButton) [[self window] makeFirstResponder:self];
    [cancelButton setEnabled:flag];
    [self rebuildFocusRing];
    [self tellWindow];
}
// The work reports from outside any event, and assistive technology reads the
// window after one.
- (void)tellWindow { [[self window] update]; }
- (void)setWorking:(NSString *)words {
    BOOL starts = [words length] > 0;
    if (starts && !working) {
        // The keyboard waits on Cancel, the one thing left to answer.
        [[self window] makeFirstResponder:cancelButton];
    }
    working = starts;
    [self reveal:nil];
    for (LMFormSheetRow *row in entries) [row->control setEnabled:!starts];
    [confirmButton setEnabled:!starts];
    [cancelButton setEnabled:YES];
    [self sayOutcome:words];
    [self rebuildFocusRing];
    [self tellWindow];
}
- (void)sayOutcome:(NSString *)words {
    if (!outcome) return;
    [outcome setStringValue:words ?: @""];
    [activity setHidden:!working];
    [activity performSelector:@selector(setLabel:) withObject:words];
    [self refreshColors:nil];
    [self resizeSubviewsWithOldSize:NSZeroSize];
    if ([words length]) {
        [[body documentView] scrollRectToVisible:[outcome frame]];
        LMAnnounce(outcome, words);
    }
}
- (void)finishWork {
    working = NO;
    [self finish:YES closing:NO];
}
- (void)answerProblem:(NSString *)words forKey:(NSString *)key {
    if (working) [self setWorking:nil];
    LMFormInput *input = (LMFormInput *)[self fieldForKey:key];
    if (!input) {
        // Nothing typed was wrong, so the keyboard is where trying again is.
        [self sayOutcome:words];
        [[self window] makeFirstResponder:confirmButton];
        [self tellWindow];
        return;
    }
    input->invalid = YES;
    [input->hint setStringValue:words ?: input->remedy];
    [self refreshColors:nil];
    [self resizeSubviewsWithOldSize:NSZeroSize];
    [self focusFieldForKey:key selectingRange:NSMakeRange(0, NSUIntegerMax)];
    [[body documentView] scrollRectToVisible:NSUnionRect([input->fieldLabel frame], [input->hint frame])];
    LMAnnounce(input, [input->hint stringValue]);
    [self tellWindow];
}

- (void)toggleDetails:(id)sender {
    if (sender && [disclosure state] != NSOnState) [[self window] makeFirstResponder:disclosure];
    [disclosure setNeedsDisplay:YES];
    [self resizeSubviewsWithOldSize:NSZeroSize];
    [self rebuildFocusRing];
    // Initial construction can put the disclosure below the fold. Only
    // follow it when somebody actually toggles the group.
    if (sender) [disclosure scrollRectToVisible:[disclosure bounds]];
}
- (NSButton *)addDetailsDisclosure:(NSString *)title {
    NSParameterAssert(!disclosure && [title length]);
    disclosure = [[[LMFormDisclosure alloc] initWithFrame:NSZeroRect] autorelease];
    [disclosure setToolTip:title];
    [disclosure setTitle:title];
    [disclosure setButtonType:NSPushOnPushOffButton];
    [disclosure setBordered:NO];
    [disclosure setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [disclosure setTarget:self];
    [disclosure setAction:@selector(toggleDetails:)];
    [self addControl:@"LMFormDetails" label:nil control:disclosure help:nil];
    [self toggleDetails:nil];
    return disclosure;
}

// Nothing about a hidden field is exported but its name, so the sheet says what was wrong with it.
- (NSString *)accessibilityHelp {
    NSString *words = [super accessibilityHelp];
    for (LMFormSheetRow *row in entries)
        if (row->textInput && row->textInput->secret && row->textInput->invalid)
            words = [NSString stringWithFormat:@"%@ %@", [row->textInput->hint stringValue], words];
    return words;
}
- (void)focusFieldForKey:(NSString *)key selectingRange:(NSRange)range {
    NSTextField *field = [self fieldForKey:key];
    if (!field || ![self window]) return;
    [[self window] makeFirstResponder:field];
    // In a small window the field can start below what is seen.
    [[body documentView] scrollRectToVisible:NSUnionRect([((LMFormInput *)field)->fieldLabel frame], [field frame])];
    LMSyncTextFieldEditor(field);
    NSText *editor = [field currentEditor];
    if (editor && range.location != NSNotFound) {
        NSUInteger len = [[editor string] length];
        NSUInteger loc = MIN(range.location, len);
        NSUInteger span = MIN(range.length, len - loc);
        [editor setSelectedRange:NSMakeRange(loc, span)];
    }
}

- (BOOL)validateSheetInput:(LMFormInput *)input {
    NSString *value = [input currentValue] ?: @"";
    BOOL valid = YES;
    if ([input isBlank]) {
        valid = !input->required;
    } else if ([validator respondsToSelector:@selector(formSheet:acceptsValue:forKey:)]) {
        valid = [validator formSheet:self acceptsValue:value forKey:input->key];
    }
    input->changed = NO;
    NSString *activeRemedy = input->remedy;
    if (!valid && [validator respondsToSelector:@selector(formSheet:remedyForKey:value:)]) {
        NSString *custom = [validator formSheet:self remedyForKey:input->key value:value];
        if ([custom length]) activeRemedy = custom;
    }
    NSString *nextHint = valid ? (input->help ?: @"") : activeRemedy;
    BOOL changedState = (input->invalid != !valid) || ![[input->hint stringValue] isEqualToString:nextHint];
    if (changedState) {
        input->invalid = !valid;
        [input->hint setStringValue:nextHint];
        [self refreshColors:nil];
        [self resizeSubviewsWithOldSize:NSZeroSize];
        if (!valid) LMAnnounce(input, activeRemedy);
    }
    return valid;
}

- (BOOL)revalidateKey:(NSString *)key {
    LMFormInput *input = (LMFormInput *)[self fieldForKey:key];
    return input ? [self validateSheetInput:input] : YES;
}

- (void)setString:(NSString *)value forKey:(NSString *)key {
    LMFormInput *input = (LMFormInput *)[self fieldForKey:key];
    if (!input) return;
    [input setStringValue:value ?: @""];
    if (input->invalid) [self validateSheetInput:input];
}

- (void)controlTextDidBeginEditing:(NSNotification *)note {
    LMFormInput *input = [note object];
    if ([input isKindOfClass:[NSTextField class]]) {
        LMPalette p = LMPaletteCurrent();
        [input setTextColor:LMRawColor(p.ink)];
        [input setBackgroundColor:LMRawColor(p.controlBg)];
        LMSyncTextFieldEditor(input);
    }
    [[body documentView] scrollRectToVisible:[input frame]];
}

- (void)controlTextDidChange:(NSNotification *)note {
    LMFormInput *input = [note object];
    if ([input isKindOfClass:[LMFormInput class]]) {
        if (input->digits) [input keepDigits];
        input->changed = YES;
        if (input->invalid) [self validateSheetInput:input];
    }
}

- (void)controlTextDidEndEditing:(NSNotification *)note {
    LMFormInput *input = [note object];
    if ([input isKindOfClass:[LMFormInput class]] && input->changed) {
        [self validateSheetInput:input];
    }
}

- (void)stepFocusBackward:(BOOL)reverse {
    NSWindow *owner = [self window];
    NSArray *order = [self focusOrder];
    if (!owner || ![order count]) return;
    id focus = [owner firstResponder];
    if ([focus isKindOfClass:[NSText class]] && [(NSText *)focus isFieldEditor]) {
        focus = [(NSText *)focus delegate];
    }
    NSUInteger i = [order indexOfObjectIdenticalTo:focus];
    NSUInteger nextIdx = (i == NSNotFound)
        ? 0
        : (i + (reverse ? [order count] - 1 : 1)) % [order count];
    NSView *next = [order objectAtIndex:nextIdx];
    [owner makeFirstResponder:next];
    if ([next isKindOfClass:[NSTextField class]]) {
        LMSyncTextFieldEditor((NSTextField *)next);
    }
    if ([next isDescendantOf:[body documentView]]) {
        [[body documentView] scrollRectToVisible:[next convertRect:[next bounds] toView:[body documentView]]];
    }
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command {
    (void)control;
    (void)textView;
    if (sel_isEqual(command, @selector(cancelOperation:))) {
        [self cancel:self];
        return YES;
    }
    if (sel_isEqual(command, @selector(insertNewline:))) {
        [self submitSheet:self];
        return YES;
    }
    if (sel_isEqual(command, @selector(insertTab:))) {
        [self stepFocusBackward:NO];
        return YES;
    }
    if (sel_isEqual(command, @selector(insertBacktab:))) {
        [self stepFocusBackward:YES];
        return YES;
    }
    return NO;
}

- (void)requireExplicitConfirmation {
    explicitConfirmation = YES;
    [confirmButton setKeyEquivalent:@""];
    [[self window] makeFirstResponder:cancelButton];
}

- (BOOL)choiceDropdownIsOpen {
    Class menuClass = NSClassFromString(@"LMChoiceMenu");
    return menuClass != Nil && [[[self window] firstResponder] isKindOfClass:menuClass];
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (dismissed || [event type] != NSKeyDown) return NO;
    if ([self choiceDropdownIsOpen]) {
        NSString *ck = [event charactersIgnoringModifiers];
        if ([ck isEqual:@"\033"] || [ck isEqual:@"\r"] || [ck isEqual:@"\n"] || [ck isEqual:@"\003"]) {
            if (![event isARepeat]) [[[self window] firstResponder] keyDown:event];
            return YES;
        }
        return NO;
    }
    NSString *key = [event charactersIgnoringModifiers];
    if ([key isEqual:@"\033"]) {
        if (![event isARepeat]) [self cancel:self];
        return YES;
    }
    if ([key isEqual:@"\r"] || [key isEqual:@"\n"] || [key isEqual:@"\003"]) {
        if (![event isARepeat]) {
            if (alternativeButton && [[self window] firstResponder] == alternativeButton)
                [alternativeButton performClick:self];
            else if (explicitConfirmation && [[self window] firstResponder] != confirmButton)
                [self cancel:self];
            // Return never answers yes while the ring is on Cancel. A second Return does not stop work under way.
            else if ([[self window] firstResponder] == cancelButton && !working)
                [self cancel:self];
            else [self submitSheet:self];
        }
        return YES;
    }
    if ([key isEqual:@"\t"] || [key isEqual:@"\031"]) {
        BOOL reverse = (([event modifierFlags] & NSShiftKeyMask) != 0) || [key isEqual:@"\031"];
        [self stepFocusBackward:reverse];
        return YES;
    }
    return NO;
}

- (void)submitSheet:(id)sender {
    (void)sender;
    if (dismissed || submittingSheet || working) return;
    if ([[NSApp currentEvent] type] == NSKeyDown && [[NSApp currentEvent] isARepeat]) return;
    submittingSheet = YES;
    LMFormInput *firstInvalid = nil;
    for (LMFormSheetRow *row in entries) {
        if (row->textInput && ![self validateSheetInput:row->textInput] && !firstInvalid) {
            firstInvalid = row->textInput;
        }
    }
    if (firstInvalid) {
        if (disclosure && [firstInvalid isHidden]) {
            [disclosure setState:NSOnState];
            [self toggleDetails:nil];
        }
        [[self window] makeFirstResponder:firstInvalid];
        LMSyncTextFieldEditor(firstInvalid);
        [[body documentView] scrollRectToVisible:
            NSUnionRect([firstInvalid->fieldLabel frame], [firstInvalid->hint frame])];
        submittingSheet = NO;
        return;
    }
    [self sayOutcome:nil];
    BOOL closes = ![validator respondsToSelector:@selector(formSheetMayClose:)] || [validator formSheetMayClose:self];
    submittingSheet = NO;
    if (closes) [self finish:YES closing:NO];
}

- (void)cancel:(id)sender {
    if (!working) { [super cancel:sender]; return; }
    if ([cancelButton isEnabled] && [validator respondsToSelector:@selector(formSheetStopWork:)])
        [validator formSheetStopWork:self];
}

- (void)finish:(BOOL)accepted closing:(BOOL)closing {
    [[self retain] autorelease];
    if (!dismissed) {
        for (LMFormSheetRow *row in entries) {
            if (!row->textInput) continue;
            [row->textInput setDelegate:nil];
            // The sheet is drawn once more on its way out.
            if (row->textInput->secret) [row->textInput setRevealed:NO];
        }
        if (!accepted) [self clearSecrets];
        if ([self window] && [[[self window] firstResponder] isKindOfClass:[NSText class]]) {
            [[self window] makeFirstResponder:nil];
        }
    }
    [super finish:accepted closing:closing];
    // The action has read what it needed.
    [self clearSecrets];
}

@end
