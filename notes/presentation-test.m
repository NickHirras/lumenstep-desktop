// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNPresentation.h"
#import "LNCanvas.h"
#import "LNPages.h"
#import "../kit/LumenFloating.inc"
#include <assert.h>

static void press(NSWindow *window, unichar c) {
    NSString *key = [NSString stringWithCharacters:&c length:1];
    for (int up=0; up<=1; up++)
        [window sendEvent:[NSEvent keyEventWithType:up ? NSKeyUp : NSKeyDown location:NSZeroPoint modifierFlags:0
            timestamp:0 windowNumber:[window windowNumber] context:nil characters:key charactersIgnoringModifiers:key
            isARepeat:NO keyCode:0]];
}

static id child(NSView *stage, Class type) {
    for (NSView *v in [stage subviews]) if ([v isKindOfClass:type]) return v;
    abort();
}

static LMBarButton *button(NSView *stage, NSString *name) {
    LMFloatingBar *bar = child(stage,[LMFloatingBar class]);
    for (id v in [bar controls])
        if ([v isKindOfClass:[LMBarButton class]] && [[v accessibilityLabel] isEqual:name]) return v;
    abort();
}

static void checkLayout(LNPresentation *stage) {
    [[stage window] display];
    LNCanvas *canvas = child(stage,[LNCanvas class]);
    LMFloatingBar *bar = child(stage,[LMFloatingBar class]);
    assert(NSContainsRect([stage bounds],[bar frame]));
    assert(!NSIntersectsRect([bar frame],[canvas frame]));
    for (NSView *item in [bar controls]) {
        if (![item isKindOfClass:[LMBarButton class]]) continue;
        assert(NSContainsRect([bar bounds],[item frame]));
        assert(NSWidth([item frame])>=LMSizeTouchTarget && NSHeight([item frame])>=LMSizeTouchTarget);
    }
    NSString *folder = [[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_PRESENTATION_CAPTURES"];
    if (folder) {
        NSString *name = [NSString stringWithFormat:@"%@-%d.png",[canvas pageCount] ? @"book" : @"board",(int)NSWidth([stage frame])];
        [stage lockFocus];
        NSBitmapImageRep *image = [[[NSBitmapImageRep alloc] initWithFocusedViewRect:[stage bounds]] autorelease];
        [stage unlockFocus];
        NSData *png = [image representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]];
        assert([png writeToFile:[folder stringByAppendingPathComponent:name] atomically:YES]);
    }
    if ([canvas pageCount]) {
        assert([canvas currentPage]==[stage currentSlide]);
        assert(NSContainsRect([canvas visiblePaperRect],LNPageRect([stage currentSlide])));
    }
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,1000,680)
        styleMask:NSTitledWindowMask|NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window makeKeyAndOrderFront:nil];
    NSView *root = [window contentView];
    LNCanvas *host = [[[LNCanvas alloc] initWithFrame:[root bounds]] autorelease];
    [host setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:host];
    NSString *fixture = @"{\"paper\":\"notebook:grid\",\"pages\":3,\"layers\":[{\"id\":\"base\"},"
        "{\"id\":\"draft\",\"hidden\":true}],\"objects\":["
        "{\"type\":\"rect\",\"id\":\"b\",\"x\":100,\"y\":900,\"w\":320,\"h\":120,\"text\":\"Publishing\"},"
        "{\"type\":\"rect\",\"id\":\"a\",\"x\":100,\"y\":80,\"w\":320,\"h\":120,\"text\":\"Planning\"},"
        "{\"type\":\"text\",\"id\":\"private\",\"layer\":\"draft\",\"text\":\"Draft\",\"y\":5000}]}";
    NSMutableDictionary *note = [NSJSONSerialization JSONObjectWithData:[fixture dataUsingEncoding:NSUTF8StringEncoding]
        options:NSJSONReadingMutableContainers error:NULL];
    NSArray *objects = [note objectForKey:@"objects"];
    [host setLayers:[note objectForKey:@"layers"] active:@"base"];
    [host showObjects:objects paper:@"plain"];
    [host selectIDs:[NSArray arrayWithObject:@"a"]];
    [host zoomIn:nil];
    [window makeFirstResponder:host];
    NSDictionary *before = [host viewport];
    [LNPresentation presentNote:note inView:host page:2];
    LNPresentation *stage = [LNPresentation activeInView:host];
    assert([host isHidden] && [window firstResponder]==stage);
    assert([stage currentSlide]==2 && [stage slideCount]==3);
    LNCanvas *canvas = child(stage,[LNCanvas class]);
    assert([[canvas lumenAccessibilityItemIDs] isEqual:[NSArray arrayWithObject:@"b"]]);
    assert(![canvas lumenAccessibilityActivateAtIndex:0]);
    [LNPresentation presentNote:note inView:host page:1];
    assert([LNPresentation activeInView:host]==stage && [stage currentSlide]==2);
    checkLayout(stage);
    press(window,NSRightArrowFunctionKey);
    assert([stage currentSlide]==3 && ![button(stage,@"Next slide") isEnabled]);
    assert(![[canvas lumenAccessibilityItemIDs] count]);
    press(window,' ');
    assert([stage currentSlide]==3);
    [button(stage,@"Previous slide") performClick:nil];
    assert([stage currentSlide]==2);
    [window setContentSize:NSMakeSize(320,640)];
    checkLayout(stage);
    press(window,NSHomeFunctionKey);
    assert([stage currentSlide]==1 && ![button(stage,@"Previous slide") isEnabled]);
    NSPoint p = [canvas convertPoint:LNCenter([canvas bounds]) toView:nil];
    [window sendEvent:[NSEvent mouseEventWithType:NSLeftMouseDown location:p modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:1 clickCount:1 pressure:1]];
    assert([stage currentSlide]==2);
    [window makeFirstResponder:button(stage,@"Next slide")];
    press(window,27);
    assert(![LNPresentation activeInView:host] && ![host isHidden] && [window firstResponder]==host);
    assert([[host viewport] isEqual:before] && [[host selectedIDs] isEqual:[NSArray arrayWithObject:@"a"]]);

    // Freeform starts with the whole canvas, then visits groups or bands
    // of writing in reading order, even when they were drawn in reverse.
    [note setObject:@"plain" forKey:@"paper"];
    for (int grouped=0; grouped<2; grouped++) {
        if (grouped) for (NSMutableDictionary *o in objects)
            [o setObject:[NSArray arrayWithObject:LNKey(o)] forKey:@"groups"];
        [LNPresentation presentNote:note inView:host page:0];
        stage = [LNPresentation activeInView:host];
        canvas = child(stage,[LNCanvas class]);
        checkLayout(stage);
        assert([stage slideCount]==3 && [stage currentSlide]==1);
        assert([[canvas lumenAccessibilityItemIDs] count]==2);
        press(window,NSPageDownFunctionKey);
        assert([[canvas lumenAccessibilityItemIDs] isEqual:[NSArray arrayWithObject:@"a"]]);
        [button(stage,@"Next slide") accessibilityPerformPress];
        assert([[canvas lumenAccessibilityItemIDs] isEqual:[NSArray arrayWithObject:@"b"]]);
        [button(stage,@"Exit presentation") performClick:nil];
        assert(![host isHidden] && ![LNPresentation activeInView:host]);
    }
    [LNPresentation presentNote:note inView:host page:0];
    stage = [LNPresentation activeInView:host];
    press(window,'\t');
    assert([window firstResponder]==button(stage,@"Next slide"));
    press(window,' ');
    assert([stage currentSlide]==2);
    [stage close];
    [window close];
    [pool drain];
    puts("Notes presentation passed");
    return 0;
}
