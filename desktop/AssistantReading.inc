// SPDX-License-Identifier: GPL-2.0-or-later
// Links and pictures in what an agent wrote. One AssistantReading belongs to each conversation view.
//
// A reply is text from a model. Nothing in it is followed or shown because it says so:
//  - A link says where it leads before it is followed, on hover and on focus. One that shows an address
//    and leads to another is asked about first, and anything but the web, mail and files is refused.
//  - A path in code or in a sentence is a link only once the broker has found it. The broker opens files
//    and refuses the places where keys are kept. See assistant_links.py.
//  - A picture is read only after the broker has called it one, on a thread of its own, and is kept at the
//    size it is shown. Nothing is fetched. A picture from the web is a link.
//
// Its feed calls -invalidate before it lets go. A thread that reads a picture, a delayed note and an app that is
// still opening all keep the reader for a while longer, and come back to nothing.

#include <malloc.h>

static const NSTimeInterval AssistantLookAgain = 1.5;      // a path is asked about again after this, when the feed is laid out
static const NSTimeInterval AssistantStillWritten = 10;    // a picture that changed this recently may be half there
static const CGFloat AssistantReadingLane = 680;           // the widest a reply is set
static const off_t AssistantPictureFile = 64 * 1024 * 1024;
static const size_t AssistantPictureHead = 256 * 1024;     // of a file, which says how large its picture is
static const NSUInteger AssistantPictureMemory = 48 * 1024 * 1024;   // for pictures that are out of sight
static const NSUInteger AssistantLookMost = 200, AssistantLooksAtOnce = 4;   // paths in one question, as assistant_links.py takes them

static CGFloat assistantReadingScale(void) {
    return MAX(1, MIN(2, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
}

@protocol AssistantReadingOwner
- (CGFloat)headerInset;
- (NSDictionary *)currentThread;
- (void)rebuildFeedFromThread:(NSDictionary *)t;
- (void)returnToComposer;
- (NSRect)coveredPartOf:(NSView *)feed;   // by the button that leads to the latest words
@end

// Where a link leads, or why it was not followed, beside the link itself.
@interface AssistantLinkNote : NSView {
@public
    LumenMarkdownFlow *flow;
    BOOL warns;
}
- (void)say:(NSString *)text warning:(BOOL)warning near:(NSRect)link in:(NSView *)feed clearOf:(NSRect)covered;
@end
@implementation AssistantLinkNote
- (void)dealloc { [flow release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (void)say:(NSString *)text warning:(BOOL)warning near:(NSRect)link in:(NSView *)feed clearOf:(NSRect)covered {
    warns = warning;
    CGFloat scale = assistantReadingScale(), lead = warns ? LMSizeIcon + LMSpace2 : 0;
    NSRect seen = [feed visibleRect];
    CGFloat most = MIN(LMSizeToast * scale, NSWidth(seen) - 2 * LMSpace2) - 2 * LMSpace3 - lead;
    if ([text length] > 400) text = [[text substringToIndex:400] stringByAppendingString:@"…"];
    [flow release];
    flow = [[LumenMarkdownFlow alloc] initWithText:[[[NSAttributedString alloc] initWithString:markdownBreakable(text, 24)
        attributes:[NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeCaptionSize * scale, NO), NSFontAttributeName,
            LMColorInk(), NSForegroundColorAttributeName, nil]] autorelease] width:MAX(60, most)];
    NSSize size = [flow size];
    size.width = size.width + lead + 2 * LMSpace3;
    size.height = MAX(size.height, warns ? LMSizeIcon : 0) + 2 * LMSpace2;
    NSRect place = { { NSMinX(link), NSMaxY(link) + LMSpace1 }, size };
    place.origin.x = MAX(NSMinX(seen) + LMSpace2, MIN(NSMinX(place), NSMaxX(seen) - LMSpace2 - size.width));
    if (NSMaxY(place) > NSMaxY(seen) || NSIntersectsRect(place, covered)) {
        // Above the link when there is no room below it, and over a picture that fills the view.
        CGFloat above = NSMinY(link) - LMSpace1 - size.height, end = NSMaxY(seen) - LMSpace1;
        if (NSMaxX(place) > NSMinX(covered) && NSHeight(covered) > 0) end = NSMinY(covered) - LMSpace1;
        place.origin.y = above >= NSMinY(seen) ? above : MAX(NSMinY(seen), end - size.height);
    }
    if ([self superview]) [[self superview] setNeedsDisplayInRect:[self frame]];
    [self setFrame:NSIntegralRect(place)];
    [feed addSubview:self positioned:NSWindowAbove relativeTo:nil];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 0.5, 0.5)
        xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.controlBg) setFill];
    [plate fill];
    [LMRawColor(warns ? p.warning : p.borderStrong) setStroke];
    [plate stroke];
    if (warns) LMDrawIcon(LMIconWarning, NSMakeRect(LMSpace3, LMSpace2, LMSizeIcon, LMSizeIcon), LMRawColor(p.warning), NO);
    [flow drawAtPoint:NSMakePoint(LMSpace3 + (warns ? LMSizeIcon + LMSpace2 : 0), LMSpace2) links:NO];
}
@end

// One link or picture, over the words that show it. The pointer belongs to the conversation, which selects text
// through it. This is where the keyboard and a screen reader find it.
@interface AssistantLinkView : NSView {
@public
    AssistantReading *reading;   // not retained, its owner. nil once the link has gone.
    LumenMarkdownSpot *spot;
    LMLink *link;
}
- (NSRect)firstRect;   // in the conversation
@end

// Where the links of one message were in its words. The view of a link stays for as long as the link does. One that has
// gone, also when another link to the same place is left, has no reader any more.
@interface AssistantLinkPlaces : NSObject {
@public
    NSString *words;
    NSMutableDictionary *views;   // the place of its first character to an AssistantLinkView
}
- (AssistantLinkView *)viewOf:(LumenMarkdownSpot *)spot in:(NSString *)now to:(LMLink *)link head:(NSUInteger)head tail:(NSUInteger)tail;
@end

// A picture file that this conversation shows, in one place or in several.
@interface AssistantPicture : NSObject {
@public
    NSString *path, *real, *mark;   // as the reply has it, where that leads now, and which state of which file it is
    NSSize size;                    // in pixels, once its head has been read
    NSImage *image;                 // as large as it is shown, while it is near what is on screen
    NSUInteger bytes;               // the memory of that
    NSString *problem;
    BOOL looked, busy, waits, old;  // its size was read; a thread is at it; it is looked at again soon; `image` is of the state before
    int tries;
    NSMutableArray *cells;
}
@end
@implementation AssistantPicture
- (id)init { if ((self = [super init])) cells = [NSMutableArray new]; return self; }
- (void)dealloc { [path release]; [real release]; [mark release]; [image release]; [problem release]; [cells release]; [super dealloc]; }
@end

