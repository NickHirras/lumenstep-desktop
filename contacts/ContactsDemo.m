// SPDX-License-Identifier: GPL-2.0-or-later
// Alternate window presentation for Debian AddressManager 0.5.
#import <AppKit/AppKit.h>
#import <Addresses/Addresses.h>
#import "../kit/LumenKit.h"
#import "../kit/GoogleView.h"

enum { SidebarWidth = 201, ListWidth = 284, ToolbarHeight = 64 };
static const int ink = 0x20242c, muted = 0x676f7e, blue = 0x1569df, hair = 0xe3e7ee;

@interface NSObject (AddressManagerController)
- (void)selectGroup:(ADGroup *)group;
- (void)selectPerson:(ADPerson *)person;
- (void)doExportPerson:(id)sender;
@end

static NSString *property(ADRecord *record, NSString *key) {
    id value = [record valueForProperty:key];
    return [value isKindOfClass:[NSString class]] ? value : @"";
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

typedef NS_ENUM(NSInteger, Glyph) {
    Book, Group, Heart, PersonIcon, SearchIcon, Plus, Pencil, CopyIcon, ExportIcon, CloseIcon
};

static void glyph(Glyph kind, CGFloat x, CGFloat y, int color) {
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
        case CloseIcon:
            MOVE(5.5,5.5); LINE(13.5,13.5); MOVE(13.5,5.5); LINE(5.5,13.5); break;
    }
    [line stroke];
#undef MOVE
#undef LINE
#undef OVAL
#undef RECT
}

static void avatar(ADPerson *person, CGFloat x, CGFloat y, CGFloat diameter) {
    NSString *name = personName(person);
    NSArray *parts = [name componentsSeparatedByString:@" "];
    NSMutableString *initials = [NSMutableString string];
    for (NSString *part in parts) {
        if ([part length] && [initials length] < 2)
            [initials appendString:[[part substringWithRange:[part rangeOfComposedCharacterSequenceAtIndex:0]] uppercaseString]];
    }
    int accents[][2] = {{0xdeebff,0x3562b2}, {0xe8e2f8,0x7351a6},
                        {0xd8eeeb,0x347f77}, {0xf6e4d7,0x985b36}, {0xf1e1eb,0x965981}};
    NSUInteger index = [name isEqual:@"Avery Morgan"] ? 0 : [name hash] % 5;
    NSRect frame = NSMakeRect(x, y, diameter, diameter);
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

@interface ContactButton : NSButton {
    Glyph icon;
    BOOL iconOnly;
    BOOL prominent;
}
- (void)setIcon:(Glyph)value only:(BOOL)only prominent:(BOOL)primary;
@end

@implementation ContactButton
- (BOOL)isFlipped { return YES; }
- (void)setIcon:(Glyph)value only:(BOOL)only prominent:(BOOL)primary {
    icon = value;
    iconOnly = only;
    prominent = primary;
}
- (void)drawRect:(NSRect)dirty {
    NSRect frame = [self bounds];
    BOOL down = [[self cell] isHighlighted];
    int fill = prominent ? (down ? 0x1058cd : 0x2375ee) : (down ? 0xe5ebf3 : 0xf6f8fb);
    LMFill(frame, prominent ? fill : 0xe0e5ec, 7);
    LMFill(NSInsetRect(frame, 1, 1), fill, 6);
    int color = prominent ? 0xffffff : 0x4a586d;
    CGFloat x = iconOnly ? (NSWidth(frame)-19)/2 : 10;
    glyph(icon, x, (NSHeight(frame)-19)/2, color);
    if (!iconOnly) LMLabel([self title], x+24, (NSHeight(frame)-17)/2, NSWidth(frame)-x-28, 13, YES, color);
}
@end

@interface ContactsSurface : NSView {
    ADAddressBook *book;
    id controller;
    ADGroup *group;
    ADPerson *selection;
    NSArray *groups, *visible;
    NSMutableArray *rowPositions;
    NSTextField *search;
    NSScrollView *listScroll;
    NSView *list;
    ContactButton *add, *edit, *exportButton, *copyEmail, *copyPhone, *cancel, *done;
    NSMutableArray *fields;
    BOOL editing, creating, saving;
    NSString *notice;
}
- (void)installWithController:(id)value;
- (void)chooseRow:(NSInteger)index;
- (void)moveSelection:(NSInteger)delta;
- (void)cancelEdit:(id)sender;
- (void)renderList;
- (void)reloadContacts;
- (void)listClick:(NSPoint)point;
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
        if (key == 27 && editing) {
            [self cancelEdit:nil];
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
    [notice release];
    [super dealloc];
}

- (void)installWithController:(id)value {
    controller = value;
    book = [ADAddressBook sharedAddressBook];
    rowPositions = [NSMutableArray new];
    fields = [NSMutableArray new];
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
    edit = button(self, @"Edit", Pencil, NO, NO, @selector(beginEdit:));
    exportButton = button(self, @"Export vCard", ExportIcon, YES, NO, @selector(exportContact:));
    copyEmail = button(self, @"Copy email address", CopyIcon, YES, NO, @selector(copyEmail:));
    copyPhone = button(self, @"Copy phone number", CopyIcon, YES, NO, @selector(copyPhone:));
    done = button(self, @"Done", Book, NO, YES, @selector(commitEdits:));
    cancel = button(self, @"Cancel", CloseIcon, NO, NO, @selector(cancelEdit:));
    [self reloadContacts];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bookChanged:)
                                                 name:ADDatabaseChangedNotification object:nil];
}

