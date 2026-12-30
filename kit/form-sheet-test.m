// SPDX-License-Identifier: LGPL-2.1-or-later
#import <AppKit/AppKit.h>
#import <LumenStep/LumenForm.inc>
#import <LumenStep/LumenChoice.h>
#import <LumenStep/LumenArchive.h>
#include <assert.h>

@interface NSSecureTextFieldCell (Drawn)
- (NSAttributedString *)_drawAttributedString;
@end

// A sheet that does its work before it may close.
@interface WorkHarness : NSObject <LMFormSheetValidator> {
@public
    int asked, stopped, answered;
    BOOL confirmed;
    NSString *read;
}
@end
@implementation WorkHarness
- (void)dealloc { [read release]; [super dealloc]; }
- (BOOL)formSheetMayClose:(LMFormSheet *)sheet { asked++; return NO; }
- (void)formSheetStopWork:(LMFormSheet *)sheet { stopped++; }
- (void)done:(LMFormSheet *)sheet {
    answered++;
    confirmed = [sheet confirmed];
    [read release];
    read = [[sheet stringForKey:@"new"] copy];
}
@end

@interface SheetHarness : NSObject <LMFormSheetValidator> {
@public
    BOOL callbackFired;
    BOOL wasConfirmed;
    NSString *submittedName, *reviewed;
    NSInteger submittedFormatIdx;
}
@end

// What a field tells the on-screen keyboard. The Wayland backend asks.
@interface NSObject (TextInputPurpose)
- (int)lumenTextInputPurpose;
@end

static NSEvent *press(NSWindow *window, NSString *key, NSUInteger flags) {
    return [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0
        windowNumber:[window windowNumber] context:nil characters:key charactersIgnoringModifiers:key
        isARepeat:NO keyCode:0];
}

static BOOL shows(NSTextField *field, NSString *text) {
    return [[[(NSSecureTextFieldCell *)[field cell] _drawAttributedString] string] isEqual:text];
}

static NSTextField *labelIn(NSView *view, NSString *text) {
    if ([view isKindOfClass:[NSTextField class]] && ![(NSTextField *)view isEditable]
        && [[(NSTextField *)view stringValue] isEqual:text]) return (NSTextField *)view;
    for (NSView *child in [view subviews]) {
        NSTextField *found = labelIn(child, text);
        if (found) return found;
    }
    return nil;
}

