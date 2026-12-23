// SPDX-License-Identifier: GPL-2.0-or-later
// lumen-gorm-compose SPEC.json OUT.gorm
// Writes an interface description as an ordinary GNUstep interface that an app
// loads with NSBundle and Interface Builder can edit. desktop/project_studio.py
// validates the description first. The result is one JSON object on stdout.
#import <LumenStep/LumenKit.h>
#import <LumenStep/LumenTokens.h>
#import <GNUstepGUI/GSGormLoading.h>
#import <GNUstepGUI/GSNibLoading.h>

static NSString * const Owner = @"NSOwner", * const First = @"NSFirst";

// Interface Builder reads data.info as this object. Only its archived form matters here.
@interface GormFilePrefsManager : NSObject <NSCoding>
@end
@implementation GormFilePrefsManager
- (void)encodeWithCoder:(NSCoder *)coder {
    int version = (1 << 16) + (5 << 8); // Gorm 1.5.0
    [coder encodeValueOfObjCType:@encode(int) at:&version];
    [coder encodeObject:@"Latest Version"];
    [coder encodeObject:@"Typed Stream"];
}
- (id)initWithCoder:(NSCoder *)coder { return self; }
@end

static void fail(NSString *format, ...) {
    va_list list;
    va_start(list, format);
    NSString *reason = [[[NSString alloc] initWithFormat:format arguments:list] autorelease];
    va_end(list);
    [NSException raise:NSInvalidArgumentException format:@"%@", reason];
}

static NSString *text(NSDictionary *spec, NSString *key, NSString *fallback) {
    id value = [spec objectForKey:key];
    return [value isKindOfClass:[NSString class]] ? value : fallback;
}
static double number(NSDictionary *spec, NSString *key, double fallback) {
    id value = [spec objectForKey:key];
    return [value isKindOfClass:[NSNumber class]] ? [value doubleValue] : fallback;
}
static BOOL flag(NSDictionary *spec, NSString *key, BOOL fallback) {
    id value = [spec objectForKey:key];
    return [value isKindOfClass:[NSNumber class]] ? [value boolValue] : fallback;
}
static NSArray *list(NSDictionary *spec, NSString *key) {
    id value = [spec objectForKey:key];
    return [value isKindOfClass:[NSArray class]] ? value : [NSArray array];
}
static NSArray *words(NSString *line) { return [line componentsSeparatedByString:@" "]; }

static NSFont *fontFor(NSDictionary *spec, CGFloat size, int weight) {
    NSDictionary *weights = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:LMTypeRegularWeight], @"regular",
        [NSNumber numberWithInt:LMTypeMediumWeight], @"medium",
        [NSNumber numberWithInt:LMTypeSemiBoldWeight], @"semibold",
        [NSNumber numberWithInt:LMTypeBoldWeight], @"bold", nil];
    NSNumber *chosen = [weights objectForKey:text(spec, @"weight", @"")];
    return LMFontWeight(number(spec, @"font_size", size), chosen ? [chosen intValue] : weight);
}

static NSString *keyEquivalent(NSDictionary *spec) {
    NSString *key = text(spec, @"key_equivalent", @"");
    if ([key isEqual:@"return"]) return @"\r";
    if ([key isEqual:@"escape"]) return @"\033";
    return key;
}

// One axis of AppKit's resizing rule: flexible margins and size share the change.
static void resizeAxis(CGFloat *start, CGFloat *length, CGFloat delta, BOOL before, BOOL size, BOOL after) {
    int parts = before + size + after;
    if (!parts) return;
    if (before) *start += delta / parts;
    if (size) *length += delta / parts;
}
static NSRect resized(NSRect r, NSUInteger mask, NSSize from, NSSize to) {
    resizeAxis(&r.origin.x, &r.size.width, to.width - from.width,
        (mask & NSViewMinXMargin) != 0, (mask & NSViewWidthSizable) != 0, (mask & NSViewMaxXMargin) != 0);
    resizeAxis(&r.origin.y, &r.size.height, to.height - from.height,
        (mask & NSViewMinYMargin) != 0, (mask & NSViewHeightSizable) != 0, (mask & NSViewMaxYMargin) != 0);
    return r;
}

@interface Composer : NSObject {
    GSNibContainer *model;
    NSMutableDictionary *classes, *literals;
    NSMutableArray *warnings, *pending, *templates;
    NSString *controller;
}
- (void)checkText:(NSDictionary *)spec view:(NSView *)view window:(NSString *)window;
- (void)check:(NSArray *)specs in:(NSView *)page window:(NSString *)window inset:(CGFloat)inset minimum:(NSSize)minimum;
@end

@implementation Composer
- (id)init {
    if (!(self = [super init])) return nil;
    model = [GSNibContainer new];
    classes = [NSMutableDictionary new];
    literals = [NSMutableDictionary new];
    warnings = [NSMutableArray new];
    pending = [NSMutableArray new];
    templates = [NSMutableArray new];
    return self;
}
- (void)dealloc {
    [model release]; [classes release]; [literals release]; [warnings release];
    [pending release]; [templates release]; [controller release];
    [super dealloc];
}
- (NSArray *)warnings { return warnings; }