- (void)bookChanged:(NSNotification *)notification {
    if (!saving) [self performSelector:@selector(reloadContacts) withObject:nil afterDelay:0];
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
    [edit setFrame:NSMakeRect(width-115, 89, 75, 30)];
    [exportButton setFrame:NSMakeRect(width-155, 89, 32, 30)];
    [copyEmail setFrame:NSMakeRect(width-72, 244, 31, 29)];
    [copyPhone setFrame:NSMakeRect(width-72, 311, 31, 29)];
    [cancel setFrame:NSMakeRect(detail+40, height-66, 92, 32)];
    [done setFrame:NSMakeRect(width-126, height-66, 86, 32)];
    [edit setHidden:editing || !selection || [selection readOnly]];
    [exportButton setHidden:editing || !selection];
    [copyEmail setHidden:editing || ![primaryText(selection, ADEmailProperty) length]];
    [copyPhone setHidden:editing || ![primaryText(selection, ADPhoneProperty) length]];
    [cancel setHidden:!editing];
    [done setHidden:!editing];
    for (NSUInteger i = 0; i < [fields count]; i++)
        [[fields objectAtIndex:i] setFrame:NSMakeRect(detail+151, 146+i*53, width-detail-191, 30)];
    [self setNeedsDisplay:YES];
    [list setNeedsDisplay:YES];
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
    NSArray *all = group ? [group members] : [book people];
    NSMutableArray *results = [NSMutableArray array];
    NSString *query = [[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    for (ADPerson *person in all) {
        NSString *details = [NSString stringWithFormat:@"%@ %@ %@ %@ %@", personName(person),
            property(person, ADOrganizationProperty), property(person, ADJobTitleProperty),
            [multiEntries(person, ADEmailProperty) componentsJoinedByString:@" "],
            [multiEntries(person, ADPhoneProperty) componentsJoinedByString:@" "]];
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
    [[listScroll contentView] scrollToPoint:NSZeroPoint];
    [self reloadContacts];
}

- (void)renderList {
    CGFloat width = NSWidth([list bounds]);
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
        if (person == selection) LMFill(NSMakeRect(9,y,width-18,47), 0xeaf2ff, 7);
        avatar(person, 17, y+8, 31);
        LMLabel(name, 58, y+7, width-70, 14, YES, person == selection ? 0x1d5fb8 : ink);
        NSString *subtitle = property(person, ADOrganizationProperty);
        LMLabel(subtitle, 58, y+26, width-70, 11.5, NO, muted);
    }
    if (![visible count]) LMLabel([search stringValue].length ? @"No matching contacts" : @"No contacts", 19, 16, width-38, 14, NO, muted);
}

- (void)chooseRow:(NSInteger)index {
    if (editing || index < 0 || index >= [visible count]) return;
    selection = [visible objectAtIndex:index];
    [notice release];
    notice = nil;
    [controller selectPerson:selection];
    [list scrollRectToVisible:NSMakeRect(0,[[rowPositions objectAtIndex:index] doubleValue]-20,1,70)];
    [self layoutControls];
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
    if (editing || point.x < 10 || point.x >= SidebarWidth-10 || point.y < 108) return;
    NSInteger index = (NSInteger)(point.y-108)/43;
    if (index > [groups count]) return;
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
    LMLabel(@"Local address book", 19, 83, 160, 11.5, YES, muted);
    for (NSUInteger index = 0; index <= [groups count]; index++) {
        ADGroup *item = index ? [groups objectAtIndex:index-1] : nil;
        CGFloat y = 108+index*43;
        NSString *name = item ? property(item, ADGroupNameProperty) : @"All Contacts";
        BOOL active = item == group;
        if (active) LMFill(NSMakeRect(10,y,SidebarWidth-20,37), 0xdfeaff, 8);
        glyph(!item ? Book : [name isEqual:@"Family"] ? PersonIcon : [name isEqual:@"Friends"] ? Heart : Group,
              19, y+9, active ? blue : 0x65758a);
        LMLabel(name, 47, y+10, 119, 13, active, active ? 0x194e99 : 0x354256);
        NSUInteger count = item ? [[item members] count] : [[book people] count];
        NSString *number = [NSString stringWithFormat:@"%lu",(unsigned long)count];
        LMLabel(number, SidebarWidth-41, y+10, 24, 12, NO, active ? 0x3561a2 : 0x687589);
    }
}

- (void)drawCardAt:(CGFloat)x width:(CGFloat)width {
    if (editing) {
        LMLabel(creating ? @"New contact" : @"Edit contact", x, 93, width, 25, YES, ink);
        NSString *labels[] = {@"First name", @"Last name", @"Job title", @"Company", @"Email", @"Phone", @"Notes"};
        for (NSUInteger i = 0; i < [fields count]; i++)
            LMLabel(labels[i], x, 151+i*53, 105, 13, NO, muted);
        if (notice) LMLabel(notice, x, NSHeight([self bounds])-120, width, 13, NO, 0xb0393d);
        return;
    }
    if (!selection) {
        LMLabel(@"No contact selected", x, 97, width, 24, YES, ink);
        return;
    }
    avatar(selection, x, 101, 80);
    LMLabel(personName(selection), x+99, 106, width-100, 27, YES, ink);
    NSString *work = property(selection, ADJobTitleProperty);
    if (!work.length) work = property(selection, ADOrganizationProperty);
    LMLabel(work, x+100, 145, width-100, 14, NO, muted);
    if (![work isEqual:property(selection, ADOrganizationProperty)])
        LMLabel(property(selection, ADOrganizationProperty), x+100, 166, width-100, 13, NO, muted);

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
    if ([memberships count]) {
        LMLabel(@"Lists", x, y, width, 12, YES, muted);
        CGFloat chipX = x;
        for (ADGroup *membership in memberships) {
            NSString *name = property(membership, ADGroupNameProperty);
            CGFloat chipWidth = MIN(130, 22 + [name sizeWithAttributes:
                [NSDictionary dictionaryWithObject:LMFont(12,YES) forKey:NSFontAttributeName]].width);
            if (chipX+chipWidth > x+width) break;
            LMFill(NSMakeRect(chipX,y+23,chipWidth,25), 0xeaf1fc, 7);
            LMLabel(name, chipX+11, y+27, chipWidth-20, 12, YES, 0x3d6299);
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
    LMLabel(group ? property(group,ADGroupNameProperty) : @"All Contacts",
            SidebarWidth+18, 77, ListWidth-36, 18, YES, ink);
    NSString *count = [NSString stringWithFormat:@"%lu %@", (unsigned long)[visible count],
        [visible count] == 1 ? @"contact" : @"contacts"];
    LMLabel(count, SidebarWidth+19, 100, ListWidth-38, 11.5, NO, muted);
    [self drawCardAt:detail+40 width:width-detail-80];
    if (notice && !editing) LMLabel(notice, detail+40, height-35, width-detail-80, 12, YES, muted);
}

- (void)showNotice:(NSString *)message {
    [notice release];
    notice = [message copy];
    [self setNeedsDisplay:YES];
}

- (void)showEditForm {
    editing = YES;
    [self showNotice:nil];
    [search setEnabled:NO];
    [add setEnabled:NO];
    ADPerson *person = creating ? nil : selection;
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
        [self addSubview:field];
        [fields addObject:field];
    }
    for (NSUInteger i = 1; i < [fields count]; i++)
        [[fields objectAtIndex:i-1] setNextKeyView:[fields objectAtIndex:i]];
    [[fields lastObject] setNextKeyView:[fields firstObject]];
    [self layoutControls];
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
    if (creating) {
        if (![book addRecord:person]) {
            saving = NO;
            [self showNotice:@"The address book could not add this contact."];
            return;
        }
        selection = (ADPerson *)[book recordForUniqueId:[person uniqueId]];
        if (group) [group addMember:selection];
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
    [controller doExportPerson:sender];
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
    [window setContentMinSize:NSMakeSize(950,650)];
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