// A reply as it was made for the last layout, for the next one.
@interface AssistantReadText : NSObject {
@public
    NSAttributedString *text;
    NSMutableSet *paths;       // what was asked about for it
    NSMutableArray *cells;     // its pictures
    BOOL taken;                // it is in this layout. The same words a second time are made again.
}
@end
@implementation AssistantReadText
- (void)dealloc { [text release]; [paths release]; [cells release]; [super dealloc]; }
@end

@interface AssistantReading : NSObject <LumenMarkdownPictures> {
@public
    AssistantFeedView *feed;     // not retained, its owner. nil once that is gone.
    NSString *folder, *threadID;
    NSMutableDictionary *facts;      // path to what the broker found there, and when it was asked
    NSMutableSet *wanted, *asked;    // paths to ask about, and those on their way
    NSMutableDictionary *lookups;    // the number of a question to its paths
    NSMutableSet *slow;              // questions that nobody waits for any more. An answer is still welcome.
    NSMutableDictionary *texts;      // Markdown to AssistantReadText
    AssistantReadText *making;
    NSData *texture;                 // the palette and the size of text they were made for
    NSMutableDictionary *pictures;   // path to AssistantPicture
    NSMutableSet *used;              // pictures in this layout
    NSArray *framed;                 // views of pictures
    NSUInteger readers;
    BOOL scrolling, inSight;         // inSight: the link with the keyboard was on screen before this layout
    NSMutableDictionary *places;     // message to AssistantLinkPlaces
    NSArray *order;                  // every AssistantLinkView, as they are read
    AssistantLinkView *hovered, *pressed, *noted;
    AssistantLinkNote *note;
    BOOL noteStays, relayout;
    NSInteger opening;               // the request that waits for an app
    AssistantLinkView *openingFrom;  // its link
    AssistantLinkView *reviewed;     // the link that the person is asked about
}
- (id)initWithFeed:(AssistantFeedView *)view;
- (void)invalidate;                              // before the feed lets go of this
- (void)beginThread:(NSDictionary *)thread;      // before the feed is laid out
- (NSAttributedString *)textFor:(NSString *)raw;
- (void)placeLinks;                              // after it
- (void)scrolled;
- (void)keepFocusInSight;                        // after the feed was laid out and scrolled
- (BOOL)reply:(NSDictionary *)reply;
- (AssistantLinkView *)viewAt:(NSPoint)point;
- (void)follow:(AssistantLinkView *)view;
- (void)copyLink:(AssistantLinkView *)view;
- (void)showDestinationOf:(AssistantLinkView *)view;
- (void)hideNote;
- (NSString *)destinationOf:(AssistantLinkView *)view warning:(BOOL *)warning;
- (void)trackPointer:(NSEvent *)event;
- (AssistantLinkView *)focused;                  // the link that has the keyboard, or nil
- (void)goOnFrom:(NSPoint)point back:(BOOL)back;  // Tab in the conversation's text
- (void)placeNote;                               // again, after a scroll or a layout
- (void)layOutAgain;
- (void)show:(AssistantPicture *)picture in:(LumenMarkdownPictureCell *)cell;
- (void)readNext;
- (void)open:(AssistantLinkView *)view;
- (void)opened:(NSDictionary *)reply;
@end

static AssistantReading *assistantReader;
static NSInteger assistantNearestFirst(id a, id b, void *far) {
    NSNumber *none = [NSNumber numberWithDouble:1e9];
    return [[(NSDictionary *)far objectForKey:a] ?: none compare:[(NSDictionary *)far objectForKey:b] ?: none];
}   // the conversation that is being laid out

static NSAttributedString *assistantReplyText(NSString *raw) {
    return assistantReader ? [assistantReader textFor:raw] : renderMarkdownAs(raw, assistantReadingScale(), nil);
}

static NSString *assistantFileName(NSString *path) {
    return [[path lastPathComponent] length] ? [path lastPathComponent] : path;
}

@implementation AssistantLinkView
- (void)dealloc { [spot release]; [link release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)canBecomeKeyView { return ![self isHiddenOrHasHiddenAncestor]; }
- (BOOL)becomeFirstResponder {
    [self setNeedsDisplay:YES];
    [reading showDestinationOf:self];
    return YES;
}
- (BOOL)resignFirstResponder {
    [self setNeedsDisplay:YES];
    if (reading && reading->noted == self) [reading hideNote];
    return YES;
}
- (NSRect)firstRect { return [[spot->rects objectAtIndex:0] rectValue]; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    if ([[self window] firstResponder] != self || ![[self window] isKeyWindow]) return;
    [LMRawColor(LMPaletteCurrent().accentFocus) setStroke];
    for (NSValue *each in spot->rects) {
        NSRect r = NSOffsetRect([each rectValue], -NSMinX([self frame]), -NSMinY([self frame]));
        CGFloat out = LMStrokeFocusGap + LMStrokeFocus / 2.0;
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, -out, -out + 1)
            xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }
}
- (void)keyDown:(NSEvent *)event {
    NSString *typed = [event charactersIgnoringModifiers];
    unichar c = [typed length] ? [typed characterAtIndex:0] : 0;
    BOOL plain = !([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask));
    if (!reading) return;
    if (plain && (c == '\r' || c == '\n' || c == NSEnterCharacter || c == ' ')) {
        if (![event isARepeat]) [reading follow:self];
    } else if (plain && c == 27) [(id<AssistantReadingOwner>)[[self window] delegate] returnToComposer];
    else if (!plain && (c == 'c' || c == 'C') && ![reading->feed->selection length]) [reading copyLink:self];
    else if (plain && (c == '\t' || c == NSBackTabCharacter)) {
        if (c == NSBackTabCharacter || ([event modifierFlags] & NSShiftKeyMask)) [[self window] selectPreviousKeyView:self];
        else [[self window] selectNextKeyView:self];
    } else [super keyDown:event];   // Page Up and Page Down scroll the conversation.
}
- (void)openLink:(id)sender { (void)sender; [reading follow:self]; }
- (void)copyLink:(id)sender { (void)sender; [reading copyLink:self]; }
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    (void)event;
    return reading ? [reading->feed menuForLink:self] : nil;
}
- (NSRect)lumenContextMenuAnchor { return NSOffsetRect([self firstRect], -NSMinX([self frame]), -NSMinY([self frame])); }
- (NSString *)accessibilityLabel {
    if (spot->picture) return [spot->picture name];
    return [spot->link->text length] ? spot->link->text : [link address];
}
- (NSString *)accessibilityHelp { return [reading destinationOf:self warning:NULL]; }
- (NSString *)accessibilityRole { return spot->picture ? NSAccessibilityImageRole : NSAccessibilityLinkRole; }
- (BOOL)accessibilityPerformPress { [reading follow:self]; return YES; }
@end

