// SPDX-License-Identifier: GPL-2.0-or-later
#import "StoreViews.h"
#import "StorePlan.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenForm.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenCheckpoint.inc"
#import <GNUstepGUI/GSTheme.h>

#define F(...) [NSString stringWithFormat:__VA_ARGS__]
static CGFloat controlHeight(CGFloat scale) { return ceil(LMTypeActionHeight * scale) + LMSpace3; }
static void replace(id *slot, id value) {
    [value retain];
    [*slot release];
    *slot = value;
}
static NSButton *button(NSView *parent, NSString *title, id target, SEL action) {
    NSButton *b = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [b setImagePosition:NSNoImage];
    [b setTitle:title];
    [b setTarget:target];
    [b setAction:action];
    [parent addSubview:b];
    return b;
}

static LMScrollView *pane(NSView *parent, NSView *document) {
    LMScrollView *s = [[[LMScrollView alloc] initWithFrame:[parent bounds]] autorelease];
    [s setBorderType:NSNoBorder];
    [s setHasVerticalScroller:YES];
    [s setAutohidesScrollers:NO];
    [s setDocumentView:document];
    [parent addSubview:s];
    return s;
}

static void textLine(NSString *s, NSRect rect, CGFloat size, BOOL bold, NSColor *color) {
    if (NSWidth(rect) <= 0) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(size, bold),
        NSFontAttributeName, color, NSForegroundColorAttributeName, nil];
    CGFloat y = floor(NSMidY(rect) - [s sizeWithAttributes:attrs].height / 2);
    [LMFit(s, NSWidth(rect), attrs) drawAtPoint:NSMakePoint(NSMinX(rect), y) withAttributes:attrs];
}

// Use Debian's installed file list and let GIO interpret desktop Exec field codes.
// Never execute package names or catalog strings as commands.
static NSArray *launchArguments(StorePackage *pkg) {
    if (![pkg isInstalled]) return nil;
    NSString *name = [pkg name];
    if (![name length] || [name rangeOfString:@"/"].location != NSNotFound) return nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm isExecutableFileAtPath:@"/usr/bin/gio"]) {
        for (NSString *key in [NSArray arrayWithObjects:name,
                [NSString stringWithFormat:@"%@:%@", name, [pkg architecture]], nil]) {
            if ([key rangeOfString:@"/"].location != NSNotFound) continue;
            NSString *list = [NSString stringWithFormat:@"/var/lib/dpkg/info/%@.list", key];
            NSString *files = [NSString stringWithContentsOfFile:list encoding:NSUTF8StringEncoding error:NULL];
            NSString *candidate = nil;
            for (NSString *path in [files componentsSeparatedByString:@"\n"]) {
                if (![[path stringByDeletingLastPathComponent] isEqual:@"/usr/share/applications"] ||
                    ![path hasSuffix:@".desktop"]) continue;
                NSString *entry = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
                BOOL mainGroup = NO, executable = NO, hidden = NO;
                for (NSString *line in [entry componentsSeparatedByString:@"\n"]) {
                    if ([line hasPrefix:@"["]) mainGroup = [line isEqual:@"[Desktop Entry]"];
                    if (!mainGroup) continue;
                    if ([line hasPrefix:@"Exec="] && [line length] > 5) executable = YES;
                    if ([line isEqual:@"Hidden=true"] || [line isEqual:@"NoDisplay=true"]) hidden = YES;
                }
                if (!executable || hidden) continue;
                // A package can ship a preferences launcher before its main app.
                NSString *stem = [[path lastPathComponent] stringByDeletingPathExtension];
                if ([stem isEqual:name] || [stem hasSuffix:[@"." stringByAppendingString:name]]) {
                    candidate = path;
                    break;
                }
                if (!candidate) candidate = path;
            }
            if (candidate) return [NSArray arrayWithObjects:@"/usr/bin/gio", @"launch", candidate, nil];
        }
    }
    NSDictionary *apps = [NSDictionary dictionaryWithObjectsAndKeys:
        @"GWorkspace", @"gworkspace.app", @"SimpleAgenda", @"agenda.app", @"GNUMail", @"gnumail.app",
        @"featherpad", @"featherpad", @"mousepad", @"mousepad", nil];
    NSString *binary = [apps objectForKey:name];
    if (!binary) return nil;
    NSString *path = [@"/usr/bin" stringByAppendingPathComponent:binary];
    return [fm isExecutableFileAtPath:path] ? [NSArray arrayWithObject:path] : nil;
}

// Monograms identify packages, including those without desktop entries.
static void badge(StorePackage *pkg, NSRect r) {
    LMPalette p = LMPaletteCurrent();
    unsigned roles[] = {p.accentText, p.success, p.warning, p.critical};
    NSColor *ink = LMRawColor(roles[[[pkg name] hash] % 4]);
    [[LMRawColor(p.canvas) blendedColorWithFraction:p.dark ? LMAccentSelectionDark :
        LMAccentSelectionLight ofColor:ink] set];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusWindow yRadius:LMRadiusWindow] fill];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(round(NSHeight(r)/3), YES), NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
    NSSize size = [[pkg monogram] sizeWithAttributes:attrs];
    [[pkg monogram] drawAtPoint:NSMakePoint(round(NSMidX(r)-size.width/2),
        round(NSMidY(r)-size.height/2)) withAttributes:attrs];
}

static const StoreCategory categories[] = {
    StoreCategoryDiscover, StoreCategoryInstalled, StoreCategoryUpdates,
    StoreCategoryCreate, StoreCategoryProductivity, StoreCategoryDeveloper,
    StoreCategoryInternet, StoreCategoryGames, StoreCategoryScience, StoreCategorySystem,
    StoreCategoryRepositories, StoreCategoryLocalDeb
};
static const NSUInteger categoryCount = sizeof(categories)/sizeof(*categories);

@interface StoreList : LMRowList {
@public
    StoreAppController *controller;
    NSArray *items;
    BOOL sidebar;
    CGFloat scale;
    NSUInteger installed, updates;
    LMCollectionLayout grid;
    NSString *pressed;
}
- (void)display:(NSArray *)rows selected:(NSString *)key;
- (void)fit:(NSSize)size;
- (NSString *)selected;
@end
@implementation StoreList
- (void)dealloc { [items release]; [pressed release]; [super dealloc]; }
- (NSString *)selected { return [[rowSelection selectedKeys] anyObject]; }
- (void)display:(NSArray *)rows selected:(NSString *)key {
    replace(&items, rows);
    NSArray *keys = sidebar ? items : [items valueForKey:@"name"];
    if (key && ![keys containsObject:key]) {
        NSArray *prior = [rowSelection keys];
        key = LMCollectionNeighborKey(prior, [prior indexOfObject:key], [NSSet setWithArray:keys]);
    }
    [self publishRows:keys selected:key];
    [self fit:[[self enclosingScrollView] contentSize]];
}
- (void)fit:(NSSize)size {
    CGFloat margin = sidebar ? LMSpace2 : LMPageInset(size.width);
    CGFloat gap = sidebar ? 0 : LMSpace3;
    NSUInteger columns = sidebar ? 1 : MAX(1, MIN(3, floor((size.width - 2*margin+gap)/(LMLayoutListInitial*scale+gap))));
    CGFloat h = ceil((sidebar ? LMSizeRow : LMSizeMessageRow) * scale);
    CGFloat w = floor((size.width-2*margin+gap)/columns)-gap;
    grid = (LMCollectionLayout){ NSMakePoint(margin, sidebar ? LMSpace3 : LMSpace1),
        NSMakeSize(w+gap,h+gap), NSMakeSize(w,h), columns, [items count] };
    CGFloat height = grid.count ? NSMaxY([self rectForRow:grid.count-1])+margin : 0;
    [self setFrameSize:NSMakeSize(size.width, MAX(height, size.height))];
    [self setNeedsDisplay:YES];
}
- (NSRect)rectForRow:(NSUInteger)i {
    NSRect r = LMCollectionRect(grid,i);
    if (sidebar) r.origin.y += (i>=3 ? LMSpace8 : 0) + (i>=10 ? LMSpace8 : 0);
    return r;
}
- (NSString *)accessibilityLabel { return sidebar ? @"Store sections" : @"Packages"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [items count]) return nil;
    if (sidebar) {
        NSString *title = [items objectAtIndex:i];
        return i==1 || i==2 ? F(@"%@, %lu",title,(unsigned long)(i==1 ? installed : updates)) : title;
    }
    StorePackage *pkg = [items objectAtIndex:i];
    return F(@"%@, %@, %@, %@",[pkg displayName],[pkg name],[pkg summary],
        [pkg isUpgradable] ? @"Update available" : [pkg isInstalled] ? @"Installed" : @"Available");
}
- (BOOL)selectRow:(NSUInteger)i {
    if (![controller canNavigate] || (i != NSNotFound && i >= grid.count)) return NO;
    [rowSelection setIndexes:i == NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:i]];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (i >= grid.count || ![self selectRow:i]) return NO;
    if (sidebar) [controller selectCategory:categories[i]];
    else [controller openPackageDetail:[items objectAtIndex:i]];
    return YES;
}
- (NSUInteger)indexAt:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!sidebar) return LMCollectionIndexAtPoint(grid,pt);
    for (NSUInteger i=0; i<grid.count; i++) if (NSPointInRect(pt,[self rectForRow:i])) return i;
    return NSNotFound;
}
- (void)mouseDown:(NSEvent *)event {
    NSUInteger i = [self indexAt:event];
    replace(&pressed,nil);
    if (i == NSNotFound) return;
    replace(&pressed,[[rowSelection keys] objectAtIndex:i]);
    [[self window] makeFirstResponder:self];
}
- (void)mouseUp:(NSEvent *)event {
    NSUInteger i = [self indexAt:event];
    BOOL activate = i < grid.count && [pressed isEqual:[[rowSelection keys] objectAtIndex:i]];
    replace(&pressed,nil);
    if (activate) [self activateRow:i];
}
- (void)keyDown:(NSEvent *)e {
    NSString *s = [e charactersIgnoringModifiers];
    unichar c = [s length] ? [s characterAtIndex:0] : 0;
    if (c >= NSUpArrowFunctionKey && c <= NSRightArrowFunctionKey) {
        NSUInteger next = LMCollectionMove(grid,[rowSelection focusIndex],c);
        if ([self lumenAccessibilityFocusAtIndex:next] && !([e modifierFlags]&NSControlKeyMask))
            [self selectRow:next];
    } else if (c=='\t') [[self window] selectNextKeyView:self];
    else [super keyDown:e];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(sidebar ? p.sidebarBg : p.windowBg) set]; NSRectFill(dirty);
    NSUInteger first = sidebar ? 0 : MAX(0,floor(NSMinY(dirty)/grid.stride.height)-1)*grid.columns;
    for (NSUInteger i=first; i<grid.count; i++) {
        NSRect r = [self rectForRow:i];
        if (sidebar && (i==3 || i==10))
            textLine(i==3 ? @"Categories" : @"Sources", NSMakeRect(NSMinX(r)+LMSpace3,NSMinY(r)-LMSpace8,
                NSWidth(r)-LMSpace4,LMSpace8),LMTypeCaptionSize*scale,YES,LMColorMuted());
        if (NSMinY(r)>NSMaxY(dirty)+LMSpace8) break;
        if (!NSIntersectsRect(dirty,r)) continue;
        if (!sidebar) {
            [LMRawColor(p.canvas) set];
            [[NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusWindow yRadius:LMRadiusWindow] fill];
        }
        [self drawSelectionForRow:i inRect:r];
        NSRect inner = NSInsetRect(r,LMSpace3,0);
        if (sidebar) {
            if (i<3 || i>=10) {
                LMIcon icons[] = {LMIconHome,LMIconCheck,LMIconUp,LMIconArchive,LMIconPackage};
                LMDrawIcon(icons[i<3 ? i : i-7], NSMakeRect(NSMinX(inner),NSMidY(r)-LMSizeIcon/2,
                    LMSizeIcon,LMSizeIcon),LMColorAccentText(),NO);
                inner.origin.x += LMSizeIcon+LMSpace2; inner.size.width -= LMSizeIcon+LMSpace2;
            }
            if ((i==1 || i==2) && scale<1.5) {
                NSString *n = F(@"%lu",(unsigned long)(i==1 ? installed : updates));
                CGFloat w = ceil([LMFont(LMTypeCaptionSize*scale,YES) widthOfString:n])+LMSpace1;
                textLine(n,NSMakeRect(NSMaxX(inner)-w,NSMinY(r),w,NSHeight(r)),LMTypeCaptionSize*scale,YES,LMColorAccentText());
                inner.size.width -= w+LMSpace1;
            }
            textLine([items objectAtIndex:i],inner,LMTypeLabelSize*scale,i<3,LMColorInk());
        } else {
            StorePackage *pkg = [items objectAtIndex:i];
            CGFloat side = MIN(LMSpace9*scale, NSWidth(inner)/4);
            badge(pkg,NSMakeRect(NSMinX(inner),round(NSMidY(r)-side/2),side,side));
            inner.origin.x += side+LMSpace3; inner.size.width -= side+LMSpace3;
            CGFloat line = LMTypeLabelHeight*scale;
            inner.size.height = line;
            inner.origin.y = round(NSMidY(r)-1.5*line);
            textLine([pkg displayName],inner,LMTypeBodySize*scale,YES,LMColorInk());
            inner.origin.y += line;
            textLine([pkg summary],inner,LMTypeLabelSize*scale,NO,LMColorMuted());
            inner.origin.y += line;
            NSString *state = [pkg isUpgradable] ? F(@"Update  %@ → %@",[pkg installedVersion],[pkg version]) :
                [pkg isInstalled] ? F(@"Installed  %@",[pkg installedVersion]) : F(@"%@   ·   %@",[pkg categoryTitle],[pkg formattedInstalledSize]);
            textLine(state,inner,LMTypeCaptionSize*scale,YES,[pkg isInstalled] ? LMRawColor(p.success) : LMColorAccentText());
        }
    }
}
@end

