// SPDX-License-Identifier: GPL-2.0-or-later
// A separate AppKit process with no Gallery code or explicit theme loading.
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>

@interface NSObject (LMOpenPanelProbe)
- (NSView *)lmPreviewView;
- (void)setPreviewPath:(NSString *)path;
- (NSString *)accessibilityValue;
@end

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    if (![NSStringFromClass([[GSTheme theme] class]) isEqual:@"LumenTheme"]) {
        NSLog(@"Unexpected theme %@", [GSTheme theme]);
        return 1;
    }
    for (NSSavePanel *panel in [NSArray arrayWithObjects:[NSOpenPanel openPanel],[NSSavePanel savePanel],nil]) {
        NSView *content=[panel contentView];
        NSBrowser *browser=(NSBrowser *)[content viewWithTag:NSFileHandlingPanelBrowser];
        NSSize original=[content frame].size;
        BOOL isOpen=[panel isKindOfClass:[NSOpenPanel class]];
        if (!browser || [[browser cellPrototype] cellSize].height < 28 ||
            ![[content viewWithTag:NSFileHandlingPanelTitleField] isHidden] ||
            ![panel defaultButtonCell] || original.width < (isOpen ? 850 : 600)) return 2;
        if (isOpen) {
            if (![panel respondsToSelector:@selector(lmPreviewView)]) return 2;
            NSView *preview=[(id)panel lmPreviewView];
            if (!preview || [preview isHidden] || fabs(NSWidth([preview frame])-224.0)>1.0) return 2;
            [(id)preview setPreviewPath:@"/tmp"];
            NSString *val=[(id)preview accessibilityValue];
            if ([val rangeOfString:@"items"].location == NSNotFound &&
                [val rangeOfString:@"item"].location == NSNotFound &&
                [val rangeOfString:@"Folder"].location == NSNotFound) return 2;
            [(id)preview setPreviewPath:nil];
            [panel setContentSize:NSMakeSize(520,360)];
            if (![preview isHidden]) return 2;
            [panel setContentSize:original];
            if ([preview isHidden]) return 2;
            [(NSOpenPanel *)panel setCanChooseDirectories:YES];
            [(NSOpenPanel *)panel setCanChooseFiles:NO];
            if (![preview isHidden]) return 2;
            [(NSOpenPanel *)panel setCanChooseFiles:YES];
            if ([preview isHidden]) return 2;
        }
        NSView *accessory=[[[NSView alloc] initWithFrame:NSMakeRect(0,0,260,40)] autorelease];
        [panel setAccessoryView:accessory];
        [panel setAccessoryView:nil];
        if (!NSEqualSizes(original,[content frame].size)) return 3;
    }
    NSFontPanel *fonts=[NSFontPanel sharedFontPanel];
    [fonts setPanelFont:[NSFont systemFontOfSize:14] isMultiple:NO];
    NSBrowser *families=(NSBrowser *)[[fonts contentView] viewWithTag:NSFPFamilyBrowser];
    if ([[families matrixInColumn:0] cellSize].height < 28 || ![fonts defaultButtonCell]) return 4;
    NSColorPanel *colors=[NSColorPanel sharedColorPanel];
    [colors setShowsAlpha:YES];
    [colors setColor:[NSColor colorWithCalibratedRed:1 green:0 blue:0 alpha:.5]];
    NSTextField *hex=nil;
    for (NSView *group in [[colors contentView] subviews])
        for (NSView *field in [group subviews])
            if ([field isKindOfClass:NSClassFromString(@"LMHexField")]) hex=(NSTextField *)field;
    if (![[hex stringValue] isEqual:@"#FF0000"]) return 5;
    [hex setStringValue:@"#12ab34"];
    [hex sendAction:[hex action] to:[hex target]];
    if (![[hex stringValue] isEqual:@"#12AB34"] || fabs([colors alpha]-.5)>.01) return 6;
    [hex setStringValue:@"  1aF  "];
    [hex sendAction:[hex action] to:[hex target]];
    if (![[hex stringValue] isEqual:@"#11AAFF"] || fabs([colors alpha]-.5)>.01) return 8;
    [hex setStringValue:@"oops"];
    [hex sendAction:[hex action] to:[hex target]];
    if (![[hex stringValue] isEqual:@"#11AAFF"]) return 7;
    NSForm *form=[[NSForm alloc] initWithFrame:NSMakeRect(0,0,280,76)];
    [[form addEntry:@"Name"] setStringValue:@"Native controls"];
    [form addEntry:@"Email"];
    [form setEntryWidth:270];
    NSImage *image=[[NSImage alloc] initWithSize:NSMakeSize(280,76)];
    [image lockFocus];
    [form drawRect:[form bounds]];
    [image unlockFocus];
    [form release]; [image release]; [pool drain];
    return 0;
}
