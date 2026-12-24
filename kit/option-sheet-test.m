// SPDX-License-Identifier: LGPL-2.1-or-later
#import <AppKit/AppKit.h>
#import <LumenStep/LumenOptionSheet.inc>
#import <LumenStep/LumenPlaces.inc>
#import <LumenStep/LumenPlaceOptions.inc>

@interface Asker : NSObject {
@public
    NSUInteger answers, changes;
    BOOL confirmed;
    NSString *key, *sameZone;
}
@end
@implementation Asker
- (void)dealloc { [key release]; [sameZone release]; [super dealloc]; }
- (void)answered:(LMOptionSheet *)sheet {
    answers++;
    confirmed = [sheet confirmed];
    [key autorelease]; key = [[sheet selectedKey] copy];
}
- (void)chose:(LMOptionSheet *)sheet {
    changes++;
    [sheet setCaption:[NSString stringWithFormat:@"%@ it is.", [sheet selectedOption]->terms]];
    // The owner knows when two rows mean the same thing.
    if (sameZone) [sheet setChangesNothing:[LMPlaceZone([sheet selectedKey]) isEqual:sameZone]];
}
@end

static BOOL press(LMOptionSheet *sheet, NSString *key, NSUInteger flags) {
    return [sheet performKeyEquivalent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint
        modifierFlags:flags timestamp:0 windowNumber:[[sheet window] windowNumber] context:nil
        characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:0]];
}
static void type(LMOptionSheet *sheet, NSString *text) {
    NSTextField *search = [[sheet picker] searchField];
    NSText *editor = [search currentEditor];
    if (!editor) {
        [search setStringValue:text];
        [(id)[sheet picker] controlTextDidChange:nil];
        return;
    }
    // As typing does: the editor tells its field, which tells the picker. A
    // field reads its editor only once it has been drawn.
    [[sheet window] display];
    [editor setString:text];
    [search textDidChange:[NSNotification notificationWithName:NSTextDidChangeNotification object:editor]];
}
// The control that holds focus, seen through a field's editor.
static id focus(NSWindow *window) {
    id responder = [window firstResponder];
    if ([responder isKindOfClass:[NSText class]] && [(NSText *)responder isFieldEditor]) return [(NSText *)responder delegate];
    return responder;
}
static NSArray *titles(LMOptionPicker *picker) {
    NSMutableArray *found = [NSMutableArray array];
    for (LMOption *option in [[picker list] options]) [found addObject:option->title];
    return found;
}

