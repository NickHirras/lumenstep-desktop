// SPDX-License-Identifier: GPL-2.0-or-later
// Alternate window presentation for Debian AddressManager 0.5.
#import <AppKit/AppKit.h>
#import <Addresses/Addresses.h>
#import "../kit/LumenKit.h"
#import "../kit/GoogleView.h"

enum { SidebarWidth = 201, ListWidth = 284, ToolbarHeight = 64 };
static const int ink = 0x20242c, muted = 0x676f7e, blue = 0x1569df, hair = 0xe3e7ee;
static const int amber = 0xd98a0b, amberFill = 0xfff6dc, amberBorder = 0xebd398;
static const int danger = 0xc23b45;
static NSString *const FavoriteProperty = @"LumenFavorite";

@interface NSObject (AddressManagerController)
- (void)selectGroup:(ADGroup *)group;
- (void)selectPerson:(ADPerson *)person;
- (void)doExportPerson:(id)sender;
@end

static NSString *property(ADRecord *record, NSString *key) {
    id value = [record valueForProperty:key];
    return [value isKindOfClass:[NSString class]] ? value : @"";
}
static BOOL isFavorite(ADPerson *person) {
    return person && [property(person, FavoriteProperty) isEqualToString:@"YES"];
}
static NSString *personName(ADPerson *person) {
    NSString *name = [[NSString stringWithFormat:@"%@ %@", property(person, ADFirstNameProperty),
                        property(person, ADLastNameProperty)]
                      stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (![name length]) name = property(person, ADOrganizationProperty);
    return [name length] ? name : @"Unnamed contact";
}
static NSInteger compareContacts(id a, id b, void *context) {
    return [personName(a) localizedCaseInsensitiveCompare:personName(b)];
}
static NSInteger compareLists(id a, id b, void *context) {
    return [property(a, ADGroupNameProperty) localizedCaseInsensitiveCompare:property(b, ADGroupNameProperty)];
}
static NSArray *multiEntries(ADPerson *person, NSString *key) {
    ADMultiValue *values = [person valueForProperty:key];
    NSMutableArray *entries = [NSMutableArray array];
    for (NSUInteger i = 0; i < [values count]; i++) {
        id value = [values valueAtIndex:i];
        if (value) [entries addObject:value];
    }
    return entries;
}
static NSString *primaryText(ADPerson *person, NSString *key) {
    return [multiEntries(person, key) firstObject] ?: @"";
}
static void setPrimaryText(ADPerson *person, NSString *key, NSString *label, NSString *text) {
    ADMultiValue *prior = [person valueForProperty:key];
    ADMutableMultiValue *values = prior ? [[prior mutableCopy] autorelease] :
        [[[ADMutableMultiValue alloc] initWithType:ADMultiStringProperty] autorelease];
    if ([text length]) {
        if ([values count]) [values replaceValueAtIndex:0 withValue:text];
        else [values addValue:text withLabel:label];
    } else if ([values count]) {
        [values removeValueAndLabelAtIndex:0];
    }
    if ([values count]) [person setValue:values forProperty:key];
    else [person removeValueForProperty:key];
}

static NSImage *personPhoto(ADPerson *person) {
    if (!person) return nil;
    static NSMutableDictionary *cache = nil;
    if (!cache) cache = [[NSMutableDictionary alloc] init];
    NSData *data = [person imageData];
    NSString *file = (!data || ![data length]) ? [person imageDataFile] : nil;
    if ((!data || ![data length]) && ![file length]) return nil;
    NSString *uid = [person uniqueId] ?: [NSString stringWithFormat:@"%p", person];
    id mod = [person valueForProperty:ADModificationDateProperty];
    NSString *cacheKey = [NSString stringWithFormat:@"%@-%@-%lu", uid, mod ?: @"", (unsigned long)[data length]];
    id cached = [cache objectForKey:cacheKey];
    if (cached) return [cached isKindOfClass:[NSImage class]] ? cached : nil;
    if ([cache count] > 96) [cache removeAllObjects];
    NSImage *img = nil;
    if ([data length]) img = [[[NSImage alloc] initWithData:data] autorelease];
    if ((!img || [img size].width <= 0) && [file length])
        img = [[[NSImage alloc] initWithContentsOfFile:file] autorelease];
    if (img && [img size].width > 0 && [img size].height > 0) {
        [cache setObject:img forKey:cacheKey];
        return img;
    }
    [cache setObject:[NSNull null] forKey:cacheKey];
    return nil;
}

typedef NS_ENUM(NSInteger, Glyph) {
    Book, Group, Heart, PersonIcon, SearchIcon, Plus, Pencil, CopyIcon,
    ExportIcon, ImportIcon, CloseIcon, StarIcon, StarFilledIcon, CameraIcon, TrashIcon, CheckIcon
};

static void drawStarPath(CGFloat cx, CGFloat cy, CGFloat outerR, CGFloat innerR, int color, BOOL filled) {
    NSBezierPath *star = [NSBezierPath bezierPath];
    for (int i = 0; i < 10; i++) {
        double angle = -M_PI / 2.0 + i * (M_PI / 5.0);
        double r = (i % 2 == 0) ? outerR : innerR;
        NSPoint p = NSMakePoint(cx + cos(angle) * r, cy + sin(angle) * r);
        if (i == 0) [star moveToPoint:p];
        else [star lineToPoint:p];
    }
    [star closePath];
    [star setLineWidth:1.35];
    [star setLineJoinStyle:NSRoundLineJoinStyle];
    if (filled) {
        [LMColor(color) setFill];
        [star fill];
    }
    [LMColor(color) setStroke];
    [star stroke];
}

static void glyph(Glyph kind, CGFloat x, CGFloat y, int color) {
    if (kind == StarIcon || kind == StarFilledIcon) {
        drawStarPath(x + 9.5, y + 9.5, 7.2, 3.3, color, kind == StarFilledIcon);
        return;
    }
    [LMColor(color) setStroke];
    NSBezierPath *line = [NSBezierPath bezierPath];
    [line setLineWidth:1.45];
    [line setLineCapStyle:NSRoundLineCapStyle];
    [line setLineJoinStyle:NSRoundLineJoinStyle];
#define MOVE(a,b) [line moveToPoint:NSMakePoint(x+(a), y+(b))]
#define LINE(a,b) [line lineToPoint:NSMakePoint(x+(a), y+(b))]
#define OVAL(a,b,c,d) [line appendBezierPathWithOvalInRect:NSMakeRect(x+(a), y+(b), (c), (d))]
#define RECT(a,b,c,d,e) [line appendBezierPathWithRoundedRect:NSMakeRect(x+(a), y+(b), (c), (d)) xRadius:(e) yRadius:(e)]
    switch (kind) {
        case Book:
            RECT(3,2,13,16,2); OVAL(7.5,5,4,4); MOVE(6.5,14); LINE(6.5,12.8);
            LINE(8.2,11.3); LINE(11,11.3); LINE(12.7,12.8); LINE(12.7,14);
            MOVE(1.5,6); LINE(4,6); MOVE(1.5,14); LINE(4,14);
            break;
        case Group:
            OVAL(3.5,3,5.5,5.5); OVAL(11,4,4.4,4.4);
            MOVE(1.5,16); LINE(1.5,13); LINE(4,10.5); LINE(9,10.5);
            LINE(11.5,13); LINE(11.5,16); MOVE(13,11); LINE(15,11); LINE(17.5,13); LINE(17.5,16);
            break;
        case Heart:
            MOVE(9.5,16);
            [line curveToPoint:NSMakePoint(x+2,y+7) controlPoint1:NSMakePoint(x+7,y+14) controlPoint2:NSMakePoint(x+2,y+10)];
            [line curveToPoint:NSMakePoint(x+9.5,y+5.5) controlPoint1:NSMakePoint(x+2,y+3) controlPoint2:NSMakePoint(x+7,y+2)];
            [line curveToPoint:NSMakePoint(x+17,y+7) controlPoint1:NSMakePoint(x+12,y+2) controlPoint2:NSMakePoint(x+17,y+3)];
            [line curveToPoint:NSMakePoint(x+9.5,y+16) controlPoint1:NSMakePoint(x+17,y+10) controlPoint2:NSMakePoint(x+12,y+14)];
            break;
        case PersonIcon:
            OVAL(6,2.5,7,7); MOVE(3.5,17); LINE(3.5,14.5);
            LINE(6,12); LINE(13,12); LINE(15.5,14.5); LINE(15.5,17);
            break;
        case SearchIcon:
            OVAL(2,2,10.7,10.7); MOVE(11.5,11.5); LINE(16.5,16.5); break;
        case Plus:
            MOVE(4,9.5); LINE(15,9.5); MOVE(9.5,4); LINE(9.5,15); break;
        case Pencil:
            MOVE(3,15.5); LINE(4,11.5); LINE(12.8,2.7); LINE(16.1,6);
            LINE(7.3,14.8); LINE(3,15.5); MOVE(11.2,4.3); LINE(14.5,7.6); break;
        case CopyIcon:
            RECT(6,2.5,9.5,12,1.5); MOVE(12,16.8); LINE(3,16.8); LINE(3,6); break;
        case ExportIcon:
            MOVE(6.5,7); LINE(3,7); LINE(3,17); LINE(16,17); LINE(16,7); LINE(12.5,7);
            MOVE(9.5,12); LINE(9.5,1.8); MOVE(6.5,4.8); LINE(9.5,1.8); LINE(12.5,4.8);
            break;
        case ImportIcon:
            MOVE(6.5,7); LINE(3,7); LINE(3,17); LINE(16,17); LINE(16,7); LINE(12.5,7);
            MOVE(9.5,1.8); LINE(9.5,12.2); MOVE(6.5,9.2); LINE(9.5,12.2); LINE(12.5,9.2);
            break;
        case CloseIcon:
            MOVE(5.5,5.5); LINE(13.5,13.5); MOVE(13.5,5.5); LINE(5.5,13.5); break;
        case CameraIcon:
            RECT(2.5,5.5,14,10.5,2);
            MOVE(6.5,5.5); LINE(7.5,3.5); LINE(11.5,3.5); LINE(12.5,5.5);
            OVAL(7,8.2,5,5);
            break;
        case TrashIcon:
            MOVE(4,5.5); LINE(15,5.5); MOVE(7.5,5.5); LINE(7.5,3.5); LINE(11.5,3.5); LINE(11.5,5.5);
            MOVE(5.5,5.5); LINE(6.2,16); LINE(12.8,16); LINE(13.5,5.5);
            MOVE(8.2,8.5); LINE(8.2,13.2); MOVE(10.8,8.5); LINE(10.8,13.2);
            break;
        case CheckIcon:
            MOVE(3.5,10.0); LINE(7.5,14.0); LINE(15.5,5.5);
            break;
        case StarIcon:
        case StarFilledIcon:
            break;
    }
    [line stroke];
#undef MOVE
#undef LINE
#undef OVAL
#undef RECT
}

static void drawAvatar(ADPerson *person, NSImage *overridePhoto, BOOL forceNoPhoto, CGFloat x, CGFloat y, CGFloat diameter) {
    NSRect frame = NSMakeRect(x, y, diameter, diameter);
    NSImage *photo = forceNoPhoto ? nil : (overridePhoto ?: personPhoto(person));
    if (photo && [photo size].width > 0 && [photo size].height > 0) {
        NSSize sz = [photo size];
        CGFloat side = MIN(sz.width, sz.height);
        NSRect src = NSMakeRect((sz.width - side) / 2.0, (sz.height - side) / 2.0, side, side);
        [NSGraphicsContext saveGraphicsState];
        NSBezierPath *clip = [NSBezierPath bezierPathWithOvalInRect:frame];
        [clip addClip];
        [photo drawInRect:frame fromRect:src operation:NSCompositeSourceOver fraction:1.0 respectFlipped:YES hints:nil];
        [NSGraphicsContext restoreGraphicsState];
        [clip setLineWidth:1.0];
        [LMColor(0xd5dce6) setStroke];
        [clip stroke];
        return;
    }

    NSString *name = person ? personName(person) : @"New Contact";
    NSArray *parts = [name componentsSeparatedByString:@" "];
    NSMutableString *initials = [NSMutableString string];
    for (NSString *part in parts) {
        if ([part length] && [initials length] < 2)
            [initials appendString:[[part substringWithRange:[part rangeOfComposedCharacterSequenceAtIndex:0]] uppercaseString]];
    }
    int accents[][2] = {{0xdeebff,0x3562b2}, {0xe8e2f8,0x7351a6},
                        {0xd8eeeb,0x347f77}, {0xf6e4d7,0x985b36}, {0xf1e1eb,0x965981}};
    NSUInteger index = [name isEqual:@"Avery Morgan"] ? 0 : [name hash] % 5;
    if (diameter >= 70) {
        NSGradient *gradient = [[[NSGradient alloc] initWithStartingColor:LMColor(0xeaf3ff)
                         endingColor:LMColor(accents[index][0])] autorelease];
        [gradient drawInBezierPath:[NSBezierPath bezierPathWithOvalInRect:frame] angle:75];
    } else LMFill(frame, accents[index][0], diameter / 2);

    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(diameter * .32, YES), NSFontAttributeName, LMColor(accents[index][1]), NSForegroundColorAttributeName, nil];
    NSSize size = [initials sizeWithAttributes:attrs];
    [initials drawAtPoint:NSMakePoint(x + (diameter-size.width)/2, y + (diameter-size.height)/2) withAttributes:attrs];
}

