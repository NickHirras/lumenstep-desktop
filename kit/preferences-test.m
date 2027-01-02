// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenPreferences.inc>

// In a window that reads from the right.
@interface MirroredChoice : LMChoice
@end
@implementation MirroredChoice
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection { return NSUserInterfaceLayoutDirectionRightToLeft; }
@end
// How far the first and the last thing in a row of an open list are from its two ends.
static NSPoint margins(LMChoice *choice, NSUInteger row) {
    LMChoiceMenu *menu=[[[LMChoiceMenu alloc] init] autorelease];
    [menu open:choice];
    NSRect box=NSInsetRect([menu lumenAccessibilityFrameAtIndex:row],0,2);
    [[choice window] display];
    NSBitmapImageRep *rep=[menu bitmapImageRepForCachingDisplayInRect:[menu bounds]];
    [menu cacheDisplayInRect:[menu bounds] toBitmapImageRep:rep];
    NSInteger first=-1, last=-1, step=[rep bitsPerPixel]/8;
    for (NSInteger x=(NSInteger)NSMinX(box)+2;x<NSMaxX(box)-2;x++) for (NSInteger y=(NSInteger)NSMinY(box);y<NSMaxY(box);y++) {
        unsigned char *at=[rep bitmapData]+y*[rep bytesPerRow]+x*step, *bare=[rep bitmapData]+y*[rep bytesPerRow]+((NSInteger)NSMinX(box)+1)*step;
        if (abs(at[0]-bare[0])+abs(at[1]-bare[1])+abs(at[2]-bare[2])<40) continue;
        if (first<0) first=x;
        last=x;
    }
    [menu finish:NO];
    return NSMakePoint(first-NSMinX(box),NSMaxX(box)-1-last);
}

@interface OwnedChoice : LMChoice
@end
@implementation OwnedChoice
- (NSRect)choiceRect { return [self convertRect:[[self superview] bounds] fromView:[self superview]]; }
- (NSView *)choiceFocus { return [self superview]; }
@end

// Three switch rows. The first says these words, the second can speak and has nothing to say.
static LMPreferenceRow *noted(LMPreferences *page, NSArray *switches, NSString *words, BOOL error, CGFloat width,
        LMPreferenceRow **silent) {
    [page beginUpdates];
    LMPreferenceRow *speaking=[page addRow:@"Files" controls:[NSArray arrayWithObject:[switches objectAtIndex:0]]];
    if (words) [page setNote:words error:error under:[switches objectAtIndex:0] key:@"files"];
    *silent=[page addRow:@"Photos" controls:[NSArray arrayWithObject:[switches objectAtIndex:1]]];
    [page setNote:@"" error:NO under:[switches objectAtIndex:1] key:@"photos"];
    [page addRow:@"Music" controls:[NSArray arrayWithObject:[switches objectAtIndex:2]]];
    [page endUpdates];
    [page fitWidth:width minimumHeight:300 scale:1 rtl:NO];
    return speaking;
}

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
    NSCAssert(![routes noteAtIndex:2],@"An item's object is the owner's own until notes are asked for");
    [routes setShowsNotes:YES];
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
    NSCAssert([[menu lumenAccessibilityLabelAtIndex:2] isEqual:@"HDMI / DP 2, Unplugged"],@"Speak what stands after a title");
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
    // Read from the right, the title starts after the check mark's place at the right and the note ends at the left.
    NSWindow *shown=[[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,320,240) styleMask:NSTitledWindowMask
        backing:NSBackingStoreBuffered defer:NO] autorelease];
    [shown setReleasedWhenClosed:NO];
    [shown orderFront:nil];
    NSPoint side[2];
    for (int i=0;i<2;i++) {
        LMChoice *noted=[[[(i ? [MirroredChoice class] : [LMChoice class]) alloc] initWithFrame:NSMakeRect(20,140,240,30)] autorelease];
        [noted addItemsWithTitles:[NSArray arrayWithObjects:@"Tide",@"Harbor",nil]];
        [[noted itemAtIndex:1] setRepresentedObject:@"Used up"];
        [noted setShowsNotes:YES];
        [[shown contentView] addSubview:noted];
        side[i]=margins(noted,1);
        [noted removeFromSuperview];
    }
    [shown close];
    NSCAssert(side[0].x>15 && side[0].y<15,@"A title leads and its note trails, not %g and %g",side[0].x,side[0].y);
    NSCAssert(fabs(side[1].y-side[0].x)<4 && fabs(side[1].x-side[0].y)<4,@"Mirrored it is the other way round: %g and %g, then %g and %g",
        side[0].x,side[0].y,side[1].x,side[1].y);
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

    // What a row says about itself sits under it and moves nothing above it.
    NSString *plain=@"Turn on to see your files here.", *asked=@"A page opens in your browser to ask once more. Choose the same account there.";
    NSString *failed=@"That didn't work. Check that you're online, then turn it on again.";
    NSSwitch *quiet=[[[NSSwitch alloc] initWithFrame:NSZeroRect] autorelease], *below=[[[NSSwitch alloc] initWithFrame:NSZeroRect] autorelease];
    NSArray *three=[NSArray arrayWithObjects:sw,quiet,below,nil];
    LMPreferenceRow *speaking=nil, *silent=nil;