int main(void) {
    setenv("LUMEN_REDUCED_MOTION", "YES", 1);
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSString *table = @"Chicago\tIllinois\tUnited States\tUS\tAmerica/Chicago\n"
        @"Denver\tColorado\tUnited States\tUS\tAmerica/Denver\n"
        @"Miami\tFlorida\tUnited States\tUS\tAmerica/New_York\n"
        @"New York\tNew York\tUnited States\tUS\tAmerica/New_York\n"
        @"Paris\t\tFrance\tFR\tEurope/Paris\n"
        @"Paris\tTexas\tUnited States\tUS\tAmerica/Chicago\n"
        @"Pensacola\tFlorida\tUnited States\tUS\tAmerica/Chicago\n"
        @"Penticton\tBritish Columbia\tCanada\tCA\tAmerica/Vancouver\n";
    LMPlaces *places = [[[LMPlaces alloc] initWithTable:table locale:@"en_US"] autorelease];

    // The rows a time zone picker lists, worded once for every place that asks.
    LMPlaceOptions *options = [[[LMPlaceOptions alloc] initWithPlaces:places near:@"US"] autorelease];
    NSArray *offered = [options optionsFor:@""];
    NSCAssert([offered count] == 3, @"the country's zones before anything is typed");
    LMOption *eastern = [offered objectAtIndex:0];
    NSCAssert([eastern->title isEqual:@"Eastern Time"] && [eastern->note isEqual:@"Same time as New York"]
        && [eastern->key isEqual:@"America/New_York"] && [eastern->terms isEqual:@"Eastern Time"], @"a zone by its everyday name");
    LMOption *town = [[options optionsFor:@"pensa"] lastObject];
    NSCAssert([town->title isEqual:@"Pensacola"] && [town->note isEqual:@"Florida · Central Time"]
        && [LMPlaceZone(town->key) isEqual:@"America/Chicago"], @"a town with its state and its zone");
    LMOption *abroad = [[options optionsFor:@"pentic"] lastObject];
    NSCAssert([abroad->note isEqual:@"British Columbia, Canada · Pacific Time"], @"a town elsewhere needs its country");
    LMOption *paris = [[options optionsFor:@"paris fr"] lastObject];
    NSCAssert([paris->note isEqual:@"France · Central European Time"], @"a town without a state is known by its country");
    NSCAssert([[options optionForZone:@"Europe/Paris"]->title isEqual:@"Central European Time"]
        && ![options optionForZone:@"Mars/Olympus_Mons"] && ![options optionForZone:nil], @"a zone on its own, or nothing");
    NSString *sixteen = LMZoneClockIn(@"America/Chicago", [NSDate dateWithTimeIntervalSince1970:1767304800], @"en_US", 24);
    NSString *four = LMZoneClockIn(@"America/Chicago", [NSDate dateWithTimeIntervalSince1970:1767304800], @"en_US", 12);
    NSCAssert([sixteen isEqual:@"16:00"] && [four hasPrefix:@"4:00"] && [four hasSuffix:@"PM"], @"the clock someone chose: %@ %@", sixteen, four);
    NSCAssert(!LMZoneClockIn(@"Mars/Olympus_Mons", [NSDate date], @"en_US", 24), @"no clock for no zone");

    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 520)
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO] autorelease];
    [window setTitle:@"Option sheet probe"];
    [window makeKeyAndOrderFront:nil];
    Asker *asker = [[Asker new] autorelease];

    LMOptionSheet *sheet = [LMOptionSheet presentOptionsIn:window header:LMSizeHeader title:@"Change Time Zone"
        explanation:@"Choose the time where you are." name:@"Time zone" confirm:@"Change"
        target:asker action:@selector(answered:)];
    NSCAssert(sheet && [LMReview activeIn:window] == sheet, @"one sheet for the window");
    [sheet setChoiceAction:@selector(chose:)];
    LMOptionPicker *picker = [sheet picker];
    [picker setPlaceholder:@"Search for a town or city" empty:@"No towns match."];
    [options supply:picker hint:@"Type a town."];
    [sheet setCurrent:[options optionForZone:@"America/Chicago"]];
    [sheet setCaption:@"Central Time. It's 10:05 AM there now."];
    NSCAssert([titles(picker) isEqual:([NSArray arrayWithObjects:@"Eastern Time", @"Central Time", @"Mountain Time", nil])],
        @"suggestions first: %@", titles(picker));
    NSCAssert([[sheet selectedKey] isEqual:@"America/Chicago"] && ![sheet canConfirm], @"the zone in effect is chosen, and is no answer");
    NSCAssert(focus(window) == [picker searchField], @"focus starts in the search");
    NSCAssert([[picker list] accessibilityLabel] == nil || [[[picker list] accessibilityLabel] isEqual:@"Time zone"], @"the list is named");

    // Return with nothing new chosen confirms nothing.
    NSCAssert(press(sheet, @"\r", 0) && [LMReview activeIn:window] == sheet && !asker->answers, @"Return keeps an unchanged sheet open");
    // Tab skips a verb that cannot answer.
    press(sheet, @"\t", 0);
    NSCAssert(focus(window) == [picker list], @"Tab reaches the list");
    press(sheet, @"\t", 0);
    NSCAssert([[(NSButton *)focus(window) title] isEqual:@"Cancel"], @"then Cancel");
    press(sheet, @"\t", 0);
    NSCAssert(focus(window) == [picker searchField], @"and back to the search, past the disabled verb");
    press(sheet, @"\t", NSShiftKeyMask);
    NSCAssert([[(NSButton *)focus(window) title] isEqual:@"Cancel"], @"Shift+Tab goes back");
    press(sheet, @"\t", 0);

    // Typing finds a town. The first Return chooses it and the second confirms.
    type(sheet, @"pensa");
    NSCAssert([titles(picker) isEqual:[NSArray arrayWithObject:@"Pensacola"]] && [[picker list] candidate] == 0, @"a town is offered: %@ %lu '%@'", titles(picker), (unsigned long)[[picker list] candidate], [[picker searchField] stringValue]);
    NSCAssert([[sheet selectedKey] isEqual:@"America/Chicago"] && ![sheet canConfirm], @"offering is not choosing");
    NSCAssert(press(sheet, @"\r", 0) && [LMReview activeIn:window] == sheet, @"the first Return chooses");
    NSCAssert([LMPlaceZone([sheet selectedKey]) isEqual:@"America/Chicago"] && asker->changes == 1
        && [[sheet caption] isEqual:@"Central Time it is."], @"the caption follows the choice: %@", [sheet caption]);
    // Another row is another answer, unless the owner says it changes nothing:
    // Pensacola keeps the zone already in effect.
    NSCAssert([sheet canConfirm], @"a different row can be confirmed");
    asker->sameZone = [@"America/Chicago" copy];
    type(sheet, @"paris tex");
    NSCAssert(press(sheet, @"\r", 0) && [[sheet selectedOption]->title isEqual:@"Paris"] && ![sheet canConfirm],
        @"a town in the zone in effect changes nothing");
    NSCAssert(press(sheet, @"\r", 0) && [LMReview activeIn:window] == sheet && !asker->answers, @"so Return confirms nothing");
    type(sheet, @"pensa");
    press(sheet, @"\r", 0);
    NSCAssert(![sheet canConfirm] && asker->changes == 3, @"and neither does the next such town");

    // Escape clears the search and keeps the choice on top of the suggestions.
    NSCAssert(press(sheet, @"\033", 0) && [LMReview activeIn:window] == sheet, @"Escape clears a search first");
    NSCAssert(![[[picker searchField] stringValue] length] && [[titles(picker) objectAtIndex:0] isEqual:@"Pensacola"]
        && [titles(picker) count] == 4 && focus(window) == [picker searchField], @"the choice stays in view: %@", titles(picker));

    // The arrows move the offer from the search field, and stop at the ends.
    unichar arrows[] = {NSDownArrowFunctionKey, NSUpArrowFunctionKey};
    NSString *down = [NSString stringWithCharacters:arrows length:1], *up = [NSString stringWithCharacters:arrows + 1 length:1];
    type(sheet, @"pen");
    // Pensacola is the choice and is listed, so the arrows start from it.
    NSCAssert([[picker list] candidate] == NSNotFound && [titles(picker) count] == 2, @"two towns: %@", titles(picker));
    NSCAssert(press(sheet, down, NSFunctionKeyMask) && [[picker list] candidate] == 1, @"Down offers the next");
    NSCAssert(press(sheet, down, NSFunctionKeyMask) && [[picker list] candidate] == 1, @"and stops at the last");
    NSCAssert(press(sheet, up, NSFunctionKeyMask) && [[picker list] candidate] == 0, @"Up goes back");
    press(sheet, down, NSFunctionKeyMask);
    NSCAssert(press(sheet, @"\r", 0) && [[sheet selectedOption]->title isEqual:@"Penticton"], @"Return takes the offer");
    press(sheet, @"\t", 0);
    NSCAssert(!press(sheet, down, NSFunctionKeyMask), @"in the list the arrows are the list's own");
    press(sheet, @"\t", NSShiftKeyMask);

    type(sheet, @"mount");
    NSCAssert(press(sheet, @"\r", 0) && [[sheet selectedKey] isEqual:@"America/Denver"] && [sheet canConfirm], @"another zone can be confirmed");
    press(sheet, @"\t", 0); press(sheet, @"\t", 0); press(sheet, @"\t", 0);
    NSCAssert([[(NSButton *)focus(window) title] isEqual:@"Change"], @"Tab now reaches the verb");
    press(sheet, @"\t", NSShiftKeyMask); press(sheet, @"\t", NSShiftKeyMask); press(sheet, @"\t", NSShiftKeyMask);

    // A short, narrow window keeps the search, three rows and both actions.
    [window setContentSize:NSMakeSize(320, 400)];
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAppearanceDidChangeNotification object:nil];
    NSRect list = [picker convertRect:[picker bounds] toView:nil];
    NSCAssert(NSHeight(list) >= LMSpace8 + LMSpace3 + LMOptionSheetRowsMin * LMSizeOptionRowCompact, @"three rows stay: %@", NSStringFromRect(list));
    [window setContentSize:NSMakeSize(640, 700)];
    list = [picker convertRect:[picker bounds] toView:nil];
    NSCAssert(NSHeight(list) == LMSpace8 + LMSpace3 + LMOptionSheetRows * LMSizeOptionRowCompact, @"six rows with room: %@", NSStringFromRect(list));

    NSCAssert(press(sheet, @"\r", 0), @"Return answers");
    NSCAssert(asker->answers == 1 && asker->confirmed && [asker->key isEqual:@"America/Denver"]
        && [LMReview activeIn:window] == nil, @"confirmed once with the new zone");

    // Escape on an empty search cancels, and so does the owner closing.
    for (int closing = 0; closing <= 1; closing++) {
        sheet = [LMOptionSheet presentOptionsIn:window header:LMSizeHeader title:@"Change Time Zone"
            explanation:nil name:@"Time zone" confirm:@"Change" target:asker action:@selector(answered:)];
        [options supply:[sheet picker] hint:nil];
        [sheet setCurrent:[options optionForZone:@"America/Chicago"]];
        type(sheet, @"miami");
        press(sheet, @"\r", 0);
        NSCAssert([sheet canConfirm], @"Miami keeps another time");
        NSUInteger before = asker->answers;
        if (closing) NSCAssert([LMReview cancelActiveIn:window], @"the owner cancels it");
        else {
            press(sheet, @"\033", 0);
            NSCAssert([LMReview activeIn:window] == sheet, @"the first Escape clears the search");
            press(sheet, @"\033", 0);
        }
        NSCAssert(asker->answers == before + 1 && !asker->confirmed && [LMReview activeIn:window] == nil, @"canceled once");
    }
    // With no value in effect nothing is chosen, nothing can be confirmed, and any choice can.
    sheet = [LMOptionSheet presentOptionsIn:window header:LMSizeHeader title:@"Change Time Zone"
        explanation:nil name:@"Time zone" confirm:@"Change" target:asker action:@selector(answered:)];
    [options supply:[sheet picker] hint:nil];
    [sheet setCurrent:nil];
    NSCAssert(![sheet selectedKey] && ![sheet canConfirm] && [titles([sheet picker]) count] == 3, @"nothing chosen");
    type(sheet, @"central");
    NSCAssert(press(sheet, @"\r", 0) && [[sheet selectedKey] isEqual:@"America/Chicago"] && [sheet canConfirm], @"a first choice");
    NSUInteger answered = asker->answers;
    NSCAssert(press(sheet, @"\r", 0) && asker->answers == answered + 1 && asker->confirmed, @"is an answer");
    // The owner may let its source go once it has the answer.
    [options supply:nil hint:nil];
    printf("LumenKit option sheet search, choice, focus order, compact rows and cancel, and place options passed\n");
    [pool drain];
    return 0;
}