static void avatar(ADPerson *person, CGFloat x, CGFloat y, CGFloat diameter) {
    drawAvatar(person, nil, NO, x, y, diameter);
}

@interface ContactButton : NSButton {
    Glyph icon;
    BOOL iconOnly;
    BOOL prominent;
    BOOL warmActive;
    BOOL destructive;
}
- (void)setIcon:(Glyph)value only:(BOOL)only prominent:(BOOL)primary;
- (void)setWarmActive:(BOOL)active;
- (void)setDestructive:(BOOL)value;
@end

@implementation ContactButton
- (BOOL)isFlipped { return YES; }
- (void)setIcon:(Glyph)value only:(BOOL)only prominent:(BOOL)primary {
    icon = value;
    iconOnly = only;
    prominent = primary;
    [self setNeedsDisplay:YES];
}
- (void)setWarmActive:(BOOL)active {
    warmActive = active;
    [self setNeedsDisplay:YES];
}
- (void)setDestructive:(BOOL)value {
    destructive = value;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    NSRect frame = [self bounds];
    BOOL down = [[self cell] isHighlighted];
    int border = prominent ? (down ? 0x1058cd : 0x2375ee) : warmActive ? amberBorder : destructive ? 0xebcfd2 : 0xe0e5ec;
    int fill = prominent ? (down ? 0x1058cd : 0x2375ee) :
               warmActive ? (down ? 0xf7e7bc : amberFill) :
               destructive ? (down ? 0xf9e1e4 : 0xfff5f6) :
               (down ? 0xe5ebf3 : 0xf6f8fb);
    LMFill(frame, border, 7);
    LMFill(NSInsetRect(frame, 1, 1), fill, 6);
    int color = prominent ? 0xffffff : warmActive ? amber : destructive ? danger : 0x4a586d;
    CGFloat x = iconOnly ? (NSWidth(frame)-19)/2 : 10;
    glyph(icon, x, (NSHeight(frame)-19)/2, color);
    if (!iconOnly) LMLabel([self title], x+23, (NSHeight(frame)-17)/2, NSWidth(frame)-x-27, 12.5, YES, color);
}
@end