// Passwords, and work that decides whether the sheet may close.
static void secretsAndWork(NSWindow *win) {
    WorkHarness *work = [[WorkHarness new] autorelease];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:win header:0 title:@"Change Password" explanation:nil
        confirm:@"Change" target:work action:@selector(done:)];
    [sheet setValidator:work];
    NSTextField *old = [sheet addSecureField:@"old" label:@"Current password" help:nil remedy:@"Enter it."];
    NSTextField *new = [sheet addSecureField:@"new" label:@"New password" help:nil remedy:@"Choose one."];
    NSButton *reveal = [sheet offerReveal:@"Show passwords"];
    NSButton *cancel = nil, *change = nil;

    // Nothing typed is no answer. Spaces are, in a password.
    [sheet submitSheet:nil];
    assert(!work->asked && [[(LMFormInput *)old accessibilityHelp] isEqual:@"Enter it."]);
    [sheet setString:@"    " forKey:@"old"];
    [sheet setString:@"river stone" forKey:@"new"];

    // Hidden until asked, then shown, while being typed and after. It stays a password field throughout.
    assert(shows(new, @"\u2022\u2022\u2022\u2022\u2022\u2022\u2022\u2022\u2022\u2022\u2022"));
    [sheet focusFieldForKey:@"new" selectingRange:NSMakeRange(2, 3)];
    NSGlyphGenerator *plain = [NSGlyphGenerator sharedGlyphGenerator];
    assert([[(NSTextView *)[new currentEditor] layoutManager] glyphGenerator] != plain);
    [reveal performClick:nil];
    assert([reveal state] == NSOnState && shows(new, @"river stone") && shows(old, @"    "));
    if (![new currentEditor]) [sheet focusFieldForKey:@"new" selectingRange:NSMakeRange(2, 3)];
    NSTextView *editor = (NSTextView *)[new currentEditor];
    assert([[editor layoutManager] glyphGenerator] == plain && [[editor string] isEqual:@"river stone"]);
    assert([editor isKindOfClass:NSClassFromString(@"NSSecureTextView")]);
    [editor selectAll:nil];
    assert(![editor writeSelectionToPasteboard:[NSPasteboard pasteboardWithUniqueName]
        types:[NSArray arrayWithObject:NSStringPboardType]]);

    // The work starts: the answers are hidden and still, and the keyboard is on Cancel.
    [sheet submitSheet:nil];
    assert(work->asked == 1 && !work->answered && [LMReview activeIn:win] == sheet);
    CGFloat top, height = NSHeight([[[sheet subviews] objectAtIndex:0] frame]);
    [sheet setWorking:@"Changing it…"];
    assert(NSHeight([[[sheet subviews] objectAtIndex:0] frame]) == height);
    cancel = (NSButton *)[win firstResponder];
    assert([[cancel title] isEqual:@"Cancel"] && [sheet isWorking] && labelIn(sheet, @"Changing it…"));
    assert(![old isEnabled] && ![new isEnabled] && ![reveal isEnabled] && !shows(new, @"river stone"));
    [sheet submitSheet:nil];
    assert([sheet performKeyEquivalent:press(win, @"\t", 0)] && [win firstResponder] == cancel);
    assert(work->asked == 1);
    // Escape asks for the work to stop. Past the last moment it does nothing.
    assert([sheet performKeyEquivalent:press(win, @"\033", 0)] && work->stopped == 1 && !work->answered);
    [sheet setCancelable:NO];
    assert([sheet performKeyEquivalent:press(win, @"\033", 0)] && work->stopped == 1);

    // Turned down: the reason is under its field, which has the keyboard, and typing clears it.
    [sheet clearSecret:@"old"];
    [sheet answerProblem:@"That isn’t it." forKey:@"old"];
    assert(![sheet isWorking] && [old isEnabled] && [cancel isEnabled] && [old currentEditor]);
    assert(!labelIn(sheet, @"Changing it…") && labelIn(sheet, @"That isn’t it."));
    assert(![[sheet stringForKey:@"old"] length] && [[sheet stringForKey:@"new"] isEqual:@"river stone"]);
    assert(shows(new, @"river stone"));
    assert([[sheet accessibilityHelp] hasPrefix:@"That isn’t it. "]);  // a hidden field says nothing itself
    [[old currentEditor] insertText:@"brook"];
    assert([[sheet accessibilityHelp] rangeOfString:@"That isn’t it."].location == NSNotFound);
    assert(!labelIn(sheet, @"That isn’t it.") && [[sheet stringForKey:@"old"] isEqual:@"brook"]);

    // Not the fault of an answer: the reason is under them all, and Return tries again.
    [sheet submitSheet:nil];
    [sheet setWorking:@"Changing it…"];
    top = NSMinY([cancel frame]);
    [sheet answerProblem:@"It took too long. Try again." forKey:nil];
    change = (NSButton *)[win firstResponder];
    assert([[change title] isEqual:@"Change"] && labelIn(sheet, @"It took too long. Try again."));
    assert(NSMinY([cancel frame]) == top);
    assert([sheet performKeyEquivalent:press(win, @"\r", 0)] && work->asked == 3);
    assert(!labelIn(sheet, @"It took too long. Try again."));

    // Done: the action reads the answers, and then they are gone.
    [sheet setWorking:@"Changing it…"];
    [[sheet retain] autorelease];
    [sheet finishWork];
    assert(work->answered == 1 && work->confirmed && [work->read isEqual:@"river stone"]);
    assert(![[old stringValue] length] && ![[new stringValue] length] && ![LMReview activeIn:win]);

    // Canceled: gone before anything else can read them.
    sheet = [LMFormSheet presentFormIn:win header:0 title:@"Change Password" explanation:nil
        confirm:@"Change" target:work action:@selector(done:)];
    [sheet addSecureField:@"new" label:@"New password" help:nil remedy:@"Choose one."];
    [sheet setString:@"river stone" forKey:@"new"];
    [sheet cancel:nil];
    assert(work->answered == 2 && !work->confirmed && ![work->read length]);
}