// Keep action controls and selectable text alive through resize, metadata
// delivery and appearance changes. Only a different page resets the viewport.
@interface StorePage : NSView {
    NSMutableDictionary *controls;
    NSMutableSet *used;
    CGFloat x,y,width,scale;
    NSSize viewport;
    id target;
    NSView *last;
}
- (void)begin:(id)owner scale:(CGFloat)value;
- (void)line:(NSString *)key text:(NSString *)text;
- (void)section:(NSString *)text;
- (NSButton *)action:(NSString *)title selector:(SEL)action key:(NSString *)key;
- (void)gallery:(NSArray *)shots;
- (void)end;
@end
@implementation StorePage
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)dealloc { [controls release]; [used release]; [super dealloc]; }
- (void)begin:(id)owner scale:(CGFloat)value {
    if (!controls) { controls = [NSMutableDictionary new]; used = [NSMutableSet new]; }
    [used removeAllObjects];
    target = owner;
    viewport = [[self enclosingScrollView] contentSize];
    scale = value;
    y = LMPageInset(viewport.width);
    width = LMFormWidth(viewport.width,y);
    x = floor((viewport.width-width)/2);
    last = self;
}
- (void)line:(NSString *)key text:(NSString *)text {
    if (![text length]) return;
    NSTextField *field = [controls objectForKey:key];
    if (!field) {
        field = LMFormLabel(self,@"");
        [field setSelectable:YES];
        [controls setObject:field forKey:key];
    }
    [used addObject:key];
    BOOL section = [key hasPrefix:@"section."], title = [key isEqual:@"title"];
    if (section) y += LMSpace3;
    if (![[field stringValue] isEqual:text]) [field setStringValue:text];
    [field setFont:LMFont((title ? LMTypeTitleSize : section ? LMTypeHeadingSize :
        LMTypeLabelSize)*scale,title||section)];
    [field setTextColor:[key isEqual:@"error"] ? LMRawColor(LMPaletteCurrent().critical) :
        [key isEqual:@"meta"] ? LMColorMuted() : LMColorInk()];
    y = LMPlaceLabel(field,x,y,width,LMTypeLabelHeight*scale,nil)+LMSpace2;
    [field setHidden:NO];
}
- (void)section:(NSString *)text { [self line:F(@"section.%@",text) text:text]; }
- (NSButton *)action:(NSString *)title selector:(SEL)action key:(NSString *)key {
    NSButton *b = [controls objectForKey:key];
    if (!b) {
        b = button(self,title,target,action);
        [controls setObject:b forKey:key];
    }
    [used addObject:key];
    [b setTitle:title]; [b setAction:action]; [b setHidden:NO];
    [b setFont:LMFont(LMTypeActionSize*scale,YES)];
    CGFloat w = MIN(width,ceil([[b font] widthOfString:title])+2*LMSpace4);
    CGFloat h = controlHeight(scale);
    [b setFrame:NSMakeRect(x,y,w,h)];
    [last setNextKeyView:b]; last = b;
    y += h+LMSpace2;
    return b;
}
- (void)gallery:(NSArray *)shots {
    if (![shots count]) return;
    NSUInteger columns = MAX(1,MIN(3,floor(width/LMLayoutNavigationMin)));
    CGFloat w = floor((width+LMSpace2)/columns)-LMSpace2, h = round(w*0.6);
    for (NSUInteger i=0; i<[shots count]; i++) {
        CGFloat start = y;
        NSButton *b = [self action:F(@"Screenshot %lu",(unsigned long)i+1)
            selector:@selector(showImage:) key:F(@"image.%lu",(unsigned long)i)];
        [b setTag:i]; [b setImagePosition:NSImageOnly];
        [b setImage:[[shots objectAtIndex:i] smallImage]];
        [b setToolTip:[b title]];
        [[b cell] setImageScaling:NSImageScaleProportionallyUpOrDown];
        [b setFrame:NSMakeRect(x+(i%columns)*(w+LMSpace2),start,w,h)];
        y = start + ((i+1)%columns && i+1<[shots count] ? 0 : h+LMSpace2);
    }
}
- (void)end {
    for (NSString *key in controls) if (![used containsObject:key]) {
        NSView *v = [controls objectForKey:key];
        if ([[self window] firstResponder] == v) [[self window] makeFirstResponder:self];
        [v setHidden:YES];
    }
    [last setNextKeyView:self];
    [self setFrameSize:NSMakeSize(viewport.width, MAX(viewport.height,y+LMSpace6))];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if ([s isEqual:@"\t"]) [[self window] selectNextKeyView:self];
    else if ([s length] && ([s characterAtIndex:0]==NSDownArrowFunctionKey || [s characterAtIndex:0]==NSUpArrowFunctionKey)) {
        CGFloat dy = [s characterAtIndex:0]==NSDownArrowFunctionKey ? 1 : -1;
        [self scrollPoint:NSMakePoint(0,NSMinY([self visibleRect])+dy*LMTypeBodyHeight*scale)];
    }
    else [super keyDown:event];
}
@end

@interface StoreSurfaceView : NSView {
    StoreAppController *controller;
    BOOL dragHover;
    NSString *dragHint;
}
@end
@implementation StoreSurfaceView

- (id)initWithFrame:(NSRect)frame controller:(StoreAppController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    [self registerForDraggedTypes:[NSArray arrayWithObjects:
        NSFilenamesPboardType, NSURLPboardType, NSStringPboardType, nil]];
    return self;
}

- (void)dealloc {
    [dragHint release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)setDragHover:(BOOL)hover hint:(NSString *)hint {
    dragHover = hover;
    replace(&dragHint,hint);
    if (hover) {
        for (NSView *v in [self subviews]) if ([v isKindOfClass:[NSScrollView class]]) [v setHidden:YES];
    } else [controller layoutMainWindow];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() set]; NSRectFill(dirty);
    if (dragHover) {
        NSRect r = NSInsetRect([self bounds],LMSpace6,LMSizeHeader*2);
        [LMColorAccentSoft() set]; NSRectFill(r);
        textLine(dragHint,NSInsetRect(r,LMSpace4,0),LMTypeHeadingSize,YES,LMColorAccentText());
    }
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [controller layoutMainWindow];
}

