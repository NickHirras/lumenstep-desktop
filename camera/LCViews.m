// SPDX-License-Identifier: GPL-2.0-or-later
#import "LCViews.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenImageCollection.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenLayout.h"

@interface LCWindow : LMDocumentWindow
@end
@implementation LCWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    return [(LCCameraController *)[self delegate] handleKey:event] || [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && [(LCCameraController *)[self delegate] handleKey:event]) return;
    [super sendEvent:event];
}
@end

@interface LCPanel : NSView
@end
@implementation LCPanel
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor([self enclosingScrollView] ? p.sidebarBg : p.canvas) set];
    NSRectFill(NSIntersectionRect(dirty,[self bounds]));
    if (![self enclosingScrollView]) {
        [LMRawColor(p.windowBg) set];
        NSRectFill(NSMakeRect(0,NSHeight([self bounds])-LMSizeHeader,NSWidth([self bounds]),LMSizeHeader));
        [LMRawColor(p.border) set];
        NSRectFill(NSMakeRect(0,NSHeight([self bounds])-LMSizeHeader,NSWidth([self bounds]),LMStrokeRule));
        [LMRawColor(p.headerBg) set];
        NSRectFill(NSMakeRect(0,0,NSWidth([self bounds]),LMSizeHeader));
    }
}
@end

static void imageIn(NSImage *image, NSRect r, CGFloat radius) {
    NSSize size = [image size];
    if (size.width<=0 || size.height<=0) return;
    CGFloat z = MIN(NSWidth(r)/size.width,NSHeight(r)/size.height);
    NSRect fit = NSMakeRect(round(NSMidX(r)-size.width*z/2),round(NSMidY(r)-size.height*z/2),
                            round(size.width*z),round(size.height*z));
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:fit xRadius:radius yRadius:radius] addClip];
    [image drawInRect:fit fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
    [NSGraphicsContext restoreGraphicsState];
}

@interface LCImages : LMImageCollection {
@public LCCameraController *owner;
}
@end
@implementation LCImages
- (NSString *)accessibilityLabel { return strip ? @"Filmstrip" : @"Photos by filename"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [[owner visibleItems] count]) return nil;
    LCPhotoItem *it = [[owner visibleItems] objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %@, %@, %@, %lu of %lu",[it filename],
        [it captureDateDisplay] ?: @"Undated",[it cameraDisplayName] ?: [it format],
        [it isImported] ? @"Imported" : @"New",(unsigned long)i+1,(unsigned long)layout.count];
}
- (void)drawImageAtIndex:(NSUInteger)i inRect:(NSRect)r selected:(BOOL)selected {
    LCPhotoItem *it = [[owner visibleItems] objectAtIndex:i];
    LMPalette p = LMPaletteCurrent();
    NSRect picture = r;
    if (!strip) picture.size.height -= LMSizeTouchTarget;
    NSImage *image = [it thumbnailImage];
    if (image) imageIn(image,picture,LMRadiusControl);
    else LMLabel(@"No preview",NSMinX(r),NSMidY(picture),NSWidth(r),LMTypeLabelSize,NO,p.mutedStrong);
    if (selected) {
        NSRect check = NSMakeRect(NSMinX(r)+LMSpace1,NSMinY(r)+LMSpace1,LMSizeIcon,LMSizeIcon);
        [LMRawColor(p.accentFill) set];
        [[NSBezierPath bezierPathWithOvalInRect:check] fill];
        LMDrawIcon(LMIconCheck,NSInsetRect(check,2,2),LMRawColor(p.onAccent),NO);
    }
    if (strip) return;
    CGFloat y = NSMaxY(picture)+LMSpace2;
    LMLabel([it filename],NSMinX(r),y,NSWidth(r),LMTypeLabelSize,YES,p.ink);
    NSString *meta = [NSString stringWithFormat:@"%@  ·  %@",[it isImported] ? @"Imported" : [it captureDateDay] ?: @"Undated",[it formattedFileSize]];
    LMLabel(meta,NSMinX(r),y+LMTypeLabelHeight,NSWidth(r),LMTypeCaptionSize,NO,[it isImported] ? p.success : p.mutedStrong);
}
- (void)selectionChanged { [owner layoutViews]; [super selectionChanged]; }
- (BOOL)openImageAtIndex:(NSUInteger)i {
    [owner setViewMode:strip ? LCModeGrid : LCModeLoupe];
    return YES;
}
- (NSRect)lumenContextMenuAnchor { return LMCollectionRect(layout,[selection focusIndex]); }
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)e {
    NSUInteger i = [e type]==NSRightMouseDown ?
        LMCollectionIndexAtPoint(layout,[self convertPoint:[e locationInWindow] fromView:nil]) : [selection focusIndex];
    if (i>=layout.count) return nil;
    [selection contextIndex:i]; [self selectionChanged];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Photo"] autorelease];
    [[menu addItemWithTitle:strip ? @"Grid" : @"Loupe" action:@selector(switchView:) keyEquivalent:@""] setTarget:owner];
    [[menu addItemWithTitle:@"Import Selected" action:@selector(importSelected:) keyEquivalent:@""] setTarget:owner];
    return menu;
}
- (NSMenu *)menuForEvent:(NSEvent *)e { return [self lumenContextMenuForEvent:e]; }
@end