@implementation AssistantLinkPlaces
- (id)init { if ((self = [super init])) views = [NSMutableDictionary new]; return self; }
- (void)dealloc { [words release]; [views release]; [super dealloc]; }
// The view that this link had, when the words around it stayed: it is in the `head` or the `tail` that both texts share.
- (AssistantLinkView *)viewOf:(LumenMarkdownSpot *)spot in:(NSString *)now to:(LMLink *)link head:(NSUInteger)head tail:(NSUInteger)tail {
    NSUInteger at = spot->words.location;
    if (at + tail >= [now length]) at = at + [words length] - [now length];
    else if (NSMaxRange(spot->words) > head) return nil;
    AssistantLinkView *view = [views objectForKey:[NSNumber numberWithUnsignedInteger:at]];
    return view && view->spot->words.length == spot->words.length && !view->spot->picture == !spot->picture &&
        [[view->link address] isEqual:[link address]] ? view : nil;
}
@end
// How much two texts share from their beginning, and of the rest from their end.
static void assistantShared(NSString *a, NSString *b, NSUInteger *head, NSUInteger *tail) {
    NSUInteger most = MIN([a length], [b length]);
    *head = most; *tail = 0;
    if ([a isEqual:b]) return;
    NSMutableData *one = [NSMutableData dataWithLength:2 * [a length] + 2], *two = [NSMutableData dataWithLength:2 * [b length] + 2];
    const unichar *x = [one bytes], *y = [two bytes];
    [a getCharacters:[one mutableBytes] range:NSMakeRange(0, [a length])];
    [b getCharacters:[two mutableBytes] range:NSMakeRange(0, [b length])];
    for (*head = 0; *head < most && x[*head] == y[*head];) ++*head;
    while (*tail < most - *head && x[[a length] - 1 - *tail] == y[[b length] - 1 - *tail]) ++*tail;
}

@implementation AssistantReading
- (id)initWithFeed:(AssistantFeedView *)view {
    if (!(self = [super init])) return nil;
    feed = view;
    facts = [NSMutableDictionary new];
    wanted = [NSMutableSet new];
    asked = [NSMutableSet new];
    lookups = [NSMutableDictionary new];
    slow = [NSMutableSet new];
    texts = [NSMutableDictionary new];
    pictures = [NSMutableDictionary new];
    used = [NSMutableSet new];
    places = [NSMutableDictionary new];
    note = [[AssistantLinkNote alloc] initWithFrame:NSZeroRect];
    // A whole picture's memory goes back to the system once it has been made smaller. The heap of each
    // reading thread would keep it, many times what is shown.
    mallopt(M_MMAP_THRESHOLD, 1024 * 1024);
    return self;
}
- (void)invalidate {
    feed = nil;
    if (assistantReader == self) assistantReader = nil;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    for (AssistantLinkView *view in order) view->reading = nil;
    hovered = pressed = noted = nil;
    // Views belong to this thread. The last to let go of the reader may be another one.
    [places removeAllObjects];
    [openingFrom release]; openingFrom = nil;
    [reviewed release]; reviewed = nil;
    [order release]; order = nil;
    [framed release]; framed = nil;
    [note release]; note = nil;
    [texts removeAllObjects];
    [pictures removeAllObjects];
    [wanted removeAllObjects];
    [lookups removeAllObjects];
    opening = 0;
}
- (void)dealloc {
    [folder release]; [threadID release]; [facts release]; [wanted release]; [asked release]; [lookups release]; [slow release];
    [texts release]; [texture release]; [pictures release]; [used release]; [framed release]; [places release]; [order release];
    [note release]; [openingFrom release]; [reviewed release];
    [super dealloc];
}
- (AssistantLinkView *)focused {
    id focus = [[feed window] firstResponder];
    return [focus isKindOfClass:[AssistantLinkView class]] && [focus superview] == feed ? focus : nil;
}
- (id<AssistantReadingOwner>)owner { return (id<AssistantReadingOwner>)[[feed window] delegate]; }

// --- What the text names ---

