// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenScene.inc>
#include <assert.h>

// A list of rows, moved and changed at random. What is left on the screen after
// only the differences were drawn must be what a whole drawing leaves.
enum { Rows = 16, RowHeight = 24, Wide = 420, High = 440 };
typedef struct { int name, figure, kind; double values[12]; } Row;

@interface Probe : NSView <LMSceneView> {
@public
    LMScene *scene;
    Row rows[Rows];
    int count, hovered, drawn, composed;
    BOOL touched[Rows];
    CGFloat size;
    unsigned ground;
}
@end
@implementation Probe
LM_SCENE_VIEW(scene)
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [scene forgetView]; [scene release]; [super dealloc]; }
- (void)composeScene:(LMScene *)list inRect:(NSRect)rect {
    static NSString *names[] = {@"python3", @"offline file", @"Überwachung", @"a very long name that has to be cut short",
        @"labwc", @"gnome-keyring-daemon", @"日本語", @"x"};
    LMPalette p = LMPaletteCurrent();
    composed++;
    [list setBackground:ground];
    for (int i = 0; i < count; i++) {
        Row *r = &rows[i];
        NSRect row = NSMakeRect(0, i*RowHeight, Wide, RowHeight);
        if (!NSIntersectsRect(row, rect)) continue;
        if (i == hovered) [list addRound:NSInsetRect(row, 2, 1) radius:6 color:p.accentFill alpha:.2];
        [list addCustom:i rect:NSMakeRect(Wide-6, NSMinY(row)+4, 4, RowHeight-8) state:0];
        [list addText:names[r->name] rect:NSMakeRect(10, NSMinY(row), 130, RowHeight) size:size bold:YES
            ink:p.ink alignment:NSLeftTextAlignment];
        [list addText:[NSString stringWithFormat:@"%d.%d%%", r->figure/10, r->figure%10]
            rect:NSMakeRect(150, NSMinY(row), 60, RowHeight) size:size bold:NO ink:p.muted alignment:NSRightTextAlignment];
        [list addFill:NSMakeRect(220, NSMaxY(row)-4, r->figure*.05, 2) color:p.critical];
        if (r->kind == 1) [list addChart:NSMakeRect(280, NSMinY(row)+3, 90, RowHeight-6) values:r->values count:12
            capacity:12 maximum:1 color:p.accentFill filled:YES];
        if (r->kind == 2) [list addArc:NSMakePoint(300, NSMidY(row)) radius:8 width:3 from:-90 to:-90+r->figure*.3 color:p.accentFill];
        if (r->kind == 3) [list addOval:NSMakeRect(300, NSMinY(row)+7, 9, 9) color:p.warning filled:r->figure & 1];
        if (r->kind == 4) [list addParagraph:names[r->name] rect:NSMakeRect(280, NSMinY(row), 90, RowHeight) size:9
            ink:p.ink byWord:YES];
    }
}
- (void)drawSceneItem:(NSInteger)tag inRect:(NSRect)rect {
    touched[tag] = YES; drawn++;
    [LMSceneColor(LMPaletteCurrent().border) set];
    NSRectFill(rect);
}
@end

