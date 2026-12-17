// SPDX-License-Identifier: LGPL-2.1-or-later
#import "LumenForm.h"

@interface LMFormPage : NSView
@end
@implementation LMFormPage
- (BOOL)isFlipped { return YES; }
@end

@interface LMFormInput : NSTextField {
@public
    NSString *key, *help, *remedy;
    NSTextField *label, *hint;
    BOOL required, changed, invalid;
}
@end

@implementation LMFormInput
- (void)dealloc {
    [key release]; [help release]; [remedy release];
    [label release]; [hint release];
    [super dealloc];
}
- (NSString *)accessibilityLabel { return [label stringValue]; }
- (NSString *)accessibilityHelp { return [hint stringValue]; }
- (id)accessibilityTitleUIElement { return label; }
- (BOOL)accessibilityRequired { return required; }
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    LMPalette p = LMPaletteCurrent();
    BOOL focus = [self currentEditor] != nil;
    CGFloat stroke = focus ? LMStrokeFocus : LMStrokeRule;
    NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:
        NSInsetRect([self bounds], stroke / 2, stroke / 2)
        xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [outline setLineWidth:stroke];
    [LMRawColor(focus ? p.accentText :
        (p.dark ? LMPaletteDarkOutline : LMPaletteLightOutline)) set];
    [outline stroke];
}
- (NSString *)currentValue {
    return [self currentEditor] ? [[self currentEditor] string] : [self stringValue];
}
@end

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
    for (LMFormInput *input in inputs) {
        [input->label setTextColor:ink];
        [input setTextColor:ink];
        [input setBackgroundColor:LMRawColor(p.controlBg)];
        [[input currentEditor] setBackgroundColor:[input backgroundColor]];
        [[input currentEditor] setTextColor:ink];
        [input setNeedsDisplay:YES];
        [input->hint setTextColor:LMRawColor(input->invalid ?
            (p.dark ? LMPaletteDarkDanger : LMPaletteLightDanger) :
            (p.dark ? LMPaletteDarkSecondary : LMPaletteLightSecondary))];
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
    for (LMFormInput *input in inputs) [input setDelegate:nil];
    [buttons release]; [inputs release]; [resultExample release];
    [super dealloc];
}

- (NSTextField *)fieldForKey:(NSString *)key {
    for (LMFormInput *input in inputs) if ([input->key isEqual:key]) return input;
    return nil;
}

- (NSString *)stringForKey:(NSString *)key {
    return [(LMFormInput *)[self fieldForKey:key] currentValue];
}