- (void)beginThread:(NSDictionary *)thread {
    AssistantLinkView *focus = [self focused];
    if (focus && NSIntersectsRect([focus firstRect], [[feed enclosingScrollView] documentVisibleRect])) inSight = YES;
    assistantReader = self;
    NSString *tid = dictStr(thread, @"id");
    if (![tid isEqual:threadID]) {
        [threadID release]; threadID = [tid copy];
        [self hideNote];
        opening = 0;
        [wanted removeAllObjects];
        [asked removeAllObjects];
        [lookups removeAllObjects];
        [slow removeAllObjects];
        [texts removeAllObjects];
    }
    NSString *cwd = dictStr(thread, @"cwd");
    if (![cwd length]) cwd = [[dictArr(thread, @"attached_folders") firstObject] description];
    if (![cwd length]) cwd = nil;
    struct { LMPalette palette; CGFloat scale; } now;
    memset(&now, 0, sizeof now);
    now.palette = LMPaletteCurrent();
    now.scale = assistantReadingScale();
    NSData *look = [NSData dataWithBytes:&now length:sizeof now];
    if (![look isEqual:texture] || (cwd != folder && ![cwd isEqual:folder])) [texts removeAllObjects];
    [texture release]; texture = [look copy];
    [folder release]; folder = [cwd copy];
    [used removeAllObjects];
    for (AssistantPicture *picture in [pictures allValues]) [picture->cells removeAllObjects];
    for (AssistantReadText *text in [texts allValues]) text->taken = NO;
}
// What was made with something else at this path is made again.
- (void)forgetTextsWith:(NSString *)path {
    for (NSString *raw in [texts allKeys])
        if ([((AssistantReadText *)[texts objectForKey:raw])->paths containsObject:path]) [texts removeObjectForKey:raw];
}
// What is at a path, or nil until the broker has said. Asks again when the last answer is not new.
- (NSDictionary *)factAt:(NSString *)path {
    NSDictionary *fact = [facts objectForKey:path];
    double now = [NSDate timeIntervalSinceReferenceDate];
    if (making) [making->paths addObject:path];
    if (!fact || now - [[fact objectForKey:@"asked"] doubleValue] > AssistantLookAgain) [wanted addObject:path];
    return fact;
}
// Relayouts during a stream want the same paths each time, so each is asked about once at a time. A long reply can
// name thousands: they go in questions of the size the broker takes, a few at once and the rest as answers come.
- (void)askAboutPlaces {
    static NSInteger serial;
    [wanted minusSet:asked];
    while ([wanted count] && [threadID length] && [lookups count] - [slow count] < AssistantLooksAtOnce) {
        NSArray *paths = [wanted allObjects];
        if ([paths count] > AssistantLookMost) paths = [paths subarrayWithRange:NSMakeRange(0, AssistantLookMost)];
        NSSet *batch = [NSSet setWithArray:paths];
        NSNumber *request = [NSNumber numberWithInteger:++serial];
        [wanted minusSet:batch];
        [asked unionSet:batch];
        [lookups setObject:batch forKey:request];
        [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:@"look_at_links", @"op",
            threadID, @"thread_id", paths, @"paths", request, @"request", nil]];
        [self performSelector:@selector(lookIsSlow:) withObject:request afterDelay:30];
    }
}
// A drive that does not answer holds nobody else up, and may be asked about again.
- (void)lookIsSlow:(NSNumber *)request {
    if (![lookups objectForKey:request]) return;
    [slow addObject:request];
    [asked minusSet:[lookups objectForKey:request]];
    [self askAboutPlaces];
}
- (void)looked:(NSDictionary *)reply {
    NSNumber *request = [NSNumber numberWithInteger:dictInt(reply, @"request")];
    NSSet *batch = [[[lookups objectForKey:request] retain] autorelease];
    if (!batch) return;   // for another window, or for a conversation that has been left
    [lookups removeObjectForKey:request];
    [slow removeObject:request];
    [asked minusSet:batch];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(lookIsSlow:) object:request];
    NSDictionary *found = dictBool(reply, @"ok") ? dictSub(reply, @"found") : nil;
    BOOL changed = NO;
    for (NSString *path in found) {
        NSMutableDictionary *fact = [[dictSub(found, path) mutableCopy] autorelease];
        if (!fact || ![batch containsObject:path]) continue;
        NSDictionary *old = [facts objectForKey:path];
        for (NSString *part in [NSArray arrayWithObjects:@"kind", @"path", @"mark", nil])
            if (![[old objectForKey:part] ?: @"" isEqual:[fact objectForKey:part] ?: @""]) {
                changed = YES;
                [self forgetTextsWith:path];
                break;
            }
        [fact setObject:[NSNumber numberWithDouble:[NSDate timeIntervalSinceReferenceDate]] forKey:@"asked"];
        [facts setObject:fact forKey:path];
    }
    if (changed) [self layOutAgain];
    [self askAboutPlaces];
}
// Paths in code and in sentences that name something that is there.
- (void)markPlacesIn:(NSMutableAttributedString *)text {
    static NSCharacterSet *space, *around;
    if (!space) {
        space = [[NSCharacterSet whitespaceAndNewlineCharacterSet] retain];
        around = [[NSCharacterSet characterSetWithCharactersInString:@"\"'“”‘’()[]{},;!?*"] retain];
    }
    NSString *string = [text string];
    NSRange all = NSMakeRange(0, [string length]), run;
    for (NSUInteger i = 0; i < all.length; i = NSMaxRange(run)) {
        id chip = [text attribute:LumenMDChip atIndex:i longestEffectiveRange:&run inRange:all];
        for (NSUInteger start = run.location, j = start; j <= NSMaxRange(run); j++) {
            BOOL end = j == NSMaxRange(run);
            if (!end && (chip || ![space characterIsMember:[string characterAtIndex:j]])) continue;
            NSRange word = NSMakeRange(start, j - start);
            start = j + 1;
            if (!chip) {
                while (word.length && [around characterIsMember:[string characterAtIndex:word.location]]) { word.location++; word.length--; }
                while (word.length && ([around characterIsMember:[string characterAtIndex:NSMaxRange(word) - 1]] ||
                    strchr(".:", MIN(127, [string characterAtIndex:NSMaxRange(word) - 1])))) word.length--;
            }
            if (word.length < 3 || word.length > 1024) continue;
            if ([text attribute:LumenMDLink atIndex:word.location effectiveRange:NULL] ||
                [text attribute:LumenMDCode atIndex:word.location effectiveRange:NULL]) continue;
            NSString *said = markdownWithoutBreaks([string substringWithRange:word]);
            BOOL dot = [said rangeOfString:@"."].location != NSNotFound, colon = [said rangeOfString:@":"].location != NSNotFound;
            if ([said rangeOfString:@"/"].location == NSNotFound && !(dot && (chip || colon))) continue;
            LMLink *place = [LMLink placeNamed:said from:folder];
            if (!place) continue;
            NSString *kind = [[self factAt:[place path]] objectForKey:@"kind"];
            if (![[NSArray arrayWithObjects:@"file", @"folder", @"picture", nil] containsObject:kind ?: @""]) continue;
            // What was looked for is what opens. Read again as a link, `a%20b` would be another file.
            LumenMarkdownLink *link = markdownLink(said, said);
            link->place = [place retain];
            [text addAttribute:LumenMDLink value:link range:word];
            [text addAttribute:NSForegroundColorAttributeName value:LMColorAccentText() range:word];
        }
    }
}
- (NSAttributedString *)textFor:(NSString *)raw {
    AssistantReadText *known = [texts objectForKey:raw];
    if (known && !known->taken) {
        // Nothing it names has changed since. What is there may have, so it is asked about again now and then.
        known->taken = YES;
        for (NSString *path in known->paths) [self factAt:path];
        for (LumenMarkdownPictureCell *cell in known->cells) {
            AssistantPicture *picture = [pictures objectForKey:[(LMLink *)cell->link->place path]];
            [used addObject:[(LMLink *)cell->link->place path]];
            if (!picture) continue;
            [picture->cells addObject:cell];
            [self show:picture in:cell];
        }
        return known->text;
    }
    making = [[AssistantReadText new] autorelease];
    making->paths = [NSMutableSet new];
    making->cells = [NSMutableArray new];
    making->taken = YES;
    NSMutableAttributedString *text = [[renderMarkdownAs(raw, assistantReadingScale(), self) mutableCopy] autorelease];
    [self markPlacesIn:text];
    NSRange all = NSMakeRange(0, [text length]), run;
    for (NSUInteger i = 0; i < all.length; i = NSMaxRange(run)) {
        id cell = [[text attribute:NSAttachmentAttributeName atIndex:i longestEffectiveRange:&run inRange:all] attachmentCell];
        if ([cell isKindOfClass:[LumenMarkdownTableCell class]])
            for (NSArray *row in ((LumenMarkdownTableCell *)cell)->rows)
                for (NSMutableAttributedString *words in row) [self markPlacesIn:words];
    }
    making->text = [text retain];
    if (!known && raw) [texts setObject:making forKey:raw];
    making = nil;
    return text;
}
- (BOOL)reply:(NSDictionary *)reply {
    NSString *op = dictStr(reply, @"op");
    if ([op isEqual:@"open_link"]) {
        if (opening && dictInt(reply, @"request") == opening) [self opened:reply];
        return YES;
    }
    if (![op isEqual:@"look_at_links"]) return NO;
    [self looked:reply];
    return YES;
}
- (void)layOutAgain {
    if (relayout || !feed) return;
    relayout = YES;
    // The sizes of many pictures come one after another. They are taken together.
    double wait = 0;
    for (AssistantPicture *picture in [pictures allValues]) if (!picture->looked && !picture->waits) wait = 0.1;
    [self performSelector:@selector(layOutNow) withObject:nil afterDelay:wait
                  inModes:[NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode, nil]];
}
- (void)layOutNow {
    relayout = NO;
    if (!feed) return;
    // Not under a drag, which counts in the characters of the layout it began in.
    if (feed->trackingSelection) { [self performSelector:@selector(layOutAgain) withObject:nil afterDelay:0.2]; return; }
    [[self owner] rebuildFeedFromThread:[[self owner] currentThread]];
}