- (void)warn:(NSString *)kind window:(NSString *)window controls:(NSArray *)ids message:(NSString *)message {
    [warnings addObject:[NSDictionary dictionaryWithObjectsAndKeys:kind, @"kind",
        window ?: @"", @"window", ids, @"controls", message, @"message", nil]];
}

// Names, parents and connections, recorded the way Gorm records them.
- (NSNibConnector *)connect:(Class)kind from:(NSString *)from to:(NSString *)to label:(NSString *)label {
    NSNibConnector *link = [[[kind alloc] init] autorelease];
    [link setSource:from];
    [link setDestination:to];
    [link setLabel:label];
    [[model connections] addObject:link];
    return link;
}
- (void)add:(id)object name:(NSString *)name parent:(NSString *)parent {
    if ([[model nameTable] objectForKey:name]) fail(@"The name %@ is used twice.", name);
    [[model nameTable] setObject:object forKey:name];
    [self connect:[NSNibConnector class] from:name to:parent label:nil];
    if ([parent isEqual:Owner]) [[model topLevelObjects] addObject:object];
}
// Targets can name an object that comes later, so resolve them at the end.
- (void)later:(Class)kind from:(NSString *)from to:(NSString *)to label:(NSString *)label {
    [pending addObject:[NSArray arrayWithObjects:kind, from, to, label, nil]];
}
- (NSString *)resolve:(NSString *)name {
    if ([name isEqual:@"controller"]) {
        if (!controller) fail(@"A connection needs a controller, but the interface has none.");
        return controller;
    }
    if ([name isEqual:@"owner"] || [name isEqual:Owner]) return Owner;
    if ([name isEqual:@"first_responder"] || [name isEqual:First]) return First;
    if (![[model nameTable] objectForKey:name]) fail(@"There is no object named %@ to connect.", name);
    return name;
}
- (void)declare:(NSString *)name super:(NSString *)parent outlets:(NSArray *)outlets actions:(NSArray *)actions {
    NSMutableDictionary *entry = [classes objectForKey:name];
    if (!entry) {
        entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:parent, @"Super",
            [NSMutableArray array], @"Outlets", [NSMutableArray array], @"Actions", nil];
        [classes setObject:entry forKey:name];
    }
    for (NSString *key in [NSArray arrayWithObjects:@"Outlets", @"Actions", nil])
        for (NSString *symbol in [key isEqual:@"Outlets"] ? outlets : actions)
            if (![[entry objectForKey:key] containsObject:symbol]) [[entry objectForKey:key] addObject:symbol];
}
// AppKit answers these commands itself, so Interface Builder already lists them.
static BOOL isStandardCommand(NSString *action) {
    SEL command = NSSelectorFromString(action);
    for (Class kind in [NSArray arrayWithObjects:[NSApplication class], [NSWindow class], [NSTextView class],
            [NSDocument class], [NSDocumentController class], nil])
        if ([kind instancesRespondToSelector:command]) return YES;
    return [words(@"undo: redo:") containsObject:action];
}
- (void)establish {
    for (NSArray *link in pending) {
        Class kind = [link objectAtIndex:0];
        NSString *from = [self resolve:[link objectAtIndex:1]], *to = [self resolve:[link objectAtIndex:2]];
        NSString *label = [link objectAtIndex:3];
        BOOL action = kind == [NSNibControlConnector class];
        [self connect:kind from:from to:to label:label];
        // The class description lists every name that the interface uses.
        if (controller && [(action ? to : from) isEqual:controller])
            [self declare:[controller substringToIndex:[controller length] - 3] super:nil
                outlets:action ? nil : [NSArray arrayWithObject:label] actions:action ? [NSArray arrayWithObject:label] : nil];
        else if (action && [to isEqual:First] && !isStandardCommand(label))
            [self declare:@"FirstResponder" super:@"NSObject" outlets:nil actions:[NSArray arrayWithObject:label]];
    }
}

// Archive `object` as a class that the app links and Interface Builder only knows by name.
- (void)customize:(id)object name:(NSString *)name class:(NSString *)class super:(NSString *)parent {
    if (![class isEqual:parent]) [[model customClasses] setObject:class forKey:name];
    [templates addObject:[NSArray arrayWithObjects:object,
        [GSTemplateFactory templateForObject:object withClassName:class withSuperClassName:parent], nil]];
}
// The archive has no slot for a placeholder, a text view's text or a slider's value.
// An outlet to an archived string calls the setter when the interface loads.
- (void)set:(NSString *)property of:(NSString *)name to:(NSString *)value {
    if (![value length]) return;
    NSString *literal = [literals objectForKey:value];
    if (!literal) {
        literal = [NSString stringWithFormat:@"Text(%lu)", (unsigned long)[literals count]];
        [literals setObject:literal forKey:value];
        [self add:value name:literal parent:Owner];
        [[model topLevelObjects] removeObject:value];
    }
    [self connect:[NSNibOutletConnector class] from:name to:literal label:property];
}

