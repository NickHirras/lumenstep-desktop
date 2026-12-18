// SPDX-License-Identifier: GPL-2.0-or-later
// Write the starter as an ordinary GNUstep interface. Gorm owns it after creation.
#import <LumenStep/LumenKit.h>
#import <LumenStep/LumenTokens.h>
#import <GNUstepGUI/GSGormLoading.h>

static void addConnection(GSNibContainer *model, Class kind, NSString *from, NSString *to, NSString *label) {
    NSNibConnector *link = [[[kind alloc] init] autorelease];
    [link setSource:from];
    [link setDestination:to];
    [link setLabel:label];
    [[model connections] addObject:link];
}

static void addObject(GSNibContainer *model, id object, NSString *name, NSString *parent) {
    [[model nameTable] setObject:object forKey:name];
    addConnection(model, [NSNibConnector class], name, parent, nil);
    if ([parent isEqual:@"NSOwner"]) [[model topLevelObjects] addObject:object];
}

static void addControl(GSNibContainer *model, NSControl *control, NSString *name) {
    NSView *page = [[model nameTable] objectForKey:@"Content"];
    [page addSubview:control];
    addObject(model, control, name, @"Content");
    addObject(model, [control cell], [name stringByAppendingString:@"Cell"], name);
}

static NSTextField *textField(NSRect frame, NSString *text, BOOL editable) {
    NSTextField *field = [[[NSTextField alloc] initWithFrame:frame] autorelease];
    [field setStringValue:text];
    [field setFont:LMFont(LMTypeLabelSize, NO)];
    [field setBezeled:editable];
    [field setEditable:editable];
    [field setSelectable:editable];
    [field setDrawsBackground:editable];
    [field setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    return field;
}

BOOL LPCWriteInterface(NSString *directory, NSString *name) {
    GSNibContainer *model = [[[GSNibContainer alloc] init] autorelease];
    [[model nameTable] setObject:@"NSApplication" forKey:@"NSOwner"];
    GSNibItem *controller = [[[GSNibItem alloc] init] autorelease];
    [controller setValue:@"AppController" forKey:@"theClass"];
    addObject(model, controller, @"AppController(0)", @"NSOwner");

    NSMenu *menu = [[[NSMenu alloc] initWithTitle:name] autorelease];
    addObject(model, menu, @"NSMenu", @"NSOwner");
    addObject(model, [menu addItemWithTitle:@"Greet" action:NULL keyEquivalent:@"g"], @"GreetItem", @"NSMenu");
    addObject(model, [menu addItemWithTitle:@"Close Window" action:NULL keyEquivalent:@"w"], @"CloseItem", @"NSMenu");
    addConnection(model, [NSNibControlConnector class], @"CloseItem", @"NSFirst", @"performClose:");
    addObject(model, [menu addItemWithTitle:@"Quit" action:NULL keyEquivalent:@"q"], @"QuitItem", @"NSMenu");
    addConnection(model, [NSNibControlConnector class], @"QuitItem", @"NSFirst", @"terminate:");

    CGFloat width = LMLayoutDetailMin, inset = LMLayoutCompactInset, inner = width - 2 * inset;
    CGFloat height = 2 * inset + LMTypeLabelHeight + LMSpace1 + 2 * LMSizeControl +
        2 * LMSpace4 + LMTypeHeadingHeight;
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,width,height)
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:YES] autorelease];
    [window setReleasedWhenClosed:NO];
    [window setTitle:name];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, height)];
    [window center];
    addObject(model, window, @"MainWindow", @"NSOwner");
    [[model visibleWindows] addObject:window];
    [[model customClasses] setObject:@"LMUtilityWindow" forKey:@"MainWindow"];
    addObject(model, [window contentView], @"Content", @"MainWindow");
    CGFloat y = height - inset - LMTypeLabelHeight;
    addControl(model, textField(NSMakeRect(inset,y,inner,LMTypeLabelHeight), @"Name", NO), @"NameLabel");
    y -= LMSpace1 + LMSizeControl;
    NSTextField *field = textField(NSMakeRect(inset,y,inner,LMSizeControl), @"Sam", YES);
    addControl(model, field, @"NameField");
    [[model customClasses] setObject:@"LMLabeledField" forKey:@"NameField"];
    addConnection(model, [NSNibOutletConnector class], @"NameField", @"NameLabel", @"fieldLabel");
    y -= LMSpace4 + LMSizeControl;
    NSButton *button = [[[NSButton alloc] initWithFrame:NSMakeRect(inset,y,LMSpace10+LMSpace6,LMSizeControl)] autorelease];
    [button setTitle:@"Greet"];
    [button setFont:LMFont(LMTypeActionSize,YES)];
    [button setAutoresizingMask:NSViewMaxXMargin | NSViewMinYMargin];
    addControl(model, button, @"GreetButton");
    NSTextField *message = textField(NSMakeRect(inset,inset,inner,LMTypeHeadingHeight), @"Welcome", NO);
    [message setFont:LMFont(LMTypeHeadingSize, YES)];
    addControl(model, message, @"Message");
    addConnection(model, [NSNibControlConnector class], @"GreetButton", @"AppController(0)", @"greet:");
    addConnection(model, [NSNibControlConnector class], @"GreetItem", @"AppController(0)", @"greet:");
    addConnection(model, [NSNibOutletConnector class], @"AppController(0)", @"NameField", @"nameField");
    addConnection(model, [NSNibOutletConnector class], @"AppController(0)", @"Message", @"message");
    // A bare archived window is treated as a legacy file by Gorm. Use the
    // same template wrapper as Gorm's Typed Stream writer.
    NSMutableData *data=[NSMutableData data];
    NSArchiver *writer=[[[NSArchiver alloc] initForWritingWithMutableData:data] autorelease];
    id wrapper=[GSTemplateFactory templateForObject:window withClassName:@"LMUtilityWindow"
                               withSuperClassName:@"NSWindow"];
    [writer replaceObject:window withObject:wrapper];
    [writer replaceObject:field withObject:[GSTemplateFactory templateForObject:field
        withClassName:@"LMLabeledField" withSuperClassName:@"NSTextField"]];
    [writer encodeRootObject:model];
    return [data writeToFile:[directory stringByAppendingPathComponent:@"objects.gorm"] atomically:YES];
}