@interface ContactsSurface : NSView {
    ADAddressBook *book;
    id controller;
    ADGroup *group;
    BOOL favoritesOnly;
    ADPerson *selection;
    NSArray *groups, *visible;
    NSMutableArray *rowPositions;
    NSTextField *search;
    NSScrollView *listScroll, *cardScroll;
    NSView *card;
    NSView *list;
    ContactButton *add, *importButton, *edit, *exportButton, *favoriteButton;
    ContactButton *copyEmail, *copyPhone, *cancel, *done, *deleteButton;
    ContactButton *photoButton, *clearPhotoButton, *editFavoriteButton, *newGroupButton;
    NSTextField *groupField;
    NSMutableArray *fields;
    NSMutableSet *editGroupIDs;
    NSData *pendingPhotoData;
    NSImage *pendingPhotoImage;
    NSString *pendingPhotoType;
    BOOL photoModified, editFavorite;
    BOOL editing, creating, saving, creatingGroup;
    NSString *notice;
}
- (void)installWithController:(id)value;
- (void)chooseRow:(NSInteger)index;
- (void)moveSelection:(NSInteger)delta;
- (void)cancelEdit:(id)sender;
- (void)renderList;
- (void)renderCard;
- (void)reloadContacts;
- (void)listClick:(NSPoint)point;
- (void)cancelNewGroup;
- (void)connectMenu:(NSMenu *)menu;
@end

@interface ContactCard : NSView
@end

@implementation ContactCard
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [(ContactsSurface *)[[self enclosingScrollView] superview] renderCard];
}
- (void)mouseDown:(NSEvent *)event {
    [[[self enclosingScrollView] superview] mouseDown:event];
}
@end

@interface ContactList : NSView {
    ContactsSurface *surface;
}
- (id)initWithSurface:(ContactsSurface *)value;
@end

@implementation ContactList
- (id)initWithSurface:(ContactsSurface *)value {
    if ((self = [super initWithFrame:NSZeroRect])) surface = value;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)drawRect:(NSRect)dirty { [surface renderList]; }
- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    [surface listClick:[self convertPoint:[event locationInWindow] fromView:nil]];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length]) {
        unichar key = [chars characterAtIndex:0];
        if (key == NSDownArrowFunctionKey || key == NSUpArrowFunctionKey) {
            [surface moveSelection:key == NSDownArrowFunctionKey ? 1 : -1];
            return;
        }
    }
    [super keyDown:event];
}
@end

static ContactButton *button(NSView *view, NSString *title, Glyph icon, BOOL iconOnly,
                             BOOL primary, SEL action) {
    ContactButton *control = [[[ContactButton alloc] initWithFrame:NSZeroRect] autorelease];
    [control setTitle:title];
    [control setToolTip:title];
    [control setButtonType:NSMomentaryPushInButton];
    [control setBordered:NO];
    [control setIcon:icon only:iconOnly prominent:primary];
    [control setTarget:view];
    [control setAction:action];
    [view addSubview:control];
    return control;
}

@implementation ContactsSurface
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length]) {
        unichar key = [chars characterAtIndex:0];
        if (key == NSDownArrowFunctionKey || key == NSUpArrowFunctionKey) {
            [self moveSelection:key == NSDownArrowFunctionKey ? 1 : -1];
            return;
        }
        if (key == 27) {
            if (editing) { [self cancelEdit:nil]; return; }
            if (creatingGroup) { [self cancelNewGroup]; return; }
            if ([[search stringValue] length]) {
                [search setStringValue:@""];
                [self reloadContacts];
                return;
            }
        }
        if (key == '/' && !editing && !creatingGroup) {
            [[self window] makeFirstResponder:search];
            return;
        }
    }
    [super keyDown:event];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [visible release];
    [groups release];
    [rowPositions release];
    [fields release];
    [editGroupIDs release];
    [pendingPhotoData release];
    [pendingPhotoImage release];
    [pendingPhotoType release];
    [notice release];
    [super dealloc];
}

- (void)installWithController:(id)value {
    controller = value;
    book = [ADAddressBook sharedAddressBook];
    rowPositions = [NSMutableArray new];
    fields = [NSMutableArray new];
    editGroupIDs = [NSMutableSet new];
    search = [[[NSSearchField alloc] initWithFrame:NSZeroRect] autorelease];
    [[search cell] setPlaceholderString:@"Search contacts"];
    [search setFont:LMFont(13, NO)];
    [search setDelegate:(id)self];
    [self addSubview:search];
    list = [[[ContactList alloc] initWithSurface:self] autorelease];
    listScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [listScroll setBorderType:NSNoBorder];
    [listScroll setHasVerticalScroller:YES];
    [listScroll setHasHorizontalScroller:NO];
    [listScroll setAutohidesScrollers:NO];
    [listScroll setDrawsBackground:NO];
    [[listScroll contentView] setDrawsBackground:NO];
    [listScroll setDocumentView:list];
    [self addSubview:listScroll];
    add = button(self, @"New contact", Plus, NO, YES, @selector(beginNew:));
    importButton = button(self, @"Import", ImportIcon, NO, NO, @selector(importVCard:));
    edit = button(self, @"Edit", Pencil, NO, NO, @selector(beginEdit:));
    exportButton = button(self, @"Export vCard", ExportIcon, YES, NO, @selector(exportContact:));
    favoriteButton = button(self, @"Toggle favorite", StarIcon, YES, NO, @selector(toggleFavorite:));
    copyEmail = button(self, @"Copy email address", CopyIcon, YES, NO, @selector(copyEmail:));
    copyPhone = button(self, @"Copy phone number", CopyIcon, YES, NO, @selector(copyPhone:));
    done = button(self, @"Done", CheckIcon, NO, YES, @selector(commitEdits:));
    cancel = button(self, @"Cancel", CloseIcon, NO, NO, @selector(cancelEdit:));
    deleteButton = button(self, @"Delete", TrashIcon, NO, NO, @selector(deleteSelectedContact:));
    [deleteButton setDestructive:YES];
    photoButton = button(self, @"Photo…", CameraIcon, NO, NO, @selector(choosePhoto:));
    clearPhotoButton = button(self, @"Clear photo", CloseIcon, YES, NO, @selector(clearPhoto:));
    editFavoriteButton = button(self, @"Toggle favorite", StarIcon, YES, NO, @selector(toggleEditFavorite:));
    cardScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [cardScroll setBorderType:NSNoBorder];
    [cardScroll setVerticalLineScroll:32];
    card = [[[ContactCard alloc] initWithFrame:NSZeroRect] autorelease];
    [cardScroll setDocumentView:card];
    [self addSubview:cardScroll];
    for (NSView *v in [NSArray arrayWithObjects:edit, exportButton, favoriteButton,
         copyEmail, copyPhone, done, cancel, deleteButton, photoButton, clearPhotoButton, editFavoriteButton, nil])
        [card addSubview:v];
    newGroupButton = button(self, @"New list", Plus, NO, NO, @selector(beginNewGroup:));
    groupField = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [[groupField cell] setPlaceholderString:@"List name…"];
    [groupField setFont:LMFont(12.5, NO)];
    [groupField setTarget:self];
    [groupField setAction:@selector(commitNewGroup:)];
    [groupField setHidden:YES];
    [self addSubview:groupField];
    [self reloadContacts];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bookChanged:)
                                                 name:ADDatabaseChangedNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
                                                 name:LMAppearanceDidChangeNotification object:nil];
}

- (void)appearanceChanged:(NSNotification *)notification {
    [self setNeedsDisplay:YES];
    [list setNeedsDisplay:YES];
    [card setNeedsDisplay:YES];
}

- (void)bookChanged:(NSNotification *)notification {
    if (!saving) [self performSelector:@selector(reloadContacts) withObject:nil afterDelay:0];
}

- (NSUInteger)favoriteCount {
    NSUInteger count = 0;
    for (ADPerson *p in [book people])
        if (isFavorite(p)) count++;
    return count;
}

- (CGFloat)favoritesRowY {
    return 108 + ([groups count] + 1) * 43 + 14;
}

- (BOOL)editHasPhoto {
    if (photoModified) return pendingPhotoImage != nil;
    return !creating && personPhoto(selection) != nil;
}

