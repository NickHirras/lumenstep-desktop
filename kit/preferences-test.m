// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenPreferences.inc>

@interface OwnedChoice : LMChoice
@end
@implementation OwnedChoice
- (NSRect)choiceRect { return [self convertRect:[[self superview] bounds] fromView:[self superview]]; }
- (NSView *)choiceFocus { return [self superview]; }
@end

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
    NSCAssert([routes accessibilityExpanded] && [menu lumenAccessibilityMenuOwner]==routes,@"Expose the open state");
    NSCAssert([[menu lumenAccessibilityItemIDs] count]==3 && [[menu lumenAccessibilityLabelAtIndex:1] isEqual:@"HDMI / DP 1"],
        @"Expose every option by title");
    NSCAssert([[menu lumenAccessibilityMenuItemAtIndex:0] state]==NSOnState && [[menu lumenAccessibilityMenuItemAtIndex:1] state]==NSOffState,
        @"Mark the selected option");
    NSCAssert([menu lumenAccessibilityFocusIndex]==0,@"The selected option starts highlighted");
    NSCAssert(NSMinY([menu lumenAccessibilityFrameAtIndex:1])==NSMaxY([menu lumenAccessibilityFrameAtIndex:0]),@"Report row frames");
    NSCAssert(![menu lumenAccessibilityFocusAtIndex:2] && ![menu lumenAccessibilityActivateAtIndex:2] &&
        [win firstResponder]==menu,@"Refuse an unavailable option");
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
    NSCAssert(![routes accessibilityExpanded] && [win firstResponder]==routes,@"Closing returns focus to the choice");
    NSCAssert([routes accessibilityPerformPress] && [routes accessibilityExpanded],@"Press opens the in-window list");
    id<LMAccessibleCollection> opened=(id)[win firstResponder];
    NSCAssert([opened lumenAccessibilityFocusIndex]==1 && [opened lumenAccessibilityActivateAtIndex:0],@"Activate an option");
    NSCAssert([routes indexOfSelectedItem]==0 && ![routes accessibilityExpanded] && [win firstResponder]==routes,@"Commit and close");
    // An editable field can own the list: it hangs from the field and gives focus back.
    NSTextField *typed=[[[NSTextField alloc] initWithFrame:NSMakeRect(20,90,260,30)] autorelease];
    OwnedChoice *owned=[[[OwnedChoice alloc] initWithFrame:NSMakeRect(230,0,30,30)] autorelease];
    [owned addItemsWithTitles:[NSArray arrayWithObjects:@"alex",@"sam",nil]];
    [typed addSubview:owned]; [[win contentView] addSubview:typed];
    [owned mouseDown:nil];
    id<LMAccessibleCollection> list=(id)[win firstResponder];
    NSCAssert([owned accessibilityExpanded] && NSWidth([list lumenAccessibilityFrameAtIndex:0])==252,@"The list spans its field");
    [list lumenAccessibilityActivateAtIndex:1];
    NSCAssert([[owned titleOfSelectedItem] isEqual:@"sam"] && [typed currentEditor]!=nil,@"The field resumes editing");
    // Tab leaves a closed choice without opening it.
    unichar tabKey='\t';
    NSString *tab=[NSString stringWithCharacters:&tabKey length:1];
    [win makeFirstResponder:routes];
    [routes keyDown:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:[win windowNumber] context:nil characters:tab charactersIgnoringModifiers:tab isARepeat:NO keyCode:0]];
    NSCAssert(![routes accessibilityExpanded],@"Tab moves past a choice");

    // Intrinsic hug-width buttons, inline row details and field + trailing action pairs.
    NSButton *act=[[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [act setTitle:@"Test speakers"];
    NSSwitch *sw=[[[NSSwitch alloc] initWithFrame:NSZeroRect] autorelease];
    NSTextField *entry=[[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    NSButton *save=[[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [save setTitle:@"Save"];
    [page beginUpdates];
    LMPreferenceRow *btnRow=[page addRow:nil controls:[NSArray arrayWithObject:act]];
    btnRow->hugControls=YES;
    LMPreferenceRow *swRow=[page addRow:@"Tap to click" controls:[NSArray arrayWithObject:sw]];
    [swRow setDetail:@"Tap the touchpad with one finger to click."];
    LMPreferenceRow *pairRow=[page addRow:@"Full name" controls:[NSArray arrayWithObjects:entry,save,nil]];
    pairRow->stacked=YES;
    [page endUpdates];
    [page fitWidth:680 minimumHeight:300 scale:1 rtl:NO];
    NSCAssert(NSWidth([act frame]) < 240,@"Action buttons hug their intrinsic title width");
    NSCAssert(NSMinY([swRow->detail frame]) >= NSMaxY([swRow->label frame]),@"Detail sits directly beneath its label");
    NSCAssert(NSWidth([entry frame]) > NSWidth([save frame]) * 2,@"Field gets remaining space while Save hugs its title");
    [pool drain]; return 0;
}
