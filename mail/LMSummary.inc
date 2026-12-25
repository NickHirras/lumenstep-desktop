// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LMSummary.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenClipboard.h"
#import "../kit/LumenLayout.h"
#include <unistd.h>

static NSString * const LMSummaryWorkingText = @"Summarizing on this device…";
static NSString * const LMSummaryFailedText = @"The summary could not be made. Try again.";

@interface LMSummaryPage : NSView
@end
@implementation LMSummaryPage
- (BOOL)isFlipped { return YES; }
@end

// Scrolls into view when the keyboard reaches it in a short card.
@interface LMSummaryButton : LMBarButton
@end
@implementation LMSummaryButton
- (BOOL)becomeFirstResponder {
    [self scrollRectToVisible:[self bounds]];
    return [super becomeFirstResponder];
}
@end

// Text to read, select and copy. Other keys keep their meaning in the window.
@interface LMSummaryText : NSTextView
@end
@implementation LMSummaryText
- (NSString *)accessibilityLabel { return @"Summary"; }
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] ? [key characterAtIndex:0] : 0;
    BOOL moves = c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey ||
        c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey;
    if (moves || ([event modifierFlags] & NSCommandKeyMask)) [super keyDown:event];
    else if (c == '\t') [[self window] selectNextKeyView:self];
    else if (c == NSBackTabCharacter) [[self window] selectPreviousKeyView:self];
    else [[self nextResponder] keyDown:event];
}
@end

// Where the last character starts once the text system has placed it. Font
// metrics alone differ by the rounding of each glyph.
static CGFloat LMSummaryIndent(NSString *line, NSFont *font) {
    NSTextStorage *text = [[[NSTextStorage alloc] initWithString:line
        attributes:[NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName]] autorelease];
    NSLayoutManager *layout = [[NSLayoutManager new] autorelease];
    NSTextContainer *box = [[[NSTextContainer alloc] initWithContainerSize:NSMakeSize(1e4, 1e4)] autorelease];
    [box setLineFragmentPadding:0];
    [layout addTextContainer:box];
    [text addLayoutManager:layout];
    [layout glyphRangeForTextContainer:box];
    return [layout locationForGlyphAtIndex:[line length] - 1].x;
}

@implementation LMSummaryCard

+ (BOOL)sessionLocked {
    const char *names[] = {"LUMEN_RUN", "XDG_RUNTIME_DIR"};
    for (int i = 0; i < 2; i++) {
        const char *folder = getenv(names[i]);
        if (!folder || !*folder) continue;
        NSString *path = [[NSString stringWithUTF8String:folder] stringByAppendingPathComponent:@"locked"];
        if (!access([path fileSystemRepresentation], F_OK)) return YES;
    }
    return NO;
}