- (void)layoutControls {
    CGFloat width = NSWidth([self bounds]), height = NSHeight([self bounds]);
    CGFloat detail = SidebarWidth + ListWidth;
    [search setFrame:NSMakeRect(SidebarWidth+15, 18, ListWidth-30, 29)];
    [listScroll setFrame:NSMakeRect(SidebarWidth+1, 118, ListWidth-1, MAX(1,height-118))];
    [listScroll setHasVerticalScroller:[[rowPositions lastObject] doubleValue]+52 > height-118];
    [list setFrameSize:NSMakeSize(NSWidth([[listScroll contentView] bounds]),
        MAX(NSHeight([[listScroll contentView] bounds]), [[rowPositions lastObject] doubleValue]+52))];
    [add setFrame:NSMakeRect(width-145, 16, 121, 31)];
    [importButton setFrame:NSMakeRect(width-243, 16, 90, 31)];
    CGFloat available = MAX(1, height-ToolbarHeight);
    CGFloat ch = MAX(650-ToolbarHeight, available);
    [cardScroll setFrame:NSMakeRect(detail+1, ToolbarHeight, MAX(1,width-detail-1), available)];
    [cardScroll setHasVerticalScroller:ch > available];
    CGFloat cw = [cardScroll contentSize].width;
    [card setFrameSize:NSMakeSize(cw,ch)];
    [edit setFrame:NSMakeRect(cw-115, 89-ToolbarHeight, 75, 30)];
    [exportButton setFrame:NSMakeRect(cw-155, 89-ToolbarHeight, 32, 30)];
    [favoriteButton setFrame:NSMakeRect(cw-195, 89-ToolbarHeight, 32, 30)];
    [copyEmail setFrame:NSMakeRect(cw-72, 244-ToolbarHeight, 31, 29)];
    [copyPhone setFrame:NSMakeRect(cw-72, 311-ToolbarHeight, 31, 29)];
    [cancel setFrame:NSMakeRect(40, ch-66, 92, 32)];
    [deleteButton setFrame:NSMakeRect(142, ch-66, 86, 32)];
    [done setFrame:NSMakeRect(cw-126, ch-66, 86, 32)];

    BOOL hasPhoto = [self editHasPhoto];
    if (hasPhoto) {
        [clearPhotoButton setFrame:NSMakeRect(cw-72, 89-ToolbarHeight, 32, 30)];
        [photoButton setFrame:NSMakeRect(cw-170, 89-ToolbarHeight, 92, 30)];
        [editFavoriteButton setFrame:NSMakeRect(cw-210, 89-ToolbarHeight, 32, 30)];
    } else {
        [photoButton setFrame:NSMakeRect(cw-132, 89-ToolbarHeight, 92, 30)];
        [editFavoriteButton setFrame:NSMakeRect(cw-172, 89-ToolbarHeight, 32, 30)];
    }
    [newGroupButton setFrame:NSMakeRect(14, height-44, SidebarWidth-28, 30)];
    [groupField setFrame:NSMakeRect(14, height-44, SidebarWidth-28, 29)];

    BOOL fav = isFavorite(selection);
    [favoriteButton setIcon:fav ? StarFilledIcon : StarIcon only:YES prominent:NO];
    [favoriteButton setWarmActive:fav];
    [editFavoriteButton setIcon:editFavorite ? StarFilledIcon : StarIcon only:YES prominent:NO];
    [editFavoriteButton setWarmActive:editFavorite];

    [importButton setEnabled:!editing];
    [edit setHidden:editing || !selection || [selection readOnly]];
    [exportButton setHidden:editing || !selection];
    [favoriteButton setHidden:editing || !selection || [selection readOnly]];
    [copyEmail setHidden:editing || ![primaryText(selection, ADEmailProperty) length]];
    [copyPhone setHidden:editing || ![primaryText(selection, ADPhoneProperty) length]];
    [cancel setHidden:!editing];
    [done setHidden:!editing];
    [deleteButton setHidden:!editing || creating || !selection || [selection readOnly]];
    [photoButton setHidden:!editing];
    [clearPhotoButton setHidden:!editing || !hasPhoto];
    [editFavoriteButton setHidden:!editing];
    [newGroupButton setHidden:editing || creatingGroup];
    [groupField setHidden:editing || !creatingGroup];
    for (NSUInteger i = 0; i < [fields count]; i++)
        [[fields objectAtIndex:i] setFrame:NSMakeRect(151, 146-ToolbarHeight+i*53, cw-191, 30)];
    [self setNeedsDisplay:YES];
    [list setNeedsDisplay:YES];
    [card setNeedsDisplay:YES];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    if (list) [self layoutControls];
}