static NSTextView *textIn(NSView *view) {
    if ([view isKindOfClass:[NSTextView class]]) return (NSTextView *)view;
    for (NSView *child in [view subviews]) {
        NSTextView *found = textIn(child);
        if (found) return found;
    }
    return nil;
}

@implementation SheetHarness
- (void)dealloc {
    [submittedName release];
    [reviewed release];
    [super dealloc];
}
- (void)reviewDone:(LMReview *)review {
    callbackFired = YES;
    wasConfirmed = [review confirmed];
    [reviewed release];
    reviewed = [[review document] copy];
}
- (BOOL)formSheet:(LMFormSheet *)sheet acceptsValue:(NSString *)value forKey:(NSString *)key {
    (void)sheet;
    if ([key isEqualToString:@"name"]) {
        NSString *t = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![t length] || [t isEqualToString:@"."] || [t isEqualToString:@".."]) return NO;
        return [t rangeOfString:@"/"].location == NSNotFound;
    }
    return YES;
}
- (NSString *)formSheet:(LMFormSheet *)sheet remedyForKey:(NSString *)key value:(NSString *)value {
    (void)sheet;
    if ([key isEqualToString:@"name"] && [value rangeOfString:@"/"].location != NSNotFound) {
        return @"Archive names cannot contain slashes.";
    }
    return @"Enter a valid archive name.";
}
- (void)sheetDone:(LMFormSheet *)sheet {
    callbackFired = YES;
    wasConfirmed = [sheet confirmed];
    [submittedName release];
    submittedName = [[sheet stringForKey:@"name"] copy];
    LMChoice *fmt = (LMChoice *)[sheet controlForKey:@"format"];
    submittedFormatIdx = fmt ? [fmt indexOfSelectedItem] : -1;
}
@end

// A code from another device: digits only, never treated as ordinary text, wiped, and shown large.
static void codes(NSWindow *win) {
    WorkHarness *asked = [[WorkHarness new] autorelease];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:win header:0 title:@"Pair with a TV?" explanation:@"It is showing 4 digits."
        confirm:@"Pair" target:asked action:@selector(done:)];
    NSTextField *code = [sheet addCodeField:@"new" label:@"Code" digits:4 help:nil remedy:@"Type all 4 digits."];
    LMInputField *address = (LMInputField *)[sheet addField:@"url" label:@"URL" required:NO
        value:@"" help:nil remedy:@"Enter a URL."];
    assert([address lumenTextInputPurpose] == LMInputNormal && [address lumenTextInputHints] == LMInputNoHints);
    [address setInputPurpose:LMInputURL hints:LMInputSensitive];
    assert([address lumenTextInputPurpose] == LMInputURL && [address lumenTextInputHints] == LMInputSensitive);
    assert([code lumenTextInputPurpose] == LMInputPIN && ![code isKindOfClass:[NSSecureTextField class]]);
    [sheet focusFieldForKey:@"new" selectingRange:NSMakeRange(0, 0)];
    NSTextView *editor = (NSTextView *)[win firstResponder];
    [editor insertText:@"2a 7"];
    assert([[sheet stringForKey:@"new"] isEqual:@"27"] && [[editor string] isEqual:@"27"]);
    unichar arabic[] = {0x0663, 0x06F4, 0xFF15};
    [editor insertText:[NSString stringWithCharacters:arabic length:3]];
    assert([[sheet stringForKey:@"new"] isEqual:@"2734"]);       // of any script, and no more than asked for
    [sheet submitSheet:nil];
    assert(asked->answered == 1 && asked->confirmed && [asked->read isEqual:@"2734"]);
    assert(![[code stringValue] length] && ![LMReview activeIn:win]);

    // Letters stay when a device may ask for them.
    sheet = [LMFormSheet presentFormIn:win header:0 title:@"Pair?" explanation:nil confirm:@"Pair" target:asked action:@selector(done:)];
    code = [sheet addCodeField:@"new" label:@"Code" digits:0 help:nil remedy:@"Type it."];
    [sheet focusFieldForKey:@"new" selectingRange:NSMakeRange(0, 0)];
    [(NSTextView *)[win firstResponder] insertText:@"ab12"];
    assert([[sheet stringForKey:@"new"] isEqual:@"ab12"]);
    // The device stopped waiting: the sheet goes and nobody is told an answer.
    [sheet withdraw];
    assert(asked->answered == 1 && ![LMReview activeIn:win] && ![[code stringValue] length]);

    // Return answers no while the keyboard is on Cancel, whatever was typed.
    sheet = [LMFormSheet presentFormIn:win header:0 title:@"Pair?" explanation:nil confirm:@"Pair" target:asked action:@selector(done:)];
    [sheet addCodeField:@"new" label:@"Code" digits:0 help:nil remedy:@"Type it."];
    [sheet focusFieldForKey:@"new" selectingRange:NSMakeRange(0, 0)];
    [(NSTextView *)[win firstResponder] insertText:@"1234"];
    assert([sheet performKeyEquivalent:press(win, @"\t", 0)]);
    assert([[(NSButton *)[win firstResponder] title] isEqual:@"Cancel"]);
    assert([sheet performKeyEquivalent:press(win, @"\r", 0)]);
    assert(asked->answered == 2 && !asked->confirmed && ![LMReview activeIn:win]);

    // A code to compare is on its own plate, in what is read first, and fits at any size.
    LMReview *compare = [LMReview presentIn:win header:0 title:@"Type this code" explanation:@"Then press Enter there."
        confirm:nil target:asked action:@selector(done:)];
    NSArray *before = [NSArray arrayWithArray:[compare subviews]];
    [compare setCode:@"482 916"];
    [compare setTextScale:2 touch:NO rightToLeft:YES];
    assert([[compare code] isEqual:@"482 916"] && [before count]);
    assert([[compare accessibilityHelp] rangeOfString:@"482 916"].location != NSNotFound);
    [compare setCode:nil];
    assert(![compare code] && [[compare accessibilityHelp] rangeOfString:@"482"].location == NSNotFound);
    [compare withdraw];
    assert(asked->answered == 2 && ![LMReview activeIn:win]);
}