- (void)linkControls {
    NSView *previous = accessory;
    for (NSView *field in inputs) { [previous setNextKeyView:field]; previous = field; }
    for (NSView *button in buttons) { [previous setNextKeyView:button]; previous = button; }
    [previous setNextKeyView:accessory ?: [inputs firstObject]];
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
    NSParameterAssert([key length] && ![self fieldForKey:key] && [remedy length]);
    LMFormInput *input = [[[LMFormInput alloc] initWithFrame:NSZeroRect] autorelease];
    input->key = [key copy];
    input->help = [help copy];
    input->remedy = [remedy copy];
    input->required = required;
    NSView *page = [self documentView];
    input->label = [LMFormLabel(page, required ?
        [label stringByAppendingString:NSLocalizedString(@" (required)", nil)] : label) retain];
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

- (CGFloat)arrangeWithWidth:(CGFloat)available {
    CGFloat inset = LMPageInset(NSWidth([self bounds]));
    CGFloat width = MAX(1, MIN(available, LMLayoutSettingsWidth) - 2 * inset);
    CGFloat x = floor((available - width) / 2);
    CGFloat target = touch ? LMSizeTouchTarget : LMSizeControl;
    CGFloat control = MAX(target, ceil(LMTypeLabelHeight * textScale) + LMSpace3);
    CGFloat y = LMPlaceLabel(heading, x, inset, width, LMTypeTitleHeight * textScale, nil) + LMSpace6;
    if (accessory) {
        [accessory setFrame:NSMakeRect(x, y, width, control)];
        y = LMPlaceLabel(accessoryHelp, x, y + control + LMSpace1, width,
                         LMTypeCaptionHeight * textScale, nil) + LMSpace4;
    }
    for (LMFormInput *input in inputs) {
        y = LMPlaceLabel(input->label, x, y, width, LMTypeLabelHeight * textScale, nil) + LMSpace1;
        [input setFrame:NSMakeRect(x, y, width, control)];
        y += control + LMSpace1;
        // Reserve the larger of the help and remedy even when the error is hidden.
        y = LMPlaceLabel(input->hint, x, y, width, LMTypeCaptionHeight * textScale,
                         input->invalid ? input->help : input->remedy) + LMSpace4;
    }
    CGFloat next = x;
    for (NSButton *button in buttons) {
        CGFloat measured = ceil([[button cell] cellSize].width) + 2 * LMSpace3;
        CGFloat extent = MIN(width, MAX(target, measured));
        if (next + extent > x + width) { next = x; y += control + LMSpace2; }
        [button setFrame:NSMakeRect(next, y, extent, control)];
        next += extent + LMSpace2;
    }
    return LMPlaceLabel(result, x, y + control + LMSpace4, width,
                        LMTypeHeadingHeight * textScale, resultExample) + inset;
}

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
    touch = coarse;
    [heading setFont:LMFont(LMTypeTitleSize * textScale, YES)];
    [result setFont:LMFont(LMTypeHeadingSize * textScale, YES)];
    [accessory setFont:LMFont(LMTypeLabelSize * textScale, NO)];
    [accessoryHelp setFont:LMFont(LMTypeCaptionSize * textScale, NO)];
    for (NSButton *button in buttons)
        [button setFont:LMFont(LMTypeActionSize * textScale, button == submitButton)];
    for (LMFormInput *input in inputs) {
        [input setFont:LMFont(LMTypeLabelSize * textScale, NO)];
        [input->label setFont:[input font]];
        [input->hint setFont:LMFont(LMTypeCaptionSize * textScale, NO)];
    }
    [self resizeSubviewsWithOldSize:NSZeroSize];
}

- (BOOL)validateInput:(LMFormInput *)input {
    NSString *value = [input currentValue];
    BOOL blank = ![[value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] length];
    BOOL valid = blank ? !input->required : [formDelegate form:self acceptsValue:value forKey:input->key];
    input->changed = NO;
    if (input->invalid != !valid) {
        input->invalid = !valid;
        [input->hint setStringValue:valid ? input->help : input->remedy];
        [self refreshColors:nil];
        if (!valid) LMAnnounce(input, input->remedy);
    }
    return valid;
}

- (void)controlTextDidBeginEditing:(NSNotification *)note {
    LMFormInput *input = [note object];
    [input scrollRectToVisible:[input bounds]];
}
- (void)controlTextDidChange:(NSNotification *)note {
    LMFormInput *input = [note object];
    input->changed = YES;
    [result setStringValue:@""];
    [input scrollRectToVisible:[input bounds]];
}
- (void)controlTextDidEndEditing:(NSNotification *)note {
    LMFormInput *input = [note object];
    if (input->changed) [self validateInput:input];
    [input setNeedsDisplay:YES];
}
- (void)submit:(id)sender {
    if (submitting || ([[NSApp currentEvent] type] == NSKeyDown && [[NSApp currentEvent] isARepeat])) return;
    submitting = YES;
    LMFormInput *first = nil;
    for (LMFormInput *input in inputs) {
        if (![self validateInput:input] && !first) first = input;
    }
    if (first) {
        [[self window] makeFirstResponder:first];
        [[self documentView] scrollRectToVisible:NSUnionRect([first->label frame], [first->hint frame])];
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
