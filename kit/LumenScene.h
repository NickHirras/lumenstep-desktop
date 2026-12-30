// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>

// What a drawn view shows, kept as a list of things: text, fills, charts. A
// view with live figures composes the list again when it has new ones, and
// only the places where the two lists differ are redrawn. AppKit remembers one
// rectangle for each view, which two changed figures stretch over all between.
//
// The view owns the scene, fills its whole bounds with the scene's background,
// writes LM_SCENE_VIEW(scene) in its implementation and answers
// composeScene:inRect:. It then calls [scene update] for new figures and
// setNeedsDisplay: for everything else: a new size, theme or text scale. The
// list is composed again before the next drawing after any of those.
@class LMScene;
@protocol LMSceneView
// Describe what is in a rectangle of the view, back to front. A thing that is
// partly inside is described whole. Do not draw.
- (void)composeScene:(LMScene *)scene inRect:(NSRect)rect;
@optional
// Draw what addCustom: announced.
- (void)drawSceneItem:(NSInteger)tag inRect:(NSRect)rect;
@end

typedef struct LMSceneItem LMSceneItem;
typedef struct { LMSceneItem *items; NSUInteger count, room; double *numbers; NSUInteger used, space; } LMSceneList;

@interface LMScene : NSObject {
    NSView<LMSceneView> *view; // Owns the scene.
    LMSceneList now, before;
    NSRect *parts;
    NSUInteger partCount;
    NSRect covered, marked;
    unsigned background;
    BOOL composed, marking, own, composing;
}
- (id)initWithView:(NSView<LMSceneView> *)owner;
// Call from the view's dealloc: a frame that was asked for may still hold the scene.
- (void)forgetView;
// Compose again and redraw what differs. Does nothing for a hidden view, which
// composes when it is shown.
- (void)update;
// The scene that is being composed, or nil while a view draws.
+ (LMScene *)composing;
- (void)setBackground:(unsigned)color;

- (void)addText:(NSString *)text rect:(NSRect)rect size:(CGFloat)size bold:(BOOL)bold
            ink:(unsigned)ink alignment:(NSTextAlignment)alignment;
- (void)addParagraph:(NSString *)text rect:(NSRect)rect size:(CGFloat)size ink:(unsigned)ink byWord:(BOOL)words;
- (void)addFill:(NSRect)rect color:(unsigned)color;
- (void)addRound:(NSRect)rect radius:(CGFloat)radius color:(unsigned)color alpha:(CGFloat)alpha;
- (void)addOval:(NSRect)rect color:(unsigned)color filled:(BOOL)filled;
// Degrees, as NSBezierPath counts them.
- (void)addArc:(NSPoint)center radius:(CGFloat)radius width:(CGFloat)width
          from:(CGFloat)start to:(CGFloat)end color:(unsigned)color;
// See LMChartDraw. The values are copied.
- (void)addChart:(NSRect)plot values:(const double *)values count:(NSUInteger)count
        capacity:(NSUInteger)capacity maximum:(double)maximum color:(unsigned)color filled:(BOOL)filled;
// Something the view draws itself, inside rect. It is drawn again when the tag,
// the rectangle or the state differs. Put all it depends on into the state.
- (void)addCustom:(NSInteger)tag rect:(NSRect)rect state:(uint64_t)state;

// For LMRequestFrame, which can take a scene for a view: only what moved is
// redrawn at the next frame.
- (NSWindow *)window;
- (void)setNeedsDisplay:(BOOL)flag;

// For LM_SCENE_VIEW.
- (void)invalidate:(NSRect)rect;
- (void)setOwnDisplay:(BOOL)flag;
- (void)drawRect:(NSRect)dirty;
@end

#define LM_SCENE_VIEW(scene) \
- (BOOL)isOpaque { return YES; } \
- (void)setNeedsDisplayInRect:(NSRect)rect { [scene invalidate:rect]; [super setNeedsDisplayInRect:rect]; } \
- (void)displayIfNeededInRectIgnoringOpacity:(NSRect)rect { \
    [scene setOwnDisplay:YES]; \
    [super displayIfNeededInRectIgnoringOpacity:rect]; \
    [scene setOwnDisplay:NO]; \
} \
- (void)drawRect:(NSRect)dirty { [scene drawRect:dirty]; }

// Fonts, colors, widths and shortened text for drawing the same few things
// again and again. They hold what LMFont, LMRawColor, widthOfString: and LMFit
// answer, for the texts used last. Main thread only.
NSFont *LMSceneFont(CGFloat size, BOOL bold);
NSColor *LMSceneColor(unsigned color);
CGFloat LMSceneTextWidth(NSString *text, CGFloat size, BOOL bold);
// The text as it fits a width, and how large that is.
NSString *LMSceneFit(NSString *text, CGFloat width, CGFloat size, BOOL bold, NSSize *dimensions);
// The same as drawAtPoint:withAttributes:, for a line in a flipped view.
void LMSceneDrawText(NSString *text, NSPoint at, CGFloat size, BOOL bold, unsigned ink);