@interface LCLocations : LMRowList {
@public LCCameraController *owner;
    NSArray *rows;
    NSUInteger additions;
}
@end
@implementation LCLocations
- (void)dealloc { [rows release]; [super dealloc]; }
- (NSString *)accessibilityLabel { return @"Sources"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i>=[rows count]) return @"Webcam";
    LCPhotoSource *s = [rows objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %lu photos, %@",[s name],(unsigned long)([[s items] count]+([s kind]==LCSourceKindImported ? additions : 0)),[s rootPath] ?: [s subtitle]];
}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(LMSpace2,i*LMSizeTouchTarget+LMSpace1,NSWidth([self bounds])-LMSpace4,LMSizeRow);
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i>[rows count] || ![owner canChangeSource]) return NO;
    if (i==[rows count]) [owner selectWebcamView:self];
    else if (i==[rows count]-1) [owner selectImportedLibrary:self];
    else [owner selectSource:[rows objectAtIndex:i]];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    [owner enterSource:self];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i=0;i<=[rows count];i++)
        if (NSPointInRect(pt,[self rectForRow:i])) { [self activateRow:i]; break; }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    for (NSUInteger i=0;i<=[rows count];i++) {
        NSRect r = [self rectForRow:i];
        [self drawSelectionForRow:i inRect:r];
        LCPhotoSource *s = i<[rows count] ? [rows objectAtIndex:i] : nil;
        NSColor *ink = LMRawColor([[rowSelection indexes] containsIndex:i] ? p.accentText : p.ink);
        LMDrawIcon(!s ? LMIconVideo : [s kind]==LCSourceKindImported ? LMIconImage : LMIconFolder,
            NSMakeRect(NSMinX(r)+LMSpace2,NSMinY(r)+LMSpace2,LMSizeIcon,LMSizeIcon),ink,NO);
        LMLabel([s name] ?: @"Webcam",NSMinX(r)+LMSizeRow,NSMinY(r)+9,NSWidth(r)-LMSizeMessageRow,LMTypeLabelSize,YES,p.ink);
        if (s) LMLabel([NSString stringWithFormat:@"%lu",(unsigned long)([[s items] count]+([s kind]==LCSourceKindImported ? additions : 0))],NSMaxX(r)-LMSizeTarget,NSMinY(r)+10,LMSizeTarget,LMTypeCaptionSize,NO,p.mutedStrong);
    }
}
@end

@interface LCLoupe : NSView {
    LCPhotoItem *item;
    NSImage *image;
    CGFloat scale, floorScale;
    BOOL manual;
    NSPoint offset, drag;
}
- (void)displayItem:(LCPhotoItem *)photo;
- (void)zoom:(CGFloat)steps at:(NSPoint)point;
- (CGFloat)scale;
@end
@implementation LCLoupe
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [item release]; [image release]; [super dealloc]; }
- (NSString *)accessibilityLabel { return [item filename]; }
- (CGFloat)scale { return scale; }
- (void)clamp {
    NSSize size = [image size];
    CGFloat x = size.width*scale-NSWidth([self bounds]), y = size.height*scale-NSHeight([self bounds]);
    offset.x = x<0 ? x/2 : MIN(x,MAX(0,offset.x));
    offset.y = y<0 ? y/2 : MIN(y,MAX(0,offset.y));
    [self setNeedsDisplay:YES];
}
- (void)displayItem:(LCPhotoItem *)photo {
    if (item!=photo) {
        [item release]; item = [photo retain];
        [image release]; image = [[item fullPreviewImage] retain];
        manual = NO;
    }
    if (!manual) {
        scale = LMCanvasFit([self bounds].size,[image size],NO);
        floorScale = MIN(.25,scale);
    }
    [self clamp];
}
- (void)zoom:(CGFloat)steps at:(NSPoint)point {
    if (!scale) return;
    manual = steps!=0;
    CGFloat next = isnan(steps) ? 1 : MAX(floorScale,MIN(8.,LMZoomBySteps(scale,steps)));
    offset = LMZoomOrigin(offset,point,NSZeroPoint,NSZeroPoint,next/scale);
    scale = next;
    if (scale>=.25) floorScale = .25;
    [self clamp];
    [(LCCameraController *)[[self window] delegate] layoutViews];
}
- (void)scrollWheel:(NSEvent *)e {
    if ([e modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) {
        CGFloat steps = LMZoomSteps(e);
        if (steps) [self zoom:steps at:[self convertPoint:[e locationInWindow] fromView:nil]];
    } else {
        offset.x -= [e deltaX]; offset.y -= [e deltaY]; [self clamp];
    }
}
- (void)mouseDown:(NSEvent *)e { drag = [e locationInWindow]; }
- (void)mouseDragged:(NSEvent *)e {
    NSPoint p = [e locationInWindow];
    offset.x += drag.x-p.x; offset.y += p.y-drag.y; drag=p; [self clamp];
}
- (void)drawRect:(NSRect)dirty {
    if (!image) { LMLabel(@"Preview unavailable · Rescan the source",8,8,NSWidth([self bounds])-16,14,YES,LMPaletteCurrent().critical); return; }
    NSSize size = [image size];
    imageIn(image,NSMakeRect(-offset.x,-offset.y,size.width*scale,size.height*scale),0);
}
@end

static NSScrollView *pane(NSView *parent, NSView *document) {
    LMScrollView *scroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0,0,200,200)] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:NO];
    [scroll setDocumentView:document];
    [parent addSubview:scroll];
    return scroll;
}

