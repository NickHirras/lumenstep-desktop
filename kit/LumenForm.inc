// SPDX-License-Identifier: LGPL-2.1-or-later
#import "LumenForm.h"
#import "LumenField.inc"

@interface LMFormPage : NSView
@end
@implementation LMFormPage
- (BOOL)isFlipped { return YES; }
@end

@interface LMFormInput : LMLabeledField {
@public
    NSString *key, *help, *remedy;
    NSTextField *hint;
    BOOL required, changed, invalid;
}
@end

@implementation LMFormInput
- (void)dealloc {
    [key release]; [help release]; [remedy release];
    [hint release];
    [super dealloc];
}
- (NSString *)accessibilityHelp { return [hint stringValue]; }
- (BOOL)accessibilityRequired { return required; }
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
        [input->fieldLabel setTextColor:ink];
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

- (CGFloat)arrangeWithWidth:(CGFloat)available {
    CGFloat inset = LMPageInset(NSWidth([self bounds]));
    CGFloat width = LMFormWidth(available, inset);
    CGFloat x = floor((available - width) / 2);
    CGFloat target = touch ? LMSizeTouchTarget : LMSizeControl;
    CGFloat control = MAX(target, ceil(LMTypeLabelHeight * textScale) + LMSpace3);
    CGFloat y = LMPlaceLabel(heading, x, inset, width, LMTypeTitleHeight * textScale, nil) + LMSpace6;
    if (accessoryHelp) {
        if (accessory) {
            [accessory setFrame:NSMakeRect(x, y, width, control)];
            y += control + LMSpace1;
        }
        y = LMPlaceLabel(accessoryHelp, x, y, width,
                         LMTypeCaptionHeight * textScale, nil) + LMSpace4;
    }
    for (LMFormInput *input in inputs) {
        y = LMPlaceLabel(input->fieldLabel, x, y, width, LMTypeLabelHeight * textScale, nil) + LMSpace1;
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
    if (![resultExample length] && ![[result stringValue] length]) return y + control + inset;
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
        [input->fieldLabel setFont:[input font]];
        [input->hint setFont:LMFont(LMTypeCaptionSize * textScale, NO)];
    }
    [self resizeSubviewsWithOldSize:NSZeroSize];
}

- (BOOL)validateInput:(LMFormInput *)input {
    NSString *value = [input currentValue];
    BOOL blank = ![[value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] length];
    BOOL valid = blank ? !input->required : (![formDelegate respondsToSelector:@selector(form:acceptsValue:forKey:)] ||
        [formDelegate form:self acceptsValue:value forKey:input->key]);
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
// An in-window picker owns Return and Escape while it borrows focus.
// AppKit visits the form's default buttons before the picker's keyDown:.
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSResponder *focus = [[self window] firstResponder];
    if ([focus isKindOfClass:[NSView class]] && ![(NSView *)focus isDescendantOf:self])
        return NO;
    return [super performKeyEquivalent:event];
}
- (NSButton *)primaryButton { return submitButton; }
- (void)submit:(id)sender {
    if (submitting || ([[NSApp currentEvent] type] == NSKeyDown && [[NSApp currentEvent] isARepeat])) return;
    submitting = YES;
    LMFormInput *first = nil;
    for (LMFormInput *input in inputs) {
        if (![self validateInput:input] && !first) first = input;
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

@implementation LMReview
+ (instancetype)presentIn:(NSWindow *)owner header:(CGFloat)inset title:(NSString *)title
    explanation:(NSString *)message confirm:(NSString *)verb target:(id)receiver action:(SEL)selector {
    NSView *root = [owner contentView];
    for (NSView *view in [root subviews]) if ([view isKindOfClass:self]) return nil;
    LMReview *sheet = [[[self alloc] initWithFrame:[root bounds]] autorelease];
    sheet->target = receiver;
    sheet->action = selector;
    sheet->top = inset;
    NSResponder *focus = [owner firstResponder];
    if ([focus isKindOfClass:[NSText class]] && [(NSText *)focus isFieldEditor])
        focus = [(NSText *)focus delegate];
    if ([focus isKindOfClass:[NSView class]]) sheet->previous = [(NSView *)focus retain];
    [sheet setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    LMForm *form = [[[LMForm alloc] initWithFrame:[root bounds] title:title
        action:NSLocalizedString(@"Cancel", nil) resultExample:@"" delegate:sheet] autorelease];
    sheet->body = form;
    [form setLeadingControl:nil help:message];
    [form addAction:verb target:sheet selector:@selector(confirm:)];
    [sheet addSubview:form];
    [root addSubview:sheet];
    [[NSNotificationCenter defaultCenter] addObserver:sheet selector:@selector(cancel:)
        name:NSWindowWillCloseNotification object:owner];
    [sheet resizeSubviewsWithOldSize:NSZeroSize];
    [owner makeFirstResponder:[form primaryButton]];
    return sheet;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [previous release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)confirmed { return confirmed; }
- (void)drawRect:(NSRect)dirty {
    [[NSColor colorWithCalibratedWhite:0 alpha:LMPaletteCurrent().dark ? .40 : .18] set];
    NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (!body) return;
    NSRect bounds = [self bounds];
    CGFloat width = MAX(1, MIN(LMSizeSheet, NSWidth(bounds)-2*LMSpace4));
    CGFloat height = MAX(1, NSHeight(bounds)-top-LMSpace4);
    CGFloat content = [body arrangeWithWidth:width];
    [body setFrame:NSMakeRect(floor((NSWidth(bounds)-width)/2), top, width, MIN(height,content))];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ([[event charactersIgnoringModifiers] isEqual:@"\033"]) {
        [self cancel:self];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
- (void)dismiss {
    if (![self superview]) return;
    [[self retain] autorelease];
    NSWindow *owner = [self window];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self removeFromSuperview];
    if (previous && [previous window] == owner) [owner makeFirstResponder:previous];
    [NSApp sendAction:action to:target from:self];
}
- (void)cancel:(id)sender { [self dismiss]; }
- (void)submitForm:(LMForm *)form { [self cancel:form]; }
- (void)confirm:(id)sender { confirmed = YES; [self dismiss]; }
@end