static NSData *pixels(NSView *view) {
    [view lockFocus];
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithFocusedViewRect:[view bounds]] autorelease];
    [view unlockFocus];
    assert(rep && [rep bitmapData]);
    return [NSData dataWithBytes:[rep bitmapData] length:[rep bytesPerRow]*[rep pixelsHigh]];
}
static void shuffle(Row *r) {
    r->name = random() % 8; r->figure = random() % 1000; r->kind = random() % 5;
    for (int i = 0; i < 12; i++) r->values[i] = random() % 9 ? (random() % 100)/100.0 : NAN;
}
// Against a scene that has never drawn, so that nothing it remembers can hide.
static void whole(Probe *view, NSString *when) {
    [view displayIfNeeded];
    NSData *parts = pixels(view);
    LMScene *kept = view->scene;
    view->scene = [[LMScene alloc] initWithView:view];
    [view lockFocus];
    [view->scene drawRect:[view bounds]];
    [view unlockFocus];
    [view->scene release];
    view->scene = kept;
    if ([parts isEqual:pixels(view)]) return;
    fprintf(stderr, "Something stale is left after %s\n", [when UTF8String]);
    exit(1);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    srandom(7);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(40, 40, Wide, High)
        styleMask:NSBorderlessWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    Probe *view = [[[Probe alloc] initWithFrame:NSMakeRect(0, 0, Wide, High)] autorelease];
    view->scene = [[LMScene alloc] initWithView:view];
    view->count = 12; view->hovered = -1; view->size = 13; view->ground = LMPaletteCurrent().canvas;
    for (int i = 0; i < Rows; i++) shuffle(&view->rows[i]);
    [[window contentView] addSubview:view];
    [window orderFront:nil];
    [window display];

    // The check itself sees pixels, and a difference between them.
    NSData *first = pixels(view);
    view->rows[3].figure ^= 512;
    [view->scene update];
    [view displayIfNeeded];
    assert(![first isEqual:pixels(view)]);

    // Nothing new asks for nothing.
    [view->scene update];
    assert(![view needsDisplay]);
    // Two figures far apart leave alone what is between them.
    view->rows[1].figure ^= 1; view->rows[10].figure ^= 1;
    [view->scene update];
    assert([view needsDisplay]);
    view->drawn = 0;
    [view displayIfNeeded];
    assert(!view->drawn);
    // A mark under the pointer takes its own row with it, and no other.
    memset(view->touched, 0, sizeof(view->touched));
    view->hovered = 5;
    [view->scene update];
    [view displayIfNeeded];
    for (int i = 0; i < 12; i++) assert(view->touched[i] == (i == 5));
    whole(view, @"a mark");

    for (int round = 0; round < 400; round++) {
        NSAutoreleasePool *inner = [NSAutoreleasePool new];
        NSString *when = @"changed rows";
        switch (random() % 8) {
            case 0: { // Two rows change places.
                int a = random() % view->count, b = random() % view->count;
                Row r = view->rows[a]; view->rows[a] = view->rows[b]; view->rows[b] = r;
                when = @"a move"; break;
            }
            case 1: // One comes in above others.
                if (view->count == Rows) break;
                int at = random() % view->count;
                memmove(&view->rows[at+1], &view->rows[at], (view->count-at)*sizeof(Row));
                shuffle(&view->rows[at]); view->count++;
                when = @"a new row"; break;
            case 2: // One ends.
                if (view->count < 4) break;
                int gone = random() % view->count;
                memmove(&view->rows[gone], &view->rows[gone+1], (view->count-gone-1)*sizeof(Row));
                view->count--;
                when = @"an ended row"; break;
            case 3: view->hovered = random() % (view->count+1)-1; when = @"a mark"; break;
            case 4: if (random() % 6) break; view->size = view->size == 13 ? 17 : 13; [view setNeedsDisplay:YES]; when = @"another text size"; break;
            case 5: if (random() % 6) break; view->ground ^= 0x101010; when = @"another background"; break;
            case 6: // Hidden meanwhile: it catches up when it is shown.
                [view setHidden:YES];
                shuffle(&view->rows[0]);
                int composed = view->composed;
                [view->scene update];
                assert(view->composed == composed);
                [view setHidden:NO];
                when = @"being hidden"; break;
            default:
                for (int n = random() % 5; n >= 0; n--) shuffle(&view->rows[random() % view->count]);
        }
        [view->scene update];
        // A second change before the first was drawn.
        if (random() % 4 == 0) { shuffle(&view->rows[random() % view->count]); [view->scene update]; }
        // Somebody else asks for a piece in between.
        if (random() % 5 == 0) [view setNeedsDisplayInRect:NSMakeRect(random() % 300, random() % 300, 50, 31)];
        whole(view, when);
        [inner drain];
    }

    // Kept glyphs are drawn and measured as AppKit does it.
    NSString *lines[] = {@"0.0%", @"12:34:56", @"gnome-session (AV) To. 'x' ~", @"offline file fly", @"Überwachung", @"日本語 1", @"—"};
    CGFloat sizes[] = {LMTypeCaptionSize, LMTypeLabelSize, LMTypeTitleSize, 26};
    [window setContentView:[[[NSView alloc] initWithFrame:NSZeroRect] autorelease]];
    Probe *paper = [[[Probe alloc] initWithFrame:NSMakeRect(0, 0, Wide, 60)] autorelease];
    [[window contentView] addSubview:paper];
    for (int s = 0; s < 4; s++) for (int bold = 0; bold < 2; bold++) for (int l = 0; l < 7; l++) {
        NSData *seen[2];
        for (int kept = 0; kept < 2; kept++) {
            [paper lockFocus];
            [[NSColor whiteColor] set]; NSRectFill([paper bounds]);
            if (kept) LMSceneDrawText(lines[l], NSMakePoint(7, 5), sizes[s], bold, 0x203040);
            else [lines[l] drawAtPoint:NSMakePoint(7, 5) withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(sizes[s], bold), NSFontAttributeName, LMRawColor(0x203040), NSForegroundColorAttributeName, nil]];
            [paper unlockFocus];
            seen[kept] = pixels(paper);
        }
        assert([seen[0] isEqual:seen[1]]);
        NSSize at, is = [lines[l] sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(sizes[s], bold) forKey:NSFontAttributeName]];
        assert([LMSceneFit(lines[l], 1e6, sizes[s], bold, &at) isEqual:lines[l]]);
        assert(fabs(at.width-is.width) < .01 && fabs(at.height-is.height) < .01);
    }
    [window close];
    [pool drain];
    puts("LumenKit scenes redraw only what changed, and leave nothing stale");
    return 0;
}