static NSTextField *label(NSView *parent) {
    NSTextField *field = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [field setEditable:NO]; [field setSelectable:NO]; [field setBezeled:NO]; [field setBordered:NO]; [field setDrawsBackground:NO];
    [[field cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [parent addSubview:field];
    return field;
}

static void place(NSView *v, NSRect r) {
    [v setHidden:NSIsEmptyRect(r)];
    if (!NSIsEmptyRect(r)) [v setFrame:r];
}

@implementation LCCameraController

- (id)init {
    self = [super init];
    if (!self) return nil;
    folderSources = [[NSMutableArray alloc] init];
    gphotoSources = [[NSMutableArray alloc] init];
    inspectorVisible = YES;

    NSString *dataDir = nil;
    const char *envData = getenv("LUMEN_CAMERA_DATA_DIR");
    if (envData && envData[0]) dataDir = [NSString stringWithUTF8String:envData];
    else dataDir = [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/lumen-camera"];

    NSString *destDir = nil;
    const char *envDest = getenv("LUMEN_CAMERA_DEST");
    if (envDest && envDest[0]) destDir = [NSString stringWithUTF8String:envDest];
    else destDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Pictures/Imports"];

    importEngine = [[LCImportEngine alloc] initWithDestination:destDir dataDirectory:dataDir];
    importedSource = [[LCPhotoSource alloc] initFolderSourceNamed:@"Imported Photos"
                                                             path:destDir
                                                             kind:LCSourceKindImported];
    webcam = [[LCWebcamController alloc] init];
    return self;
}

- (void)dealloc {
    [self shutdown];
    [folderSources release];
    [gphotoSources release];
    [importedSource release];
    [activeSource release];
    [importEngine release];
    [webcam release];
    [lastWebcamFrame release];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [buttons release]; [visits release]; [stops release]; [visibleButtons release]; [labels release];
    [visible release]; [batch release]; [batchDestination release]; [result release];
    [activityWindow release];
    [window release];
    [super dealloc];
}

- (void)shutdown { [webcam deactivate]; }
- (void)startApplication {
    buttons = [NSMutableDictionary new];
    labels = [NSMutableDictionary new];
    visits = [NSMutableDictionary new];
    stops = [NSMutableArray new];
    visibleButtons = [NSMutableSet new];
    window = [[LCWindow alloc] initWithContentRect:NSMakeRect(0,0,1240,760)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSResizableWindowMask|NSMiniaturizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Camera"];
    [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,LMLayoutDetailMin)];
    surface = [[[LCPanel alloc] initWithFrame:[[window contentView] bounds]] autorelease];
    [window setContentView:surface];
    sidebar = [[[LCPanel alloc] initWithFrame:NSZeroRect] autorelease];
    locations = [[[LCLocations alloc] initWithFrame:NSZeroRect] autorelease];
    locations->owner = self;
    [sidebar addSubview:locations];
    sourceScroll = pane(surface,sidebar);
    photos = [[[LCImages alloc] initWithFrame:NSZeroRect] autorelease];
    photos->owner = self;
    photoScroll = pane(surface,photos);
    inspector = [[[LCPanel alloc] initWithFrame:NSZeroRect] autorelease];
    infoScroll = pane(surface,inspector);
    loupe = [[[LCLoupe alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:loupe];
    still = [[[NSImageView alloc] initWithFrame:NSZeroRect] autorelease];
    [still setImageScaling:NSImageScaleProportionallyUpOrDown];
    [surface addSubview:still];
    heading = label(surface); countLabel = label(surface);
    status = [[[LMTransferStatus alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:status];
    webcamLabel = label(surface);
    progress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:progress]; [progress setActive:NO];
    [LMHeaderClass() attachTo:surface title:@"Camera"];
    [window setDelegate:self];
    [(LMWindow *)window restoreUtilityGeometry:nil];
    [self loadInitialSources];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearance:)
        name:LMAppearanceDidChangeNotification object:nil];
    [[LMLifetime shared] handleTerminationOnMainThread];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [self enterSource:nil];
    [NSApp activateIgnoringOtherApps:YES];
    NSLog(@"LumenCamera: ready sources=%lu photos=%lu webcamActive=%d",
        (unsigned long)([folderSources count]+[gphotoSources count]),(unsigned long)[visible count],[webcam isActive]);
}
- (void)windowDidResize:(NSNotification *)n {
    if ([n object]==window) { [self layoutViews]; [photos revealFocus]; }
}
- (void)appearance:(NSNotification *)n { [self layoutViews]; [self updateReport]; }
- (NSArray *)visibleItems { return visible; }
- (LCPhotoItem *)focusedItem {
    NSUInteger i = [selection focusIndex];
    return i<[visible count] ? [visible objectAtIndex:i] : nil;
}
- (void)publish {
    NSMutableArray *items = [NSMutableArray array];
    for (LCPhotoItem *it in [activeSource items]) {
        if (filterMode==LCFilterNewOnly && [it isImported]) continue;
        if (filterMode==LCFilterImportedOnly && ![it isImported]) continue;
        [items addObject:it];
    }
    [visible release]; visible = [items copy];
    NSString *key = [NSString stringWithFormat:@"%ld/%d/%@",(long)[activeSource kind],filterMode,[activeSource sourceId]];
    selection = [visits objectForKey:key];
    if (!selection) {
        selection = [[[LMSelection alloc] init] autorelease];
        [visits setObject:selection forKey:key];
    }
    NSSet *prior = [selection selectedKeys];
    [prior retain];
    [selection publish:[items valueForKey:@"itemId"]];
    // A neighbor can inherit focus, never authorization to import.
    if ([[selection selectedKeys] count] && ![prior intersectsSet:[selection selectedKeys]])
        [selection replaceSelection:[NSIndexSet indexSet]];
    [prior release];
    if ([selection focusIndex]==NSNotFound && [items count]) [selection focusIndex:0];
    [photos useSelection:selection];
    locations->additions = newCopies;
    [locations->rows release];
    locations->rows = [[[folderSources arrayByAddingObjectsFromArray:gphotoSources] arrayByAddingObject:importedSource] retain];
    NSMutableArray *ids = [NSMutableArray arrayWithArray:[locations->rows valueForKey:@"sourceId"]];
    [ids addObject:@"webcam"];
    [locations publishRows:ids selected:viewMode==LCModeWebcam ? @"webcam" : [activeSource sourceId]];
    [photos selectionChanged];
}
- (void)setBanner:(NSString *)msg isError:(BOOL)err {
    [status setMessage:msg error:err];
}
- (void)text:(NSString *)s key:(NSString *)key in:(NSView *)parent rect:(NSRect)rect
        size:(CGFloat)size bold:(BOOL)bold color:(unsigned)ink {
    NSTextField *field = [labels objectForKey:key];
    if (!field) { field=label(parent); [labels setObject:field forKey:key]; }
    place(field,rect);
    [field setStringValue:s ?: @"—"]; [field setToolTip:s];
    [field setTextColor:LMRawColor(ink)]; [field setFont:LMFont(size,bold)];
}
- (LMBarButton *)button:(NSString *)name action:(SEL)action in:(NSView *)parent
        rect:(NSRect)rect marked:(BOOL)marked enabled:(BOOL)enabled {
    NSString *key = NSStringFromSelector(action);
    LMBarButton *b = [buttons objectForKey:key];
    if (!b) {
        b = [[[LMBarButton alloc] initWithFrame:rect] autorelease];
        [b setTarget:self]; [b setAction:action]; [parent addSubview:b];
        [buttons setObject:b forKey:key];
    }
    [b configure:name label:name selected:marked palette:LMPaletteCurrent()];
    [visibleButtons addObject:b];
    [b setEnabled:enabled]; place(b,rect);
    if (enabled) [stops addObject:b];
    return b;
}
- (void)layoutSources:(NSRect)rect {
    place(sourceScroll,rect);
    if (NSIsEmptyRect(rect)) return;
    LMPalette p = LMPaletteCurrent();
    CGFloat height = ([locations->rows count]+1)*LMSizeTouchTarget;
    CGFloat h = MAX(NSHeight(rect),height+340);
    [sourceScroll setHasVerticalScroller:h>NSHeight(rect)];
    CGFloat w = [sourceScroll contentSize].width;
    [sidebar setFrameSize:NSMakeSize(w,h)];
    [self text:@"Sources" key:@"sources" in:sidebar rect:NSMakeRect(16,14,w-32,24) size:LMTypeHeadingSize bold:YES color:p.ink];
    [locations setFrame:NSMakeRect(0,44,w,height)];
    [stops addObject:locations];
    [self button:@"Open Folder…" action:@selector(openFolderPanel:) in:sidebar rect:NSMakeRect(8,height+52,w-16,32) marked:NO enabled:!worker];
    [self button:@"Rescan" action:@selector(rescanSources:) in:sidebar rect:NSMakeRect(8,height+92,w-16,32) marked:NO enabled:!worker];
    [self text:@"Import to" key:@"to" in:sidebar rect:NSMakeRect(16,h-192,w-32,20) size:14 bold:YES color:p.ink];
    NSString *dest = [importEngine destinationDirectory];
    LMBarButton *destBtn = [self button:[dest lastPathComponent] action:@selector(chooseDestinationPanel:) in:sidebar
        rect:NSMakeRect(8,h-168,w-16,32) marked:NO enabled:!worker];
    [destBtn setToolTip:[NSString stringWithFormat:@"Choose destination · %@",dest]];
    [self button:[importEngine organizeByDate] ? @"✓  Date folders" : @"Date folders" action:@selector(toggleOrganizeByDate:)
        in:sidebar rect:NSMakeRect(8,h-128,w-16,32) marked:[importEngine organizeByDate] enabled:!worker];
    [self button:[importEngine skipDuplicates] ? @"✓  Skip duplicates" : @"Skip duplicates" action:@selector(toggleSkipDuplicates:)
        in:sidebar rect:NSMakeRect(8,h-88,w-16,32) marked:[importEngine skipDuplicates] enabled:!worker];
    [self text:@"Originals stay on the source." key:@"safe" in:sidebar rect:NSMakeRect(12,h-36,w-24,20) size:12 bold:NO color:p.mutedStrong];
}
- (void)layoutInspector:(NSRect)rect {
    place(infoScroll,rect);
    if (NSIsEmptyRect(rect)) return;
    LMPalette p = LMPaletteCurrent();
    LCPhotoItem *it = [self focusedItem];
    CGFloat h = MAX(NSHeight(rect),640);
    [infoScroll setHasVerticalScroller:h>NSHeight(rect)];
    CGFloat w = [infoScroll contentSize].width;
    [inspector setFrameSize:NSMakeSize(w,h)];
    [self text:[it filename] key:@"photo" in:inspector rect:NSMakeRect(16,14,w-32,26) size:18 bold:YES color:p.ink];
    [self text:[it caption] ?: [it relativeFolder] key:@"caption" in:inspector rect:NSMakeRect(16,44,w-32,40) size:14 bold:NO color:p.mutedStrong];
    NSTextFieldCell *caption = [[labels objectForKey:@"caption"] cell];
    [caption setWraps:YES];
    [caption setLineBreakMode:NSLineBreakByWordWrapping];
    [self text:[it cameraDisplayName] key:@"camera" in:inspector rect:NSMakeRect(16,90,w-32,28) size:18 bold:YES color:p.ink];
    [self text:[it lensModel] key:@"lens" in:inspector rect:NSMakeRect(16,118,w-32,24) size:14 bold:NO color:p.mutedStrong];
    NSArray *settings = [NSArray arrayWithObjects:[it aperture] ?: @"—",[it exposureTime] ?: @"—",[it isoSpeed] ?: @"—",nil];
    for (NSUInteger i=0;i<3;i++) {
        NSRect cell = LMGridCell(NSMakeRect(16,168,w-32,54),3,1,i,8);
        NSString *name = [[@"Aperture|Shutter|ISO" componentsSeparatedByString:@"|"] objectAtIndex:i];
        [self text:name key:name in:inspector rect:NSMakeRect(NSMinX(cell),NSMinY(cell),NSWidth(cell),18)
            size:LMTypeCaptionSize bold:NO color:p.mutedStrong];
        [self text:[settings objectAtIndex:i] key:[name stringByAppendingString:@"Value"] in:inspector
            rect:NSMakeRect(NSMinX(cell),NSMinY(cell)+20,NSWidth(cell),24) size:14 bold:YES color:p.ink];
    }
    NSArray *names = [@"Focal length|Captured|Dimensions|Format|Size|SHA-256|Folder" componentsSeparatedByString:@"|"];
    NSArray *values = [NSArray arrayWithObjects:[it focalLength] ?: @"—",[it captureDateDisplay] ?: @"—",[it pixelWidth] ?
        [NSString stringWithFormat:@"%ld × %ld",(long)[it pixelWidth],(long)[it pixelHeight]] : @"—",
        [it format] ?: @"—",[it formattedFileSize],[it shortHash],[it relativeFolder] ?: @"—",nil];
    for (NSUInteger i=0;i<[names count];i++) {
        NSString *name = [names objectAtIndex:i];
        CGFloat y = 248+i*LMSizeRow;
        [self text:name key:name in:inspector rect:NSMakeRect(16,y,94,22) size:14 bold:NO color:p.mutedStrong];
        [self text:[values objectAtIndex:i] key:[name stringByAppendingString:@"Value"] in:inspector
            rect:NSMakeRect(112,y,w-120,22) size:14 bold:YES color:p.ink];
    }
    [self button:[it isImported] && ([importEngine skipDuplicates] || activeSource==importedSource) ? @"Imported" : @"Import This Photo" action:@selector(importFocusedPhoto:)
        in:inspector rect:NSMakeRect(16,524,w-32,32) marked:NO enabled:!worker && activeSource!=importedSource && (![it isImported] || ![importEngine skipDuplicates])];

}
- (void)layoutViews {
    if (!selection) return;
    LMPalette p = LMPaletteCurrent();
    id previous = [window firstResponder];
    [stops removeAllObjects];
    NSMutableSet *unused = [NSMutableSet setWithArray:[buttons allValues]];
    [visibleButtons removeAllObjects];
    [surface setNeedsDisplay:YES]; [sidebar setNeedsDisplay:YES]; [inspector setNeedsDisplay:YES];
    CGFloat width = NSWidth([surface bounds]), height = NSHeight([surface bounds]);
    BOOL video = viewMode==LCModeWebcam, zoom = viewMode==LCModeLoupe;
    BOOL compact = width<LMLayoutNavigationMin+LMLayoutDetailMin;
    BOOL dock = width>=LMLayoutNavigationMin+LMLayoutDetailMin+LMLayoutInspector;
    if (dock) infoPage=NO;
    BOOL info = !video && [self focusedItem] && (dock ? inspectorVisible : infoPage);
    NSRect area = NSMakeRect(0,LMSizeHeader,width,height-LMSizeHeader-LMSizeHeader);
    LMLayout layout = LMColumns(area,(LMColumnOptions){.hasNavigation=YES,.page=locationsPage ? LMNavigation : LMDetail,
        .inspector=info && dock});
    if (!compact) locationsPage = NO;
    if (info && !dock) {
        layout.navigation=layout.detail=NSZeroRect;
        layout.inspector=area;
    }
    [self layoutSources:layout.navigation];
    NSRect body = layout.detail;
    CGFloat x=NSMinX(body), w=NSWidth(body), y=NSMinY(body), h=NSHeight(body);
    BOOL show = w>0, narrow = w<500;
    [heading setHidden:YES]; [countLabel setHidden:YES]; [webcamLabel setHidden:YES]; [still setHidden:YES];
    [loupe setHidden:!show || !zoom]; [photoScroll setHidden:!show || video || ![visible count]];
    if (!show) {
        if (infoPage) [self button:@"Done" action:@selector(toggleInspector:) in:surface rect:NSMakeRect(8,height-40,80,32) marked:NO enabled:YES];
        else [self button:@"Back" action:@selector(back:) in:surface rect:NSMakeRect(8,height-40,80,32) marked:NO enabled:YES];
    } else {
        if (compact) [self button:@"Sources" action:@selector(showSources:) in:surface rect:NSMakeRect(x+4,y+8,84,32) marked:NO enabled:YES];
        CGFloat lead = compact ? 92 : 12;
        if (!narrow && !zoom) {
            place(heading,NSMakeRect(x+lead,y+13,w-lead-(video ? 24 : 270),28));
            [heading setStringValue:video ? @"Webcam" : [activeSource name] ?: @"Photos"];
            [heading setFont:LMFont(LMTypeHeadingSize,YES)]; [heading setTextColor:LMRawColor(p.ink)];
        }
        if (video) {
            BOOL on = [webcam isActive];
            place(webcamLabel,NSMakeRect(x+8,y+h/2-54,w-16,32));
            [webcamLabel setAlignment:NSCenterTextAlignment]; [webcamLabel setTextColor:LMRawColor(p.ink)];
            [webcamLabel setFont:LMFont(LMTypeHeadingSize,YES)];
            [webcamLabel setStringValue:on ? [webcam deviceName] ?: @"Webcam on" : @"Webcam off"];
            if (lastWebcamFrame) {
                place(still,NSMakeRect(x+16,y+48,w-32,h-168));
                [still setImage:lastWebcamFrame]; [webcamLabel setHidden:YES];
            }
            CGFloat sy = lastWebcamFrame ? y+h-92 : y+h/2;
            [[self button:on ? @"Take Photo" : @"Enable Webcam" action:@selector(webcamAction:) in:surface
                    rect:NSMakeRect(x+w/2-(on ? 144 : 84),sy,168,36) marked:NO enabled:!worker] setPrimary:YES];
            if (on) [self button:@"Stop" action:@selector(deactivateWebcam:) in:surface
                rect:NSMakeRect(x+w/2+32,sy,104,36) marked:NO enabled:YES];
            [self text:on ? @"Leaving this view stops the webcam." : @"Only Enable Webcam starts the device."
                key:@"privacy" in:surface rect:NSMakeRect(x+w/2-138,sy+48,284,24) size:14 bold:NO color:p.mutedStrong];
        } else {
            CGFloat right = x+w-8;
            [self button:@"Info" action:@selector(info:) in:surface rect:NSMakeRect(right-56,y+8,56,32) marked:info enabled:[self focusedItem]!=nil];
            [self button:zoom ? @"Grid" : @"Loupe" action:@selector(switchView:) in:surface
                rect:NSMakeRect(right-132,y+8,68,32) marked:NO enabled:[self focusedItem]!=nil];
            if (!zoom) {
                NSString *filter = filterMode==LCFilterAll ? @"All" : filterMode==LCFilterNewOnly ? @"New" : @"Imported";
                [self button:[filter stringByAppendingString:@" ▾"] action:@selector(filters:) in:surface
                    rect:NSMakeRect(MAX(x+lead,right-250),y+8,MIN(110,right-140-x-lead),32) marked:filterMode!=LCFilterAll enabled:YES];
            } else {
                CGFloat extra = w<lead+360 ? LMSizeHeader : 0;
                CGFloat cy = y+8+extra;
                [self button:@"−" action:@selector(zoomOut:) in:surface rect:NSMakeRect(x+lead,cy,32,32) marked:NO enabled:YES];
                [self button:@"+" action:@selector(zoomIn:) in:surface rect:NSMakeRect(x+lead+116,cy,32,32) marked:NO enabled:YES];
                [self button:@"Fit" action:@selector(fit:) in:surface rect:NSMakeRect(x+lead+156,cy,52,32) marked:NO enabled:YES];
                y+=extra; h-=extra;
                place(loupe,NSMakeRect(x+12,y+48,w-24,h-160));
                [loupe displayItem:[self focusedItem]];
                NSString *percent = [NSString stringWithFormat:@"%.0f%%",100*[loupe scale]];
                [[self button:percent action:@selector(actual:) in:surface rect:NSMakeRect(x+lead+40,cy,68,32)
                     marked:NO enabled:YES] setToolTip:@"Actual size"];
            }
            if (![visible count]) {
                place(countLabel,NSMakeRect(x+16,y+h/2-32,w-32,28));
                [countLabel setAlignment:NSCenterTextAlignment]; [countLabel setTextColor:LMRawColor(p.mutedStrong)];
                [countLabel setStringValue:filterMode ? @"No matching photos" : @"No photos here"];
                [self button:filterMode ? @"Show All" : @"Open Folder…" action:@selector(emptyAction:) in:surface
                    rect:NSMakeRect(x+w/2-84,y+h/2,168,32) marked:NO enabled:!worker];
            } else {
                place(photoScroll,zoom ? NSMakeRect(x,y+h-104,w,104) : NSMakeRect(x,y+48,w,h-48));
                [photoScroll setHasVerticalScroller:NO];
                [photos layoutInViewport:[photoScroll contentSize] filmstrip:zoom minWidth:zoom ? 108 : 200 captionHeight:44];
                if (!zoom && NSHeight([photos frame])>NSHeight([photoScroll bounds])) {
                    [photoScroll setHasVerticalScroller:YES];
                    [photos layoutInViewport:[photoScroll contentSize] filmstrip:NO minWidth:200 captionHeight:44];
                }
                [stops addObject:photos];
            }
        }
    }
    [[labels objectForKey:@"privacy"] setHidden:!video || !show];
    if (!zoom) [loupe displayItem:nil];
    [self layoutInspector:layout.inspector];
    NSUInteger count = [[selection indexes] count];
    CGFloat end = width-8;
    if (show && !video && activeSource!=importedSource && !worker) {
        NSString *title = count ? [NSString stringWithFormat:@"Import %lu",(unsigned long)count] : @"Import";
        [[self button:title action:@selector(importSelected:) in:surface rect:NSMakeRect(end-112,height-40,112,32)
            marked:NO enabled:count>0] setPrimary:YES];
        end-=120;
    }
    if ((worker || result) && (show || width>=500)) {
        [self button:worker ? @"Cancel" : @"Activity" action:@selector(jobAction:) in:surface
            rect:NSMakeRect(end-88,height-40,88,32) marked:NO enabled:![worker isCancelled]];
        end-=96;
    }
    CGFloat start = show ? 16 : 96;
    if (show && !video && !worker && end>500) {
        unsigned long long bytes = 0;
        for (LCPhotoItem *it in [visible objectsAtIndexes:[selection indexes]]) bytes += [it fileSize];
        NSString *scope = [NSString stringWithFormat:@"%lu photos   ·   %lu selected   ·   %.1f MB",
            (unsigned long)[visible count],(unsigned long)count,bytes/1048576.];
        [self text:scope key:@"scope" in:surface rect:NSMakeRect(16,height-34,286,24) size:14 bold:YES color:p.ink];
        start=312;
    } else [[labels objectForKey:@"scope"] setHidden:YES];
    place(status,NSMakeRect(start,height-(worker ? 44 : 34),end-start,22));
    [status setNeedsDisplay:YES];
    if (worker) [progress setFrame:NSMakeRect(start,height-21,end-start,LMSizeProgressHeight)];
    [unused minusSet:visibleButtons];
    for (NSView *v in unused) [v setHidden:YES];
    if ([stops containsObject:previous] && previous!=[window firstResponder]) [window makeFirstResponder:previous];
    id focused = [window firstResponder];
    if ([focused isKindOfClass:[NSView class]] && [focused isHiddenOrHasHiddenAncestor] && [stops count])
        [window makeFirstResponder:[stops lastObject]];
}
- (void)loadInitialSources {
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
    NSString *path = [defs stringForKey:@"SourcePath"] ?: [[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_CAMERA_SOURCE"];
    if ([path length]) [self addFolderSourcePath:path select:YES];
    [self rescanGPhotoOnly];
    [importedSource reloadItems]; newCopies=0;
    if (!activeSource) [self selectSource:[gphotoSources firstObject] ?: importedSource];
    NSString *mode = [defs stringForKey:@"StartMode"];
    if ([mode isEqual:@"webcam"]) viewMode=LCModeWebcam;
    if ([mode isEqual:@"loupe"] && [visible count]) viewMode=LCModeLoupe;
    [self publish];
}
- (void)leaveWebcam {
    [webcam deactivate];
    [lastWebcamFrame release]; lastWebcamFrame=nil;
    [still setImage:nil];
}
- (BOOL)canChangeSource { return worker==nil; }
- (void)selectSource:(LCPhotoSource *)source {
    if (worker || !source) return;
    [self leaveWebcam];
    if (source!=activeSource) filterMode=LCFilterAll;
    [source retain]; [activeSource release]; activeSource=source;
    viewMode=LCModeGrid;
    if (source==importedSource) for (LCPhotoItem *it in [source items]) [it setImported:YES];
    BOOL missing = [source kind]==LCSourceKindFolder && ![[NSFileManager defaultManager] fileExistsAtPath:[source rootPath]];
    [self setBanner:missing ? @"Source disconnected. Reconnect and rescan." : @"" isError:missing];
    [self publish];
}
- (void)selectImportedLibrary:(id)sender {
    if (worker) return;
    [importedSource reloadItems]; newCopies=0; [self selectSource:importedSource];
}
- (void)selectWebcamView:(id)sender {
    if (worker) return;
    viewMode=LCModeWebcam; infoPage=NO;
    [self setBanner:@"" isError:NO]; [self publish];
    if (sender!=locations) [self enterSource:nil];
}
- (void)enterSource:(id)sender {
    locationsPage=infoPage=NO;
    [self layoutViews];
    NSView *target = viewMode==LCModeWebcam ? [buttons objectForKey:@"webcamAction:"] :
        [visible count] ? (NSView *)photos : [buttons objectForKey:@"emptyAction:"];
    [window makeFirstResponder:target];
    [photos revealFocus];
}
- (void)showSources:(id)sender {
    locationsPage=YES; infoPage=NO;
    if (viewMode==LCModeWebcam) [self leaveWebcam];
    [self layoutViews]; [window makeFirstResponder:locations];
}
- (void)back:(id)sender { [self enterSource:nil]; }
- (void)rescanSources:(id)sender {
    if (worker) return;
    [importEngine refreshImportedIndex];
    for (LCPhotoSource *s in folderSources) {
        [s reloadItems]; [importEngine annotateItemsWithImportStatus:[s items]];
    }
    [self rescanGPhotoOnly];
    [importedSource reloadItems]; newCopies=0;
    if ([activeSource kind]==LCSourceKindGPhoto) {
        for (LCPhotoSource *s in gphotoSources)
            if ([[s sourceId] isEqual:[activeSource sourceId]]) { [self selectSource:s]; return; }
        [self selectSource:importedSource];
        [self setBanner:@"Camera disconnected. Reconnect and rescan." isError:YES];
    } else [self selectSource:activeSource];
}
- (void)rescanGPhotoOnly {
    [gphotoSources removeAllObjects];
    NSString *st = nil;
    NSArray *cams = [LCDigitalCamera autodetectCamerasStatus:&st];
    for (LCDigitalCamera *cam in cams) {
        LCPhotoSource *s = [[[LCPhotoSource alloc] initGPhotoSourceWithCamera:cam] autorelease];
        [s reloadItems];
        [importEngine annotateItemsWithImportStatus:[s items]];
        [gphotoSources addObject:s];
    }
}

- (void)addFolderSourcePath:(NSString *)path select:(BOOL)selectNow {
    NSString *std = [path stringByStandardizingPath];
    for (LCPhotoSource *existing in folderSources) {
        if ([[existing rootPath] isEqualToString:std]) {
            [existing reloadItems];
            [importEngine annotateItemsWithImportStatus:[existing items]];
            if (selectNow) [self selectSource:existing];
            return;
        }
    }
    NSString *label = [[std lastPathComponent] isEqualToString:@"lumen-camera-card"]
        ? @"EOS_DIGITAL (SD)" : [std lastPathComponent];
    LCPhotoSource *src = [[[LCPhotoSource alloc] initFolderSourceNamed:label
                                                                  path:std
                                                                  kind:LCSourceKindFolder] autorelease];
    [src reloadItems];
    [importEngine annotateItemsWithImportStatus:[src items]];
    [folderSources addObject:src];
    [importEngine setReadOnlyRoots:[folderSources valueForKey:@"rootPath"]];
    if (selectNow || !activeSource) {
        [self selectSource:src];
    }
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    if (worker) return NO;
    filterMode = LCFilterAll;
    BOOL isDir = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:filename isDirectory:&isDir]) {
        NSString *dir = isDir ? filename : [filename stringByDeletingLastPathComponent];
        [self addFolderSourcePath:dir select:YES];
        if (!isDir) {
            for (LCPhotoItem *it in [activeSource items]) {
                if ([[it sourcePath] isEqualToString:[filename stringByStandardizingPath]]) {
                    [selection focusIndex:[visible indexOfObject:it]];
                    [self setViewMode:LCModeLoupe];
                    break;
                }
            }
        }
        return YES;
    }
    return NO;
}

- (void)openFolderPanel:(id)sender {
    if (worker) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:NO];
    [panel setCanChooseDirectories:YES];
    [panel setTitle:@"Open Removable Card or Photo Folder"];
    if ([panel runModal] == NSOKButton) {
        [self addFolderSourcePath:[panel filename] select:YES];
        [self enterSource:nil];
        [self setBanner:[NSString stringWithFormat:@"Opened %@ (read-only source)",
            [[panel filename] lastPathComponent]] isError:NO];
        [self publish];
    }
}

- (void)chooseDestinationPanel:(id)sender {
    if (worker) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:NO];
    [panel setCanChooseDirectories:YES];
    [panel setTitle:@"Choose Import Destination Folder"];
    if ([panel runModal] == NSOKButton) {
        NSString *dest = [panel filename];
        if (![importEngine canWriteTo:dest]) { [self setBanner:@"Choose a folder outside the source." isError:YES]; return; }
        BOOL library = activeSource==importedSource;
        [importEngine setDestinationDirectory:dest];
        [importedSource release];
        importedSource = [[LCPhotoSource alloc] initFolderSourceNamed:@"Imported Photos"
                                                                 path:dest
                                                                 kind:LCSourceKindImported];
        [importedSource reloadItems]; newCopies=0;
        for (LCPhotoSource *s in folderSources) [importEngine annotateItemsWithImportStatus:[s items]];
        for (LCPhotoSource *s in gphotoSources) [importEngine annotateItemsWithImportStatus:[s items]];
        if (library) [self selectSource:importedSource];
        [self updateReport];
        [self setBanner:[NSString stringWithFormat:@"Import destination set to %@", [dest lastPathComponent]]
                isError:NO];
        [self publish];
    }
}

- (void)setViewMode:(LCViewMode)mode {
    if (mode==LCModeLoupe && ![self focusedItem]) return;
    if (viewMode==LCModeWebcam) { [self leaveWebcam]; [self setBanner:@"" isError:NO]; }
    viewMode=mode; [self publish]; [self enterSource:nil];
}
- (void)switchView:(id)sender { [self setViewMode:viewMode==LCModeGrid ? LCModeLoupe : LCModeGrid]; }
- (void)toggleInspector:(id)sender {
    if (![self focusedItem] || viewMode==LCModeWebcam) return;
    if (NSWidth([surface bounds])>=LMLayoutNavigationMin+LMLayoutDetailMin+LMLayoutInspector)
        inspectorVisible=!inspectorVisible;
    else infoPage=!infoPage;
    [self layoutViews]; [photos revealFocus];
    if (infoPage) {
        NSView *done = [buttons objectForKey:@"toggleInspector:"];
        [window makeFirstResponder:done];
        [inspector scrollPoint:NSZeroPoint];
    }
    else [self enterSource:nil];
}
- (void)info:(id)sender { [self toggleInspector:sender]; }
- (void)emptyAction:(id)sender {
    if (!filterMode) [self openFolderPanel:sender];
    else { filterMode=LCFilterAll; [self publish]; [self enterSource:nil]; }
}
- (void)filter:(id)sender {
    filterMode=[sender tag];
    [self publish]; [self enterSource:nil];
}
- (void)filters:(id)sender {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Show"] autorelease];
    NSInteger i=0;
    for (NSString *s in [@"All Photos|New|Imported" componentsSeparatedByString:@"|"]) {
        NSMenuItem *entry = [menu addItemWithTitle:s action:@selector(filter:) keyEquivalent:@""];
        [entry setTarget:self]; [entry setTag:i]; [entry setState:i++==filterMode];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Select All" action:@selector(selectAllVisible:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Select New" action:@selector(selectNewOnly:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Clear Selection" action:@selector(clearSelection:) keyEquivalent:@""] setTarget:self];
    [sender showMenu:menu];
}
- (void)selectAllVisible:(id)sender {
    [photos lumenAccessibilitySetSelection:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,[visible count])]];
}
- (void)selectNewOnly:(id)sender {
    NSMutableIndexSet *set = [NSMutableIndexSet indexSet];
    for (NSUInteger i=0;i<[visible count];i++) if (![[visible objectAtIndex:i] isImported]) [set addIndex:i];
    [photos lumenAccessibilitySetSelection:set];
}
- (void)clearSelection:(id)sender { [photos lumenAccessibilitySetSelection:[NSIndexSet indexSet]]; }
- (void)previousPhoto:(id)sender { if (viewMode!=LCModeWebcam) [photos lumenAccessibilityFocusAtIndex:[selection focusIndex]-1]; }
- (void)nextPhoto:(id)sender { if (viewMode!=LCModeWebcam) [photos lumenAccessibilityFocusAtIndex:[selection focusIndex]+1]; }
- (void)zoomBy:(CGFloat)steps {
    if (viewMode==LCModeLoupe) [loupe zoom:steps at:NSMakePoint(NSMidX([loupe bounds]),NSMidY([loupe bounds]))];
}
- (void)zoomIn:(id)sender { [self zoomBy:1]; }
- (void)zoomOut:(id)sender { [self zoomBy:-1]; }
- (void)fit:(id)sender { [self zoomBy:0]; }
- (void)actual:(id)sender { [self zoomBy:NAN]; }
- (void)toggleOrganizeByDate:(id)sender {
    if (!worker) [importEngine setOrganizeByDate:![importEngine organizeByDate]];
    [self layoutViews]; [self updateReport];
}
- (void)toggleSkipDuplicates:(id)sender {
    if (!worker) [importEngine setSkipDuplicates:![importEngine skipDuplicates]];
    [self layoutViews]; [self updateReport];
}
- (void)webcamAction:(id)sender {
    if (viewMode!=LCModeWebcam || worker) return;
    if ([webcam isActive]) { [self captureWebcamStill:sender]; return; }
    NSString *err=nil;
    BOOL ok = [webcam activateWithUserConsentError:&err];
    [self setBanner:ok ? [webcam statusMessage] : err isError:!ok];
    [self layoutViews];
}
- (void)deactivateWebcam:(id)sender {
    [self leaveWebcam]; [self setBanner:@"Webcam off" isError:NO]; [self layoutViews];
}
- (void)captureWebcamStill:(id)sender {
    NSString *destDir = [importEngine destinationDirectory];
    if (![importEngine canWriteTo:destDir]) { [self setBanner:@"Choose a destination outside the source." isError:YES]; return; }
    [[NSFileManager defaultManager] createDirectoryAtPath:destDir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    NSString *fname = [NSString stringWithFormat:@"WEBCAM_%@.jpg", [[NSUUID UUID] UUIDString]];
    NSString *outPath = [destDir stringByAppendingPathComponent:fname];
    NSString *err = nil;
    NSImage *img = [webcam captureFrameImageAndSaveJPEGTo:outPath error:&err];
    if (img) {
        [img retain];
        [lastWebcamFrame release];
        lastWebcamFrame = img;
        [importedSource reloadItems]; newCopies=0;
        [self publish];
        [self setBanner:[NSString stringWithFormat:@"Saved capture %@", fname] isError:NO];
    } else {
        [self setBanner:err ?: @"Capture failed" isError:YES];
    }
    [self layoutViews];
}

#import "LCImport.inc"

- (BOOL)handleKey:(NSEvent *)event {
    if ([event type]!=NSKeyDown || [window attachedSheet]) return NO;
    NSString *key = [[event charactersIgnoringModifiers] lowercaseString];
    if (![key length]) return NO;
    unichar c = [key characterAtIndex:0];
    BOOL ctrl = ([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask))!=0;
    BOOL shift = ([event modifierFlags] & NSShiftKeyMask) || c==NSBackTabCharacter;
    if (c==27) {
        if (locationsPage || infoPage) [self enterSource:nil];
        else if (viewMode!=LCModeGrid) [self setViewMode:LCModeGrid];
        else if (worker) [activity stop:self];
        else [self clearSelection:nil];
        return YES;
    }
    if (c==NSF6FunctionKey || c=='\t' || c==NSBackTabCharacter) {
        NSMutableArray *order = [NSMutableArray array];
        if (c==NSF6FunctionKey) {
            if ([stops containsObject:locations]) [order addObject:locations];
            for (NSString *k in [@"filters:|zoomOut:|webcamAction:" componentsSeparatedByString:@"|"]) {
                id b = [buttons objectForKey:k];
                if (b && [stops containsObject:b]) [order addObject:b];
            }
            if ([stops containsObject:photos]) [order addObject:photos];
            for (NSString *k in [@"importFocusedPhoto:|toggleInspector:|info:" componentsSeparatedByString:@"|"]) {
                id b = [buttons objectForKey:k];
                if (b && [stops containsObject:b]) { [order addObject:b]; break; }
            }
        }
        if (![order count]) order=stops;
        NSInteger n=[order count], i=[order indexOfObject:[window firstResponder]];
        if (n) {
            NSView *v = [order objectAtIndex:i==NSNotFound ? 0 : (i+n+(shift ? -1 : 1))%n];
            [window makeFirstResponder:v]; [v scrollRectToVisible:[v bounds]];
            if (v==photos) [photos revealFocus];
        }
        return YES;
    }
    if (!ctrl) return NO;
    switch (c) {
        case 'w': [window performClose:self]; break;
        case 'q': [NSApp terminate:self]; break;
        case 'o': [self openFolderPanel:self]; break;
        case 'd': [self chooseDestinationPanel:self]; break;
        case 'r': [self rescanSources:self]; break;
        case 'l': [self selectImportedLibrary:self]; [self enterSource:nil]; break;
        case 'a': [self selectAllVisible:self]; break;
        case 'i': if (![event isARepeat]) [self importSelected:self]; break;
        case '1': [self setViewMode:LCModeGrid]; break;
        case '2': [self setViewMode:LCModeLoupe]; break;
        case '3': [self toggleInspector:self]; break;
        case '4': [self selectWebcamView:self]; break;
        case '5': [self showActivity:self]; break;
        case '[': [self previousPhoto:self]; break;
        case ']': [self nextPhoto:self]; break;
        case '=': case '+': [self zoomIn:self]; break;
        case '-': [self zoomOut:self]; break;
        case '0': [self actual:self]; break;
        case '9': [self fit:self]; break;
        default: return NO;
    }
    return YES;
}
@end
