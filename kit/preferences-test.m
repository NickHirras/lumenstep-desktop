// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenPreferences.inc>

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LMPreferences *page=[[[LMPreferences alloc] initWithFrame:NSZeroRect] autorelease];
    LMLabeledField *field=[[[LMLabeledField alloc] initWithFrame:NSZeroRect] autorelease];
    [field setStringValue:@"Untouched"];
    LMPreferenceChoice *choices=[[[LMPreferenceChoice alloc] initWithFrame:NSZeroRect] autorelease];
    [choices addItemsWithTitles:[NSArray arrayWithObjects:@"One",@"Two",nil]];
    [choices selectItemAtIndex:1];
    [page beginUpdates];
    LMPreferenceRow *first=[page addRow:@"Destination" controls:[NSArray arrayWithObject:field]];
    first->minimum=LMLayoutNavigationMin;
    [page addRow:@"Priority" controls:[NSArray arrayWithObject:choices]];
    [page endUpdates];
    for (NSInteger i=0;i<2;i++) {
        [page fitWidth:320 minimumHeight:300 scale:2 rtl:i];
        NSCAssert(NSMinY([field frame])>=NSMaxY([first->label frame])+LMSpace1,@"Narrow form stacks");
        NSCAssert(NSMaxY([field frame])<NSMinY([choices frame]),@"Reading order");
        [page fitWidth:3440 minimumHeight:300 scale:1 rtl:i];
        NSRect row=[page rowForView:field];
        NSCAssert(NSWidth(row)==LMLayoutSettingsFormMax && NSMidX(row)==1720,@"Centered form");
        NSCAssert((NSMidX([field frame])<NSMidX([first->label frame]))==i,@"Mirrored controls");
        NSCAssert([[field accessibilityLabel] isEqual:@"Destination"] && [[field stringValue] isEqual:@"Untouched"],@"Keep value and name");
        NSCAssert([[choices accessibilityLabel] isEqual:@"Priority, Two"],@"Expose effective choice");
    }
    [page beginUpdates];
    [page addRow:@"New destination" controls:[NSArray arrayWithObject:field]];
    [page endUpdates];
    NSCAssert([field superview]==page && ![choices superview] && [[field accessibilityLabel] isEqual:@"New destination"],@"Reconcile by identity");

    NSWindow *win=[[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,640,480)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO] autorelease];
    [win setContentView:page];
    NSAutoreleasePool *inner=[NSAutoreleasePool new];
    LMLabeledField *retired=[[LMLabeledField alloc] initWithFrame:NSMakeRect(0,0,180,28)];
    [retired setStringValue:@"Draft"];
    [page beginUpdates];
    [page addRow:@"Temporary" controls:[NSArray arrayWithObject:retired]];
    [page addRow:@"New destination" controls:[NSArray arrayWithObject:field]];
    [page endUpdates];
    [win makeFirstResponder:retired];
    [retired selectText:nil];
    [page beginUpdates];
    [page addRow:@"New destination" controls:[NSArray arrayWithObject:field]];
    [page endUpdates];
    [retired release];
    [inner drain];
    NSCAssert([[win fieldEditor:NO forObject:nil] delegate]==nil,@"Retiring an edited field clears fieldEditor delegate");
    [win makeFirstResponder:field];
    [field selectText:nil];
    NSCAssert([[win fieldEditor:NO forObject:nil] delegate]==(id)field,@"Subsequent text field safely reuses fieldEditor");

    LMPreferenceChoice *routes=[[[LMPreferenceChoice alloc] initWithFrame:NSMakeRect(20,40,260,30)] autorelease];
    [[routes menu] setAutoenablesItems:NO];
    [routes addItemsWithTitles:[NSArray arrayWithObjects:@"Built-in Audio Speaker",@"HDMI / DP 1",@"HDMI / DP 2",nil]];
    [[routes itemAtIndex:2] setEnabled:NO];
    [[routes itemAtIndex:2] setRepresentedObject:@"Unplugged"];
    [routes selectItemAtIndex:0];
    [page beginUpdates];
    [page addRow:@"Output" controls:[NSArray arrayWithObject:routes]];
    [page endUpdates];
    [page fitWidth:640 minimumHeight:300 scale:1 rtl:NO];
    LMChoiceMenu *menu=[[[LMChoiceMenu alloc] init] autorelease];
    [menu open:routes];
    NSCAssert([win firstResponder]==menu,@"Choice menu takes first responder");
    unichar endKey=NSEndFunctionKey, enterKey='\r';
    NSEvent *toEnd=[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:[win windowNumber] context:nil
        characters:[NSString stringWithCharacters:&endKey length:1]
        charactersIgnoringModifiers:[NSString stringWithCharacters:&endKey length:1]
        isARepeat:NO keyCode:0];
    [menu keyDown:toEnd];
    [menu display];
    NSEvent *commit=[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:[win windowNumber] context:nil
        characters:[NSString stringWithCharacters:&enterKey length:1]
        charactersIgnoringModifiers:[NSString stringWithCharacters:&enterKey length:1]
        isARepeat:NO keyCode:0];
    [menu keyDown:commit];
    NSCAssert([routes indexOfSelectedItem]==1,@"Disabled Unplugged choice item is skipped by keyboard navigation");
    [pool drain]; return 0;
}