- (void)wire:(NSDictionary *)spec name:(NSString *)name {
    NSString *outlet = text(spec, @"outlet", nil), *action = text(spec, @"action", nil);
    if (outlet) [self later:[NSNibOutletConnector class] from:text(spec, @"outlet_source", @"controller") to:name label:outlet];
    if (action) {
        NSString *target = text(spec, @"target", controller ? @"controller" : @"first_responder");
        [self later:[NSNibControlConnector class] from:name to:target label:action];
    }
    for (NSString *key in words(@"delegate data_source")) {
        id value = [spec objectForKey:key];
        if (!value || ([value isKindOfClass:[NSNumber class]] && ![value boolValue])) continue;
        [self later:[NSNibOutletConnector class] from:name to:[value isKindOfClass:[NSString class]] ? value : @"controller"
            label:[key isEqual:@"delegate"] ? @"delegate" : @"dataSource"];
    }
    // The accessibility bridge reads a tool tip as the name of an untitled control.
    NSString *tip = text(spec, @"tool_tip", nil) ?: text(spec, @"accessibility_label", nil);
    if (tip) {
        NSIBHelpConnector *help = (id)[self connect:[NSIBHelpConnector class] from:nil to:name label:nil];
        [help setFile:@"NSToolTipHelpKey"];
        [help setMarker:tip];
    }
}

// MARK: Menus

- (void)fill:(NSMenu *)menu name:(NSString *)name items:(NSArray *)items {
    NSUInteger index = 0;
    for (NSDictionary *spec in items) {
        NSString *itemName = text(spec, @"id", [NSString stringWithFormat:@"Item(%@,%lu)", name, (unsigned long)index++]);
        if (flag(spec, @"separator", NO)) {
            NSMenuItem *rule = (NSMenuItem *)[NSMenuItem separatorItem];
            [menu addItem:rule];
            [self add:rule name:itemName parent:name];
            continue;
        }
        NSString *title = text(spec, @"title", @"");
        NSMenuItem *item = (NSMenuItem *)[menu addItemWithTitle:title action:NULL keyEquivalent:keyEquivalent(spec)];
        [item setTag:(NSInteger)number(spec, @"tag", 0)];
        [item setEnabled:flag(spec, @"enabled", YES)];
        [self add:item name:itemName parent:name];
        if ([spec objectForKey:@"items"]) {
            NSMenu *sub = [[[NSMenu alloc] initWithTitle:title] autorelease];
            // AppKit fills the menu with this name with the app's open windows.
            NSString *subName = flag(spec, @"windows_menu", NO) ? @"NSWindowsMenu" : [NSString stringWithFormat:@"Menu(%@)", itemName];
            [menu setSubmenu:sub forItem:item];
            [item setTarget:nil];
            [item setAction:NULL];
            [self add:sub name:subName parent:itemName];
            [self fill:sub name:subName items:list(spec, @"items")];
            [self connect:[NSNibControlConnector class] from:itemName to:name label:@"submenuAction:"];
        } else [self wire:spec name:itemName];
    }
}
static NSDictionary *item(NSString *title, NSString *action, NSString *key) {
    return [NSDictionary dictionaryWithObjectsAndKeys:title, @"title", action, @"action",
        key, @"key_equivalent", First, @"target", nil];
}
static NSDictionary *submenu(NSString *title, NSArray *items) {
    return [NSDictionary dictionaryWithObjectsAndKeys:title, @"title", items, @"items", nil];
}
// The same commands as LMUtilityMenu in kit/LumenMenu.h.
static NSDictionary *standardMenu(NSString *kind, NSString *app) {
    NSDictionary *rule = [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"separator"];
    if ([kind isEqual:@"app"]) return submenu(app, [NSArray arrayWithObject:item(@"Quit", @"terminate:", @"q")]);
    if ([kind isEqual:@"file"]) return submenu(@"File", [NSArray arrayWithObjects:
        item(@"New", @"newDocument:", @"n"), item(@"Open…", @"openDocument:", @"o"), rule,
        item(@"Save", @"saveDocument:", @"s"), item(@"Save As…", @"saveDocumentAs:", @"S"), nil]);
    if ([kind isEqual:@"edit"]) return submenu(@"Edit", [NSArray arrayWithObjects:
        item(@"Undo", @"undo:", @"z"), item(@"Redo", @"redo:", @"Z"), rule,
        item(@"Cut", @"cut:", @"x"), item(@"Copy", @"copy:", @"c"), item(@"Paste", @"paste:", @"v"),
        item(@"Select All", @"selectAll:", @"a"), nil]);
    if ([kind isEqual:@"window"]) {
        NSMutableDictionary *menu = [[submenu(@"Window", [NSArray arrayWithObjects:
            item(@"Minimize", @"performMiniaturize:", @"m"), item(@"Close Window", @"performClose:", @"w"), nil]) mutableCopy] autorelease];
        [menu setObject:[NSNumber numberWithBool:YES] forKey:@"windows_menu"];
        return menu;
    }
    if ([kind isEqual:@"help"]) return submenu(@"Help", [NSArray arrayWithObject:
        item([app stringByAppendingString:@" Help"], @"showHelp:", @"?")]);
    fail(@"Unknown standard menu: %@", kind);
    return nil;
}
// Each entry is the name of a standard menu or a description of a custom one.
- (void)addMenu:(NSArray *)entries app:(NSString *)app {
    NSMutableArray *items = [NSMutableArray array];
    for (id entry in entries) [items addObject:[entry isKindOfClass:[NSString class]] ? standardMenu(entry, app) : entry];
    if (![items count]) return;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:app] autorelease];
    [self add:menu name:@"NSMenu" parent:Owner];
    [self fill:menu name:@"NSMenu" items:items];
}