- (NSString *)extractDebPathFromPasteboard:(NSPasteboard *)pb {
    NSString *path = nil;
    if ([[pb types] containsObject:NSFilenamesPboardType]) {
        NSArray *files = [pb propertyListForType:NSFilenamesPboardType];
        if (![files isKindOfClass:[NSArray class]] || [files count] != 1) return nil;
        path = [files objectAtIndex:0];
    } else {
        NSURL *url = nil;
        if ([[pb types] containsObject:NSURLPboardType]) url = [NSURL URLFromPasteboard:pb];
        else {
            NSString *str = [[pb stringForType:NSStringPboardType]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([str hasPrefix:@"file:/"]) url = [NSURL URLWithString:str];
        }
        if (![url isFileURL] || ([[url host] length] && ![[url host] isEqual:@"localhost"])) return nil;
        path = [url path];
    }
    if (![path isKindOfClass:[NSString class]] || ![path hasPrefix:@"/"] ||
        [path hasPrefix:@"//"] || ![path hasSuffix:@".deb"]) return nil;
    return path;
}

- (NSDragOperation)draggingEntered:(id <NSDraggingInfo>)sender {
    if (![controller canNavigate]) return NSDragOperationNone;
    NSPasteboard *pb = [sender draggingPasteboard];
    // Wayland only delivers plain text after release. File offers are available at hover.
    BOOL textOnly = ![[pb types] containsObject:NSFilenamesPboardType] &&
        ![[pb types] containsObject:NSURLPboardType];
    NSString *path = textOnly ? nil : [self extractDebPathFromPasteboard:pb];
    if (!textOnly && !path) return NSDragOperationNone;
    NSString *name = path ? [path lastPathComponent] : @"a local .deb URL";
    [self setDragHover:YES hint:[NSString stringWithFormat:@"Drop %@ to inspect", name]];
    return NSDragOperationCopy;
}

- (NSDragOperation)draggingUpdated:(id <NSDraggingInfo>)sender {
    return dragHover ? NSDragOperationCopy : NSDragOperationNone;
}

- (void)draggingExited:(id <NSDraggingInfo>)sender {
    [self setDragHover:NO hint:nil];
}

- (BOOL)prepareForDragOperation:(id <NSDraggingInfo>)sender {
    return YES;
}

- (BOOL)performDragOperation:(id <NSDraggingInfo>)sender {
    NSString *path = [self extractDebPathFromPasteboard:[sender draggingPasteboard]];
    [self setDragHover:NO hint:nil];
    if ([path length]) {
        [controller inspectLocalDebPath:path];
        return YES;
    }
    return NO;
}

@end

@interface StoreWindow : LMDocumentWindow
@end
@implementation StoreWindow
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && [[event charactersIgnoringModifiers] isEqual:@"\033"] &&
        ![LMReview activeIn:self] && (![[self firstResponder] respondsToSelector:@selector(hasMarkedText)] || ![(NSTextView *)[self firstResponder] hasMarkedText])) {
        [(StoreAppController *)[self delegate] navigateBack:self];
        return;
    }
    [super sendEvent:event];
}
@end

@interface StoreSearch : NSTextField
@end
@implementation StoreSearch
- (NSString *)accessibilityLabel { return @"Search all packages"; }
@end

@implementation StoreAppController
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [searchTimer invalidate];
    [window setDelegate:nil]; [activityWindow setDelegate:nil];
    [window release]; [activityWindow release]; [lightboxWindow release];
    [lumenTheme release]; [backend release];
    [allPackages release]; [featuredPackages release]; [repositories release]; [packagesByName release];
    [searchQuery release]; [savedSelection release]; [catalogError release];
    [detailPackage release]; [detailScreenshots release]; [screenshotStatus release];
    [startupLocalDeb release]; [startupPackage release]; [startupView release];
    [localPreview release]; [pending release];
    [launchCommand release]; [outcome release]; [diagnostic release]; [checkpoint release];
    [super dealloc];
}
- (void)parseLaunchArguments {
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *a = [args objectAtIndex:i];
        if ([a isEqual:@"-LocalDeb"] && i + 1 < [args count]) {
            [startupLocalDeb release];
            startupLocalDeb = [[args objectAtIndex:++i] copy];
        } else if ([a isEqual:@"-Package"] && i + 1 < [args count]) {
            [startupPackage release];
            startupPackage = [[args objectAtIndex:++i] copy];
        } else if ([a isEqual:@"-View"] && i + 1 < [args count]) {
            [startupView release];
            startupView = [[args objectAtIndex:++i] copy];
        } else if ([[a lowercaseString] hasSuffix:@".deb"] && [a hasPrefix:@"/"]) {
            [startupLocalDeb release];
            startupLocalDeb = [a copy];
        }
    }
}

- (void)loadLumenTheme {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundleParent = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSString *grandParent = [bundleParent stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/work/build/Lumen.theme",
        @"/theme/Lumen.theme",
        [bundleParent stringByAppendingPathComponent:@"Lumen.theme"],
        [grandParent stringByAppendingPathComponent:@"Lumen.theme"],
        nil];

    for (NSString *path in candidates) {
        if (![path length] || ![fm fileExistsAtPath:path]) continue;
        GSTheme *t = [GSTheme loadThemeNamed:path];
        if (t && [NSStringFromClass([t class]) isEqual:@"LumenTheme"]) {
            lumenTheme = [t retain];
            [[NSUserDefaults standardUserDefaults] registerDefaults:
                [NSDictionary dictionaryWithObject:path forKey:@"GSTheme"]];
            [GSTheme setTheme:lumenTheme];
            break;
        }
    }
}