// --- Pictures ---

- (BOOL)fillPicture:(LumenMarkdownPictureCell *)cell {
    if (!cell->link->place) cell->link->place = [[LMLink linkTo:cell->link->address from:folder] retain];
    LMLink *link = cell->link->place;
    if ([link kind] != LMLinkFile) return NO;
    NSString *path = [link path], *name = assistantFileName(path), *problem = nil;
    NSDictionary *fact = [self factAt:path];
    NSString *kind = [fact objectForKey:@"kind"];
    [making->cells addObject:cell];
    [used addObject:path];
    if ([kind isEqual:@"missing"]) problem = [NSString stringWithFormat:@"There is no picture at %@.", [link destination]];
    else if ([kind isEqual:@"private"]) problem = [NSString stringWithFormat:@"%@ is kept with sign-ins and keys, so it is not shown.", [link destination]];
    else if ([kind isEqual:@"own"]) problem = @"Assistant keeps this file to itself.";
    else if ([kind isEqual:@"hidden"]) problem = @"The name of this file has hidden characters in it, so it is not shown.";
    else if ([kind isEqual:@"closed"]) problem = [NSString stringWithFormat:@"You don’t have permission to open %@.", name];
    else if (kind && ![kind isEqual:@"picture"]) problem = [NSString stringWithFormat:@"%@ is not a PNG, JPEG, GIF or WebP picture.", name];
    if (problem) {
        // What was shown before is not shown again until the broker finds a picture there.
        [pictures removeObjectForKey:path];
        cell->state = LumenPictureProblem;
        cell->problem = [problem copy];
        return YES;
    }
    if (!kind) return YES;
    AssistantPicture *picture = [pictures objectForKey:path];
    if (!picture) {
        picture = [[AssistantPicture new] autorelease];
        picture->path = [path copy];
        [pictures setObject:picture forKey:path];
    }
    NSString *real = [fact objectForKey:@"path"], *mark = [fact objectForKey:@"mark"];
    if (![picture->real isEqual:real] || ![picture->mark isEqual:mark]) {
        // A file that was written again keeps its old picture until the new one has been read. Another file does not.
        if (![picture->real isEqual:real]) {
            [picture->image release]; picture->image = nil;
            picture->bytes = 0;
            picture->size = NSZeroSize;
        }
        [picture->real release]; picture->real = [real copy];
        [picture->mark release]; picture->mark = [mark copy];
        picture->looked = picture->busy = picture->waits = NO;
        picture->old = picture->image != nil;
    }
    [picture->cells addObject:cell];
    [self show:picture in:cell];
    return YES;
}
- (void)show:(AssistantPicture *)picture in:(LumenMarkdownPictureCell *)cell {
    if (cell->image != picture->image) { [cell->image release]; cell->image = [picture->image retain]; }
    LumenPictureState state = picture->problem ? LumenPictureProblem : picture->size.width > 0 ? LumenPictureShown : LumenPictureWaiting;
    if (cell->state == state && NSEqualSizes(cell->natural, picture->size) &&
        (cell->problem == picture->problem || [cell->problem isEqual:picture->problem])) return;
    cell->state = state;
    cell->natural = picture->size;
    [cell->problem release]; cell->problem = [picture->problem copy];
    cell->laidOut = 0;
}
// How far each picture is from what is on screen, by its path.
- (NSDictionary *)distances {
    NSRect seen = [[feed enclosingScrollView] documentVisibleRect];
    NSMutableDictionary *far = [NSMutableDictionary dictionary];
    for (AssistantLinkView *view in framed) {
        NSString *path = [view->link path];
        NSRect r = [view frame];
        CGFloat away = MAX(0, MAX(NSMinY(seen) - NSMaxY(r), NSMinY(r) - NSMaxY(seen)));
        NSNumber *known = [far objectForKey:path];
        if (path && (!known || [known doubleValue] > away)) [far setObject:[NSNumber numberWithDouble:away] forKey:path];
    }
    return far;
}
- (void)scrolled {
    if (scrolling || !feed) return;
    scrolling = YES;
    [self performSelector:@selector(stoodStill) withObject:nil afterDelay:0.05
                  inModes:[NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode, NSEventTrackingRunLoopMode, nil]];
}
- (void)stoodStill { scrolling = NO; [self readNext]; }
// The sizes of all pictures are read first, so that the text finds its place. Then those on screen and one screenful
// around it are made, two at a time: each takes the memory of the whole picture while it is made smaller. The rest are
// made when they are scrolled to, and kept while there is room for them.
- (void)readNext {
    if (!feed) return;
    NSDictionary *far = [self distances];
    CGFloat near = NSHeight([[feed enclosingScrollView] documentVisibleRect]);
    while (readers < 2) {
        AssistantPicture *next = nil;
        double least = 0;
        for (NSString *path in pictures) {
            AssistantPicture *picture = [pictures objectForKey:path];
            NSNumber *away = [far objectForKey:path];
            double at = away ? [away doubleValue] : 1e9;
            if (picture->busy || picture->waits || (picture->looked && (picture->problem || (picture->image && !picture->old) || at > near))) continue;
            if (picture->looked) at += 1e10;
            if (!next || at < least) { next = picture; least = at; }
        }
        if (!next) break;
        next->busy = YES;
        readers++;
        [NSThread detachNewThreadSelector:@selector(readPicture:) toTarget:self withObject:
            [NSDictionary dictionaryWithObjectsAndKeys:next->path, @"path", next->real, @"real", next->mark, @"mark",
                [NSNumber numberWithBool:next->looked], @"make", nil]];
    }
    NSUInteger total = 0;
    NSMutableArray *spare = [NSMutableArray array];
    for (NSString *path in pictures) {
        AssistantPicture *picture = [pictures objectForKey:path];
        if (!picture->image || (([far objectForKey:path] ? [[far objectForKey:path] doubleValue] : 1e9) <= near)) continue;
        total += picture->bytes;
        [spare addObject:path];
    }
    if (total <= AssistantPictureMemory) return;
    [spare sortUsingFunction:assistantNearestFirst context:far];
    while (total > AssistantPictureMemory && [spare count]) {
        AssistantPicture *picture = [pictures objectForKey:[spare lastObject]];
        total -= picture->bytes;
        [picture->image release]; picture->image = nil;
        picture->bytes = 0;
        for (LumenMarkdownPictureCell *cell in picture->cells) [self show:picture in:cell];
        [spare removeLastObject];
    }
}
static BOOL assistantPictureIsWhole(NSData *data) {
    const unsigned char *p = [data bytes];
    size_t n = [data length], end = MIN(n, 64);
    if (n < 26) return NO;
    if (p[0] == 0x89) return memmem(p + n - end, end, "IEND", 4) != NULL;
    if (p[0] == 0xff) return memmem(p + n - end, end, "\xff\xd9", 2) != NULL;
    if (p[0] == 'G') return memchr(p + n - end, 0x3b, end) != NULL;
    return n >= (size_t)lmPhotoNumber(p + 4, 4, YES) + 8;
}
// As file_mark in assistant_links.py says it.
static BOOL assistantFileIs(int fd, NSString *mark, struct stat *info) {
    return !fstat(fd, info) && S_ISREG(info->st_mode) && [mark isEqual:[NSString stringWithFormat:@"%llu-%llu-%lld-%lld-%lld",
        (unsigned long long)info->st_dev, (unsigned long long)info->st_ino,
        (long long)info->st_mtim.tv_sec * 1000000000LL + info->st_mtim.tv_nsec,
        (long long)info->st_ctim.tv_sec * 1000000000LL + info->st_ctim.tv_nsec, (long long)info->st_size]];
}
// At most `most` bytes from the start. nil when the file could not be read.
static NSData *assistantReadPart(int fd, size_t most) {
    NSMutableData *data = [NSMutableData dataWithLength:most];
    size_t have = 0;
    while (data && have < most) {
        ssize_t n = pread(fd, (char *)[data mutableBytes] + have, MIN(most - have, 1 << 20), (off_t)have);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) return nil;
        if (!n) break;
        have += (size_t)n;
    }
    [data setLength:have];
    return data;
}
// On a thread of its own. Fills in the answer.
static void assistantReadPicture(int fd, NSString *mark, BOOL make, NSMutableDictionary *answer) {
    struct stat info;
    if (!assistantFileIs(fd, mark, &info)) { [answer setObject:mark forKey:@"changed"]; return; }
    if (info.st_size > AssistantPictureFile) { [answer setObject:@"This file is" forKey:@"large"]; return; }
    // One byte to spare shows a file that has grown since it was asked for its size.
    size_t whole = (size_t)info.st_size + 1;
    NSData *data = assistantReadPart(fd, make ? whole : MIN(whole, AssistantPictureHead));
    LMPhotoFacts said = LMPhotoLook(data);
    if (data && !make && whole > AssistantPictureHead && !LMPhotoMoves(data) && (said.broken || said.wide <= 0 || said.high <= 0)) {
        data = assistantReadPart(fd, whole);   // It starts with a long note, such as the profile of its colors.
        said = LMPhotoLook(data);
    }
    if ([data length] >= whole || !assistantFileIs(fd, mark, &info)) { [answer setObject:mark forKey:@"changed"]; return; }
    if (!data) { [answer setObject:@"%@ could not be read." forKey:@"problem"]; return; }
    if (LMPhotoMoves(data)) { [answer setObject:@"%@ moves. Moving WebP pictures are not shown here." forKey:@"problem"]; return; }
    if ([data length] + 1 == whole && !assistantPictureIsWhole(data)) [answer setObject:mark forKey:@"cut"];
    if (!LMPhotoIsPlain(data) || said.broken || said.wide <= 0 || said.high <= 0) return;
    if (LMPhotoTooLarge(said)) { [answer setObject:[NSString stringWithFormat:@"%ld × %ld pixels is", said.wide, said.high] forKey:@"large"]; return; }
    [answer setObject:[NSValue valueWithSize:NSMakeSize(said.wide, said.high)] forKey:@"size"];
    if (!make) return;
    // Twice the size it is shown at, for a dense display.
    double fit = MIN(1, MIN(AssistantReadingLane / (double)said.wide, LMSizeReplyPicture / (double)said.high));
    NSImage *image = LMPhotoMake(data, MAX(1, lround(2 * fit * MAX(said.wide, said.high))), NULL);
    if (image) [answer setObject:image forKey:@"image"];
}
- (void)readPicture:(NSDictionary *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSMutableDictionary *answer = [NSMutableDictionary dictionaryWithDictionary:request];
    NSString *mark = [request objectForKey:@"mark"];
    const char *real = [[request objectForKey:@"real"] fileSystemRepresentation];
    // The very file the broker looked at, and not a link that has taken its place.
    char itself[32], where[PATH_MAX];
    int fd = open(real, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    @try {
        ssize_t n = -1;
        if (fd >= 0) {
            snprintf(itself, sizeof itself, "/proc/self/fd/%d", fd);
            n = readlink(itself, where, sizeof where - 1);
        }
        if (n > 0 && (where[n] = 0, !strcmp(where, real))) assistantReadPicture(fd, mark, [[request objectForKey:@"make"] boolValue], answer);
        else [answer setObject:mark forKey:@"changed"];
    } @catch (NSException *problem) {
        NSLog(@"Assistant could not read a picture: %@", [problem reason]);
        [answer removeObjectForKey:@"size"];
        [answer removeObjectForKey:@"image"];
    }
    if (fd >= 0) close(fd);
    [self performSelectorOnMainThread:@selector(pictureRead:) withObject:answer waitUntilDone:NO];
    [pool drain];
}
- (void)take:(NSDictionary *)answer for:(AssistantPicture *)picture {
    NSImage *image = [answer objectForKey:@"image"];
    NSValue *size = [answer objectForKey:@"size"];
    NSString *name = assistantFileName(picture->path), *large = [answer objectForKey:@"large"], *problem = [answer objectForKey:@"problem"];
    BOOL made = [[answer objectForKey:@"make"] boolValue], changed = [answer objectForKey:@"changed"] != nil;
    picture->busy = NO;
    double age = [[NSDate date] timeIntervalSince1970] - [[[facts objectForKey:picture->path] objectForKey:@"changed"] doubleValue];
    BOOL again = picture->tries < 60 && (changed || ([answer objectForKey:@"cut"] && age < AssistantStillWritten && (made || !size)));
    if (again) {
        // Still being written. Look again until it is whole, or has stopped growing.
        picture->tries++;
        picture->waits = YES;
        [self performSelector:@selector(lookAgainAt:) withObject:picture->path afterDelay:1];
        if (!image) return;
    } else if (made && image) picture->tries = 0;
    picture->looked = YES;
    if (size && (image || !made)) {
        BOOL moved = picture->problem || !NSEqualSizes(picture->size, [size sizeValue]);
        picture->size = [size sizeValue];
        [picture->problem release]; picture->problem = nil;
        if (image) {
            NSImageRep *rep = [[image representations] count] ? [[image representations] objectAtIndex:0] : nil;
            [picture->image release]; picture->image = [image retain];
            picture->old = NO;
            picture->bytes = [rep isKindOfClass:[NSBitmapImageRep class]] ? (NSUInteger)([(NSBitmapImageRep *)rep bytesPerRow] * [rep pixelsHigh])
                : (NSUInteger)([rep pixelsWide] * [rep pixelsHigh] * 4);
        }
        if (moved) { [self forgetTextsWith:picture->path]; [self layOutAgain]; return; }
        for (LumenMarkdownPictureCell *cell in picture->cells) [self show:picture in:cell];
        for (AssistantLinkView *view in framed)
            if ([[view->link path] isEqual:picture->path]) [feed setNeedsDisplayInRect:[view frame]];
        return;
    }
    [picture->image release]; picture->image = nil;
    picture->bytes = 0;
    picture->old = NO;
    picture->size = NSZeroSize;
    [picture->problem release];
    picture->problem = [(problem ? [NSString stringWithFormat:problem, name]
        : large ? [NSString stringWithFormat:@"%@ is too large to show here. %@ more than fits in a reply.", name, large]
        : changed ? [NSString stringWithFormat:@"%@ keeps changing, so it is not shown.", name]
        : [NSString stringWithFormat:@"%@ is damaged and cannot be shown.", name]) retain];
    [self forgetTextsWith:picture->path];
    [self layOutAgain];
}
- (void)pictureRead:(NSDictionary *)answer {
    readers--;
    if (!feed) return;
    AssistantPicture *picture = [pictures objectForKey:[answer objectForKey:@"path"]];
    // Not for a file that has changed, or left the conversation, since.
    if (picture && [picture->real isEqual:[answer objectForKey:@"real"]] && [picture->mark isEqual:[answer objectForKey:@"mark"]])
        [self take:answer for:picture];
    [self readNext];
}
- (void)lookAgainAt:(NSString *)path {
    AssistantPicture *picture = [pictures objectForKey:path];
    if (!picture) return;
    picture->waits = NO;
    if (!picture->image) picture->looked = NO;   // Read it again even when it has not grown.
    [facts removeObjectForKey:path];
    [wanted addObject:path];
    [self askAboutPlaces];
    [self readNext];
}

// --- Where they are ---

- (void)placeLinks {
    NSMutableDictionary *now = [NSMutableDictionary dictionary];
    NSMutableSet *there = [NSMutableSet set];
    NSMutableArray *inOrder = [NSMutableArray array], *withPictures = [NSMutableArray array];
    NSUInteger n = 0;
    for (AssistantFeedCard *card in feed->cards) {
        if (!card->selectableBody || !card->bodyLayout || card->isApproval || card->isQuestion || card->isOnboarding) continue;
        n++;
        NSArray *spots = LumenMarkdownSpots(card->bodyLayout, card->bodyRect.origin);
        if (![spots count]) continue;
        NSString *message = [NSString stringWithFormat:@"%@ %@ %lu", threadID, card->messageID, [card->messageID length] ? 0 : (unsigned long)n];
        AssistantLinkPlaces *before = [places objectForKey:message], *here = [[AssistantLinkPlaces new] autorelease];
        here->words = [LumenMarkdownWords(card->bodyStorage) copy];
        [now setObject:here forKey:message];
        NSUInteger head = 0, tail = 0;
        if (before) assistantShared(before->words, here->words, &head, &tail);
        for (LumenMarkdownSpot *spot in spots) {
            if (!spot->link->place) spot->link->place = [[LMLink linkTo:spot->link->address ?: @"" from:folder] retain];
            AssistantLinkView *view = [before viewOf:spot in:here->words to:spot->link->place head:head tail:tail];
            if (!view) {
                view = [[[AssistantLinkView alloc] initWithFrame:NSZeroRect] autorelease];
                view->reading = self;
            }
            [here->views setObject:view forKey:[NSNumber numberWithUnsignedInteger:spot->words.location]];
            [view->spot release]; view->spot = [spot retain];
            [view->link release]; view->link = [spot->link->place retain];
            if ([view->link kind] == LMLinkFile) [self factAt:[view->link path]];
            NSRect whole = NSZeroRect;
            for (NSValue *rect in spot->rects) whole = NSIsEmptyRect(whole) ? [rect rectValue] : NSUnionRect(whole, [rect rectValue]);
            [view setFrame:NSIntegralRect(NSInsetRect(whole, -2 * LMSpace1, -2 * LMSpace1))];
            if ([view superview] != feed) [feed addSubview:view];
            [there addObject:view];
            [inOrder addObject:view];
            if (spot->picture) [withPictures addObject:view];
        }
    }
    AssistantLinkView *focused = [self focused];
    for (AssistantLinkView *old in order) {
        if ([there containsObject:old]) continue;
        old->reading = nil;
        if (old == focused) [[self owner] returnToComposer];
        if (old == hovered) hovered = nil;
        if (old == pressed) pressed = nil;
        if (old == noted) [self hideNote];
        [old removeFromSuperview];
    }
    [places setDictionary:now];
    [order release]; order = [inOrder copy];
    [framed release]; framed = [withPictures copy];
    [self placeNote];

    for (NSString *path in [pictures allKeys]) if (![used containsObject:path]) [pictures removeObjectForKey:path];
    for (NSString *raw in [texts allKeys]) if (!((AssistantReadText *)[texts objectForKey:raw])->taken) [texts removeObjectForKey:raw];
    [self askAboutPlaces];
    [self readNext];
    if (assistantReader == self) assistantReader = nil;
}
// What grows above or below a link does not take it from under the keyboard.
- (void)keepFocusInSight {
    AssistantLinkView *focus = inSight ? [self focused] : nil;
    inSight = NO;
    if (!focus || NSContainsRect([[feed enclosingScrollView] documentVisibleRect], [focus firstRect])) return;
    [focus scrollRectToVisible:[focus convertRect:NSInsetRect([focus firstRect], 0, -LMSpace2) fromView:feed]];
    [self placeNote];
}
- (AssistantLinkView *)viewAt:(NSPoint)point {
    for (AssistantLinkView *view in order)
        for (NSValue *rect in view->spot->rects)
            if (NSPointInRect(point, [rect rectValue])) return view;
    return nil;
}
- (void)trackPointer:(NSEvent *)event {
    NSPoint p = [feed convertPoint:[event locationInWindow] fromView:nil];
    AssistantLinkView *over = NSPointInRect(p, [feed visibleRect]) && ![feed isHiddenOrHasHiddenAncestor] &&
        ![LMReview activeIn:[feed window]] ? [self viewAt:p] : nil;
    if (over) [[NSCursor pointingHandCursor] set];
    if (over == hovered) return;
    hovered = over;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showHovered) object:nil];
    if (noted && noted != over && !noteStays && [[feed window] firstResponder] != noted) [self hideNote];
    if (over) [self performSelector:@selector(showHovered) withObject:nil afterDelay:LMTimeActivityDelay / 1000.0];
    else {
        [[feed window] invalidateCursorRectsForView:feed];
        if ([self focused] && !noted) [self showDestinationOf:[self focused]];
    }
}
// The next control after the place that was clicked, as on a page in a browser.
- (void)goOnFrom:(NSPoint)point back:(BOOL)back {
    NSView *best = nil;
    NSPoint at = NSZeroPoint;
    for (NSView *view in [feed subviews]) {
        if (![view acceptsFirstResponder] || [view isHidden] || ([view isKindOfClass:[NSControl class]] && ![(NSControl *)view isEnabled])) continue;
        NSRect r = [view isKindOfClass:[AssistantLinkView class]] ? [(AssistantLinkView *)view firstRect] : [view frame];
        BOOL after = NSMinY(r) > point.y || (NSMaxY(r) > point.y && NSMinX(r) > point.x);
        if (after == back) continue;
        BOOL sooner = NSMinY(r) < at.y || (NSMinY(r) == at.y && NSMinX(r) < at.x);
        if (best && sooner == back) continue;
        best = view;
        at = r.origin;
    }
    if (best) {
        [[feed window] makeFirstResponder:best];
        [best scrollRectToVisible:NSInsetRect([best bounds], 0, -LMSpace2)];
        [self placeNote];
    } else if (back) [[feed window] selectPreviousKeyView:feed];
    else [[self owner] returnToComposer];
}
- (void)showHovered { if (hovered && ![LMReview activeIn:[feed window]] && !(noted == hovered && noteStays)) [self showDestinationOf:hovered]; }