// MARK: Controls

- (NSUInteger)maskFor:(NSDictionary *)spec frame:(NSRect)r in:(NSSize)room {
    id chosen = [spec objectForKey:@"autoresizing"];
    if ([chosen isKindOfClass:[NSArray class]]) {
        NSArray *names = words(@"min_x width max_x min_y height max_y");
        static const NSUInteger bits[] = { NSViewMinXMargin, NSViewWidthSizable, NSViewMaxXMargin,
            NSViewMinYMargin, NSViewHeightSizable, NSViewMaxYMargin };
        NSUInteger mask = 0;
        for (NSString *name in chosen) mask |= bits[[names indexOfObject:name]];
        return mask;
    }
    // Stay at the top left. Widen with the window when both side margins match.
    BOOL spans = NSMinX(r) <= LMLayoutPageInset && fabs(room.width - NSMaxX(r) - NSMinX(r)) < 1;
    return NSViewMinYMargin | (spans ? NSViewWidthSizable : NSViewMaxXMargin);
}

- (NSTextField *)textField:(Class)class spec:(NSDictionary *)spec frame:(NSRect)r editable:(BOOL)editable {
    NSTextField *field = [[[class alloc] initWithFrame:r] autorelease];
    BOOL edits = editable && flag(spec, @"editable", YES);
    [field setStringValue:text(spec, @"string_value", text(spec, @"title", @""))];
    [field setBezeled:editable];
    [field setDrawsBackground:editable];
    [field setEditable:edits];
    [field setSelectable:editable];
    [[field cell] setScrollable:editable];
    return field;
}

- (NSScrollView *)scroll:(NSRect)r around:(NSView *)content {
    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:r] autorelease];
    [scroll setBorderType:NSBezelBorder];
    [scroll setHasVerticalScroller:YES];
    [scroll setAutohidesScrollers:YES];
    [scroll setDocumentView:content];
    return scroll;
}