- (void)installMainMenu {
    NSMenu *browse = LMUtilityMenu(@"Store",@"Browse",YES);
    NSMenu *edit = [[[NSApp mainMenu] itemAtIndex:1] submenu];
    [[edit addItemWithTitle:@"Find Packages" action:@selector(focusSearch:) keyEquivalent:@"f"] setTarget:self];
    [[browse addItemWithTitle:@"Back" action:@selector(navigateBack:) keyEquivalent:@"["] setTarget:self];
    [[browse addItemWithTitle:@"Open Local Package…" action:@selector(openLocal:) keyEquivalent:@"o"] setTarget:self];
    [[browse addItemWithTitle:@"Reload Catalog" action:@selector(refreshCatalog:) keyEquivalent:@"r"] setTarget:self];
    [browse addItem:[NSMenuItem separatorItem]];
    for (NSUInteger i=0; i<categoryCount; i++) {
        StoreCategory cat = categories[i];
        NSString *eq = cat<9 ? F(@"%d",cat+1) : cat==StoreCategoryRepositories ? @"k" : cat==StoreCategoryUpdates ? @"0" : @"";
        NSMenuItem *item = [browse addItemWithTitle:[StoreValidators titleForCategory:cat]
            action:@selector(menuCategory:) keyEquivalent:eq];
        [item setTag:cat]; [item setTarget:self];
    }
    [[[NSApp windowsMenu] addItemWithTitle:@"Activity" action:@selector(showActivity:) keyEquivalent:@""] setTarget:self];
    [[[NSApp windowsMenu] addItemWithTitle:@"Store" action:@selector(reopen:) keyEquivalent:@""] setTarget:self];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if ([item action]==@selector(showActivity:) || [item action]==@selector(reopen:)) return YES;
    if (![self canNavigate]) return NO;
    if ([item action]==@selector(refreshCatalog:)) return !loading;
    if ([item action]==@selector(menuCategory:)) [item setState:[item tag]==activeCategory && ![searchQuery length]];
    return YES;
}
- (void)menuCategory:(NSMenuItem *)sender { [self selectCategory:[sender tag]]; }
- (void)reopen:(id)sender { [window makeKeyAndOrderFront:nil]; }
- (void)buildForm {
    form = [[[LMForm alloc] initWithFrame:[surface bounds] title:@"Add repository"
        action:@"Review Source…" resultExample:@"Check the signing key and try again." delegate:self] autorelease];
    [surface addSubview:form];
    [form addField:@"id" label:@"Repository ID" required:YES value:@"" help:@"Use lowercase letters, numbers or hyphens."
        remedy:@"Enter a unique ID of 2 to 48 characters."];
    [form addField:@"uri" label:@"Repository URL" required:YES value:@"" help:@"Use HTTPS, for example https://packages.example.org/debian"
        remedy:@"Enter a valid HTTPS repository address."];
    [form addField:@"suite" label:@"Suite" required:YES value:@"" help:@"Use the publisher’s suite, such as trixie."
        remedy:@"Enter a valid suite."];
    [form addField:@"components" label:@"Components" required:YES value:@"main" help:@"Separate components with spaces."
        remedy:@"Enter one or more valid components."];
    [form addField:@"key" label:@"Signing key" required:YES value:@"" help:@"Choose a .gpg or .asc file. Check its fingerprint independently."
        remedy:@"Enter an absolute path to a public key."];
    [form addAction:@"Choose Key…" target:self selector:@selector(chooseKey:)];
}
- (BOOL)form:(LMForm *)f acceptsValue:(NSString *)v forKey:(NSString *)key {
    if ([key isEqual:@"id"]) return [StoreValidators isValidRepoId:v];
    if ([key isEqual:@"uri"]) return [StoreValidators isValidRepoURI:v allowFile:[backend allowFileRepos]];
    if ([key isEqual:@"suite"]) return [StoreValidators isValidSuite:v];
    if ([key isEqual:@"components"]) return [StoreValidators isValidComponents:v normalizedCSV:NULL];
    return [v isAbsolutePath];
}
- (StoreAPTBackend *)newBackend { return [[StoreAPTBackend alloc] initWithDelegate:self]; }
- (void)startApplication {
    [self parseLaunchArguments];
    [self loadLumenTheme];
    [self installMainMenu];
    backend = [self newBackend];
    searchQuery = [@"" copy];
    NSRect frame = NSMakeRect(0,0,1100,760);
    window = [[StoreWindow alloc] initWithContentRect:frame styleMask:NSTitledWindowMask |
        NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO]; [window setDelegate:self];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,LMLayoutDetailMin)];
    [window setTitle:@"Lumen Store"];
    surface = [[[StoreSurfaceView alloc] initWithFrame:frame controller:self] autorelease];
    [window setContentView:surface];
    navigation = [[[StoreList alloc] initWithFrame:frame] autorelease];
    navigation->controller = self; navigation->sidebar = YES;
    sidebar = pane(surface,navigation);
    results = [[[StoreList alloc] initWithFrame:frame] autorelease];
    results->controller = self;
    listScroll = pane(surface,results);
    page = [[[StorePage alloc] initWithFrame:frame] autorelease];
    pageScroll = pane(surface,page);
    [self buildForm];
    searchField = [[[StoreSearch alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:searchField];
    [searchField setDelegate:self]; [searchField setTarget:self]; [searchField setAction:@selector(searchSubmitted:)];
    [[searchField cell] setPlaceholderString:@"Search all packages"];
    [searchField setToolTip:@"Search all packages (Ctrl+F)"];
    back = button(surface,@"Browse",self,@selector(navigateBack:));
    clear = button(surface,@"Clear",self,@selector(clearSearch:));
    reload = button(surface,@"Reload",self,@selector(refreshCatalog:));
    [reload setToolTip:@"Read the local APT indexes again (Ctrl+R)"];
    filter = [[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [filter addItemsWithTitles:[NSArray arrayWithObjects:@"All",@"Installed",@"Available",nil]];
    [filter setTarget:self]; [filter setAction:@selector(filterChanged:)];
    [surface addSubview:filter];
    heading = LMFormLabel(surface,@"");
    subtitle = LMFormLabel(surface,@"");
    status = LMFormLabel(surface,@"");
    cancel = button(surface,@"Cancel",self,@selector(stop:));
    activityButton = button(surface,@"Activity",self,@selector(showActivity:));
    progress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:progress];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surface title:@"Store"];
    NSString *state = [[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_STATE_HOME"];
    if (![state isAbsolutePath]) state = [NSHomeDirectory() stringByAppendingPathComponent:@".local/state"];
    NSString *path = [state stringByAppendingPathComponent:@"lumenstep/store/result.plist"];
    checkpoint = [[LMCheckpoint alloc] initWithPath:path byteLimit:8192];
    NSDictionary *record = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfFile:path]
        options:NSPropertyListImmutable format:NULL error:NULL];
    if ([record isKindOfClass:[NSDictionary class]] && [[record objectForKey:@"issue"] isKindOfClass:[NSString class]]) {
        outcome = [[record objectForKey:@"issue"] copy];
        failed = needsReload = YES;
    }
    [self appearanceChanged:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
        name:LMAppearanceDidChangeNotification object:nil];
    [[LMLifetime shared] handleTerminationOnMainThread];
    [(LMDocumentWindow *)window restoreUtilityGeometry:nil];
    [window center]; [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    for (NSUInteger i=0; i<categoryCount; i++) {
        StoreCategory cat = categories[i];
        if ([startupView isEqual:[[StoreValidators titleForCategory:cat] lowercaseString]]) activeCategory = cat;
    }
    if ([startupView isEqual:@"localdeb"]) activeCategory = StoreCategoryLocalDeb;
    [self selectCategory:activeCategory];
    [self refreshCatalog:nil];
    if ([startupLocalDeb length]) [self inspectLocalDebPath:startupLocalDeb];
}

- (void)appearanceChanged:(NSNotification *)note {
    scale = MIN(2,MAX(1,[[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    results->scale = navigation->scale = scale;
    for (NSControl *c in [NSArray arrayWithObjects:back,clear,reload,filter,cancel,activityButton,nil])
        [c setFont:LMFont(LMTypeActionSize*scale,YES)];
    [searchField setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [searchField setTextColor:LMColorInk()];
    [searchField setBackgroundColor:LMColorSurfaceBg()];
    [heading setFont:LMFont(LMTypeTitleSize*scale,YES)]; [heading setTextColor:LMColorInk()];
    [subtitle setFont:LMFont(LMTypeLabelSize*scale,NO)]; [subtitle setTextColor:LMColorMuted()];
    [status setFont:LMFont(LMTypeCaptionSize*scale,NO)];
    for (LMScrollView *s in [NSArray arrayWithObjects:sidebar,listScroll,pageScroll,activityScroll,nil]) {
        [s setScrollTextScale:scale];
        [s setBackgroundColor:s==sidebar ? LMColorSidebarBg() :
            s==listScroll ? LMColorWindowBg() : LMRawColor(LMPaletteCurrent().canvas)];
    }
    [form setTextScale:scale touch:NO];
    [[LMReview activeIn:window] setTextScale:scale touch:NO rightToLeft:NO];
    [surface setNeedsDisplay:YES];
    [self layoutMainWindow];
}
- (BOOL)canNavigate { return ![LMReview activeIn:window] && !job; }
- (BOOL)showPage {
    return detailPackage || (![searchQuery length] &&
        (activeCategory==StoreCategoryRepositories || activeCategory==StoreCategoryLocalDeb));
}
- (void)layoutMainWindow {
    if (arranging || !activityButton) return;
    arranging = YES;
    NSRect bounds = [surface bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    CGFloat inset = LMPageInset(w), header = LMHeaderClass() ? LMSizeHeader : 0;
    CGFloat buttonH = controlHeight(scale);
    CGFloat foot = h-buttonH-LMSpace6;
    NSRect work = NSMakeRect(0,header,w,foot-header);
    LMColumnOptions options = {.hasNavigation=YES,.page=showNavigation ? LMNavigation : LMDetail,
        .navigationMin=ceil(LMLayoutNavigationMin*scale)};
    LMLayout layout = LMColumns(work,options);
    BOOL compact = NSIsEmptyRect(layout.navigation) || NSIsEmptyRect(layout.detail);
    if (!compact) showNavigation = NO;
    BOOL navOnly = NSIsEmptyRect(layout.detail);
    BOOL showPage = [self showPage], list = !showPage && !editingRepo;
    if (NSIsEmptyRect(layout.navigation) && [window firstResponder]==navigation)
        [window makeFirstResponder:back];
    [sidebar setHidden:NSIsEmptyRect(layout.navigation)];
    if (![sidebar isHidden]) {
        [sidebar setFrame:layout.navigation];
        [navigation fit:[sidebar contentSize]];
    }
    CGFloat x = NSMinX(layout.detail)+inset, y = header+LMSpace3;
    CGFloat width = NSWidth(layout.detail)-2*inset;
    BOOL goBack = detailPackage || editingRepo || [searchQuery length];
    BOOL showBack = compact || goBack;
    BOOL narrow = width < LMLayoutInspectorOverlayMin*scale;
    [back setHidden:navOnly || !showBack]; [back setTitle:goBack ? @"Back" : @"Browse"];
    [back setFrame:NSMakeRect(x,y,ceil(LMSpace10*scale)+LMSpace4,buttonH)];
    CGFloat left = showBack ? NSMaxX([back frame])+LMSpace2 : x;
    BOOL searching = [searchQuery length]>0;
    [clear setHidden:navOnly || !searching || narrow];
    [reload setHidden:navOnly || narrow];
    [reload setFrame:NSMakeRect(x+width-ceil(LMSpace10*scale)-LMSpace4,y,ceil(LMSpace10*scale)+LMSpace4,buttonH)];
    [clear setFrame:NSMakeRect(NSMinX([reload frame])-LMSpace2-LMSpace10*scale,y,LMSpace10*scale,buttonH)];
    [searchField setHidden:navOnly || editingRepo || (showPage && narrow)];
    CGFloat right = narrow ? x+width : NSMinX([(searching ? clear : reload) frame])-LMSpace2;
    [searchField setFrame:NSMakeRect(left,y,MAX(1,right-left),buttonH)];
    [searchField setEnabled:[self canNavigate]];
    [back setEnabled:[self canNavigate]];
    [clear setEnabled:[self canNavigate]];
    [reload setEnabled:!loading && [self canNavigate]];
    y += buttonH+LMSpace3;
    BOOL showFilter = list && !navOnly && (searching || activeCategory<StoreCategoryInstalled);
    [filter setHidden:!showFilter]; [filter setEnabled:[self canNavigate]];
    [heading setHidden:navOnly || !list]; [subtitle setHidden:navOnly || !list];
    if (list && !navOnly) {
        CGFloat fw = MIN(width,ceil(LMTypeCaptionSize*10*scale));
        BOOL stack = showFilter && width-fw<LMLayoutListMin*scale;
        CGFloat labelW = showFilter && !stack ? width-fw-LMSpace2 : width;
        NSString *title = searching ? @"Search results" : [StoreValidators titleForCategory:activeCategory];
        BOOL shortWindow = foot-y < LMSizeMessageRow*3*scale;
        [heading setFont:LMFont((shortWindow ? LMTypeHeadingSize : LMTypeTitleSize)*scale,YES)];
        [heading setStringValue:shortWindow ? LMFit(title,labelW-LMSpace2,
            [NSDictionary dictionaryWithObject:[heading font] forKey:NSFontAttributeName]) : title];
        NSString *hint = !catalogLoaded ? (catalogError ?: @"Reading the local APT indexes…") :
            searching && !results->grid.count ? @"No matches. Clear the filter or try another name." :
            activeCategory==StoreCategoryUpdates && !results->grid.count && !searching ? @"No upgrades in the local indexes." :
            !searching && activeCategory==StoreCategoryDiscover && ![filter indexOfSelectedItem] ?
                @"Featured software from your APT catalog" : F(@"%lu packages in the local catalog",(unsigned long)results->grid.count);
        [subtitle setStringValue:hint];
        CGFloat start = y;
        y = LMPlaceLabel(heading,x,y,labelW,(shortWindow ? LMTypeHeadingHeight : LMTypeTitleHeight)*scale,nil);
        [subtitle setHidden:shortWindow && results->grid.count];
        if (![subtitle isHidden]) y = LMPlaceLabel(subtitle,x,y,labelW,LMTypeLabelHeight*scale,nil);
        y += LMSpace3;
        [filter setFrame:NSMakeRect(stack ? x : x+width-fw,stack ? y : start+LMSpace2,fw,buttonH)];
        if (stack) y += buttonH+LMSpace2;
    }
    NSRect body = NSMakeRect(NSMinX(layout.detail),y,NSWidth(layout.detail),MAX(1,foot-y));
    [form setHidden:navOnly || !editingRepo];
    [listScroll setHidden:navOnly || !list];
    [pageScroll setHidden:navOnly || !showPage || editingRepo];
    if (![form isHidden]) [form setFrame:body];
    if (![listScroll isHidden]) { [listScroll setFrame:body]; [results fit:[listScroll contentSize]]; }
    if (![pageScroll isHidden]) { [pageScroll setFrame:body]; [self updatePage]; }
    CGFloat aw = ceil([[activityButton font] widthOfString:@"Activity"])+2*LMSpace3;
    [activityButton setFrame:NSMakeRect(w-inset-aw,foot+LMSpace3,aw,buttonH)];
    CGFloat cx = NSMinX([activityButton frame])-LMSpace2-aw;
    [cancel setFrame:NSMakeRect(cx,foot+LMSpace3,aw,buttonH)];
    [status setFrame:NSMakeRect(inset,foot+LMSpace3,MAX(1,([job canStop] ? cx :
        NSMinX([activityButton frame]))-LMSpace2-inset),buttonH)];
    [progress setFrame:NSMakeRect(inset,foot,w-2*inset,LMSizeProgressHeight)];
    if (!editingRepo && ![LMReview activeIn:window]) {
        NSView *prior = nil, *first = nil;
        for (NSView *v in [NSArray arrayWithObjects:navigation,back,searchField,clear,reload,filter,
            results,activityButton,cancel,nil]) {
            if ([v isHiddenOrHasHiddenAncestor]) continue;
            if (!first) first = v;
            [prior setNextKeyView:v]; prior = v;
        }
        [prior setNextKeyView:first];
    }
    [self updateStatus];
    arranging = NO;
}
- (void)windowDidResize:(NSNotification *)note { [self layoutMainWindow]; }

- (void)updatePage {
    [page begin:self scale:scale];
    BOOL enabled = [self canNavigate] && !loading && !needsReload && !catalogError;
    if (detailPackage) {
        StorePackage *pkg = detailPackage;
        BOOL local = [[pkg localDebPath] length]>0;
        [page line:@"title" text:[pkg displayName]];
        [page line:@"meta" text:F(@"%@  ·  %@  ·  %@  ·  %@",[pkg name],[pkg version],[pkg architecture],
             local ? @"Local file" : [pkg categoryTitle])];
        if ([pkg isInstalled])
            [page line:@"installed" text:F(@"Installed version %@",[pkg installedVersion])];
        if (local) {
            [page line:@"path" text:[pkg localDebPath]];
            [page line:@"trust" text:@"Local files can run administrator scripts. Verify the source and checksum before installing."];
            if ([localPreview isOk])
                [[page action:@"Review Install…" selector:@selector(change:) key:@"install-deb"] setEnabled:enabled];
            else [page line:@"error" text:[localPreview errorMessage]];
            [page action:@"Choose Another File…" selector:@selector(openLocal:) key:@"local"];
        } else {
            if (launchCommand) [page action:@"Open" selector:@selector(launch:) key:@"launch"];
            if (![pkg isInstalled] || [pkg isUpgradable])
                [[page action:[pkg isInstalled] ? @"Review Update…" : @"Review Install…"
                    selector:@selector(change:) key:@"change"] setEnabled:enabled];
            if ([pkg isInstalled])
                [[page action:@"Review Removal…" selector:@selector(remove:) key:@"remove"] setEnabled:enabled];
        }
        [page line:@"description" text:[pkg fullDescription]];
        if (!local) {
            if ([detailScreenshots count]) {
                [page section:@"Debian Screenshots"];
                [page gallery:detailScreenshots];
            } else [page line:@"screenshots" text:screenshotStatus ?: @"Looking for screenshots…"];
        }
        [page section:@"Package details"];
        if ([pkg installedSizeKB]>0) [page line:@"size" text:F(@"Installed size   %@",[pkg formattedInstalledSize])];
        if ([pkg downloadSizeBytes]) [page line:@"download" text:F(@"Package download   %.1f MB",[pkg downloadSizeBytes]/1e6)];
        [page line:@"maintainer" text:[pkg maintainer]];
        [page line:@"homepage" text:[pkg homepage]];
        if ([[pkg depends] length]) { [page section:@"Dependencies"]; [page line:@"depends" text:[pkg depends]]; }
        if (local) {
            [page section:@"APT simulation"]; [page line:@"apt" text:[localPreview rawOutput]];
            [page section:@"Archive contents · first 30 entries"]; [page line:@"contents" text:[pkg debContents]];
        }
    } else if (activeCategory==StoreCategoryRepositories) {
        [page line:@"title" text:@"Repositories"];
        [page line:@"meta" text:@"APT reads software from these sources. Only sources added by Store can be removed here."];
        [page action:@"Add Repository…" selector:@selector(addSource:) key:@"add"];
        for (StoreRepository *repo in repositories) {
            NSString *rid = [repo repoId];
            NSUInteger index = [repositories indexOfObjectIdenticalTo:repo];
            NSString *name = [rid length] ? rid : [repo suites];
            [page line:F(@"section.repo.%lu",(unsigned long)index)
                text:F(@"%@  ·  %@",name,[repo isEnabled] ? @"Enabled" : @"Disabled")];
            [page line:F(@"repo.%lu",(unsigned long)index) text:F(@"%@\n%@   %@\n%@\n%@",
                [repo uris],[repo suites],[repo components],[repo filePath],
                [[repo signedBy] length] ? [repo signedBy] : @"No explicit signing key shown")];
            if ([repo isManagedByStore]) {
                NSButton *b = [page action:@"Review Removal…" selector:@selector(removeSource:) key:F(@"remove.%@",rid)];
                [b setTag:[repositories indexOfObjectIdenticalTo:repo]]; [b setEnabled:enabled];
            }
        }
    } else {
        [page line:@"title" text:@"Inspect a Debian package"];
        [page line:@"meta" text:inspecting ? @"Reading package metadata and simulating dependencies…" :
            @"Drop one .deb here or choose a file. Inspection makes no changes."];
        [[page action:@"Open Package…" selector:@selector(openLocal:) key:@"local"] setEnabled:!job];
        if (failed) [page line:@"error" text:outcome];
    }
    [page end];
}
- (void)launch:(id)sender {
    if (![self canNavigate]) return;
    NSArray *args = launchArguments(detailPackage);
    if (![args count]) return;
    @try {
        [NSTask launchedTaskWithLaunchPath:[args firstObject] arguments:
            [args subarrayWithRange:NSMakeRange(1,[args count]-1)]];
    } @catch (NSException *error) {
        replace(&outcome,@"Could not open the application. Check the installed files.");
        replace(&diagnostic,[error reason]); failed = YES;
        [self updateStatus];
    }
}
- (void)publishResults:(NSString *)selected {
    BOOL searching = [searchQuery length]>0;
    NSInteger mode = [filter indexOfSelectedItem];
    NSArray *source = !searching && activeCategory==StoreCategoryDiscover ? featuredPackages : allPackages;
    NSMutableArray *exact = [NSMutableArray array], *prefix = [NSMutableArray array], *rest = [NSMutableArray array];
    for (StorePackage *pkg in source) {
        if (!searching) {
            if (activeCategory==StoreCategoryInstalled && ![pkg isInstalled]) continue;
            if (activeCategory==StoreCategoryUpdates && ![pkg isUpgradable]) continue;
            if (activeCategory>StoreCategoryDiscover && activeCategory<StoreCategoryInstalled &&
                [pkg category]!=activeCategory) continue;
            if (activeCategory>=StoreCategoryRepositories) break;
        }
        if ((mode==1 && ![pkg isInstalled]) || (mode==2 && [pkg isInstalled])) continue;
        if (!searching) { [rest addObject:pkg]; continue; }
        NSString *name = [pkg name], *display = [[pkg displayName] lowercaseString];
        if ([name isEqual:searchQuery] || [display isEqual:searchQuery]) [exact addObject:pkg];
        else if ([name hasPrefix:searchQuery] || [display hasPrefix:searchQuery]) [prefix addObject:pkg];
        else if ([name rangeOfString:searchQuery].location!=NSNotFound ||
            [[pkg summary] rangeOfString:searchQuery options:NSCaseInsensitiveSearch].location!=NSNotFound ||
            [[pkg section] rangeOfString:searchQuery options:NSCaseInsensitiveSearch].location!=NSNotFound) [rest addObject:pkg];
    }
    [exact addObjectsFromArray:prefix]; [exact addObjectsFromArray:rest];
    [results display:exact selected:selected];
    NSMutableArray *titles = [NSMutableArray array];
    for (NSUInteger i=0; i<categoryCount; i++) [titles addObject:[StoreValidators titleForCategory:categories[i]]];
    [navigation display:titles selected:searching ? nil : [StoreValidators titleForCategory:activeCategory]];
    [self layoutMainWindow];
}
- (void)leaveDetail {
    screenshotGeneration++;
    replace(&detailPackage,nil); replace(&detailScreenshots,nil); replace(&screenshotStatus,nil);
    replace(&localPreview,nil); replace(&launchCommand,nil); [lightboxWindow close];
}
- (void)selectCategory:(StoreCategory)cat {
    if (![self canNavigate]) return;
    [self reopen:nil]; [window makeFirstResponder:nil];
    [searchTimer invalidate]; searchTimer = nil;
    [self leaveDetail];
    showNavigation = editingRepo = NO;
    activeCategory = cat;
    replace(&searchQuery,@""); [searchField setStringValue:@""];
    [filter selectItemAtIndex:0];
    [self publishResults:nil];
    [results scrollPoint:NSZeroPoint]; [page scrollPoint:NSZeroPoint];
    [window makeFirstResponder:[self showPage] ? (NSView *)page : results];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: view=%@ count=%lu",
        [StoreValidators titleForCategory:cat],(unsigned long)results->grid.count);
}
- (void)openPackageDetail:(StorePackage *)pkg {
    if (!pkg || ![self canNavigate] || [packagesByName objectForKey:[pkg name]]!=pkg) return;
    [self leaveDetail]; replace(&detailPackage,pkg);
    replace(&launchCommand, launchArguments(pkg));
    [self layoutMainWindow]; [page scrollPoint:NSZeroPoint]; [window makeFirstResponder:page];
    if (![pkg detailsLoaded]) [backend loadDetailsForPackageAsync:[pkg name] generation:screenshotGeneration];
    [backend fetchScreenshotsForPackageAsync:[pkg name] generation:screenshotGeneration];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: detail=%@ version=%@",[pkg name],[pkg version]);
}
- (void)navigateBack:(id)sender {
    if (![self canNavigate]) return;
    if (detailPackage || editingRepo) {
        BOOL local = [[detailPackage localDebPath] length]>0;
        [window makeFirstResponder:nil]; [self leaveDetail]; editingRepo = NO;
        if (local) { [self selectCategory:StoreCategoryLocalDeb]; return; }
        [self layoutMainWindow];
        [window makeFirstResponder:[self showPage] ? (NSView *)page : results];
    } else if ([searchQuery length] || [[searchField stringValue] length]) [self clearSearch:nil];
    else {
        showNavigation = !showNavigation;
        [self layoutMainWindow];
        [window makeFirstResponder:showNavigation ? (NSView *)navigation : [self showPage] ? (NSView *)page : results];
    }
}
- (void)focusSearch:(id)sender {
    if (![self canNavigate]) return;
    [window makeFirstResponder:nil];
    [self reopen:nil]; showNavigation = editingRepo = NO;
    if (detailPackage) [self leaveDetail];
    if (activeCategory>=StoreCategoryRepositories && ![searchQuery length]) [self selectCategory:StoreCategoryDiscover];
    [self layoutMainWindow];
    [searchField selectText:nil];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object]!=searchField) return;
    [searchTimer invalidate];
    searchTimer = [NSTimer scheduledTimerWithTimeInterval:LMTimeActivityDelay/1000.0
        target:self selector:@selector(searchTimer:) userInfo:nil repeats:NO];
}
- (void)searchTimer:(NSTimer *)timer { searchTimer = nil; [self applySearchNow]; }
- (void)searchSubmitted:(id)sender {
    [self applySearchNow];
    if ([searchQuery length] && results->grid.count) [results activateRow:0];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (control!=searchField || [editor hasMarkedText]) return NO;
    if (sel_isEqual(command,@selector(cancelOperation:))) { [self clearSearch:nil]; return YES; }
    if (sel_isEqual(command,@selector(moveDown:))) {
        [self applySearchNow]; [results lumenAccessibilityFocusAtIndex:0]; [results selectRow:0]; return YES;
    }
    return NO;
}
- (void)clearSearch:(id)sender {
    if (![self canNavigate]) return;
    [window makeFirstResponder:nil];
    [searchField setStringValue:@""]; [self applySearchNow];
    [window makeFirstResponder:[self showPage] ? (NSView *)page : results];
}
- (void)applySearchNow {
    [searchTimer invalidate]; searchTimer = nil;
    if (![self canNavigate]) return;
    NSString *q = [[[searchField stringValue] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if ([q isEqual:searchQuery]) return;
    if (![searchQuery length]) {
        savedPosition = [results visibleRect].origin;
        replace(&savedSelection,[results selected]); savedFilter = [filter indexOfSelectedItem];
        [filter selectItemAtIndex:0];
    }
    if (![q length]) [filter selectItemAtIndex:savedFilter];
    [self leaveDetail];
    replace(&searchQuery,q);
    [self publishResults:[q length] ? nil : savedSelection];
    [results scrollPoint:[q length] ? NSZeroPoint : savedPosition];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: search=<%@>",q);
}
- (void)filterChanged:(id)sender { [self publishResults:[results selected]]; [results scrollPoint:NSZeroPoint]; }
- (void)refreshCatalog:(id)sender {
    if (loading || ![self canNavigate]) return;
    if (sender && needsReload) {
        recovering = YES;
        if ([[detailPackage localDebPath] length]) [self selectCategory:StoreCategoryLocalDeb];
    }
    loading = YES; [self layoutMainWindow];
    [backend loadCatalogAsync];
}
- (void)backend:(StoreAPTBackend *)b didLoadCatalog:(NSDictionary *)catalog {
    if (!loading) return;
    loading = NO; catalogLoaded = YES;
    replace(&catalogError,nil);
    replace(&allPackages,[catalog objectForKey:@"packages"]);
    replace(&packagesByName,[catalog objectForKey:@"byName"]);
    replace(&repositories,[catalog objectForKey:@"repositories"]);
    navigation->installed = installedCount = [[catalog objectForKey:@"installedCount"] unsignedIntegerValue];
    navigation->updates = upgradableCount = [[catalog objectForKey:@"upgradableCount"] unsignedIntegerValue];
    NSMutableArray *featured = [NSMutableArray array];
    for (NSString *key in [StoreValidators featuredPackageNames]) {
        StorePackage *pkg = [packagesByName objectForKey:key];
        if (pkg) [featured addObject:pkg];
    }
    if (![featured count]) [featured addObjectsFromArray:[allPackages subarrayWithRange:NSMakeRange(0,MIN(8,[allPackages count]))]];
    replace(&featuredPackages,featured);
    if (recovering) {
        recovering = NO;
        if ([self saveIssue:nil]) {
            needsReload = failed = NO;
            replace(&outcome,@"Catalog reloaded. Check installed versions before requesting another review.");
        } else [self recordFailure:@"Could not update recovery state. Check free space and reload." details:nil];
    }
    if (detailPackage && ![[detailPackage localDebPath] length]) {
        StorePackage *updated = [packagesByName objectForKey:[detailPackage name]];
        [self leaveDetail];
        if (updated) [self openPackageDetail:updated];
    }
    [self publishResults:[results selected]];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: catalog-loaded total=%lu installed=%lu upgradable=%lu",
        (unsigned long)[allPackages count], (unsigned long)installedCount, (unsigned long)upgradableCount);
    if ([startupPackage length]) {
        StorePackage *pkg = [packagesByName objectForKey:startupPackage];
        replace(&startupPackage,nil);
        if (!detailPackage && ![searchQuery length]) [self openPackageDetail:pkg];
    }
}
- (void)backend:(StoreAPTBackend *)b didFailCatalog:(NSString *)reason {
    loading = recovering = NO;
    replace(&catalogError,F(@"%@ Check APT and reload.",reason));
    [self layoutMainWindow];
}
- (void)backend:(StoreAPTBackend *)b didLoadDetails:(NSDictionary *)details forPackage:(NSString *)pkgName generation:(NSInteger)gen {
    if (gen!=screenshotGeneration) return;
    StorePackage *pkg = [packagesByName objectForKey:pkgName];
    if (!pkg) return;
    if ([details objectForKey:@"fullDescription"]) [pkg setFullDescription:[details objectForKey:@"fullDescription"]];
    if ([details objectForKey:@"depends"]) [pkg setDepends:[details objectForKey:@"depends"]];
    if ([details objectForKey:@"homepage"]) [pkg setHomepage:[details objectForKey:@"homepage"]];
    if ([details objectForKey:@"maintainer"]) [pkg setMaintainer:[details objectForKey:@"maintainer"]];
    if ([details objectForKey:@"version"]) [pkg setVersion:[details objectForKey:@"version"]];
    if ([details objectForKey:@"installedSizeKB"]) [pkg setInstalledSizeKB:[[details objectForKey:@"installedSizeKB"] longLongValue]];
    [pkg setDetailsLoaded:YES];

    if (detailPackage && [[detailPackage name] isEqual:pkgName]) {
        [self layoutMainWindow];
    }
}

- (void)backend:(StoreAPTBackend *)b didLoadScreenshots:(NSArray *)screenshots
     forPackage:(NSString *)pkgName generation:(NSInteger)gen status:(NSString *)message {
    if (gen != screenshotGeneration || !detailPackage || ![[detailPackage name] isEqual:pkgName]) return;
    [detailScreenshots release];
    detailScreenshots = [screenshots retain];
    [screenshotStatus release];
    screenshotStatus = [message copy];
    [self layoutMainWindow];

    if (getenv("LUMEN_STORE_TEST")) {
        NSLog(@"Store: screenshots pkg=%@ count=%lu status=<%@>",
              pkgName, (unsigned long)[detailScreenshots count], screenshotStatus ?: @"");
    }
}

- (void)backend:(StoreAPTBackend *)b didLoadFullImage:(NSImage *)image forScreenshot:(StoreScreenshot *)shot {
    if (!image || !lightboxWindow || ![lightboxWindow isVisible]) return;
    if (lightboxIndex >= 0 && lightboxIndex < (NSInteger)[detailScreenshots count] &&
        [detailScreenshots objectAtIndex:(NSUInteger)lightboxIndex] == shot) {
        [lightboxImageView setImage:image];
    }
}

- (void)showImage:(NSButton *)sender { [self openScreenshotAtIndex:[sender tag]]; }
- (void)openScreenshotAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)[detailScreenshots count]) return;
    lightboxIndex = index;
    StoreScreenshot *shot = [detailScreenshots objectAtIndex:(NSUInteger)index];

    if (!lightboxWindow) {
        NSRect wr = NSMakeRect(0, 0, 840, 580);
        lightboxWindow = [[LMDocumentWindow alloc] initWithContentRect:wr
            styleMask:NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask
              backing:NSBackingStoreBuffered defer:NO];
        [lightboxWindow setReleasedWhenClosed:NO];
        NSView *cv = [[[NSView alloc] initWithFrame:wr] autorelease];
        [lightboxWindow setContentView:cv];

        lightboxImageView = [[[NSImageView alloc] initWithFrame:NSMakeRect(20, 62, 800, 498)] autorelease];
        [lightboxImageView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [lightboxImageView setImageScaling:NSImageScaleProportionallyUpOrDown];
        [lightboxImageView setImageFrameStyle:NSImageFrameGroove];
        [cv addSubview:lightboxImageView];

        lightboxCaption = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 20, 490, 26)] autorelease];
        [lightboxCaption setBezeled:NO]; [lightboxCaption setDrawsBackground:NO]; [lightboxCaption setEditable:NO]; [lightboxCaption setSelectable:NO];
        [lightboxCaption setFont:LMFont(13, YES)]; [lightboxCaption setTextColor:LMColorInk()];
        [cv addSubview:lightboxCaption];
        [lightboxWindow setContentMinSize:NSMakeSize(840,420)];
        [button(cv,@"Previous",self,@selector(lightboxPrev:)) setFrame:NSMakeRect(536,16,88,32)];
        [button(cv,@"Next",self,@selector(lightboxNext:)) setFrame:NSMakeRect(632,16,88,32)];
        [button(cv,@"Close",self,@selector(lightboxClose:)) setFrame:NSMakeRect(728,16,92,32)];

    }

    [lightboxWindow setTitle:[NSString stringWithFormat:@"%@ — Screenshot (%ld/%lu)",
        [detailPackage displayName], (long)(index + 1), (unsigned long)[detailScreenshots count]]];
    [lightboxImageView setImage:[shot fullImage] ?: [shot smallImage]];
    [lightboxCaption setStringValue:[NSString stringWithFormat:@"%@  ·  Debian v%@  ·  screenshots.debian.net",
        [detailPackage name], [shot version]]];
    [lightboxWindow center];
    [lightboxWindow makeKeyAndOrderFront:nil];

    if (![shot fullImage]) {
        [backend fetchFullScreenshotAsync:shot packageName:[detailPackage name]];
    }
}

- (void)lightboxPrev:(id)sender {
    if (![detailScreenshots count]) return;
    NSInteger next = (lightboxIndex - 1 + (NSInteger)[detailScreenshots count]) % (NSInteger)[detailScreenshots count];
    [self openScreenshotAtIndex:next];
}

- (void)lightboxNext:(id)sender {
    if (![detailScreenshots count]) return;
    NSInteger next = (lightboxIndex + 1) % (NSInteger)[detailScreenshots count];
    [self openScreenshotAtIndex:next];
}

- (void)lightboxClose:(id)sender {
    [lightboxWindow close];
}

// --- StoreAPTBackendDelegate ---

// One foreground plan or submitted transaction. A read can be canceled up to
// the main-thread handoff. Never kill dpkg or assume an interrupted apply failed.
- (void)revealProgress:(LMActivity *)activity {
    if (activity!=job) return;
    showProgress = YES; [self updateStatus];
}
- (void)beginJob:(NSString *)label canStop:(BOOL)safe {
    NSAssert(!job,@"Concurrent Store transaction");
    job = [LMActivity begin:label owner:self show:@selector(reopen:) stop:safe ? @selector(cancelJob:) : NULL];
    [self performSelector:@selector(revealProgress:) withObject:job afterDelay:LMTimeActivityDelay/1000.0];
    [self layoutMainWindow];
    LMAnnounce(status,label);
}
- (void)finishJob {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealProgress:) object:job];
    LMActivity *done = job; job = nil;
    showProgress = canceling = applying = inspecting = NO;
    [done finish];
    [self layoutMainWindow];
    if (quitPending) { quitPending = NO; [NSApp performSelector:@selector(terminate:) withObject:self afterDelay:0]; }
}
- (void)cancelJob:(LMActivity *)sender {
    if (sender!=job || applying || canceling) return;
    canceling = YES; [self layoutMainWindow];
}
- (void)stop:(id)sender { [job stop:sender]; }
- (BOOL)discardCanceled {
    if (!canceling) return NO;
    replace(&pending,nil);
    if (!failed) replace(&outcome,@"Canceled. No changes were sent.");
    [self finishJob];
    return YES;
}
- (void)recordFailure:(NSString *)message details:(NSString *)details {
    failed = YES;
    replace(&outcome,message); replace(&diagnostic,details);
    [self layoutMainWindow]; LMAnnounce(status,message);
}
- (void)updateStatus {
    NSString *summary = job ? (canceling ? @"Canceling…" : [job label]) :
        loading ? @"Reading local APT indexes…" : catalogError ?: outcome ?:
        (getenv("LUMEN_STORE_PREVIEW") ? @"Preview only · No system changes" :
         geteuid()==0 ? @"Running as root · Changes apply here" : @"System packages · Administrator approval required");
    [status setTextColor:!job && (failed || catalogError) ? LMRawColor(LMPaletteCurrent().critical) : LMColorMuted()];
    [status setToolTip:summary];
    [status setStringValue:LMFit(summary, MAX(1,NSWidth([status frame])-LMSpace2),
        [NSDictionary dictionaryWithObject:[status font] forKey:NSFontAttributeName])];
    [cancel setHidden:![job canStop]];
    for (LMProgress *indicator in [NSArray arrayWithObjects:progress,activityProgress,nil]) {
        [indicator setCompleted:0 total:0 label:summary];
        [indicator setWorking:!canceling && !applying];
        [indicator setActive:showProgress && [[indicator window] isVisible]];
    }
    if (![activityWindow isVisible]) return;
    [activityPage begin:self scale:scale];
    [activityPage line:@"title" text:job ? @"In progress" : failed || catalogError ? @"Needs attention" : @"Store activity"];
    [activityPage line:@"meta" text:summary];
    if (job) {
        [activityPage line:@"pending" text:applying ?
            @"1 pending · Waiting for authorization or APT. Cancel in the authorization prompt if available. Once APT starts, let it finish." :
            canceling ? @"1 pending · Waiting for the check to finish." : @"1 pending · Read-only check"];
        if ([job canStop]) [activityPage action:@"Cancel" selector:@selector(stop:) key:@"stop"];
    } else {
        if (catalogError && outcome) [activityPage line:@"issue" text:outcome];
        if (failed || catalogError) {
            [activityPage line:@"help" text:needsReload ?
                @"Verify Installed and Repositories. If APT was interrupted, ask your administrator to check package state. Reload before a new review." :
                @"Check the details below. Correct the source or package and request a new review."];
            [[activityPage action:@"Reload Catalog" selector:@selector(recover:) key:@"recover"] setEnabled:!loading];
        }
        if ([diagnostic length]) { [activityPage section:@"Details"]; [activityPage line:@"log" text:diagnostic]; }
    }
    [activityPage action:@"Show Store" selector:@selector(reopen:) key:@"return"];
    [activityPage end];
}
- (void)showActivity:(id)sender {
    if (!activityWindow) {
        NSRect frame = NSMakeRect(0,0,LMLayoutSettingsWidth,LMSizeSheet);
        activityWindow = [[LMDocumentWindow alloc] initWithContentRect:frame styleMask:NSTitledWindowMask |
            NSClosableWindowMask | NSResizableWindowMask | NSMiniaturizableWindowMask backing:NSBackingStoreBuffered defer:NO];
        [activityWindow setTitle:@"Store Activity"]; [activityWindow setReleasedWhenClosed:NO];
        [activityWindow setContentMinSize:NSMakeSize(LMLayoutCompactMin,LMLayoutNavigationMin)];
        NSView *root = [activityWindow contentView];
        activityPage = [[[StorePage alloc] initWithFrame:frame] autorelease];
        activityScroll = pane(root,activityPage);
        frame.size.height -= LMSizeProgressHeight;
        [activityScroll setFrame:frame];
        [activityScroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        activityProgress = [[[LMProgress alloc] initWithFrame:NSMakeRect(LMSpace6,NSHeight(frame),
            NSWidth(frame)-2*LMSpace6,LMSizeProgressHeight)] autorelease];
        [activityProgress setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
        [root addSubview:activityProgress]; [activityWindow setDelegate:self];
        [activityWindow center];
    }
    [activityWindow makeKeyAndOrderFront:nil];
    [self appearanceChanged:nil];
    [activityPage scrollPoint:NSZeroPoint];
}
- (BOOL)windowShouldClose:(NSWindow *)owner {
    LMReview *review = [LMReview activeIn:owner];
    if (review) { [review cancel:self]; return NO; }
    if (job && owner==window) {
        if (!applying) [self stop:nil];
        [self showActivity:nil];
    } else if (job && owner==activityWindow && ![window isVisible]) [self reopen:nil];
    return YES;
}
- (NSApplicationTerminateReply)requestQuit {
    if ([LMReview activeIn:window]) { [[LMReview activeIn:window] cancel:self]; return NSTerminateCancel; }
    if (!job) return NSTerminateNow;
    if (applying) [self showActivity:nil];
    else { quitPending = YES; [self stop:nil]; }
    return NSTerminateCancel;
}
- (void)recover:(id)sender {
    if (loading || ![self canNavigate]) return;
    [self reopen:nil];
    if ([[detailPackage localDebPath] length]) [self selectCategory:StoreCategoryLocalDeb];
    recovering = YES;
    [self refreshCatalog:nil];
}
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    if (![self canNavigate] || ![filename hasSuffix:@".deb"]) return NO;
    [self inspectLocalDebPath:filename]; return YES;
}
- (void)openLocal:(id)sender {
    if (![self canNavigate]) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setAllowsMultipleSelection:NO]; [panel setCanChooseDirectories:NO];
    [panel setTitle:@"Inspect a Debian package"];
    if ([panel runModal]==NSOKButton) [self inspectLocalDebPath:[[panel filenames] firstObject]];
}
- (void)inspectLocalDebPath:(NSString *)path {
    if (![self canNavigate]) return;
    [self selectCategory:StoreCategoryLocalDeb];
    inspecting = YES;
    [self beginJob:@"Inspecting local package…" canStop:YES];
    [backend inspectLocalDebAsync:path];
}
- (void)backend:(StoreAPTBackend *)b didInspectLocalDeb:(StorePackage *)pkg
        preview:(StoreTransactionPreview *)preview error:(NSString *)error {
    if (!inspecting || [self discardCanceled]) return;
    [self finishJob];
    if (pkg) {
        replace(&detailPackage,pkg); replace(&localPreview,preview);
        [self layoutMainWindow]; [page scrollPoint:NSZeroPoint];
    } else [self recordFailure:error ?: @"Cannot read the package. Choose another file." details:nil];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: local-deb pkg=%@ ok=%d",[pkg name],[preview isOk]);
}
- (void)addSource:(id)sender {
    if (![self canNavigate]) return;
    [window makeFirstResponder:nil];
    editingRepo = YES; [self layoutMainWindow];
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: repository form");
    [window makeFirstResponder:[form fieldForKey:@"id"]];
}
- (void)chooseKey:(id)sender {
    if (![self canNavigate]) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setAllowsMultipleSelection:NO]; [panel setCanChooseDirectories:NO];
    if ([panel runModal]==NSOKButton) [[form fieldForKey:@"key"] setStringValue:[[panel filenames] firstObject]];
}
- (BOOL)canPlan { return [self canNavigate] && !loading && !catalogError && !needsReload && catalogLoaded; }
- (void)submitForm:(LMForm *)sender {
    if (![self canPlan] || !editingRepo) { [form showResult:@"Check Activity before submitting."]; return; }
    [self beginJob:@"Checking the signing key…" canStop:YES];
    [backend previewAddRepoAsync:[form stringForKey:@"id"] uri:[form stringForKey:@"uri"]
        suite:[form stringForKey:@"suite"] components:[form stringForKey:@"components"]
        keyringPath:[form stringForKey:@"key"]];
}
- (void)removeSource:(NSButton *)sender {
    if (![self canPlan] || [sender tag]<0 || [sender tag]>=(NSInteger)[repositories count]) return;
    StoreRepository *r = [repositories objectAtIndex:[sender tag]];
    if (![r isManagedByStore]) return;
    [self beginJob:@"Checking repository…" canStop:YES];
    [backend previewRemoveRepoAsync:[r repoId]];
}
- (void)change:(id)sender {
    if (![self canPlan] || !detailPackage) return;
    if (localPreview) { [self showReview:localPreview]; return; }
    [self beginJob:F(@"Checking dependencies for %@…",[detailPackage name]) canStop:YES];
    [backend previewPackageActionAsync:[detailPackage isInstalled] ? @"upgrade-pkg" : @"install-pkg"
        packageName:[detailPackage name]];
}
- (void)remove:(id)sender {
    if (![self canPlan] || ![detailPackage isInstalled]) return;
    [self beginJob:F(@"Checking removal of %@…",[detailPackage name]) canStop:YES];
    [backend previewPackageActionAsync:@"remove-pkg" packageName:[detailPackage name]];
}
- (void)backend:(StoreAPTBackend *)b didPreparePreview:(StoreTransactionPreview *)preview {
    if (!job || applying || pending || [self discardCanceled]) return;
    [self finishJob];
    if (![preview isOk]) {
        if (editingRepo) [form showResult:[preview errorMessage]];
        [self recordFailure:[preview errorMessage] details:[preview rawOutput]];
        [self showActivity:nil]; return;
    }
    [self showReview:preview];
}
- (void)showReview:(StoreTransactionPreview *)preview {
    if (![self canPlan] || ![preview isOk]) return;
    if ([[preview action] isEqual:@"add-repo"]) {
        NSString *csv = nil;
        [StoreValidators isValidComponents:[form stringForKey:@"components"] normalizedCSV:&csv];
        if (![[preview repoId] isEqual:[form stringForKey:@"id"]] ||
            ![[preview repoURI] isEqual:[form stringForKey:@"uri"]] ||
            ![[preview repoSuite] isEqual:[form stringForKey:@"suite"]] ||
            ![[preview repoComponents] isEqual:csv] ||
            ![[preview repoKeyringPath] isEqual:[form stringForKey:@"key"]]) {
            [form showResult:@"The source changed. Review the new values."]; return;
        }
    }
    BOOL simulation = getenv("LUMEN_STORE_PREVIEW")!=NULL;
    NSString *scope = simulation ? @"Preview only. Nothing will be changed." :
        geteuid()==0 ? @"Running as root. This changes the entire current system." :
        @"For all users on this computer. Administrator authorization is required.";
    NSString *action = [preview action];
    NSString *verb = @"Install";
    NSMutableString *body = [NSMutableString stringWithString:scope];
    if ([action isEqual:@"add-repo"]) {
        verb = @"Add Source";
        [body appendFormat:@"\n\nTrust this key for packages from %@ and refresh all APT sources. These packages can replace system software. Verify the fingerprint independently.\n\n%@",
            [preview repoURI],[preview rawOutput]];
    } else if ([action isEqual:@"remove-repo"]) {
        verb = @"Remove Source";
        [body appendFormat:@"\n\nDelete this source and its key, then refresh APT. Installed software stays but may stop receiving updates.\n\n%@\n%@",[preview repoURI],[preview rawOutput]];
    } else {
        if ([action isEqual:@"remove-pkg"]) verb = @"Remove";
        if ([action isEqual:@"upgrade-pkg"]) verb = @"Update";
        [body appendFormat:@"\n\nRemove %lu   ·   Install %lu   ·   Update %lu",
            (unsigned long)[[preview toRemove] count],(unsigned long)[[preview toInstall] count],
            (unsigned long)[[preview toUpgrade] count]];
        // Put the requested package first even in very large plans. APT
        // also emits Conf for ordinary installs. Call those out once.
        NSString *prefix = F(@"%@ ",[preview targetName]);
        NSArray *groups = [NSArray arrayWithObjects:[preview toRemove],[preview toInstall],[preview toUpgrade],nil];
        NSArray *titles = [NSArray arrayWithObjects:@"Remove",@"Install",@"Update",nil];
        NSMutableSet *configured = [NSMutableSet set];
        NSMutableString *dependencies = [NSMutableString string];
        for (NSUInteger i=0; i<[groups count]; i++) {
            NSMutableArray *others = [NSMutableArray array];
            for (NSString *entry in [groups objectAtIndex:i]) {
                if (i) [configured addObject:[[entry componentsSeparatedByString:@" "] firstObject]];
                if ([entry hasPrefix:prefix]) [body appendFormat:@"\n\n%@ %@",[titles objectAtIndex:i],entry];
                else [others addObject:entry];
            }
            if ([others count]) [dependencies appendFormat:@"\n\nAlso %@\n%@",
                [[titles objectAtIndex:i] lowercaseString],[others componentsJoinedByString:@"\n"]];
        }
        [body appendString:@"\n\nPackage scripts can run as administrator and restart services."];
        if ([[preview targetPath] length])
            [body appendFormat:@"\n\nUnverified local file\n%@\nSHA-256  %@",[preview targetPath],[preview digest]];
        else [body appendString:@"\n\nAPT uses the configured repositories and their trust settings."];
        [body appendString:dependencies];
        NSMutableArray *configure = [NSMutableArray array];
        for (NSString *line in [[preview plan] componentsSeparatedByString:@"\n"]) {
            if (![line hasPrefix:@"Conf "]) continue;
            NSString *entry = [line substringFromIndex:5];
            if (![configured containsObject:[[entry componentsSeparatedByString:@" "] firstObject]])
                [configure addObject:entry];
        }
        if ([configured count]) [body appendString:@"\n\nAPT also configures the installed and updated packages."];
        if ([configure count]) [body appendFormat:@"\n\nAlso configure\n%@",[configure componentsJoinedByString:@"\n"]];
        for (NSString *info in [NSArray arrayWithObjects:[preview downloadSummary],[preview diskSummary],nil])
            if ([info length]) [body appendFormat:@"\n%@",info];
    }
    replace(&pending,preview);
    LMReview *sheet = [LMReview presentIn:window header:LMHeaderClass() ? LMSizeHeader : 0
        title:[preview title] explanation:body confirm:simulation ? @"Done" : verb target:self action:@selector(reviewed:)];
    [sheet setTextScale:scale touch:NO rightToLeft:NO];
    if (!sheet) replace(&pending,nil);
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: preview-ready action=%@ target=%@",action,[preview targetName]);
}
- (void)reviewed:(LMReview *)review {
    if (![review confirmed] || !pending || getenv("LUMEN_STORE_PREVIEW") || ![self canPlan]) {
        replace(&pending,nil); [self layoutMainWindow]; return;
    }
    [self beginJob:@"Rechecking the reviewed changes…" canStop:YES];
    [backend checkTransactionAsync:pending];
}
- (BOOL)saveIssue:(NSString *)issue {
    return [checkpoint flush:issue ? [NSDictionary dictionaryWithObject:issue forKey:@"issue"] :
        [NSDictionary dictionary]];
}
- (void)backend:(StoreAPTBackend *)b checked:(StoreTransactionPreview *)preview current:(BOOL)current {
    if (pending!=preview || !job || applying || [self discardCanceled]) return;
    [self finishJob];
    NSString *uncertain = F(@"%@ · Outcome unknown. Verify the system before starting a new review.",[preview title]);
    if (!current || ![self saveIssue:uncertain]) {
        replace(&pending,nil);
        needsReload = YES;
        [self recordFailure:current ? @"Could not save recovery state. Check free space and reload. Nothing was sent." :
            @"The plan or file changed. Reload and review again. Nothing was sent." details:nil];
        [self showActivity:nil]; return;
    }
    applying = YES;
    [self beginJob:F(@"%@ · Authorization or APT pending",[preview title]) canStop:NO];
    [backend executeTransactionAsync:preview];
}
- (void)backend:(StoreAPTBackend *)b didFinishTransaction:(StoreTransactionPreview *)preview
         status:(int)code output:(NSString *)output {
    if (!applying || preview!=pending) return;
    if (getenv("LUMEN_STORE_TEST")) NSLog(@"Store: transaction-done action=%@ status=%d",[preview action],code);
    NSString *message = nil;
    if (!code) message = F(@"%@ · Completed",[preview title]);
    else if (code==STORE_STALE) message = @"The reviewed plan changed. Reload and review again.";
    else if (code==126 && geteuid()!=0) message = @"Authorization canceled or unavailable. Check the log, then reload.";
    else if ([output length] && [output rangeOfString:@"Removed repository lumen-store-"].location!=NSNotFound)
        message = @"Repository removed. The APT refresh failed. Check the log and refresh APT.";
    else message = F(@"%@ · Outcome uncertain. Check the log and installed state before continuing.",[preview title]);
    failed = needsReload = code!=0;
    if (![self saveIssue:failed ? message : nil]) {
        message = F(@"%@ Recovery status could not be saved.",message); failed = YES;
    }
    replace(&outcome,message); replace(&diagnostic,output); replace(&pending,nil);
    [self finishJob]; LMAnnounce(status,message);
    if (failed) [self showActivity:nil];
    else {
        if ([[detailPackage localDebPath] length]) [self selectCategory:StoreCategoryInstalled];
        if (editingRepo) [self selectCategory:StoreCategoryRepositories];
        [self refreshCatalog:nil];
    }
}
@end