- (void)reloadContacts {
    if (editing) return;
    [groups autorelease];
    groups = [[[book groups] sortedArrayUsingFunction:compareLists context:NULL] retain];
    if (group && ![[groups valueForKey:@"uniqueId"] containsObject:[group uniqueId]]) group = nil;
    NSArray *all;
    if (favoritesOnly) {
        NSMutableArray *favs = [NSMutableArray array];
        for (ADPerson *p in [book people])
            if (isFavorite(p)) [favs addObject:p];
        all = favs;
    } else {
        all = group ? [group members] : [book people];
    }
    NSMutableArray *results = [NSMutableArray array];
    NSString *query = [[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    for (ADPerson *person in all) {
        NSMutableString *extra = [NSMutableString stringWithString:property(person, ADNoteProperty)];
        NSDictionary *addr = [multiEntries(person, ADAddressProperty) firstObject];
        if (addr) {
            [extra appendFormat:@" %@ %@ %@",
                [addr objectForKey:ADAddressStreetKey] ?: @"",
                [addr objectForKey:ADAddressCityKey] ?: @"",
                [addr objectForKey:ADAddressStateKey] ?: @""];
        }
        NSString *details = [NSString stringWithFormat:@"%@ %@ %@ %@ %@ %@", personName(person),
            property(person, ADOrganizationProperty), property(person, ADJobTitleProperty),
            [multiEntries(person, ADEmailProperty) componentsJoinedByString:@" "],
            [multiEntries(person, ADPhoneProperty) componentsJoinedByString:@" "], extra];
        if (![query length] || [details rangeOfString:query options:NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch].location != NSNotFound)
            [results addObject:person];
    }
    NSString *selectedID = [[selection uniqueId] copy];
    [visible autorelease];
    visible = [[results sortedArrayUsingFunction:compareContacts context:NULL] retain];
    selection = [visible firstObject];
    for (ADPerson *person in visible) {
        if ([[person uniqueId] isEqual:selectedID]) {
            selection = person;
            break;
        }
    }
    [selectedID release];

    [rowPositions removeAllObjects];
    NSString *last = nil;
    CGFloat y = 0;
    for (ADPerson *person in visible) {
        NSString *name = personName(person);
        NSString *initial = [[name substringWithRange:[name rangeOfComposedCharacterSequenceAtIndex:0]] uppercaseString];
        if (![initial isEqual:last]) y += 23;
        [rowPositions addObject:[NSNumber numberWithDouble:y]];
        y += 51;
        last = initial;
    }
    [controller selectPerson:selection];
    [[[self window] contentView] setNeedsDisplay:YES];
    [[self window] setTitle:@"Contacts"];
    [self layoutControls];
    NSLog(@"Contacts view: %lu visible", (unsigned long)[visible count]);
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if ([notification object] == search) {
        [[listScroll contentView] scrollToPoint:NSZeroPoint];
        [self reloadContacts];
    }
}

- (void)renderList {
    CGFloat width = NSWidth([list bounds]);
    LMPalette pal = LMPaletteCurrent();
    LMFill([list bounds], 0xffffff, 0);
    NSString *last = nil;
    for (NSUInteger i = 0; i < [visible count]; i++) {
        ADPerson *person = [visible objectAtIndex:i];
        NSString *name = personName(person);
        NSString *initial = [[name substringWithRange:[name rangeOfComposedCharacterSequenceAtIndex:0]] uppercaseString];
        CGFloat y = [[rowPositions objectAtIndex:i] doubleValue];
        if (![initial isEqual:last]) {
            LMLabel(initial, 19, y-20, 165, 11, YES, muted);
            last = initial;
        }
        BOOL isSelected = (person == selection);
        if (isSelected) LMFill(NSMakeRect(9,y,width-18,47), 0xeaf2ff, 7);
        avatar(person, 17, y+8, 31);
        BOOL fav = isFavorite(person);
        int nameHex = isSelected ? (pal.dark ? 0xffffff : 0x1d5fb8) : ink;
        int subHex = (isSelected && pal.dark) ? 0xd8e2f3 : muted;
        LMLabel(name, 58, y+7, width-(fav ? 92 : 70), 14, YES, nameHex);
        if (fav) drawStarPath(width-26, y+16, 5.2, 2.3, amber, YES);
        NSString *subtitle = property(person, ADOrganizationProperty);
        LMLabel(subtitle, 58, y+26, width-70, 11.5, NO, subHex);
    }
    if (![visible count]) {
        NSString *empty = [search stringValue].length ? @"No matching contacts" :
                          favoritesOnly ? @"No favorite contacts" : @"No contacts";
        LMLabel(empty, 19, 16, width-38, 14, NO, muted);
    }
}

- (void)chooseRow:(NSInteger)index {
    if (editing || index < 0 || index >= [visible count]) return;
    selection = [visible objectAtIndex:index];
    [notice release];
    notice = nil;
    [controller selectPerson:selection];
    [list scrollRectToVisible:NSMakeRect(0,[[rowPositions objectAtIndex:index] doubleValue]-20,1,70)];
    [self layoutControls];
    [card scrollPoint:NSZeroPoint];
    NSLog(@"Contact selected: %@", personName(selection));
}

- (void)moveSelection:(NSInteger)delta {
    NSUInteger index = [visible indexOfObjectIdenticalTo:selection];
    if (index != NSNotFound) [self chooseRow:(NSInteger)index+delta];
}

- (void)listClick:(NSPoint)point {
    for (NSUInteger i = 0; i < [rowPositions count]; i++) {
        CGFloat y = [[rowPositions objectAtIndex:i] doubleValue];
        if (point.y >= y && point.y < y+47) {
            [self chooseRow:i];
            return;
        }
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    if (editing) {
        point = [card convertPoint:[event locationInWindow] fromView:nil];
        point.y += ToolbarHeight;
        CGFloat width = NSWidth([card bounds]);
        // Clickable group membership chips in Edit mode (y = 509..535)
        if (point.x >= 151 && point.y >= 507 && point.y <= 537 && [groups count]) {
            CGFloat chipX = 151;
            for (ADGroup *item in groups) {
                NSString *name = property(item, ADGroupNameProperty);
                CGFloat chipW = MIN(132, 26 + [name sizeWithAttributes:
                    [NSDictionary dictionaryWithObject:LMFont(12, YES) forKey:NSFontAttributeName]].width);
                if (chipX + chipW > width - 40) break;
                if (point.x >= chipX && point.x <= chipX + chipW) {
                    NSString *uid = [item uniqueId];
                    if ([editGroupIDs containsObject:uid]) [editGroupIDs removeObject:uid];
                    else [editGroupIDs addObject:uid];
                    [card setNeedsDisplay:YES];
                    return;
                }
                chipX += chipW + 8;
            }
        }
        return;
    }

    if (creatingGroup && (point.x >= SidebarWidth || point.y < NSHeight([self bounds]) - 56))
        [self cancelNewGroup];

    if (point.x < 10 || point.x >= SidebarWidth-10 || point.y < 108) return;

    CGFloat favY = [self favoritesRowY];
    if (point.y >= favY && point.y < favY + 37) {
        favoritesOnly = YES;
        group = nil;
        [controller selectGroup:nil];
        [search setStringValue:@""];
        selection = nil;
        [[listScroll contentView] scrollToPoint:NSZeroPoint];
        [self reloadContacts];
        NSLog(@"Contact filter: Favorites");
        return;
    }

    NSInteger index = (NSInteger)(point.y-108)/43;
    if (index > (NSInteger)[groups count]) return;
    favoritesOnly = NO;
    group = index == 0 ? nil : [groups objectAtIndex:index-1];
    [controller selectGroup:group];
    [search setStringValue:@""];
    selection = nil;
    [[listScroll contentView] scrollToPoint:NSZeroPoint];
    [self reloadContacts];
}

- (void)drawSidebar {
    CGFloat height = NSHeight([self bounds]);
    LMFill(NSMakeRect(0,0,SidebarWidth,height), 0xf1f4f9, 0);
    if (!LMHeaderClass()) {
        LMFill(NSMakeRect(16,15,35,35), 0xdceaff, 9);
        glyph(Book, 24, 23, blue);
        LMLabel(@"Contacts", 61, 19, 134, 19, YES, ink);
    }
    LMPalette pal = LMPaletteCurrent();
    LMLabel(@"Local address book", 19, 83, 160, 11.5, YES, muted);
    for (NSUInteger index = 0; index <= [groups count]; index++) {
        ADGroup *item = index ? [groups objectAtIndex:index-1] : nil;
        CGFloat y = 108+index*43;
        NSString *name = item ? property(item, ADGroupNameProperty) : @"All Contacts";
        BOOL active = !favoritesOnly && (item == group);
        if (active) LMFill(NSMakeRect(10,y,SidebarWidth-20,37), 0xdfeaff, 8);
        glyph(!item ? Book : [name isEqual:@"Family"] ? PersonIcon : [name isEqual:@"Friends"] ? Heart : Group,
              19, y+9, active ? (pal.dark ? 0xffffff : blue) : 0x65758a);
        LMLabel(name, 47, y+10, 119, 13, active, active ? (pal.dark ? 0xffffff : 0x194e99) : 0x354256);
        NSUInteger count = item ? [[item members] count] : [[book people] count];
        NSString *number = [NSString stringWithFormat:@"%lu",(unsigned long)count];
        LMLabel(number, SidebarWidth-41, y+10, 24, 12, NO, active ? (pal.dark ? 0xd8e2f3 : 0x3561a2) : 0x687589);
    }

    // Favorites filter section cleanly placed below groups
    CGFloat favY = [self favoritesRowY];
    LMFill(NSMakeRect(16, favY-9, SidebarWidth-32, 1), 0xdfe4ec, 0);
    if (favoritesOnly) LMFill(NSMakeRect(10, favY, SidebarWidth-20, 37), 0xdfeaff, 8);
    glyph(favoritesOnly ? StarFilledIcon : StarIcon, 19, favY+9, favoritesOnly ? amber : 0x65758a);
    LMLabel(@"Favorites", 47, favY+10, 119, 13, favoritesOnly, favoritesOnly ? (pal.dark ? 0xffffff : 0x194e99) : 0x354256);
    LMLabel([NSString stringWithFormat:@"%lu", (unsigned long)[self favoriteCount]],
            SidebarWidth-41, favY+10, 24, 12, NO, favoritesOnly ? (pal.dark ? 0xd8e2f3 : 0x3561a2) : 0x687589);
}

- (void)drawCardAt:(CGFloat)x width:(CGFloat)width {
    if (editing) {
        LMLabel(creating ? @"New contact" : @"Edit contact", x, 93, width-226, width < 420 ? 18 : 25, YES, ink);
        NSImage *preview = photoModified ? pendingPhotoImage : nil;
        CGFloat avatarX = NSWidth([card bounds]) - ([self editHasPhoto] ? 260 : 222);
        drawAvatar(creating ? nil : selection, preview, photoModified && !pendingPhotoImage, avatarX, 84, 40);
        NSString *labels[] = {@"First name", @"Last name", @"Job title", @"Company", @"Email", @"Phone", @"Notes"};
        for (NSUInteger i = 0; i < [fields count]; i++)
            LMLabel(labels[i], x, 151+i*53, 105, 13, NO, muted);
        if ([groups count]) {
            LMPalette pal = LMPaletteCurrent();
            LMLabel(@"Lists", x, 514, 105, 13, NO, muted);
            CGFloat chipX = x + 111;
            for (ADGroup *item in groups) {
                NSString *name = property(item, ADGroupNameProperty);
                BOOL member = [editGroupIDs containsObject:[item uniqueId]];
                CGFloat chipW = MIN(132, 26 + [name sizeWithAttributes:
                    [NSDictionary dictionaryWithObject:LMFont(12, YES) forKey:NSFontAttributeName]].width);
                if (chipX + chipW > x + width) break;
                if (pal.dark && member) {
                    NSRect chipRect = NSMakeRect(chipX, 509, chipW, 26);
                    [LMRawColor(pal.accentBorder) setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:chipRect xRadius:7 yRadius:7] fill];
                    [LMRawColor(pal.accentSoft) setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(chipRect, 1, 1) xRadius:6 yRadius:6] fill];
                    LMLabel(name, chipX+12, 514, chipW-22, 12, YES, 0xeef3ff);
                } else {
                    LMFill(NSMakeRect(chipX, 509, chipW, 26), member ? 0x2375ee : 0xdce2ec, 7);
                    LMFill(NSMakeRect(chipX+1, 510, chipW-2, 24), member ? 0xeaf2ff : 0xf7f9fc, 6);
                    LMLabel(name, chipX+12, 514, chipW-22, 12, member, member ? 0x194e99 : muted);
                }
                chipX += chipW + 8;
            }
        }
        if (notice) LMLabel(notice, x, NSHeight([card bounds])+ToolbarHeight-104, width, 13, NO, 0xb0393d);
        return;
    }
    if (!selection) {
        LMLabel(@"No contact selected", x, 97, width, 24, YES, ink);
        return;
    }
    avatar(selection, x, 101, 80);
    BOOL stack = width < 490;
    LMLabel(personName(selection), x+99, stack ? 122 : 106, stack ? width-100 : width-265, 27, YES, ink);
    NSString *work = property(selection, ADJobTitleProperty);
    if (!work.length) work = property(selection, ADOrganizationProperty);
    LMLabel(work, x+100, stack ? 158 : 145, width-110, 14, NO, muted);
    if (![work isEqual:property(selection, ADOrganizationProperty)])
        LMLabel(property(selection, ADOrganizationProperty), x+100, stack ? 177 : 166, width-110, 13, NO, muted);

    LMFill(NSMakeRect(x,216,width,1), hair, 0);
    LMLabel(@"Work email", x, 240, width, 12, YES, muted);
    LMLabel(primaryText(selection,ADEmailProperty).length ? primaryText(selection,ADEmailProperty) : @"—",
        x, 261, width-39, 15, NO, blue);
    LMFill(NSMakeRect(x,286,width,1), hair, 0);
    LMLabel(@"Mobile", x, 307, width, 12, YES, muted);
    LMLabel(primaryText(selection,ADPhoneProperty).length ? primaryText(selection,ADPhoneProperty) : @"—",
        x, 328, width-39, 15, NO, ink);
    LMFill(NSMakeRect(x,353,width,1), hair, 0);

    NSDictionary *address = [multiEntries(selection, ADAddressProperty) firstObject];
    CGFloat y = 374;
    if (address) {
        LMLabel(@"Work address", x, y, width, 12, YES, muted);
        LMLabel([address objectForKey:ADAddressStreetKey], x, y+22, width, 14, NO, ink);
        NSString *city = [NSString stringWithFormat:@"%@, %@ %@", [address objectForKey:ADAddressCityKey] ?: @"",
            [address objectForKey:ADAddressStateKey] ?: @"", [address objectForKey:ADAddressZIPKey] ?: @""];
        LMLabel(city, x, y+43, width, 14, NO, ink);
        LMLabel([address objectForKey:ADAddressCountryKey], x, y+64, width, 14, NO, ink);
        LMFill(NSMakeRect(x,y+97,width,1), hair, 0);
        y += 117;
    }
    NSString *note = property(selection, ADNoteProperty);
    if ([note length]) {
        LMLabel(@"Notes", x, y, width, 12, YES, muted);
        LMLabel(note, x, y+22, width, 14, NO, ink);
        LMFill(NSMakeRect(x,y+52,width,1), hair, 0);
        y += 69;
    }
    NSMutableArray *memberships = [NSMutableArray array];
    for (ADGroup *item in groups) {
        if ([[[item members] valueForKey:@"uniqueId"] containsObject:[selection uniqueId]])
            [memberships addObject:item];
    }
    if ([memberships count] || isFavorite(selection)) {
        LMLabel(@"Lists", x, y, width, 12, YES, muted);
        CGFloat chipX = x;
        if (isFavorite(selection)) {
            LMFill(NSMakeRect(chipX, y+23, 86, 25), amberFill, 7);
            drawStarPath(chipX+14, y+35.5, 5.2, 2.3, amber, YES);
            LMLabel(@"Favorite", chipX+25, y+27, 56, 12, YES, amber);
            chipX += 94;
        }
        LMPalette pal = LMPaletteCurrent();
        for (ADGroup *membership in memberships) {
            NSString *name = property(membership, ADGroupNameProperty);
            CGFloat chipWidth = MIN(130, 22 + [name sizeWithAttributes:
                [NSDictionary dictionaryWithObject:LMFont(12,YES) forKey:NSFontAttributeName]].width);
            if (chipX+chipWidth > x+width) break;
            NSRect pillRect = NSMakeRect(chipX, y+23, chipWidth, 25);
            if (pal.dark) {
                [LMRawColor(pal.accentBorder) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:pillRect xRadius:7 yRadius:7] fill];
                [LMRawColor(pal.accentSoft) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(pillRect, 1, 1) xRadius:6 yRadius:6] fill];
                LMLabel(name, chipX+11, y+27, chipWidth-20, 12, YES, 0xeef3ff);
            } else {
                LMFill(pillRect, 0xeaf2ff, 7);
                LMLabel(name, chipX+11, y+27, chipWidth-20, 12, YES, 0x1d5fb8);
            }
            chipX += chipWidth+8;
        }
    }
}