// --- Saying where, and going there ---

- (NSString *)destinationOf:(AssistantLinkView *)view warning:(BOOL *)warning {
    LMLink *link = view->link;
    NSString *kind = [link path] ? [[facts objectForKey:[link path]] objectForKey:@"kind"] : nil;
    LumenMarkdownPictureCell *picture = view->spot->picture;
    if (warning) *warning = YES;
    if ([link kind] == LMLinkRefused) return [NSString stringWithFormat:@"%@\n%@", [link reason], [link address]];
    if (picture && picture->state == LumenPictureProblem) return picture->problem;
    if ([kind isEqual:@"missing"]) return [NSString stringWithFormat:@"“%@” is no longer here.\n%@", assistantFileName([link path]), [link destination]];
    if ([kind isEqual:@"private"]) return [NSString stringWithFormat:@"“%@” is kept with sign-ins and keys, so it is not opened from here.", assistantFileName([link path])];
    if ([kind isEqual:@"own"]) return @"Assistant keeps this file to itself.";
    if ([kind isEqual:@"hidden"]) return @"The name of this file has hidden characters in it, so it is not opened from here.";
    NSString *mislead = [link warningForText:view->spot->link->text];
    if (mislead) return [NSString stringWithFormat:@"%@\n%@", mislead, [link destination]];
    if (warning) *warning = NO;
    if (picture) return [NSString stringWithFormat:@"Open in Preview · %@", [link destination]];
    if ([kind isEqual:@"folder"]) return [NSString stringWithFormat:@"Open in Files · %@", [link destination]];
    return [link destination];
}
- (void)say:(NSString *)text warning:(BOOL)warning at:(AssistantLinkView *)view stays:(BOOL)stays {
    noted = view;
    noteStays = stays;
    [note say:text warning:warning near:[view firstRect] in:feed clearOf:[[self owner] coveredPartOf:feed]];
    if (stays) LMAnnounce(view, text);
}
- (void)showDestinationOf:(AssistantLinkView *)view {
    BOOL warning = NO;
    NSString *text = [self destinationOf:view warning:&warning];
    [self say:text warning:warning at:view stays:NO];
}
- (void)placeNote {
    if (noted) [note say:markdownWithoutBreaks([note->flow->storage string]) warning:note->warns near:[noted firstRect]
                      in:feed clearOf:[[self owner] coveredPartOf:feed]];
}
- (void)hideNote {
    noted = nil;
    noteStays = NO;
    [note removeFromSuperview];
}
- (void)copyLink:(AssistantLinkView *)view {
    LMCopyPlainText([view->link address], feed, [view firstRect]);
}
- (void)follow:(AssistantLinkView *)view {
    LMLink *link = view->link;
    if (!feed || !view->reading || !link || [LMReview activeIn:[feed window]]) return;
    [[view retain] autorelease];
    [[feed window] makeFirstResponder:view];
    NSString *mislead = [link warningForText:view->spot->link->text];
    if ([link kind] == LMLinkRefused) {
        [self say:[self destinationOf:view warning:NULL] warning:YES at:view stays:YES];
    } else if (mislead) {
        [reviewed release]; reviewed = [view retain];
        [self hideNote];
        LMReview *sheet = [LMReview presentIn:[feed window] header:[[self owner] headerInset] title:@"Open this link?"
            explanation:mislead confirm:@"Open" target:self action:@selector(linkReviewed:)];
        [sheet setConstructive:YES];
        [sheet setDocument:[link kind] == LMLinkMail ? [link destination] : [link address]];
        [sheet setTextScale:assistantReadingScale() touch:NO rightToLeft:NO];
    } else [self open:view];
}
// The reply may have changed under the question. A link that has gone is not opened, and nothing is said about it.
- (void)linkReviewed:(LMReview *)sheet {
    AssistantLinkView *view = [reviewed autorelease];
    reviewed = nil;
    if (feed && view && view->reading && [sheet confirmed]) [self open:view];
}
- (void)open:(AssistantLinkView *)view {
    LMLink *link = view->link;
    if ([link kind] != LMLinkFile) {
        if (![link openAddress]) [self say:@"Nothing on this computer took this address. Copy Link keeps it." warning:YES at:view stays:YES];
        return;
    }
    static NSInteger serial;
    opening = ++serial;
    [view retain];
    [openingFrom release]; openingFrom = view;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:@"open_link", @"op", threadID, @"thread_id",
        [link path], @"path", [NSNumber numberWithInteger:[link line]], @"line", [NSNumber numberWithInteger:opening], @"request", nil]];
    [self performSelector:@selector(stillOpening:) withObject:[NSNumber numberWithInteger:opening] afterDelay:LMTimeActivityDelay / 1000.0];
}
// Said beside the link that was followed. When the person has gone on to another link, that one's words stay.
- (void)stillOpening:(NSNumber *)request {
    AssistantLinkView *view = openingFrom, *focus = [self focused];
    if (!feed || [request integerValue] != opening || !view || !view->reading || (focus && focus != view) || (noted && noted != view)) return;
    [self say:[NSString stringWithFormat:@"Opening “%@”…", assistantFileName([view->link path] ?: @"")] warning:NO at:view stays:YES];
}
- (void)opened:(NSDictionary *)reply {
    opening = 0;
    AssistantLinkView *view = [openingFrom autorelease];
    openingFrom = nil;
    if (!feed || !view || !view->reading) return;
    if (dictBool(reply, @"ok")) {
        if (noted != view || !noteStays) return;
        if (view == [self focused]) [self showDestinationOf:view];
        else [self hideNote];
        return;
    }
    [self say:dictStr(reply, @"error") warning:YES at:view stays:YES];
    NSString *path = [view->link path];
    if (!path) return;
    [facts removeObjectForKey:path];
    [wanted addObject:path];
    [self askAboutPlaces];
}
@end
