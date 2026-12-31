// SPDX-License-Identifier: LGPL-2.1-or-later
// Run with bash theme/tests/text.sh in the project root.
#import <AppKit/AppKit.h>
#include <assert.h>
#import "../../kit/LumenTouchText.h"

static NSWindow *window;
static void key(unichar c, NSUInteger flags) {
    NSString *s = [NSString stringWithCharacters:&c length:1];
    [NSApp sendEvent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:1 windowNumber:[window windowNumber] context:nil characters:s
        charactersIgnoringModifiers:s isARepeat:NO keyCode:0]];
}

static NSEvent *mouse(NSTextView *view, NSEventType type, NSUInteger i, NSUInteger flags) {
    NSRect caret = [[view layoutManager] insertionPointRectForCharacterIndex:i inTextContainer:[view textContainer]];
    NSPoint origin = [view textContainerOrigin];
    NSPoint point = NSMakePoint(origin.x+NSMinX(caret)+1, origin.y+NSMidY(caret));
    return [NSEvent mouseEventWithType:type location:[view convertPoint:point toView:nil] modifierFlags:flags
        timestamp:1 windowNumber:[window windowNumber] context:nil eventNumber:1 clickCount:1 pressure:1];
}

// GNUstep drains queued drag events before drawing. Deliver the release on
// the next blocking poll so the drag has one complete tracking iteration.
@interface ProbeWindow : NSWindow {
@public
    NSEvent *motion, *release;
}
@end
@implementation ProbeWindow
- (NSEvent *)nextEventMatchingMask:(NSUInteger)mask untilDate:(NSDate *)date
                            inMode:(NSString *)mode dequeue:(BOOL)dequeue {
    if (release && (mask & NSLeftMouseUpMask) && [mode isEqual:NSEventTrackingRunLoopMode]) {
        if ([date timeIntervalSinceNow] <= 0) return nil;
        NSEvent *event = motion ?: release;
        if (dequeue) {
            if (motion) motion = nil;
            else release = nil;
        }
        return event;
    }
    return [super nextEventMatchingMask:mask untilDate:date inMode:mode dequeue:dequeue];
}
@end

static void drag(NSTextView *view, NSUInteger start, NSUInteger end, NSUInteger flags) {
    ProbeWindow *host = (id)window;
    host->release = mouse(view, NSLeftMouseUp, end, flags);
    if (start != end) host->motion = mouse(view, NSLeftMouseDragged, end, flags);
    [view mouseDown:mouse(view, NSLeftMouseDown, start, flags)];
}

static void expect(NSTextView *view, NSUInteger start, NSUInteger length) {
    if (!NSEqualRanges([view selectedRange], NSMakeRange(start,length))) {
        NSLog(@"Expected %lu + %lu, got %@", start, length, NSStringFromRange([view selectedRange]));
        abort();
    }
}

@interface NSView (TextMenuProbe)
- (NSArray *)accessibilityChildren;
@end

static id pane(void) {
    NSView *overlay = [[[window contentView] subviews] lastObject];
    return [overlay isKindOfClass:NSClassFromString(@"LMTextMenu")] ? [[overlay subviews] lastObject] : nil;
}

static NSMenuItem *item(NSString *title) {
    for (NSMenuItem *entry in [pane() accessibilityChildren])
        if ([[entry title] isEqual:title]) return entry;
    return nil;
}

static void capture(NSString *name) {
    NSView *view = [window contentView];
    [window display];
    NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:[view bounds]];
    [view cacheDisplayInRect:[view bounds] toBitmapImageRep:rep];
    [[rep representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]]
        writeToFile:[@"build/text/" stringByAppendingString:name] atomically:YES];
}

// Like Mail's document reader, this opts into the menu without NSTextView layout.
@interface DocumentProbe : NSView
@end
@implementation DocumentProbe
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)lumenSelectableDocument { return YES; }
- (NSString *)string { return @"Read only"; }
- (NSRange)selectedRange { return NSMakeRange(0,4); }
@end

@interface FailedWriter : NSTextView
@end
@implementation FailedWriter
- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)board types:(NSArray *)types { return NO; }
@end

// Force a collision without relying on an allocator reusing a dead editor.
@interface EqualEditor : NSTextView
@end
@implementation EqualEditor
- (NSUInteger)hash { return 17; }
- (BOOL)isEqual:(id)other { return [other isKindOfClass:[EqualEditor class]]; }
@end

