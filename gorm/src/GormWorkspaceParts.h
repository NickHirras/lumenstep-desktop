// SPDX-License-Identifier: GPL-2.0-or-later
// The views that make up a GormWorkspace.
#pragma once
#import "GormWorkspace.h"
#import "GormInternalViewEditor.h"
#import "GormWorkspaceUI.h"

// Drawn above everything: the dragged image and the connection being made.
@interface GormOverlay : NSView {
    @public
    NSImage *image;
    NSPoint origin, cursor, guides;
    NSView *guideParent;
    NSString *badge;
    BOOL forbidden;
    BOOL linking;
    id source, destination;
    GormDocument *document;
}
- (void)setImage:(NSImage *)picture at:(NSPoint)base;
- (void)setLinking:(BOOL)flag cursor:(NSPoint)base;
- (id)source;
- (void)setSource:(id)from destination:(id)to;
@end

@interface GormMenuPane : NSView {
    @public
    GormWorkspace *workspace;
    NSMenu *menu;
    NSMenuItem *selected, *link;
    NSTextField *field;
    BOOL strip;
    NSInteger insertion;
}
- (id)initWithWorkspace:(GormWorkspace *)owner strip:(BOOL)flag;
- (void)setMenu:(NSMenu *)edited selected:(NSMenuItem *)item;
- (NSRect)rectOfItem:(NSMenuItem *)item;
- (CGFloat)naturalHeight;
- (void)addItem:(id)sender;
@end

@interface GormCanvas : NSView {
    @public
    GormWorkspace *workspace;
    NSView *holder;
    NSWindow *edited;
    BOOL tiling;
}
- (id)initWithWorkspace:(GormWorkspace *)owner;
- (void)showWindow:(NSWindow *)window;
- (void)release:(NSWindow *)window;
- (void)tile;
@end

@interface GormNavigator : NSView {
    GormWorkspace *workspace;
    NSMutableArray *rows;
    NSMutableSet *closed;
    id link;
    NSInteger hoveredRow;
    LMSpring hoverWash, markY;
    NSTimeInterval hoverRequested, markRequested;
    NSTrackingRectTag hoverTracking;
    BOOL markReady;
}
- (id)initWithWorkspace:(GormWorkspace *)owner;
- (void)reload;
- (void)reveal:(id)object;
- (BOOL)getRect:(NSRect *)rect forObject:(id)object;
@end

@interface GormLibrary : NSView {
    GormWorkspace *workspace;
    NSMutableArray *sections;
    NSString *filter;
    id pressed, hovered;
    LMSpring hoverWash;
    NSTimeInterval hoverRequested;
    NSTrackingRectTag hoverTracking;
    NSString *dragName, *message;
    NSUInteger match;
    NSPasteboard *board;
}
- (id)initWithWorkspace:(GormWorkspace *)owner;
- (void)setFilter:(NSString *)text;
- (void)reload;
- (NSUInteger)count;
- (NSString *)dragName;
- (void)moveMatch:(NSInteger)step;
- (void)insertMatch:(id)sender;
@end