int main(int argc, const char **argv) {
    (void)argc; (void)argv;
    setenv("LUMEN_REDUCED_MOTION", "YES", 1);
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];

    NSWindow *win = [[[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 460)
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO] autorelease];
    [win setTitle:@"Form sheet probe"];
    [win makeKeyAndOrderFront:nil];

    codes(win);
    SheetHarness *harness = [[[SheetHarness alloc] init] autorelease];

    // 1. Present sheet with field + LMChoice, test invalid value rejection, then fix and submit
    LMFormSheet *sheet = [LMFormSheet presentFormIn:win header:LMSizeHeader
        title:@"Create Archive"
        explanation:@"Compress 3 selected items."
        confirm:@"Create Archive"
        target:harness action:@selector(sheetDone:)];
    assert(sheet != nil);
    assert([LMReview activeIn:win] == sheet);
    [sheet setValidator:harness];

    NSTextField *nameField = [sheet addField:@"name" label:@"Archive name" required:YES
        value:@"Summer Photos.zip"
        help:@"Choose a name for the new archive."
        remedy:@"Enter a valid archive name."];
    LMChoice *choice = [[[LMChoice alloc] initWithFrame:NSMakeRect(0, 0, 240, LMSizeControl) pullsDown:NO] autorelease];
    [choice addItemsWithTitles:[NSArray arrayWithObjects:
        @"ZIP (.zip) — Compatible everywhere",
        @"TAR.GZ (.tar.gz) — Linux & macOS archive",
        @"7-Zip (.7z) — High compression", nil]];
    [choice selectItemAtIndex:0];
    [sheet addControl:@"format" label:@"Format" control:choice help:nil];

    // Help under a control follows its value and takes room only while it says something.
    NSString *note = @"Opens on any computer without another app.";
    CGFloat plain = NSHeight([[choice superview] frame]);
    [sheet setHelp:note forKey:@"format"];
    NSTextField *shown = nil;
    for (NSView *each in [[choice superview] subviews])
        if ([each isKindOfClass:[NSTextField class]] && [[(NSTextField *)each stringValue] isEqual:note]) shown = (NSTextField *)each;
    assert(shown && NSHeight([shown frame]) > 0 && NSMinY([shown frame]) >= NSMaxY([choice frame]));
    assert(NSHeight([[choice superview] frame]) > plain);
    [sheet setHelp:nil forKey:@"format"];
    assert(NSHeight([[choice superview] frame]) == plain && ![[shown stringValue] length]);
    [sheet setHelp:note forKey:@"format"];

    NSString *stem = LMArchiveStemForFilename(@"Summer Photos.zip");
    [sheet focusFieldForKey:@"name" selectingRange:NSMakeRange(0, [stem length])];
    NSText *ed = [nameField currentEditor];
    assert(ed != nil);
    assert(NSEqualRanges([ed selectedRange], NSMakeRange(0, [@"Summer Photos" length])));

    // Reject slash in filename without dismissing
    [nameField setStringValue:@"bad/name.zip"];
    [sheet submitSheet:nil];
    assert(!harness->callbackFired);
    assert([LMReview activeIn:win] == sheet);

    // Fix name, switch choice to TAR.GZ, resize to compact 320px & Dark Mode, then submit
    [choice selectItemAtIndex:1];
    [nameField setStringValue:LMArchiveApplyFormatToFilename(@"Summer Photos.zip", LMArchiveFormatTarGz)];
    [win setContentSize:NSMakeSize(320, 420)];
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAppearanceDidChangeNotification object:nil];
    [sheet submitSheet:nil];

    assert(harness->callbackFired);
    assert(harness->wasConfirmed);
    assert([harness->submittedName isEqualToString:@"Summer Photos.tar.gz"]);
    assert(harness->submittedFormatIdx == 1);
    assert([LMReview activeIn:win] == nil);

    // A sheet that only asks to choose starts on the choice, and Return takes it.
    for (int careful = 0; careful < 2; careful++) {
        harness->callbackFired = NO;
        LMFormSheet *shares = [LMFormSheet presentFormIn:win header:LMSizeHeader
            title:@"Shared Folders on Studio" explanation:@"Choose a folder to open in Files." confirm:@"Connect"
            target:harness action:@selector(sheetDone:)];
        LMChoice *share = [[[LMChoice alloc] initWithFrame:NSMakeRect(0, 0, 240, LMSizeControl) pullsDown:NO] autorelease];
        [share addItemsWithTitles:[NSArray arrayWithObjects:@"Family", @"Photos", nil]];
        [shares addControl:@"share" label:@"Shared folder" control:share help:nil];
        assert([win firstResponder] == share);
        if (careful) {
            [shares requireExplicitConfirmation];
            assert([win firstResponder] != share);
        }
        NSEvent *enter = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
            windowNumber:[win windowNumber] context:nil characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36];
        assert([shares performKeyEquivalent:enter]);
        assert(harness->callbackFired && harness->wasConfirmed == !careful);
        assert([LMReview activeIn:win] == nil);
    }

    // 2. Cancel via LMReview cancelActiveIn: restores clean state with confirmed == NO
    harness->callbackFired = NO;
    LMFormSheet *sheet2 = [LMFormSheet presentFormIn:win header:LMSizeHeader
        title:@"Extract Archive" explanation:nil confirm:@"Extract"
        target:harness action:@selector(sheetDone:)];
    [sheet2 addField:@"name" label:@"Destination" required:YES value:@"/tmp/Studio"
        help:nil remedy:@"Choose a folder."];
    for (int i=0; i<4; i++)
        [sheet2 addField:[NSString stringWithFormat:@"extra%d",i] label:@"Folder" required:NO
            value:@"" help:nil remedy:@"Choose a folder."];
    [sheet2 setDocument:@"Read this before choosing the destination."];
    NSTextView *preview = textIn(sheet2);
    assert(preview && NSHeight([[preview superview] frame]) > 0);
    assert(NSMaxY([[preview superview] frame]) < NSMinY([[sheet2 fieldForKey:@"name"] frame]));
    NSButton *details = [sheet2 addDetailsDisclosure:@"More options"];
    NSView *page = [details superview];
    assert(NSMaxY([details frame]) > NSHeight([page visibleRect]));
    assert(NSMinY([page visibleRect]) == 0);
    NSTextField *optional = [sheet2 addField:@"option" label:@"Option" required:YES
        value:@"Draft" help:nil remedy:@"Enter a value."];
    assert([optional isHidden]);
    [details performClick:nil];
    assert(![optional isHidden]);
    [sheet2 setString:@"" forKey:@"option"];
    [details performClick:nil];
    assert([optional isHidden]);
    [sheet2 submitSheet:nil];
    assert(![optional isHidden] && !harness->callbackFired);
    assert([LMReview cancelActiveIn:win]);
    assert(harness->callbackFired && !harness->wasConfirmed);
    assert([LMReview activeIn:win] == nil);

    // A separate action such as Guest must be reachable without filling the form.
    LMFormSheet *login = [LMFormSheet presentFormIn:win header:0 title:@"Sign In" explanation:nil
        confirm:@"Sign In" target:harness action:@selector(sheetDone:)];
    [login addField:@"name" label:@"User name" required:YES value:@"" help:nil remedy:@"Enter your name."];
    [login offerAlternative:@"Guest"];
    [login focusFieldForKey:@"name" selectingRange:NSMakeRange(0, 0)];
    assert([login performKeyEquivalent:press(win, @"\t", 0)]);
    assert([[(NSButton *)[win firstResponder] title] isEqual:@"Guest"]);
    assert([login performKeyEquivalent:press(win, @"\r", 0)]);
    assert([login choseAlternative] && !harness->wasConfirmed && ![LMReview activeIn:win]);

    secretsAndWork(win);

    for (int tab = 0; tab <= 1; tab++) {
        LMFormSheet *consent = [LMFormSheet presentFormIn:win header:0
            title:@"Show messages?" explanation:nil confirm:@"Show Messages"
            target:harness action:@selector(sheetDone:)];
        [consent requireExplicitConfirmation];
        assert([[(NSButton *)[win firstResponder] title] isEqual:@"Cancel"]);
        assert([[[win defaultButtonCell] title] isEqual:@"Show Messages"]);
        for (int step = 0; step <= tab; step++) {
            NSString *key = step < tab ? @"\t" : @"\r";
            NSEvent *event = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint
                modifierFlags:0 timestamp:0 windowNumber:[win windowNumber] context:nil
                characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:0];
            assert([consent performKeyEquivalent:event]);
        }
        assert([LMReview activeIn:win] == nil && harness->wasConfirmed == tab);
    }
    // Something to read in full before answering. The text is whole and can be
    // selected, the safe answer says what it does and keeps the keyboard, and
    // what is acted on is the text that was shown.
    NSMutableString *report = [NSMutableString stringWithString:@"Hardware report 2\n\n"];
    for (int i = 0; i < 40; i++) [report appendFormat:@"Part %d: found, with a driver\n", i];
    // Optional text stays off the initial sheet. Toggling it neither
    // answers the question nor changes the safe default, even in Preview.
    for (int preview = 0; preview <= 1; preview++) {
        harness->callbackFired = NO;
        LMReview *asking = [LMReview presentIn:win header:0 title:@"Install Paint?"
            explanation:@"For everyone." confirm:preview ? nil : @"Install" target:harness action:@selector(reviewDone:)];
        [asking offerDetails:report];
        assert(!textIn(asking));
        NSButton *safe = (NSButton *)[win firstResponder];
        assert([asking performKeyEquivalent:press(win, @"\t", NSShiftKeyMask)]);
        NSButton *toggle = (NSButton *)[win firstResponder];
        assert([[toggle title] isEqual:@"Show Details"]);
        [toggle performClick:nil];
        assert([[toggle title] isEqual:@"Hide Details"] && [[asking document] isEqual:report]);
        assert(!harness->callbackFired && [win defaultButtonCell] == [safe cell]);
        assert([asking performKeyEquivalent:press(win, @"\t", 0)] && [win firstResponder] == textIn(asking));
        [toggle performClick:nil];
        assert(!textIn(asking) && [win firstResponder] == toggle && !harness->callbackFired);
        assert([asking performKeyEquivalent:press(win, @"\r", 0)] && harness->callbackFired && !harness->wasConfirmed);
    }
    for (int send = 0; send <= 1; send++) {
        harness->callbackFired = NO;
        LMReview *asking = [LMReview presentIn:win header:0 title:@"Send this report?"
            explanation:@"It goes to the project." confirm:@"Send" target:harness action:@selector(reviewDone:)];
        [asking setConstructive:YES];
        [asking setDismissTitle:@"Don’t Send"];
        [asking setDocument:report];
        NSButton *safe = (NSButton *)[win firstResponder];
        assert([[safe title] isEqual:@"Don’t Send"] && [[[win defaultButtonCell] title] isEqual:@"Don’t Send"]);
        assert([(LMReviewButton *)safe lmButtonRole] == LMButtonRoleSecondary);
        NSTextView *text = textIn(asking);
        assert(text && [text isSelectable] && ![text isEditable] && [[asking document] isEqual:report]);
        // Every line is laid out. The sheet scrolls, not the text.
        NSView *paper = [text superview], *scrolled = [paper superview];
        CGFloat line = [[text layoutManager] defaultLineHeightForFont:[text font]];
        assert(NSHeight([text frame]) >= 42 * line && NSHeight([paper frame]) > NSHeight([text frame]));
        assert(NSMaxY([paper frame]) <= NSHeight([scrolled frame]) && NSHeight([scrolled frame]) > NSHeight([scrolled visibleRect]));
        assert(NSMaxX([paper frame]) <= NSWidth([scrolled visibleRect]) + 1);
        // Tab goes to the verb, then to the text, then back to the safe answer.
        assert([asking performKeyEquivalent:press(win, @"\t", 0)]);
        NSButton *verb = (NSButton *)[win firstResponder];
        assert([[verb title] isEqual:@"Send"] && [(LMReviewButton *)verb lmButtonRole] == LMButtonRolePrimary);
        if (send) {
            [verb performClick:nil];
            assert(harness->callbackFired && harness->wasConfirmed && [harness->reviewed isEqual:report]);
            continue;
        }
        assert([asking performKeyEquivalent:press(win, @"\t", 0)] && [win firstResponder] == text);
        assert(![asking performKeyEquivalent:press(win, @"a", 0)] && ![text selectedRange].length);
        assert([asking performKeyEquivalent:press(win, @"a", NSControlKeyMask)]);
        assert(NSEqualRanges([text selectedRange], NSMakeRange(0, [report length])));
        assert([asking performKeyEquivalent:press(win, @"c", NSControlKeyMask)] && [LMReview activeIn:win] == asking);
        // With the keyboard in the text the arrows still scroll the sheet.
        CGFloat before = NSMinY([scrolled visibleRect]);
        [text keyDown:press(win, [NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey], 0)];
        assert(NSMinY([scrolled visibleRect]) > before);
        // End shows the last line and Home the first, from the text and from an answer.
        NSString *home = [NSString stringWithFormat:@"%C", (unichar)NSHomeFunctionKey];
        NSString *end = [NSString stringWithFormat:@"%C", (unichar)NSEndFunctionKey];
        [text keyDown:press(win, end, 0)];
        assert(NSMaxY([scrolled visibleRect]) >= NSMaxY([scrolled bounds]) - 1 && NSMinY([scrolled visibleRect]) > before);
        [text keyDown:press(win, home, 0)];
        assert(NSMinY([scrolled visibleRect]) == NSMinY([scrolled bounds]));
        [win makeFirstResponder:safe];
        [safe keyDown:press(win, end, 0)];
        assert(NSMaxY([scrolled visibleRect]) >= NSMaxY([scrolled bounds]) - 1);
        [safe keyDown:press(win, home, 0)];
        assert(NSMinY([scrolled visibleRect]) == NSMinY([scrolled bounds]));
        [win makeFirstResponder:text];
        assert([asking performKeyEquivalent:press(win, @"\t", 0)] && [win firstResponder] == safe);
        // Return is the safe answer wherever the keyboard is.
        [win makeFirstResponder:text];
        [text keyDown:press(win, @"\r", 0)];
        assert(harness->callbackFired && !harness->wasConfirmed && [LMReview activeIn:win] == nil);
    }
    printf("LumenKit LMFormSheet validation, stem selection, compact layout and cancel, and a review of a text to read passed\n");

    // LMReview blocks momentum scroll and absorbs mouseMoved:.
    NSWindow *rvWin = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 500, 400)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [rvWin setReleasedWhenClosed:NO];
    LMReview *rvSheet = [LMReview presentIn:rvWin header:0 title:@"Check sheet?"
        explanation:@"Sheet absorbs mouse moves." confirm:@"Continue"
        target:harness action:@selector(reviewDone:)];
    assert(rvSheet && [rvSheet lumenBlocksScrollMomentum]);
    [rvSheet mouseMoved:[NSEvent mouseEventWithType:NSMouseMoved location:NSMakePoint(10, 10)
        modifierFlags:0 timestamp:0 windowNumber:[rvWin windowNumber] context:nil eventNumber:1 clickCount:0 pressure:0]];
    assert(LMWindowHasActiveSheet(rvWin));
    assert([LMReview cancelActiveIn:rvWin]);
    [rvWin close];
    [rvWin release];

    // LMChoiceMenu resizes with owner and dismisses on window resize.
    NSWindow *chWin = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 400, 300)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [chWin setReleasedWhenClosed:NO];
    LMChoice *resizeChoice = [[[LMChoice alloc] initWithFrame:NSMakeRect(20, 20, 120, 32)] autorelease];
    [resizeChoice addItemsWithTitles:[NSArray arrayWithObjects:@"One", @"Two", @"Three", nil]];
    [[chWin contentView] addSubview:resizeChoice];
    [resizeChoice mouseDown:nil];
    NSView *menuOverlay = [[[chWin contentView] subviews] lastObject];
    assert([menuOverlay isKindOfClass:[LMChoiceMenu class]]);
    assert(([menuOverlay autoresizingMask] & (NSViewWidthSizable | NSViewHeightSizable)) ==
           (NSViewWidthSizable | NSViewHeightSizable));
    [chWin setContentSize:NSMakeSize(460, 340)];
    assert(![menuOverlay superview]);
    [chWin close];
    [chWin release];

    // LMForm addControl: supports LMChoice + NSSwitchButton, pairing at >=420 and collapsing at 320.
    {
        LMForm *inlineForm = [[[LMForm alloc] initWithFrame:NSMakeRect(0, 0, 560, 420)
            title:@"Entry" action:@"Save" resultExample:@"" delegate:nil] autorelease];
        NSTextField *titleField = [inlineForm addField:@"title" label:@"Title" required:YES value:@"Oil" help:@"" remedy:@"Enter a title."];
        LMChoice *catChoice = [[[LMChoice alloc] initWithFrame:NSMakeRect(0, 0, 140, 32)] autorelease];
        [catChoice addItemsWithTitles:[NSArray arrayWithObjects:@"Car", @"Home", nil]];
        [inlineForm addControl:@"category" label:@"Category" control:catChoice help:@"Pick a group."];
        NSButton *remSwitch = [[[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 180, 32)] autorelease];
        [remSwitch setButtonType:NSSwitchButton];
        [inlineForm addControl:@"remind" label:@"Remind me" control:remSwitch help:@""];
        [inlineForm pairField:@"title" withField:@"category"];
        assert([inlineForm controlForKey:@"title"] == titleField);
        assert([inlineForm controlForKey:@"category"] == catChoice);
        assert([inlineForm controlForKey:@"remind"] == remSwitch);
        assert([[remSwitch title] isEqualToString:@"Remind me"]);
        assert([inlineForm fieldForKey:@"category"] == nil);
        [inlineForm contentHeightForWidth:520];
        assert(fabs(NSMinY([titleField frame]) - NSMinY([catChoice frame])) < 1.0);
        assert(NSMinX([catChoice frame]) > NSMaxX([titleField frame]));
        [inlineForm contentHeightForWidth:320];
        assert(NSMinY([catChoice frame]) > NSMaxY([titleField frame]));
        assert([titleField nextKeyView] == catChoice);
        assert([catChoice nextKeyView] == remSwitch);
    }

    [pool drain];
    return 0;
}