- (void)addControl:(NSDictionary *)spec to:(NSView *)page name:(NSString *)parent window:(NSString *)window {
    NSString *name = text(spec, @"id", @""), *type = text(spec, @"type", @"");
    NSArray *f = list(spec, @"frame");
    if ([f count] != 4) fail(@"%@ needs a frame of x, y, width and height.", name);
    NSRect r = NSMakeRect([[f objectAtIndex:0] doubleValue], [[f objectAtIndex:1] doubleValue],
        [[f objectAtIndex:2] doubleValue], [[f objectAtIndex:3] doubleValue]);
    NSView *view = nil, *inner = nil; // `inner` is the text or table view that connections use.
    NSFont *font = fontFor(spec, LMTypeLabelSize, LMTypeRegularWeight);

    if ([type isEqual:@"label"]) view = [self textField:[NSTextField class] spec:spec frame:r editable:NO];
    else if ([type isEqual:@"text_field"]) view = [self textField:[NSTextField class] spec:spec frame:r editable:YES];
    else if ([type isEqual:@"secure_text_field"]) view = [self textField:[NSSecureTextField class] spec:spec frame:r editable:YES];
    else if ([type isEqual:@"search_field"]) view = [self textField:[NSSearchField class] spec:spec frame:r editable:YES];
    else if ([type isEqual:@"button"] || [type isEqual:@"checkbox"]) {
        NSButton *button = [[[NSButton alloc] initWithFrame:r] autorelease];
        [button setTitle:text(spec, @"title", @"")];
        if ([type isEqual:@"checkbox"]) {
            [button setButtonType:NSSwitchButton];
            [button setState:flag(spec, @"state", NO) ? NSOnState : NSOffState];
        } else {
            [button setKeyEquivalent:keyEquivalent(spec)];
            font = fontFor(spec, LMTypeActionSize, LMTypeActionWeight);
        }
        view = button;
    } else if ([type isEqual:@"popup_button"]) {
        NSPopUpButton *popup = [[[NSPopUpButton alloc] initWithFrame:r pullsDown:NO] autorelease];
        for (NSString *title in list(spec, @"items")) [popup addItemWithTitle:title];
        if ([popup numberOfItems]) [popup selectItemAtIndex:(NSInteger)number(spec, @"selected_index", 0)];
        view = popup;
    } else if ([type isEqual:@"slider"]) {
        NSSlider *slider = [[[NSSlider alloc] initWithFrame:r] autorelease];
        [slider setMinValue:number(spec, @"min_value", 0)];
        [slider setMaxValue:number(spec, @"max_value", 100)];
        [slider setDoubleValue:number(spec, @"double_value", 0)];
        [slider setContinuous:flag(spec, @"continuous", YES)];
        view = slider;
    } else if ([type isEqual:@"progress_indicator"]) {
        NSProgressIndicator *progress = [[[NSProgressIndicator alloc] initWithFrame:r] autorelease];
        [progress setMinValue:number(spec, @"min_value", 0)];
        [progress setMaxValue:number(spec, @"max_value", 100)];
        [progress setDoubleValue:number(spec, @"double_value", 0)];
        [progress setIndeterminate:flag(spec, @"indeterminate", NO)];
        view = progress;
    } else if ([type isEqual:@"box"]) {
        NSBox *box = [[[NSBox alloc] initWithFrame:r] autorelease];
        [box setTitle:text(spec, @"title", @"")];
        [box setTitleFont:fontFor(spec, LMTypeCaptionSize, LMTypeSemiBoldWeight)];
        if (![[box title] length]) [box setTitlePosition:NSNoTitle];
        [box setFrame:r];
        view = box;
    } else if ([type isEqual:@"scroll_text_view"]) {
        NSTextView *editor = [[[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(r), NSHeight(r))] autorelease];
        view = [self scroll:r around:editor];
        [editor setFrameSize:[(NSScrollView *)view contentSize]];
        [editor setRichText:NO];
        [editor setEditable:flag(spec, @"editable", YES)];
        [editor setFont:font];
        [editor setAutoresizingMask:NSViewWidthSizable];
        [editor setVerticallyResizable:YES];
        [editor setHorizontallyResizable:NO];
        [editor setMinSize:NSMakeSize(0, [(NSScrollView *)view contentSize].height)];
        [editor setMaxSize:NSMakeSize(1e7, 1e7)];
        [[editor textContainer] setWidthTracksTextView:YES];
        inner = editor;
    } else if ([type isEqual:@"table_view"]) {
        NSTableView *table = [[[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(r), NSHeight(r))] autorelease];
        [table setRowHeight:number(spec, @"row_height", LMSizeRow)];
        [table setDrawsGrid:NO];
        [table setAllowsMultipleSelection:flag(spec, @"allows_multiple_selection", NO)];
        BOOL even = YES; // Columns without a width share the table equally at every size.
        for (NSDictionary *column in list(spec, @"columns")) {
            if ([column objectForKey:@"width"]) even = NO;
            NSTableColumn *c = [[[NSTableColumn alloc] initWithIdentifier:text(column, @"identifier", @"")] autorelease];
            [[c headerCell] setStringValue:text(column, @"title", text(column, @"identifier", @""))];
            [[c headerCell] setFont:LMFontWeight(LMTypeCaptionSize, LMTypeSemiBoldWeight)];
            [[c headerCell] setAlignment:NSLeftTextAlignment];
            [c setMinWidth:LMSizeDragMin];
            [c setWidth:number(column, @"width", floor(NSWidth(r) / [list(spec, @"columns") count]) - 1)];
            [c setEditable:flag(column, @"editable", NO)];
            [[c dataCell] setFont:font];
            [table addTableColumn:c];
        }
        view = [self scroll:r around:table];
        [table setAutoresizesAllColumnsToFit:even];
        [table sizeLastColumnToFit];
        // Columns follow the window only after a first change of width. Loading restores this point and makes it.
        NSClipView *clip = [(NSScrollView *)view contentView];
        [clip setFrameSize:NSMakeSize(NSWidth([clip frame]) - 1, NSHeight([clip frame]))];
        inner = table;
    } else fail(@"Unknown control type: %@", type);

    [view setAutoresizingMask:[self maskFor:spec frame:r in:[page bounds].size]];
    if ([view isKindOfClass:[NSControl class]]) {
        NSControl *control = (NSControl *)view;
        [control setFont:font];
        [control setTag:(NSInteger)number(spec, @"tag", 0)];
        [control setEnabled:flag(spec, @"enabled", YES)];
        NSUInteger align = [words(@"left center right justified natural") indexOfObject:text(spec, @"alignment", @"")];
        static const NSTextAlignment alignments[] = { NSLeftTextAlignment, NSCenterTextAlignment,
            NSRightTextAlignment, NSJustifiedTextAlignment, NSNaturalTextAlignment };
        if (align != NSNotFound) [control setAlignment:alignments[align]];
    }
    [page addSubview:view];

    if (inner) {
        NSString *scroll = [NSString stringWithFormat:@"Scroll(%@)", name];
        [self add:view name:scroll parent:parent];
        [self add:inner name:name parent:scroll];
        if ([inner isKindOfClass:[NSTableView class]]) {
            if ([inner respondsToSelector:@selector(setEnabled:)]) [(NSTableView *)inner setEnabled:flag(spec, @"enabled", YES)];
            [(NSTableView *)inner setTag:(NSInteger)number(spec, @"tag", 0)];
            for (NSTableColumn *c in [(NSTableView *)inner tableColumns])
                [self add:c name:[NSString stringWithFormat:@"Column(%@,%@)", name, [c identifier]] parent:name];
        } else [self set:@"string" of:name to:text(spec, @"string_value", nil)];
    } else {
        [self add:view name:name parent:parent];
        if ([view isKindOfClass:[NSControl class]]) {
            NSString *cell = [NSString stringWithFormat:@"Cell(%@)", name];
            if ([view isKindOfClass:[NSPopUpButton class]]) {
                NSUInteger index = 0;
                for (NSMenuItem *each in [(NSPopUpButton *)view itemArray]) {
                    NSString *itemName = [NSString stringWithFormat:@"Item(%@,%lu)", name, (unsigned long)index++];
                    [each setTarget:nil];
                    [each setAction:NULL];
                    [self add:each name:itemName parent:name];
                    [self connect:[NSNibControlConnector class] from:itemName to:cell label:@"_popUpItemAction:"];
                }
            }
            [self add:[(NSControl *)view cell] name:cell parent:name];
        }
        [self set:@"placeholderString" of:name to:text(spec, @"placeholder", nil)];
        if ([view isKindOfClass:[NSSlider class]] && number(spec, @"double_value", 0))
            [self set:@"objectValue" of:name to:[[spec objectForKey:@"double_value"] stringValue]];
    }
    [self wire:spec name:name];
    NSString *label = text(spec, @"labeled_by", nil);
    if (label) {
        [self declare:@"LMLabeledField" super:@"NSTextField" outlets:[NSArray arrayWithObject:@"fieldLabel"] actions:nil];
        [self customize:view name:name class:@"LMLabeledField" super:@"NSTextField"];
        [self later:[NSNibOutletConnector class] from:name to:label label:@"fieldLabel"];
    }
    if ([view isKindOfClass:[NSBox class]]) {
        NSView *content = [(NSBox *)view contentView];
        NSString *contentName = [NSString stringWithFormat:@"Content(%@)", name];
        [self add:content name:contentName parent:name];
        for (NSDictionary *child in list(spec, @"controls")) [self addControl:child to:content name:contentName window:window];
        [self check:list(spec, @"controls") in:content window:window inset:0 minimum:[content frame].size];
    }
    [self checkText:spec view:view window:window];
}