- (void)drawRect:(NSRect)dirty {
    CGFloat width = NSWidth([self bounds]), height = NSHeight([self bounds]);
    CGFloat detail = SidebarWidth + ListWidth;
    LMFill([self bounds], 0xffffff, 0);
    [self drawSidebar];
    LMFill(NSMakeRect(SidebarWidth,0,width-SidebarWidth,ToolbarHeight), 0xfafbfd, 0);
    LMFill(NSMakeRect(SidebarWidth,ToolbarHeight-1,width-SidebarWidth,1), hair, 0);
    LMFill(NSMakeRect(SidebarWidth,0,1,height), hair, 0);
    LMFill(NSMakeRect(detail,ToolbarHeight,1,height-ToolbarHeight), hair, 0);
    NSString *heading = favoritesOnly ? @"Favorites" : group ? property(group,ADGroupNameProperty) : @"All Contacts";
    LMLabel(heading, SidebarWidth+18, 77, ListWidth-36, 18, YES, ink);
    NSString *count = [NSString stringWithFormat:@"%lu %@", (unsigned long)[visible count],
        [visible count] == 1 ? @"contact" : @"contacts"];
    LMLabel(count, SidebarWidth+19, 100, ListWidth-38, 11.5, NO, muted);
}
- (void)renderCard {
    LMFill([card bounds], 0xffffff, 0);
    // Card drawing uses positions measured from the top of the window.
    NSAffineTransform *offset = [NSAffineTransform transform];
    [offset translateXBy:0 yBy:-ToolbarHeight];
    [offset concat];
    CGFloat width = NSWidth([card bounds])-80;
    [self drawCardAt:40 width:width];
    if (notice && !editing) LMLabel(notice, 40, NSHeight([card bounds])+ToolbarHeight-35, width, 12, YES, muted);
}

