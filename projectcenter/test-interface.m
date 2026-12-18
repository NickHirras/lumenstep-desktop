// SPDX-License-Identifier: GPL-2.0-or-later
// Load the built project's resource with the generated controller, without Gorm.
#import <AppKit/AppKit.h>
#import "AppController.h"
#import <objc/runtime.h>

// Count actual dispatches in the test process without modifying the project.
static NSUInteger calls;
static IMP greet;
static void countGreet(id target, SEL action, id sender) {
    calls++;
    ((void (*)(id,SEL,id))greet)(target,action,sender);
}

int main(int argc, char **argv) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSMutableArray *top=[NSMutableArray array];
    NSDictionary *names=[NSDictionary dictionaryWithObjectsAndKeys:
        NSApp, NSNibOwner, top, NSNibTopLevelObjects, nil];
    if (![NSBundle loadNibFile:[NSString stringWithUTF8String:argv[1]] externalNameTable:names withZone:NULL])
        return 1;
    Method method=class_getInstanceMethod([AppController class],@selector(greet:));
    greet=method_setImplementation(method,(IMP)countGreet);
    BOOL passed=NO;
    for (id item in top) {
        if (![item isKindOfClass:[NSWindow class]]) continue;
        for (id view in [[item contentView] subviews]) {
            if (![view isKindOfClass:[NSButton class]] || ![[view title] isEqual:@"Greet"]) continue;
            id target=[view target];
            if (![target isKindOfClass:[AppController class]] || !sel_isEqual([view action], @selector(greet:))) return 1;
            id field=[target valueForKey:@"nameField"];
            if (![field isKindOfClass:NSClassFromString(@"LMLabeledField")] ||
                ![[field accessibilityLabel] isEqual:@"Guest"]) {
                NSLog(@"Unexpected field or label: %@ %@", [field class], [field valueForKey:@"fieldLabel"]);
                return 1;
            }
            [view performClick:nil];
            passed=calls==1 && [[[target valueForKey:@"message"] stringValue] isEqual:@"Hello, Robin!"];
        }
    }
    [pool drain];
    return passed ? 0 : 1;
}