#define say(words,error,width) speaking=noted(page,three,words,error,width,&silent)
    [page setGrouped:YES];
    say(nil,NO,680);
    NSRect bare=[sw frame] /* with room around it for its ring */, label=[speaking->label frame];
    CGFloat next=NSMinY([below frame]);
    NSCAssert(!speaking->note && !silent->note,@"A row with nothing to say has no line under it");
    say(plain,NO,680);
    LMPalette palette=LMPaletteCurrent();
    NSColor *danger=LMRawColor(palette.dark ? LMPaletteDarkDanger : LMPaletteLightDanger);
    NSCAssert(NSEqualRects([sw frame],bare) && NSEqualRects([speaking->label frame],label),@"The label and the switch stay where they were");
    NSCAssert(NSMinY([speaking->note frame])>=MAX(NSMaxY(bare),NSMaxY(label)) && NSMaxY([speaking->note frame])<NSMinY([quiet frame]),
        @"The words are under their own row and above the next");
    NSCAssert(NSMinX([speaking->note frame])==NSMinX(label) && NSMaxX([speaking->note frame])==NSMaxX(bare)-LMSpace1,@"The words take the width of the row");
    NSCAssert([speaking->note superview]==page && [[speaking->note stringValue] isEqual:plain] && ![speaking->mark superview] &&
        [[speaking->note textColor] isEqual:LMRawColor(palette.muted)] && ![[speaking->note textColor] isEqual:danger],
        @"Plain words are muted, with no mark and no red");
    NSCAssert(NSEqualRects([page rowWithNewNote],speaking->frame),@"New words under a row that was on the page are announced");
    CGFloat roomy=NSMinY([below frame]), line=NSHeight([speaking->note frame]);
    NSCAssert(roomy>next,@"The words open room under their row");
    say(failed,YES,680);
    NSCAssert([[speaking->note textColor] isEqual:danger] && [speaking->mark superview]==page &&
        NSMaxX([speaking->mark frame])<=NSMinX([speaking->note frame]) && NSMinX([speaking->mark frame])==NSMinX(label) &&
        NSMinY([speaking->mark frame])>=NSMinY([speaking->note frame]),@"An error is in the danger role with a mark before its words");
    NSCAssert(NSEqualRects([page rowWithNewNote],speaking->frame),@"Words that take the place of others are announced");
    NSCAssert(NSMinY([below frame])==roomy && NSEqualRects([sw frame],bare),@"New words of the same length move nothing");
    say(failed,YES,680);
    NSCAssert(NSIsEmptyRect([page rowWithNewNote]),@"The same words are announced once");
    say(@"",NO,680);
    NSCAssert(NSMinY([below frame])==roomy && ![[speaking->note stringValue] length] && ![speaking->mark superview],
        @"Words that go away leave their room and take their mark");
    say(asked,NO,320);
    NSCAssert(NSHeight([speaking->note frame])>=2*line-2 && NSMaxX([speaking->note frame])<=320 &&
        NSMaxY([speaking->note frame])<NSMinY([quiet frame]) && NSMinY([speaking->note frame])>=NSMaxY([sw frame]),
        @"Long words wrap under the row at compact width");
    CGFloat wrapped=NSMinY([below frame]);
    say(plain,NO,320);
    NSCAssert(NSMinY([below frame])==wrapped,@"A shorter sentence keeps the room of the longest");
    [page forgetNotes];
    say(nil,NO,680);
    NSCAssert(NSMinY([below frame])==next && !speaking->note,@"Leaving the page gives the room back");
    [page forgetNotes];
    say(plain,NO,680);
    NSCAssert(NSIsEmptyRect([page rowWithNewNote]),@"What a row says when the page opens is not announced");
    NSButton *inside=[[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [sw addSubview:inside];
    [page beginUpdates];
    speaking=[page addRow:@"Files" controls:[NSArray arrayWithObject:sw]];
    [page setNote:failed error:YES under:inside key:@"files"];
    [page endUpdates];
    NSCAssert([[speaking->note stringValue] isEqual:failed] && NSEqualRects([page rowWithNewNote],speaking->frame),
        @"A view inside a row's control speaks for the row");
    [inside removeFromSuperview];
    [page forgetNotes];
    [page fitWidth:680 minimumHeight:300 scale:1 rtl:YES];
    say(failed,YES,680);
    [page fitWidth:680 minimumHeight:300 scale:1 rtl:YES];
    NSCAssert(NSMinX([speaking->mark frame])>=NSMaxX([speaking->note frame]) && NSMaxX([speaking->mark frame])==NSMaxX([speaking->label frame]),
        @"The mark leads the words from the right in a right-to-left layout");

    // Indented child switch rows align their trailing switches with top-level rows in both LTR and RTL.
    NSSwitch *topSw=[[[NSSwitch alloc] initWithFrame:NSZeroRect] autorelease];
    NSSwitch *subSw=[[[NSSwitch alloc] initWithFrame:NSZeroRect] autorelease];
    [page setGrouped:YES];
    [page beginUpdates];
    LMPreferenceRow *topRow=[page addRow:@"Group" controls:[NSArray arrayWithObject:topSw]];
    LMPreferenceRow *subRow=[page addRow:@"Child" controls:[NSArray arrayWithObject:subSw]];
    subRow->indent=24;
    [page endUpdates];
    [page fitWidth:640 minimumHeight:300 scale:1 rtl:NO];
    NSCAssert(NSMinX([subRow->label frame])==NSMinX([topRow->label frame])+24,@"Indented LTR label");
    NSCAssert(NSMaxX([subSw frame])==NSMaxX([topSw frame]),@"Indented LTR switch aligns with parent");
    [page fitWidth:640 minimumHeight:300 scale:1 rtl:YES];
    NSCAssert(NSMaxX([subRow->label frame])==NSMaxX([topRow->label frame])-24,@"Indented RTL label");
    NSCAssert(NSMinX([subSw frame])==NSMinX([topSw frame]),@"Indented RTL switch aligns with parent");
    [page beginUpdates];
    LMPreferenceRow *firstHeader=[page addRow:@"First model" controls:nil];
    firstHeader->groupHeader=YES;
    topRow=[page addRow:@"Variant" controls:[NSArray arrayWithObject:topSw]];
    LMPreferenceRow *secondHeader=[page addRow:@"Second model" controls:nil];
    secondHeader->groupHeader=YES;
    subRow=[page addRow:@"Variant" controls:[NSArray arrayWithObject:subSw]];
    [page endUpdates];
    [page fitWidth:640 minimumHeight:300 scale:1 rtl:NO];
    NSCAssert(NSMaxY(firstHeader->plateRect)==NSMinY(topRow->plateRect) &&
        NSMaxY(secondHeader->plateRect)==NSMinY(subRow->plateRect) &&
        NSMaxY(topRow->plateRect)+LMSpace4<=NSMinY(secondHeader->plateRect),@"Separate adjacent groups at headers");
    [pool drain]; return 0;
}