- (void)showNotice:(NSString *)message {
    [notice release];
    notice = [message copy];
    [card setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)toggleFavorite:(id)sender {
    if (editing || !selection || [selection readOnly]) return;
    BOOL next = !isFavorite(selection);
    saving = YES;
    if (next) [selection setValue:@"YES" forProperty:FavoriteProperty];
    else [selection removeValueForProperty:FavoriteProperty];
    BOOL saved = [book save];
    saving = NO;
    NSLog(@"Contact favorite: %@ %@", personName(selection), next ? @"YES" : @"NO");
    if (favoritesOnly && !next) [self reloadContacts];
    else [self layoutControls];
    [self showNotice:saved ? (next ? @"Added to Favorites" : @"Removed from Favorites") : @"Could not save favorite."];
}

- (void)toggleEditFavorite:(id)sender {
    editFavorite = !editFavorite;
    [self layoutControls];
}

- (void)choosePhoto:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    [panel setTitle:@"Choose Contact Photo"];
    NSArray *types = [NSArray arrayWithObjects:@"png", @"jpg", @"jpeg", @"tiff", @"tif", @"gif", nil];
    if ([panel runModalForTypes:types] != NSOKButton) return;
    NSString *path = [panel filename];
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSImage *img = data ? [[[NSImage alloc] initWithData:data] autorelease] : nil;
    if (!img || [img size].width <= 0 || [img size].height <= 0) {
        [self showNotice:@"Selected file is not a supported image."];
        return;
    }
    [pendingPhotoData release]; pendingPhotoData = [data retain];
    [pendingPhotoImage release]; pendingPhotoImage = [img retain];
    [pendingPhotoType release]; pendingPhotoType = [[[path pathExtension] lowercaseString] copy];
    photoModified = YES;
    [self layoutControls];
    NSLog(@"Contact photo staged: %@", path);
}

- (void)clearPhoto:(id)sender {
    [pendingPhotoData release]; pendingPhotoData = nil;
    [pendingPhotoImage release]; pendingPhotoImage = nil;
    [pendingPhotoType release]; pendingPhotoType = nil;
    photoModified = YES;
    [self layoutControls];
}

- (void)beginNewGroup:(id)sender {
    if (editing) return;
    creatingGroup = YES;
    [groupField setStringValue:@""];
    [self layoutControls];
    [[self window] makeFirstResponder:groupField];
}

- (void)cancelNewGroup {
    creatingGroup = NO;
    [groupField setStringValue:@""];
    [self layoutControls];
    [[self window] makeFirstResponder:list];
}

- (void)commitNewGroup:(id)sender {
    NSString *name = [[groupField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    creatingGroup = NO;
    [groupField setStringValue:@""];
    if (![name length]) {
        [self layoutControls];
        return;
    }
    saving = YES;
    ADGroup *created = [[[ADGroup alloc] init] autorelease];
    [created setValue:name forProperty:ADGroupNameProperty];
    BOOL ok = [book addRecord:created] && [book save];
    saving = NO;
    if (ok) {
        favoritesOnly = NO;
        group = (ADGroup *)[book recordForUniqueId:[created uniqueId]];
        [self reloadContacts];
        [self showNotice:[NSString stringWithFormat:@"Created list %@", name]];
        NSLog(@"Group created: %@", name);
    } else {
        [self layoutControls];
        [self showNotice:@"Could not create list."];
    }
}

- (void)showEditForm {
    editing = YES;
    creatingGroup = NO;
    [self showNotice:nil];
    [search setEnabled:NO];
    [add setEnabled:NO];
    ADPerson *person = creating ? nil : selection;
    photoModified = NO;
    [pendingPhotoData release]; pendingPhotoData = nil;
    [pendingPhotoImage release]; pendingPhotoImage = nil;
    [pendingPhotoType release]; pendingPhotoType = nil;
    editFavorite = creating ? favoritesOnly : isFavorite(person);
    [editGroupIDs removeAllObjects];
    if (creating) {
        if (group && [group uniqueId]) [editGroupIDs addObject:[group uniqueId]];
    } else if (person) {
        for (ADGroup *item in groups) {
            if ([[[item members] valueForKey:@"uniqueId"] containsObject:[person uniqueId]])
                [editGroupIDs addObject:[item uniqueId]];
        }
    }
    NSString *values[] = {
        property(person,ADFirstNameProperty), property(person,ADLastNameProperty),
        property(person,ADJobTitleProperty), property(person,ADOrganizationProperty),
        primaryText(person,ADEmailProperty), primaryText(person,ADPhoneProperty),
        property(person,ADNoteProperty)
    };
    for (NSUInteger i = 0; i < sizeof(values)/sizeof(*values); i++) {
        NSTextField *field = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [field setFont:LMFont(14,NO)];
        [field setStringValue:values[i]];
        [card addSubview:field];
        [fields addObject:field];
    }
    for (NSUInteger i = 1; i < [fields count]; i++)
        [[fields objectAtIndex:i-1] setNextKeyView:[fields objectAtIndex:i]];
    [[fields lastObject] setNextKeyView:[fields firstObject]];
    [self layoutControls];
    [card scrollPoint:NSZeroPoint];
    [[self window] makeFirstResponder:[fields firstObject]];
}

- (void)beginNew:(id)sender {
    if (editing) return;
    creating = YES;
    [self showEditForm];
}

- (void)beginEdit:(id)sender {
    if (editing || !selection || [selection readOnly]) return;
    creating = NO;
    [self showEditForm];
}

- (void)closeEditForm {
    [[self window] makeFirstResponder:list];
    for (NSTextField *field in fields) [field removeFromSuperview];
    [fields removeAllObjects];
    [editGroupIDs removeAllObjects];
    photoModified = NO;
    [pendingPhotoData release]; pendingPhotoData = nil;
    [pendingPhotoImage release]; pendingPhotoImage = nil;
    [pendingPhotoType release]; pendingPhotoType = nil;
    editing = NO;
    creating = NO;
    [search setEnabled:YES];
    [add setEnabled:YES];
    [self reloadContacts];
}

- (void)cancelEdit:(id)sender {
    [self showNotice:nil];
    [self closeEditForm];
}

- (void)deleteSelectedContact:(id)sender {
    if (!selection || [selection readOnly]) return;
    NSString *name = [[personName(selection) copy] autorelease];
    ADPerson *victim = selection;
    saving = YES;
    for (ADGroup *item in groups) {
        if ([[[item members] valueForKey:@"uniqueId"] containsObject:[victim uniqueId]])
            [item removeMember:victim];
    }
    [book removeRecord:victim];
    BOOL saved = [book save];
    saving = NO;
    selection = nil;
    if (editing) [self closeEditForm];
    else [self reloadContacts];
    [self showNotice:saved ? @"Contact deleted" : @"Could not delete contact."];
    NSLog(@"Contact deleted: %@", name);
}

- (void)commitEdits:(id)sender {
    [[self window] makeFirstResponder:nil];
    NSString *values[7];
    for (NSUInteger i = 0; i < [fields count]; i++)
        values[i] = [[[fields objectAtIndex:i] stringValue] stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!values[0].length && !values[1].length && !values[3].length) {
        [self showNotice:@"Enter a name or company."];
        [[self window] makeFirstResponder:[fields firstObject]];
        return;
    }
    ADPerson *person = creating ? [[[ADPerson alloc] init] autorelease] : selection;
    saving = YES;
    NSString *keys[] = {ADFirstNameProperty, ADLastNameProperty, ADJobTitleProperty, ADOrganizationProperty};
    for (NSUInteger i = 0; i < sizeof(keys)/sizeof(*keys); i++)
        if (values[i].length) [person setValue:values[i] forProperty:keys[i]];
        else [person removeValueForProperty:keys[i]];
    setPrimaryText(person, ADEmailProperty, ADEmailWorkLabel, values[4]);
    setPrimaryText(person, ADPhoneProperty, ADPhoneMobileLabel, values[5]);
    if (values[6].length) [person setValue:values[6] forProperty:ADNoteProperty];
    else [person removeValueForProperty:ADNoteProperty];
    if (editFavorite) [person setValue:@"YES" forProperty:FavoriteProperty];
    else [person removeValueForProperty:FavoriteProperty];
    if (photoModified) {
        if (pendingPhotoData) {
            [person setImageData:pendingPhotoData];
            if ([pendingPhotoType length]) [person setValue:pendingPhotoType forProperty:ADImageTypeProperty];
        } else {
            [person removeValueForProperty:ADImageProperty];
            [person removeValueForProperty:ADImageTypeProperty];
        }
    }
    if (creating) {
        if (![book addRecord:person]) {
            saving = NO;
            [self showNotice:@"The address book could not add this contact."];
            return;
        }
        selection = (ADPerson *)[book recordForUniqueId:[person uniqueId]];
    }
    ADPerson *stored = selection;
    for (ADGroup *item in groups) {
        BOOL want = [editGroupIDs containsObject:[item uniqueId]];
        BOOL has = [[[item members] valueForKey:@"uniqueId"] containsObject:[stored uniqueId]];
        if (want && !has) [item addMember:stored];
        else if (!want && has) [item removeMember:stored];
    }
    BOOL saved = [book save];
    saving = NO;
    [search setStringValue:@""];
    [self closeEditForm];
    NSUInteger index = [visible indexOfObjectIdenticalTo:selection];
    if (index != NSNotFound) [self chooseRow:index];
    [self showNotice:saved ? @"Changes saved" : @"The address book could not save these changes."];
    NSLog(@"Contact saved: %@", personName(person));
}

- (void)copyText:(NSString *)text notice:(NSString *)message {
    NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
    [pasteboard declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    if ([pasteboard setString:text forType:NSStringPboardType]) [self showNotice:message];
}

- (void)copyEmail:(id)sender {
    [self copyText:primaryText(selection,ADEmailProperty) notice:@"Email address copied"];
}
- (void)copyPhone:(id)sender {
    [self copyText:primaryText(selection,ADPhoneProperty) notice:@"Phone number copied"];
}

- (void)exportContact:(id)sender {
    if (editing || !selection) return;
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setRequiredFileType:@"vcf"];
    [panel setTitle:[NSString stringWithFormat:@"Export %@", personName(selection)]];
    NSString *dir = [[NSUserDefaults standardUserDefaults] objectForKey:@"ExportDirectory"] ?: NSHomeDirectory();
    NSString *defaultFile = [[personName(selection) stringByReplacingOccurrencesOfString:@"/" withString:@"-"]
        stringByAppendingPathExtension:@"vcf"];
    if ([panel runModalForDirectory:dir file:defaultFile] != NSOKButton) return;
    [[NSUserDefaults standardUserDefaults] setObject:[panel directory] forKey:@"ExportDirectory"];
    NSString *path = [panel filename];
    ADVCFConverter *conv = [[[ADVCFConverter alloc] initForOutput] autorelease];
    [conv storeRecord:selection];
    NSString *vcf = [conv string];
    NSError *err = nil;
    if ([vcf writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err]) {
        [self showNotice:[NSString stringWithFormat:@"Exported %@", [path lastPathComponent]]];
        NSLog(@"Exported vCard: %@", path);
    } else {
        [self showNotice:@"Could not export vCard."];
    }
}

- (BOOL)personHasContent:(ADPerson *)person {
    return property(person, ADFirstNameProperty).length > 0 ||
           property(person, ADLastNameProperty).length > 0 ||
           property(person, ADOrganizationProperty).length > 0 ||
           primaryText(person, ADEmailProperty).length > 0 ||
           primaryText(person, ADPhoneProperty).length > 0;
}

- (void)importVCard:(id)sender {
    if (editing) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:YES];
    [panel setTitle:@"Import vCard"];
    NSString *dir = [[NSUserDefaults standardUserDefaults] objectForKey:@"ImportDirectory"] ?: NSHomeDirectory();
    NSArray *types = [NSArray arrayWithObjects:@"vcf", @"vcard", nil];
    if ([panel runModalForDirectory:dir file:nil types:types] != NSOKButton) return;
    [[NSUserDefaults standardUserDefaults] setObject:[panel directory] forKey:@"ImportDirectory"];

    NSUInteger imported = 0;
    ADPerson *firstImported = nil;
    saving = YES;
    for (NSString *path in [panel filenames]) {
        NSError *err = nil;
        NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&err];
        if (!content) content = [NSString stringWithContentsOfFile:path encoding:NSISOLatin1StringEncoding error:&err];
        if (![content length]) continue;
        ADVCFConverter *conv = [[[ADVCFConverter alloc] initForInput] autorelease];
        [conv useString:content];
        ADRecord *rec = nil;
        while ((rec = [conv nextRecord])) {
            if (![rec isKindOfClass:[ADPerson class]]) continue;
            ADPerson *person = (ADPerson *)rec;
            if (![self personHasContent:person]) continue;
            if (favoritesOnly) [person setValue:@"YES" forProperty:FavoriteProperty];
            if ([book addRecord:person]) {
                ADPerson *stored = (ADPerson *)[book recordForUniqueId:[person uniqueId]];
                if (group && stored) [group addMember:stored];
                if (!firstImported) firstImported = stored;
                imported++;
            }
        }
    }
    BOOL saved = imported ? [book save] : NO;
    saving = NO;
    if (imported && saved) {
        [search setStringValue:@""];
        selection = firstImported;
        [self reloadContacts];
        [self showNotice:[NSString stringWithFormat:@"Imported %lu %@", (unsigned long)imported,
            imported == 1 ? @"contact" : @"contacts"]];
        NSLog(@"Imported vCard: %lu contacts", (unsigned long)imported);
    } else if (!imported) {
        [self showNotice:@"No contacts found in vCard."];
    } else {
        [self showNotice:@"Could not save imported contacts."];
    }
}