+ (NSString *)helperPath {
    const char *override = getenv("LUMEN_LOCAL_SUMMARIZE_HELPER");
    if (override && *override) return [NSString stringWithUTF8String:override];
    NSString *bundled = [[[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"../../desktop/local_summarize.py"];
    NSArray *paths = [NSArray arrayWithObjects:@"/usr/lib/lumenstep/desktop/local_summarize.py",
        @"/desktop/local_summarize.py", @"/work/desktop/local_summarize.py",
        [bundled stringByStandardizingPath], nil];
    for (NSString *path in paths)
        if ([[NSFileManager defaultManager] isReadableFileAtPath:path]) return path;
    return nil;
}

// --- Setup ---

- (LMBarButton *)button:(NSString *)title action:(SEL)action {
    LMBarButton *button = [[[LMSummaryButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button configure:title label:title selected:NO palette:palette];
    [button setOutlined:YES];
    [button setTarget:self];
    [button setAction:action];
    [button setHidden:YES];
    [page addSubview:button];
    return button;
}
- (NSTextField *)label {
    NSTextField *label = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setBordered:NO];
    [label setBezeled:NO];
    [label setDrawsBackground:NO];
    [[label cell] setWraps:YES];
    [label setHidden:YES];
    [page addSubview:label];
    return label;
}
- (id)initWithDelegate:(id<LMSummaryCardDelegate>)owner {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    delegate = owner;
    tasks = [NSMutableArray new];
    palette = LMPaletteCurrent();
    textScale = 1;
    controlHeight = LMSizeControl;

    scroller = [[LMScrollView alloc] initWithFrame:NSZeroRect];
    [scroller setDrawsBackground:NO];
    [scroller setBorderType:NSNoBorder];
    [self addSubview:scroller];
    page = [[LMSummaryPage alloc] initWithFrame:NSZeroRect];
    [scroller setDocumentView:page];

    loader = [[[LMLoadingIndicator alloc] initWithFrame:NSZeroRect] autorelease];
    [loader setLabel:LMSummaryWorkingText];
    [loader setActive:NO];
    [page addSubview:loader];
    titleLabel = [self label];
    textView = [[[LMSummaryText alloc] initWithFrame:NSMakeRect(0, 0, 100, 1)] autorelease];
    [textView setEditable:NO];
    [textView setSelectable:YES];
    [textView setRichText:NO];
    [textView setDrawsBackground:NO];
    [textView setVerticallyResizable:NO];
    [textView setHorizontallyResizable:NO];
    [textView setTextContainerInset:NSZeroSize];
    [[textView textContainer] setLineFragmentPadding:0];
    [[textView textContainer] setWidthTracksTextView:NO];
    [[textView textContainer] setHeightTracksTextView:NO];
    [textView setHidden:YES];
    [page addSubview:textView];
    noteLabel = [self label];

    stopButton = [self button:@"Stop" action:@selector(stop:)];
    copyButton = [self button:@"Copy Summary" action:@selector(copySummary:)];
    [copyButton setIcon:LMIconCopy];
    setUpButton = [self button:@"Set Up On-Device Models…" action:@selector(setUpModels:)];
    assistantButton = [self button:@"Ask Assistant…" action:@selector(askAssistant:)];
    retryButton = [self button:@"Try Again" action:@selector(tryAgain:)];
    dismissButton = [self button:@"Dismiss" action:@selector(dismiss:)];
    [self setHidden:YES];
    return self;
}
- (void)forget {
    [document release]; document = nil;
    [bullets release]; bullets = nil;
    [summary release]; summary = nil;
    [modelName release]; modelName = nil;
    [problem release]; problem = nil;
    [note release]; note = nil;
    [caption release]; caption = nil;
    [textView setString:@""];
}
- (void)dealloc {
    [watch invalidate];
    for (LMHelper *task in tasks) [task abandon:YES];
    [tasks release];
    [self forget];
    [page release];
    [scroller release];
    [super dealloc];
}

// --- State ---

- (BOOL)isFlipped { return YES; }
- (LMSummaryState)state { return state; }
- (BOOL)isShown { return state != LMSummaryIdle; }
- (NSString *)summary { return summary; }
- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel { return state == LMSummaryIdle ? nil : @"Summary on this device"; }

- (NSString *)message {
    switch (state) {
        case LMSummaryWorking: return LMSummaryWorkingText;
        case LMSummaryReady: return [NSString stringWithFormat:@"Summary · On this device (%@)", modelName];
        case LMSummaryMissing: return [NSString stringWithFormat:
            @"No on-device model is installed yet. Download a local model to summarize %@ privately on this computer, "
            "or stage an unsent draft in Assistant.",
            [[document objectForKey:@"kind"] isEqual:@"article"] ? @"articles" : @"mail"];
        case LMSummaryFailed: return problem;
        default: return nil;
    }
}
- (NSArray *)visibleButtons {
    switch (state) {
        case LMSummaryWorking: return [NSArray arrayWithObject:stopButton];
        case LMSummaryReady: return [NSArray arrayWithObjects:copyButton, dismissButton, nil];
        case LMSummaryMissing: return [NSArray arrayWithObjects:setUpButton, assistantButton, dismissButton, nil];
        case LMSummaryFailed: return [NSArray arrayWithObjects:retryButton, dismissButton, nil];
        default: return [NSArray array];
    }
}

// The lock is a file. It is only watched while there is something to protect,
// or until a lock that disabled Summarize has ended.
- (void)updateWatch {
    BOOL wanted = state != LMSummaryIdle || [tasks count] > 0 || wasLocked || lockUnreported;
    if (wanted == (watch != nil)) return;
    if (!wanted) { [watch invalidate]; watch = nil; return; }
    watch = [NSTimer timerWithTimeInterval:.25 target:self selector:@selector(checkLock:) userInfo:nil repeats:YES];
    for (NSString *mode in [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSEventTrackingRunLoopMode,
                            NSModalPanelRunLoopMode, nil])
        [[NSRunLoop currentRunLoop] addTimer:watch forMode:mode];
}
- (BOOL)hasFocus {
    id focus = [[self window] firstResponder];
    return [focus isKindOfClass:[NSView class]] && [focus isDescendantOf:self];
}
// The answer arrives without an event, so assistive technology has to be told
// that the contents changed.
- (void)changed {
    [delegate summaryCardDidChange:self];
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAccessibilityCollectionChangedNotification object:self];
}
- (void)show:(LMSummaryState)next {
    BOOL focused = [self hasFocus];
    state = next;
    if (focused) {
        // The focused button is about to leave. Offer the first one that stays.
        NSArray *buttons = [self visibleButtons];
        NSView *target = [buttons count] ? [buttons objectAtIndex:0] : [delegate summaryCardReturnView:self];
        for (NSView *button in buttons) [button setHidden:NO];
        [[self window] makeFirstResponder:target];
    }
    [self setHidden:next == LMSummaryIdle];
    [loader setWorkingDelayed:next == LMSummaryWorking];
    [self updateWatch];
    [self changed];
}

- (void)checkLock:(NSTimer *)timer {
    for (LMHelper *stale in [[tasks copy] autorelease])
        if (stale != current) [stale requestCancellation];
    BOOL locked = [LMSummaryCard sessionLocked], changed = locked != wasLocked || lockUnreported;
    wasLocked = locked;
    lockUnreported = NO;
    if (locked && state != LMSummaryIdle) { [self clear]; return; }
    [[self retain] autorelease];
    [self updateWatch];
    if (changed) [self changed];
}
- (BOOL)isAvailable {
    BOOL locked = [LMSummaryCard sessionLocked];
    // Menu validation can notice first. The delegate still has to hear of it.
    if (locked != wasLocked) lockUnreported = YES;
    wasLocked = locked;
    [self updateWatch];
    return !locked;
}

- (void)endCurrent {
    // Its exit still arrives, so the process is reaped. Its answer is ignored.
    LMHelper *task = current;
    current = nil;
    [task requestCancellation];
}
- (void)clear {
    [self endCurrent];
    if (state == LMSummaryIdle) return;
    [self forget];
    [self show:LMSummaryIdle];
}
- (void)fail:(NSString *)text {
    [problem release]; problem = [([text length] ? text : LMSummaryFailedText) copy];
    [self show:LMSummaryFailed];
    LMAnnounce(self, problem);
}

// --- Helper ---

- (BOOL)run:(NSString *)action input:(NSDictionary *)text {
    NSString *helper = [LMSummaryCard helperPath];
    NSData *input = text ? [NSJSONSerialization dataWithJSONObject:text options:0 error:NULL] : nil;
    if (!helper || (text && !input)) return NO;
    LMHelper *task = [[[LMHelper alloc] initWithName:action delegate:self] autorelease];
    if (![task launch:[NSArray arrayWithObjects:@"/usr/bin/python3", @"-B", helper, action, nil]
                input:input mergeReports:YES]) return NO;
    [tasks addObject:task];
    current = task;
    return YES;
}
- (void)task:(LMHelper *)task report:(NSDictionary *)report {
    if (task != current) return;
    if ([[report objectForKey:@"event"] isEqual:@"progress"]) {
        NSInteger sections = [[report objectForKey:@"sections"] integerValue];
        if (state != LMSummaryWorking || sections < 2) return;
        [caption release];
        caption = [[NSString alloc] initWithFormat:@"Part %ld of %ld",
            (long)[[report objectForKey:@"section"] integerValue], (long)sections];
        [self changed];
        return;
    }
    if (![report objectForKey:@"ok"]) return;
    current = nil;
    if ([LMSummaryCard sessionLocked] || [[report objectForKey:@"status"] isEqual:@"locked"]) {
        [self clear];
        return;
    }
    BOOL ok = [[report objectForKey:@"ok"] boolValue];
    NSString *error = [report objectForKey:@"error"];
    if (![error isKindOfClass:[NSString class]]) error = nil;
    if ([[task name] isEqual:@"--summarize-stdin"]) {
        NSArray *found = [report objectForKey:@"bullets"];
        [caption release]; caption = nil;
        if (ok && [found isKindOfClass:[NSArray class]] && [found count]) {
            bullets = [found copy];
            summary = [[report objectForKey:@"summary"] copy];
            modelName = [[report objectForKey:@"model_label"] copy];
            if ([[report objectForKey:@"truncated"] boolValue])
                caption = [[NSString alloc] initWithFormat:@"Covers the first part of this %@.",
                    [[document objectForKey:@"kind"] isEqual:@"article"] ? @"article" : @"message"];
            [document release]; document = nil;
            [self show:LMSummaryReady];
            LMAnnounce(self, @"Summary ready");
        } else if ([[report objectForKey:@"status"] isEqual:@"not_installed"]) {
            [self show:LMSummaryMissing];
            LMAnnounce(self, [self message]);
        } else [self fail:error];
        return;
    }
    if (state != LMSummaryMissing) return;
    [note release];
    if (!ok) note = [(error ?: @"That did not work. Try again.") copy];
    else note = [[task name] isEqual:@"--ask-assistant-stdin"]
        ? @"The draft is in Assistant. Nothing was sent." : nil;
    [self show:state];
    LMAnnounce(self, note);
}
- (void)task:(LMHelper *)task finished:(int)status {
    BOOL silent = task == current;  // It ended without an answer.
    if (silent) current = nil;
    [tasks removeObject:task];
    [self updateWatch];
    if (!silent) return;
    if (state == LMSummaryWorking) [self fail:nil];
    else [self show:state];
}

// --- Actions ---

- (void)summarize:(NSDictionary *)text {
    [self clear];
    if (![self isAvailable]) return;
    document = [text copy];
    if (![self run:@"--summarize-stdin" input:document]) {
        [self fail:@"Summaries are not available. Update LumenStep and try again."];
        return;
    }
    [self show:LMSummaryWorking];
    LMAnnounce(self, LMSummaryWorkingText);
}
- (void)stop:(id)sender { [self clear]; }
- (void)dismiss:(id)sender { [self clear]; }
- (void)copySummary:(id)sender { LMCopyPlainText(summary, copyButton, [copyButton bounds]); }
- (void)tryAgain:(id)sender {
    NSDictionary *text = [[document retain] autorelease];
    if (text) [self summarize:text];
}
- (void)handOff:(NSString *)action input:(NSDictionary *)text {
    if (current || state != LMSummaryMissing) return;
    [note release]; note = nil;
    if (![self run:action input:text]) note = [@"That did not work. Try again." copy];
    [self show:state];
}
- (void)setUpModels:(id)sender { [self handOff:@"--open-settings" input:nil]; }
- (void)askAssistant:(id)sender { [self handOff:@"--ask-assistant-stdin" input:document]; }
- (void)keyDown:(NSEvent *)event {
    if ([[event charactersIgnoringModifiers] isEqual:@"\033"] && state != LMSummaryIdle) [self clear];
    else [super keyDown:event];
}

// --- Layout ---

- (void)setPalette:(LMPalette)colors textScale:(CGFloat)scale controlHeight:(CGFloat)height rightToLeft:(BOOL)rtl {
    palette = colors;
    textScale = scale;
    controlHeight = height;
    rightToLeft = rtl;
}
- (CGFloat)place:(NSTextField *)label text:(NSString *)text font:(NSFont *)font color:(unsigned int)color
              at:(NSPoint)origin width:(CGFloat)width in:(NSRect)box {
    [label setHidden:![text length]];
    if (![text length]) { [label setStringValue:@""]; return 0; }
    [label setFont:font];
    [label setTextColor:LMRawColor(color)];
    [label setAlignment:rightToLeft ? NSRightTextAlignment : NSLeftTextAlignment];
    if (![[label stringValue] isEqual:text]) [label setStringValue:text];
    CGFloat height = LMTextHeight(text, font, width);
    [label setFrame:LMLogicalRect(box, NSMakeRect(origin.x, origin.y, width, height), rightToLeft)];
    return height;
}
- (CGFloat)placeBulletsAt:(CGFloat)y width:(CGFloat)width in:(NSRect)box {
    NSFont *font = LMFont(LMTypeBodySize * textScale, NO);
    NSString *mark = @"• ";
    NSMutableParagraphStyle *style = [[[NSParagraphStyle defaultParagraphStyle] mutableCopy] autorelease];
    [style setAlignment:rightToLeft ? NSRightTextAlignment : NSLeftTextAlignment];
    [style setMinimumLineHeight:LMTypeBodyHeight * textScale];
    [style setMaximumLineHeight:LMTypeBodyHeight * textScale];
    [style setParagraphSpacing:LMSpace1];
    if (!rightToLeft) [style setHeadIndent:LMSummaryIndent([mark stringByAppendingString:@"x"], font)];
    NSDictionary *attributes = [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName,
        LMRawColor(palette.ink), NSForegroundColorAttributeName, style, NSParagraphStyleAttributeName, nil];
    NSAttributedString *text = [[[NSAttributedString alloc] initWithString:
        [mark stringByAppendingString:[bullets componentsJoinedByString:@"\n• "]] attributes:attributes] autorelease];
    // Replacing equal text would drop the selection on every resize.
    if (![[textView textStorage] isEqualToAttributedString:text]) [[textView textStorage] setAttributedString:text];
    [textView setFrame:LMLogicalRect(box, NSMakeRect(LMSpace3, y, width, 1), rightToLeft)];
    [[textView textContainer] setContainerSize:NSMakeSize(width, 1e6)];
    [[textView layoutManager] ensureLayoutForTextContainer:[textView textContainer]];
    CGFloat height = ceil(NSHeight([[textView layoutManager] usedRectForTextContainer:[textView textContainer]]));
    [textView setFrameSize:NSMakeSize(width, height)];
    return height;
}
// Buttons keep their reading order and wrap to further rows.
- (CGFloat)placeButtonsAt:(CGFloat)y width:(CGFloat)width in:(NSRect)box {
    CGFloat x = 0;
    for (LMBarButton *button in [self visibleButtons]) {
        [button setFont:LMFont(LMTypeActionSize * textScale, NO)];
        CGFloat wide = MIN(width, ceil([button fittingSize].width));
        if (x > 0 && x + wide > width) { x = 0; y += controlHeight + LMSpace2; }
        [button setFrame:LMLogicalRect(box, NSMakeRect(LMSpace3 + x, y, wide, controlHeight), rightToLeft)];
        x += wide + LMSpace2;
    }
    return y + controlHeight;
}
- (CGFloat)arrange:(CGFloat)width {
    NSRect box = NSMakeRect(0, 0, width, 1);
    CGFloat inner = MAX(1, width - 2 * LMSpace3), y = LMSpace3, lead = 0;
    BOOL working = state == LMSummaryWorking, ready = state == LMSummaryReady;
    NSArray *shown = [self visibleButtons];
    for (LMBarButton *button in [NSArray arrayWithObjects:stopButton, copyButton, setUpButton, assistantButton,
                                 retryButton, dismissButton, nil]) {
        [button configure:[button command] label:[button title] selected:NO palette:palette];
        [button setHidden:![shown containsObject:button]];
        [button setEnabled:state != LMSummaryMissing || !current || button == dismissButton];
    }
    if (working) {
        lead = LMSizeLoading + LMSpace2;
        [loader setFrame:LMLogicalRect(box, NSMakeRect(LMSpace3, y + floor((LMTypeBodyHeight * textScale - LMSizeLoading) / 2),
            LMSizeLoading, LMSizeLoading), rightToLeft)];
    }
    NSFont *font = LMFont(LMTypeBodySize * textScale, ready || working);
    y += [self place:titleLabel text:[self message] font:font color:palette.ink
                  at:NSMakePoint(LMSpace3 + lead, y) width:inner - lead in:box] + LMSpace2;
    [textView setHidden:!ready];
    if (ready) y += [self placeBulletsAt:y width:inner in:box] + LMSpace2;
    CGFloat extra = [self place:noteLabel text:state == LMSummaryMissing ? note : caption
        font:LMFont(LMTypeCaptionSize * textScale, NO) color:palette.mutedStrong
        at:NSMakePoint(LMSpace3 + lead, y) width:inner - lead in:box];
    if (extra > 0) y += extra + LMSpace2;
    return [self placeButtonsAt:y width:inner in:box] + LMSpace3;
}
- (CGFloat)layoutForWidth:(CGFloat)width limit:(CGFloat)limit {
    if (state == LMSummaryIdle || width < 1) return 0;
    CGFloat full = [self arrange:width], height = MIN(full, MAX(controlHeight + 2 * LMSpace3, limit));
    // Automatic hiding can show and hide the scroller without end in GNUstep.
    [scroller setHasVerticalScroller:full > height];
    // Scrolled text and the scroller stay inside the rounded edge.
    CGFloat edge = full > height ? LMSpace1 : 1;
    [scroller setFrame:NSMakeRect(edge, edge, width - 2 * edge, height - 2 * edge)];
    CGFloat available = [scroller contentSize].width;
    if (full > height) full = [self arrange:available];
    [page setFrame:NSMakeRect(0, 0, available, full - 2 * edge)];
    [self setNeedsDisplay:YES];
    return height;
}
- (void)joinTabOrderFrom:(NSView *)before to:(NSView *)after {
    NSMutableArray *order = [NSMutableArray arrayWithArray:[self visibleButtons]];
    if (state == LMSummaryReady) [order insertObject:textView atIndex:0];
    for (NSView *view in order) { [before setNextKeyView:view]; before = view; }
    [before setNextKeyView:[order count] ? after : nil];
}
- (void)drawRect:(NSRect)dirty {
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], .5, .5)
                                                         xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [LMRawColor(palette.controlBg) set];
    [path fill];
    [LMRawColor(palette.outline) set];
    [path setLineWidth:LMStrokeRule];
    [path stroke];
}
@end