// MARK: Layout advice

- (void)checkText:(NSDictionary *)spec view:(NSView *)view window:(NSString *)window {
    NSArray *ids = [NSArray arrayWithObject:text(spec, @"id", @"")];
    NSString *type = text(spec, @"type", @"");
    BOOL titled = [words(@"label button checkbox") containsObject:type];
    if (titled) {
        NSSize need = [[(NSControl *)view cell] cellSize], have = [view frame].size;
        // A label tall enough for two lines can wrap.
        if (need.width > have.width + 1 && (![type isEqual:@"label"] || have.height < need.height * 1.8))
            [self warn:@"clipped" window:window controls:ids message:[NSString stringWithFormat:
                @"%@ is %.0f points wide, but its text needs about %.0f.", [ids lastObject], have.width, ceil(need.width)]];
    }
    if (titled || [type isEqual:@"box"] || [type isEqual:@"secure_text_field"]) return;
    BOOL named = NO;
    for (NSString *key in words(@"labeled_by accessibility_label tool_tip placeholder"))
        if ([text(spec, key, @"") length]) named = YES;
    if (!named) [self warn:@"accessibility" window:window controls:ids message:[NSString stringWithFormat:
        @"%@ has no accessible name. Add accessibility_label%@.", [ids lastObject],
        [type isEqual:@"text_field"] ? @" or labeled_by" : @""]];
}