static void fieldSessions(void) {
    NSTextField *field = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    NSTextView *a = [[[EqualEditor alloc] initWithFrame:NSMakeRect(0,0,100,30)] autorelease];
    NSTextView *b = [[[EqualEditor alloc] initWithFrame:NSMakeRect(0,30,100,30)] autorelease];
    for (NSTextView *editor in [NSArray arrayWithObjects:a,b,nil]) {
        [editor setFieldEditor:YES];
        [editor setDelegate:(id)field];
        [[window contentView] addSubview:editor];
    }
    NSUndoManager *first = [[[a undoManager] retain] autorelease];
    NSUndoManager *second = [b undoManager];
    assert([first isKindOfClass:NSClassFromString(@"LMFieldUndo")]);
    assert(second && first != second);
    // A panel may disappear without ending editing or closing the window.
    // Reattach the same editor to exercise reuse of exactly the same address.
    [a removeFromSuperview];
    [[window contentView] addSubview:a];
    assert([a undoManager] && first != [a undoManager]);
    assert(second == [b undoManager]);
    [b removeFromSuperview];
    [a removeFromSuperview];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    window = [[ProbeWindow alloc] initWithContentRect:NSMakeRect(50,50,520,360)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    NSTextView *view = [[[NSTextView alloc] initWithFrame:NSMakeRect(12,80,496,268)] autorelease];
    [[window contentView] addSubview:view];
    [view setFont:[NSFont userFixedPitchFontOfSize:18]];
    [view setString:@"This is a sample text selection."];
    [view setAllowsUndo:YES];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:view];
    [window display];
    NSPasteboard *board = [NSPasteboard generalPasteboard];
    [board declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [board setString:@"Sample" forType:NSStringPboardType];
    NSPoint word = [mouse(view,NSLeftMouseDown,12,0) locationInWindow];
    assert([window lumenTouchTextBegin:word count:1] == 1);
    [window lumenTouchTextHold];
    expect(view,10,6);
    // Restating the selected range sends a notification in GNUstep.
    // It must not interrupt an active finger or clear the released menu.
    [view setSelectedRange:[view selectedRange]];
    NSPoint end = [mouse(view,NSLeftMouseDown,21,0) locationInWindow];
    [window lumenTouchTextMove:end];
    expect(view,10,11);
    capture(@"finger-lens.png");
    [window lumenTouchTextEnd:end cancel:NO];
    [view setSelectedRange:[view selectedRange]];
    capture(@"finger-actions.png");
    NSPoint handle = NSMakePoint(end.x,end.y-18);
    assert([window lumenTouchTextBegin:handle count:1] == 2);
    [window lumenTouchTextMove:NSMakePoint(word.x,handle.y)];
    expect(view,10,2);
    [window lumenTouchTextEnd:handle cancel:YES];
    expect(view,10,11);
    [view setString:@"One long first line.\nA second line.\nA third line."];
    word = [mouse(view,NSLeftMouseDown,5,0) locationInWindow];
    assert([window lumenTouchTextBegin:word count:1] == 1);
    [window lumenTouchTextHold];
    end = [mouse(view,NSLeftMouseDown,25,0) locationInWindow];
    [window lumenTouchTextMove:end];
    expect(view,4,21);
    [view setSelectedRange:[view selectedRange]];
    end = [mouse(view,NSLeftMouseDown,43,0) locationInWindow];
    [window lumenTouchTextMove:end];
    expect(view,4,39);
    [window lumenTouchTextEnd:end cancel:NO];
    NSView *controls = [[[[window contentView] subviews] lastObject] retain];
    assert([controls isKindOfClass:NSClassFromString(@"LMTouchSelection")] && [[controls subviews] count]);
    [view setSelectedRange:NSMakeRange(0,0)];
    assert(![[[window contentView] subviews] containsObject:controls]);
    [controls release];
    [view setString:@"This is a sample text selection."];
    word = [mouse(view,NSLeftMouseDown,12,0) locationInWindow];
    assert([window lumenTouchTextBegin:word count:1]==1);
    [window lumenTouchTextEnd:word cancel:NO];
    expect(view,12,0);
    assert([window lumenTouchTextBegin:word count:2]==1);
    [window lumenTouchTextEnd:word cancel:NO];
    expect(view,10,6);
    NSView *overlay = [[[window contentView] subviews] lastObject];
    NSButton *copy = nil;
    for (NSButton *b in [overlay subviews]) if ([[b title] isEqual:@"Copy"]) copy = b;
    assert(copy);
    NSPoint tap = [overlay convertPoint:NSMakePoint(NSMidX([copy frame]),NSMidY([copy frame])) toView:nil];
    assert([window lumenTouchTextBegin:tap count:1]==2);
    [window lumenTouchTextEnd:tap cancel:NO];
    assert([[board stringForType:NSStringPboardType] isEqual:@"sample"]);
    assert([window firstResponder]==view);
    [board declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [board setString:@"Sample" forType:NSStringPboardType];
    drag(view, 5, 12, 0);
    expect(view, 5, 7);
    key(NSLeftArrowFunctionKey, NSShiftKeyMask);
    expect(view, 5, 6);
    for (int i=0; i<7; i++) key(NSLeftArrowFunctionKey, NSShiftKeyMask);
    expect(view, 4, 1);
    drag(view, 16, 5, 0);
    key(NSRightArrowFunctionKey, NSShiftKeyMask);
    expect(view, 6, 10);
    drag(view, 19, 19, NSShiftKeyMask);
    expect(view, 16, 3);
    drag(view, 4, 4, 0);
    drag(view, 16, 5, 0);
    [NSApp sendEvent:mouse(view, NSRightMouseDown, 8, 0)];
    expect(view, 5, 11);
    assert([item(@"Copy") isEnabled] && [item(@"Paste as Plain Text") isEnabled]);
    assert(item(@"Undo") && ![item(@"Undo") isEnabled]);
    capture(@"menu.png");
    key(27, 0);
    assert(!pane() && [window firstResponder] == view);
    key(NSF10FunctionKey, NSShiftKeyMask);
    expect(view, 5, 11);
    assert(pane() && NSMinX([pane() frame]) < 110);
    NSDictionary *base = [view selectedTextAttributes];
    key('c',0);
    key('o',0);
    key('\r',0);
    assert([[board stringForType:NSStringPboardType] isEqual:@"is a sample"]);
    expect(view, 5, 11);
    assert([[view selectedTextAttributes] objectForKey:NSBackgroundColorAttributeName]);
    key('c',NSControlKeyMask);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.35]];
    assert(base == [view selectedTextAttributes]);
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    key('c',NSControlKeyMask);
    assert([[[[window contentView] subviews] lastObject] isKindOfClass:NSClassFromString(@"LMCopyMark")]);
    capture(@"copied.png");
    [NSApp sendEvent:mouse(view, NSRightMouseDown, 23, 0)];
    expect(view, 23, 0);
    assert(![item(@"Cut") isEnabled] && ![item(@"Copy") isEnabled]);
    assert([[[window contentView] subviews] count] == 2);
    key(27,0);
    // Distinguish choosing the plain flavor from ordinary rich paste.
    [board declareTypes:[NSArray arrayWithObjects:NSRTFPboardType, NSStringPboardType, nil] owner:nil];
    [board setString:@"is a sample" forType:NSStringPboardType];
    [board setData:[@"{\\rtf1\\ansi Rich token}" dataUsingEncoding:NSASCIIStringEncoding] forType:NSRTFPboardType];
    [view setSelectedRange:NSMakeRange(17,4)];
    key('V',NSControlKeyMask|NSShiftKeyMask);
    assert([[view string] isEqual:@"This is a sample is a sample selection."]);
    key(NSMenuFunctionKey,0);
    assert([item(@"Undo") isEnabled] && ![item(@"Redo") isEnabled]);
    key('\r',0);
    expect(view, 17, 4);
    key('Z',NSControlKeyMask|NSShiftKeyMask);
    assert([[view string] isEqual:@"This is a sample is a sample selection."]);
    key('z',NSControlKeyMask);
    [board declareTypes:[NSArray arrayWithObject:@"Unsupported"] owner:nil];
    key(NSMenuFunctionKey,0);
    assert(![item(@"Paste") isEnabled] && ![item(@"Paste as Plain Text") isEnabled]);
    key(27,0);
    key('x', NSControlKeyMask);
    assert([[board stringForType:NSStringPboardType] isEqual:@"text"]);
    expect(view,17,0);
    key('z',NSControlKeyMask);
    expect(view,17,4);
    [view setEditable:NO];
    key(NSMenuFunctionKey,0);
    assert([[pane() accessibilityChildren] count] == 2 && item(@"Select All") && item(@"Copy"));
    key(27,0);
    [view setEditable:YES];
    [view setString:@"A long line with enough words to wrap the text across the layout. More words here."];
    drag(view, 9, 67, 0);
    key(NSLeftArrowFunctionKey, NSShiftKeyMask);
    expect(view,9,57);
    key(NSUpArrowFunctionKey, NSShiftKeyMask);
    assert(NSMaxRange([view selectedRange]) < 66);
    key(NSDownArrowFunctionKey, NSShiftKeyMask);
    expect(view,9,57);
    [view setSelectedRange:NSMakeRange(0,0)];
    drag(view,67,9,0);
    key(NSRightArrowFunctionKey, NSShiftKeyMask);
    expect(view,10,57);
    [view setString:@"ab👩‍💻éx"];
    [view setSelectedRange:NSMakeRange(2,0)];
    key(NSRightArrowFunctionKey, NSShiftKeyMask);
    expect(view,2,5);
    key(NSRightArrowFunctionKey, NSShiftKeyMask);
    expect(view,2,7);
    key(NSHomeFunctionKey,NSControlKeyMask|NSShiftKeyMask);
    expect(view,0,2);
    [view setMenu:[[[NSMenu alloc] initWithTitle:@"Custom"] autorelease]];
    key(NSF10FunctionKey,NSShiftKeyMask);
    assert(!pane());
    FailedWriter *failed = [[[FailedWriter alloc] initWithFrame:NSMakeRect(12,20,200,40)] autorelease];
    [[window contentView] addSubview:failed];
    [failed setString:@"Keep"];
    [window makeFirstResponder:failed];
    [failed selectAll:nil];
    key('x',NSControlKeyMask);
    assert([[failed string] isEqual:@"Keep"]);
    expect(failed,0,4);
    [board declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [board setString:@"is a sample" forType:NSStringPboardType];
    [view setMenu:nil];
    [window makeFirstResponder:view];
    [view setString:@"Document"];
    [[view undoManager] removeAllActions];
    [view selectAll:nil];
    key('v',NSControlKeyMask);
    assert([[view undoManager] canUndo]);
    for (int secure=0; secure<2; secure++) {
        Class cls = secure ? [NSSecureTextField class] : [NSTextField class];
        NSTextField *field = [[[cls alloc] initWithFrame:NSMakeRect(230,20,250,36)] autorelease];
        [[window contentView] addSubview:field];
        [field setStringValue:@"Field"];
        [window display];
        NSPoint contact = NSMakePoint(245,38);
        assert([window lumenTouchTextBegin:contact count:1]==1);
        [window lumenTouchTextHold];
        [window lumenTouchTextEnd:contact cancel:NO];
        assert([field currentEditor]);
        overlay = [[[window contentView] subviews] lastObject];
        BOOL offersCopy = NO, offersPaste = NO;
        for (NSButton *b in [overlay subviews]) {
            if ([[b title] isEqual:@"Copy"]) offersCopy = YES;
            if ([[b title] isEqual:@"Paste"]) offersPaste = YES;
        }
        assert(offersCopy == !secure && offersPaste);
        [window makeFirstResponder:view];
        [NSApp sendEvent:[NSEvent mouseEventWithType:NSRightMouseDown location:NSMakePoint(241,38)
            modifierFlags:0 timestamp:1 windowNumber:[window windowNumber] context:nil
            eventNumber:1 clickCount:1 pressure:1]];
        assert(pane() && [field currentEditor] && ![[field currentEditor] selectedRange].length);
        key(27,0);
        NSTextView *text = (id)[field currentEditor];
        [text selectAll:nil];
        key(NSF10FunctionKey,NSShiftKeyMask);
        assert(item(@"Paste") && item(@"Select All"));
        if (secure) {
            assert([[pane() accessibilityChildren] count] == 2);
            key(27,0);
            key('c',NSControlKeyMask);
            key('x',NSControlKeyMask);
            assert([[text string] isEqual:@"Field"]);
            assert([[board stringForType:NSStringPboardType] isEqual:@"is a sample"]);
        } else {
            assert(item(@"Undo") && ![item(@"Undo") isEnabled]);
            key(27,0);
            key('z',NSControlKeyMask);
            assert([[view string] isEqual:@"is a sample"]);
            key('v',NSControlKeyMask);
            assert([[text string] isEqual:@"is a sample"]);
            key('z',NSControlKeyMask);
            assert([[text string] isEqual:@"Field"]);
        }
        [window makeFirstResponder:view];
        [field removeFromSuperview];
    }
    key('z',NSControlKeyMask);
    assert([[view string] isEqual:@"Document"]);
    DocumentProbe *document = [[[DocumentProbe alloc] initWithFrame:[view frame]] autorelease];
    [[window contentView] addSubview:document];
    [window makeFirstResponder:document];
    key(NSF10FunctionKey, NSShiftKeyMask);
    assert([item(@"Copy") isEnabled] && [item(@"Select All") isEnabled] && !item(@"Paste"));
    key(27,0);
    assert([window firstResponder] == document);
    fieldSessions();
    [window close];
    [pool drain];
    return 0;
}