- (void)connectMenu:(NSMenu *)menu {
    for (NSMenuItem *item in [menu itemArray]) {
        if ([item hasSubmenu]) [self connectMenu:[item submenu]];
        SEL action = [item action];
        if (!action) continue;
        if (sel_isEqual(action,@selector(doEditPerson:)) ||
            sel_isEqual(action,@selector(doTogglePersonEditable:))) {
            [item setTarget:self];
            [item setAction:@selector(beginEdit:)];
        } else if (sel_isEqual(action,@selector(doCreatePerson:))) {
            [item setTarget:self];
            [item setAction:@selector(beginNew:)];
        } else if (sel_isEqual(action,@selector(doDeletePerson:))) {
            [item setTarget:self];
            [item setAction:@selector(deleteSelectedContact:)];
        } else if (sel_isEqual(action,@selector(doExportPerson:))) {
            [item setTarget:self];
            [item setAction:@selector(exportContact:)];
        } else if (sel_isEqual(action,@selector(doImportPerson:))) {
            [item setTarget:self];
            [item setAction:@selector(importVCard:)];
        } else if (sel_isEqual(action,@selector(doCreateGroup:))) {
            [item setTarget:self];
            [item setAction:@selector(beginNewGroup:)];
        }
    }
}
@end

@interface ContactsDemo : NSObject
@end

@implementation ContactsDemo
- (id)init {
    if ((self = [super init]))
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(started:)
                             name:NSApplicationDidFinishLaunchingNotification object:nil];
    return self;
}
- (void)started:(NSNotification *)notification {
    [self performSelector:@selector(install) withObject:nil afterDelay:.15];
}
- (void)install {
    id controller = [NSApp delegate];
    NSBrowser *browser = [controller valueForKey:@"groupsBrowser"];
    NSWindow *window = [browser window];
    if (!window) return;
    if (getenv("LUMEN_NATIVE")) [window orderOut:nil];
    NSRect screen = [[window screen] visibleFrame];
    CGFloat width = MIN(1116, NSWidth(screen)-36), height = MIN(704, NSHeight(screen)-74);
    [window setContentMinSize:NSMakeSize(950,480)];
    [window setContentSize:NSMakeSize(width,height)];
    [window center];
    NSView *root = [window contentView];
    for (NSView *view in [root subviews]) [view setHidden:YES];
    ContactsSurface *surface = [[[ContactsSurface alloc] initWithFrame:[root bounds]] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:surface];
    [surface installWithController:controller];
    [surface connectMenu:[NSApp mainMenu]];
    [window makeFirstResponder:surface];
    [LMGoogleView install:@"contacts" title:@"Google Contacts"];
    [LMHeaderClass() attachTo:surface title:@"Contacts" menuX:180];
    [window makeKeyAndOrderFront:nil];
    NSLog(@"Contacts demo ready");
}
@end
