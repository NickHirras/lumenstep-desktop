// SPDX-License-Identifier: LGPL-2.1-or-later
#import <AppKit/AppKit.h>
#import <LumenStep/LumenForm.inc>
#import <LumenStep/LumenChoice.h>
#import <LumenStep/LumenArchive.h>
#include <assert.h>

@interface SheetHarness : NSObject <LMFormSheetValidator> {
@public
    BOOL callbackFired;
    BOOL wasConfirmed;
    NSString *submittedName;
    NSInteger submittedFormatIdx;
}
@end

@implementation SheetHarness
- (void)dealloc {
    [submittedName release];
    [super dealloc];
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
    printf("LumenKit LMFormSheet validation, stem selection, compact layout and cancel passed\n");
    [pool drain];
    return 0;
}
