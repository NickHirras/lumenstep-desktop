// SPDX-License-Identifier: GPL-2.0-or-later
// One window per interface: navigator and library, canvas, inspector.
// Gorm's own editors, inspectors, palettes and archiving stay in charge of the document.
#pragma once
#import "GormPrivate.h"

#import "GormAbstractDelegate.h"

@class GormCanvas, GormNavigator, GormLibrary, GormMenuPane, GormOverlay, GormSegments, GormPill;

// This header is also read by the patched upstream files, so it stays free of LumenKit.
@interface GormPalettesManager (LumenWorkspace)
- (NSArray *)palettes;
@end

// Runs a drag inside Gorm, because compositor drags carry only text and files.
@interface GormLocalDrag : NSObject <NSDraggingInfo> {
    NSWindow *window;
    NSPasteboard *board;
    NSImage *image;
    id source, destination;
    NSPoint point, imagePoint;
    NSDragOperation operation;
}
+ (void)dragImage:(NSImage *)image at:(NSPoint)base event:(NSEvent *)event
    pasteboard:(NSPasteboard *)board source:(id)source window:(NSWindow *)window;
+ (BOOL)drop:(NSPasteboard *)board on:(id)target frame:(NSRect)rect window:(NSWindow *)window;
+ (void)linkFrom:(id)object view:(NSView *)view document:(GormDocument *)document event:(NSEvent *)event;
@end

@interface GormWorkspace : NSView {
    @public
    GormDocument *document;
    GormCanvas *canvas;
    GormNavigator *navigator;
    GormLibrary *library;
    GormMenuPane *strip;
    GormOverlay *overlay;
    NSScrollView *canvasScroll, *navigatorScroll, *libraryScroll, *inspectorScroll;
    NSBox *pages;
    GormSegments *tabs, *modes;
    GormPill *test;
    NSTextField *search;
    NSView *buttons;
    NSMutableArray *panes;
    NSInteger page;
    BOOL pending, edited;
    CGFloat preferencesHeight;
    NSDate *fileDate; // When the file on disk was last read or written here.
}
+ (BOOL)isEnabled;
+ (NSColor *)accentColor;
+ (NSString *)windowTitle:(NSString *)title;
+ (GormWorkspace *)workspaceForDocument:(id)document;
+ (GormWorkspace *)activeWorkspace;
+ (void)installInDocument:(GormDocument *)document window:(NSWindow *)window pages:(NSBox *)pages;

// Hooks called from the patched upstream classes.
+ (BOOL)orderWindow:(NSWindow *)window place:(NSWindowOrderingMode)place;
+ (id)contentViewOfWindow:(NSWindow *)window;
+ (void)editorDidActivate:(NSView *)editor;
+ (void)editorWillDeactivate:(NSView *)editor;
+ (BOOL)showConnectionFrom:(id)source to:(id)destination;
+ (void)selectAll;
+ (void)inspectorDidChange:(GormInspectorsManager *)manager;
+ (void)sizeInspector:(NSBox *)box for:(NSView *)view;

- (void)documentDidActivate;
- (void)documentDidShowPage:(int)tag;
- (void)setEdited:(BOOL)flag;
- (void)reloadSoon;
- (void)refreshOverlay;
- (BOOL)getRect:(NSRect *)rect forObject:(id)object;
- (GormDocument *)document;
- (NSWindow *)editedWindow;
- (id)selectedObject;
- (void)selectObject:(id)object;
- (void)selectMenuItem:(NSMenuItem *)item;
- (void)showMenu:(NSMenu *)menu;
- (id)contentEditor;
- (void)addMainMenu;
@end

// LumenMenus exports these on the session bus as org.lumenstep.MCP for org.lumenstep.gorm.
@interface GormAbstractDelegate (LumenWorkspace)
- (NSDictionary *)lumenMCPContext;
- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)arguments;
@end