- (void)check:(NSArray *)specs in:(NSView *)page window:(NSString *)window inset:(CGFloat)inset minimum:(NSSize)minimum {
    NSSize full = [page bounds].size;
    NSArray *views = [page subviews];
    NSUInteger count = [specs count];
    for (NSUInteger i = 0; i < count; i++) {
        NSString *name = text([specs objectAtIndex:i], @"id", @"");
        NSArray *one = [NSArray arrayWithObject:name];
        NSRect a = [[views objectAtIndex:i] frame];
        NSUInteger mask = [[views objectAtIndex:i] autoresizingMask];
        NSRect smallA = resized(a, mask, full, minimum);
        NSRect bounds = NSMakeRect(0, 0, full.width, full.height), smallBounds = NSMakeRect(0, 0, minimum.width, minimum.height);
        BOOL inside = NSContainsRect(bounds, a);
        if (!inside)
            [self warn:@"out_of_bounds" window:window controls:one message:[NSString stringWithFormat:
                @"%@ extends past the %.0f × %.0f content area.", name, full.width, full.height]];
        else if (!NSContainsRect(smallBounds, smallA) || NSWidth(smallA) < 1 || NSHeight(smallA) < 1)
            [self warn:@"compact" window:window controls:one message:[NSString stringWithFormat:
                @"%@ does not fit when the window is at its minimum of %.0f × %.0f.", name, minimum.width, minimum.height]];
        // Scrolling content may run flush to the edges.
        BOOL flush = [[views objectAtIndex:i] isKindOfClass:[NSScrollView class]];
        CGFloat edges[] = { NSMinX(a), NSMinY(a), full.width - NSMaxX(a), full.height - NSMaxY(a) };
        CGFloat edge = inset;
        for (int e = 0; e < 4; e++) if (!(flush && edges[e] == 0)) edge = MIN(edge, edges[e]);
        if (inside && edge < inset)
            [self warn:@"margin" window:window controls:one message:[NSString stringWithFormat:
                @"%@ is %.0f points from the window edge. Leave %.0f.", name, edge, inset]];
        for (NSUInteger j = i + 1; j < count; j++) {
            NSString *other = text([specs objectAtIndex:j], @"id", @"");
            NSArray *both = [NSArray arrayWithObjects:name, other, nil];
            NSRect b = [[views objectAtIndex:j] frame];
            NSRect smallB = resized(b, [[views objectAtIndex:j] autoresizingMask], full, minimum);
            if (NSIntersectsRect(a, b)) {
                NSRect shared = NSIntersectionRect(a, b);
                [self warn:@"overlap" window:window controls:both message:[NSString stringWithFormat:
                    @"%@ and %@ overlap by %.0f × %.0f points.", name, other, NSWidth(shared), NSHeight(shared)]];
                continue;
            }
            if (NSIntersectsRect(smallA, smallB))
                [self warn:@"compact" window:window controls:both message:[NSString stringWithFormat:
                    @"%@ and %@ overlap when the window is at its minimum of %.0f × %.0f.", name, other, minimum.width, minimum.height]];
            CGFloat across = MAX(NSMinX(a), NSMinX(b)) - MIN(NSMaxX(a), NSMaxX(b));
            CGFloat down = MAX(NSMinY(a), NSMinY(b)) - MIN(NSMaxY(a), NSMaxY(b));
            // A label sits closer to the field below it than controls sit to each other.
            BOOL label = [text([specs objectAtIndex:i], @"type", @"") isEqual:@"label"] ||
                [text([specs objectAtIndex:j], @"type", @"") isEqual:@"label"];
            CGFloat gap = across < 0 ? down : across, want = across < 0 && label ? LMSpace1 : LMSpace2;
            if ((across < 0) != (down < 0) && gap < want)
                [self warn:@"spacing" window:window controls:both message:[NSString stringWithFormat:
                    @"%@ and %@ are %.0f points apart. Leave %.0f.", name, other, gap, want]];
        }
    }
}

// MARK: Windows

static NSInteger readingOrder(id a, id b, void *context) {
    NSArray *f = list(a, @"frame"), *g = list(b, @"frame");
    CGFloat down = [[g objectAtIndex:1] doubleValue] + [[g objectAtIndex:3] doubleValue] / 2 -
        [[f objectAtIndex:1] doubleValue] - [[f objectAtIndex:3] doubleValue] / 2;
    if (fabs(down) < LMSizeControl / 2) down = [[f objectAtIndex:0] doubleValue] - [[g objectAtIndex:0] doubleValue];
    return down < 0 ? NSOrderedAscending : down > 0 ? NSOrderedDescending : NSOrderedSame;
}
static NSArray *focusOrder(NSArray *specs) {
    NSMutableArray *names = [NSMutableArray array];
    for (NSDictionary *spec in [specs sortedArrayUsingFunction:readingOrder context:NULL]) {
        [names addObjectsFromArray:focusOrder(list(spec, @"controls"))];
        if (![words(@"label progress_indicator box") containsObject:text(spec, @"type", @"")]) [names addObject:text(spec, @"id", @"")];
    }
    return names;
}

- (void)addWindow:(NSDictionary *)spec {
    NSString *name = text(spec, @"id", @"MainWindow"), *class = text(spec, @"class", @"NSWindow");
    NSSize size = NSMakeSize(number(spec, @"width", LMLayoutDetailMin), number(spec, @"height", LMLayoutDetailMin));
    BOOL resizable = flag(spec, @"resizable", YES);
    NSSize minimum = !resizable ? size : NSMakeSize(number(spec, @"min_width", MIN(size.width, LMLayoutCompactMin)),
        number(spec, @"min_height", size.height));
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | (resizable ? NSResizableWindowMask : 0)
        backing:NSBackingStoreBuffered defer:YES] autorelease];
    [window setReleasedWhenClosed:NO];
    [window setTitle:text(spec, @"title", name)];
    [window setContentMinSize:minimum];
    if (!resizable) [window setContentMaxSize:size];
    [window center];
    [self add:window name:name parent:Owner];
    if (flag(spec, @"visible_at_launch", YES)) [[model visibleWindows] addObject:window];
    if (![class isEqual:@"NSWindow"]) [self declare:class super:@"NSWindow" outlets:nil actions:nil];
    // Gorm treats a bare archived window as a file from an older version.
    [self customize:window name:name class:class super:@"NSWindow"];
    NSString *content = [NSString stringWithFormat:@"Content(%@)", name];
    [self add:[window contentView] name:content parent:name];
    for (NSDictionary *control in list(spec, @"controls"))
        [self addControl:control to:[window contentView] name:content window:name];
    [self check:list(spec, @"controls") in:[window contentView] window:name inset:LMLayoutPageInset minimum:minimum];
    [self wire:spec name:name];
    // AppKit computes a Tab order only for a window without an initial first responder.
    NSArray *focus = focusOrder(list(spec, @"controls"));
    NSUInteger count = [focus count];
    for (NSUInteger i = 0; count > 1 && i < count; i++)
        [self later:[NSNibOutletConnector class] from:[focus objectAtIndex:i]
            to:[focus objectAtIndex:(i + 1) % count] label:@"nextKeyView"];
    NSString *first = text(spec, @"initial_first_responder", count ? [focus objectAtIndex:0] : nil);
    if (first) [self later:[NSNibOutletConnector class] from:name to:first label:@"initialFirstResponder"];
}

- (NSDictionary *)compose:(NSDictionary *)spec into:(NSString *)directory {
    NSString *app = text(spec, @"app_name", @"Application"), *owner = text(spec, @"owner_class", @"NSApplication");
    [[model nameTable] setObject:owner forKey:Owner];
    NSDictionary *object = [spec objectForKey:@"controller"];
    if ([object isKindOfClass:[NSDictionary class]]) {
        NSString *class = text(object, @"class", @"AppController");
        GSNibItem *proxy = [[[GSNibItem alloc] init] autorelease];
        [proxy setValue:class forKey:@"theClass"];
        controller = [[class stringByAppendingString:@"(0)"] retain];
        [self add:proxy name:controller parent:Owner];
        [self declare:class super:text(object, @"superclass", @"NSObject")
            outlets:list(object, @"outlets") actions:list(object, @"actions")];
        if (flag(object, @"app_delegate", NO)) [self later:[NSNibOutletConnector class] from:Owner to:controller label:@"delegate"];
    }
    [self addMenu:list(spec, @"menu") app:app];
    for (NSDictionary *window in list(spec, @"windows")) [self addWindow:window];
    [self establish];

    NSMutableData *archive = [NSMutableData data];
    NSArchiver *writer = [[[NSArchiver alloc] initForWritingWithMutableData:archive] autorelease];
    for (NSArray *pair in templates) [writer replaceObject:[pair objectAtIndex:0] withObject:[pair objectAtIndex:1]];
    [writer encodeRootObject:model];
    [classes setObject:@"Do NOT change this file, Gorm maintains it" forKey:@"## Comment"];
    NSData *table = [NSPropertyListSerialization dataFromPropertyList:classes
        format:NSPropertyListOpenStepFormat errorDescription:NULL];
    NSData *info = [NSArchiver archivedDataWithRootObject:[[GormFilePrefsManager new] autorelease]];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    if (![archive writeToFile:[directory stringByAppendingPathComponent:@"objects.gorm"] atomically:YES] ||
        ![table writeToFile:[directory stringByAppendingPathComponent:@"data.classes"] atomically:YES] ||
        ![info writeToFile:[directory stringByAppendingPathComponent:@"data.info"] atomically:YES])
        fail(@"The interface could not be written to %@.", directory);

    NSUInteger outlets = 0, actions = 0;
    for (id link in [model connections]) {
        if ([[link label] hasPrefix:@"_"] || [[link label] isEqual:@"submenuAction:"]) continue;
        if ([link isKindOfClass:[NSNibOutletConnector class]] && ![[link destination] hasPrefix:@"Text("] &&
            ![words(@"nextKeyView initialFirstResponder") containsObject:[link label]]) outlets++;
        if ([link isKindOfClass:[NSNibControlConnector class]]) actions++;
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"ok",
        [NSNumber numberWithUnsignedInteger:[[model nameTable] count]], @"object_count",
        [NSNumber numberWithUnsignedInteger:outlets], @"outlet_connections",
        [NSNumber numberWithUnsignedInteger:actions], @"action_connections",
        warnings, @"layout_warnings", nil];
}
@end

int main(int argc, const char **argv) {
    if (argc < 3) {
        fprintf(stderr, "Usage: lumen-gorm-compose SPEC.json OUT.gorm\n");
        return 2;
    }
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSDictionary *result = nil;
    // An exception must not reach AppKit, which would wait on an alert.
    @try {
        NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]];
        id spec = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (![spec isKindOfClass:[NSDictionary class]]) fail(@"The interface description is not a JSON object.");
        [NSApplication sharedApplication];
        result = [[[Composer new] autorelease] compose:spec into:[NSString stringWithUTF8String:argv[2]]];
    } @catch (NSException *error) {
        result = [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", [error reason], @"error", nil];
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:result options:0 error:NULL];
    fwrite([json bytes], 1, [json length], stdout);
    fputc('\n', stdout);
    fflush(stdout);
    BOOL ok = [[result objectForKey:@"ok"] boolValue];
    [pool release];
    return ok ? 0 : 1;
}
