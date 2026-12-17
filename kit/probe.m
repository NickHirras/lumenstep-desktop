// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenForm.inc>
#include <assert.h>

static LMLayout columns(CGFloat width, LMColumnOptions options) {
    return LMColumns(NSMakeRect(10, 20, width, 400), options);
}

static void layouts(void) {
    LMColumnOptions mail = {.hasNavigation=YES, .hasList=YES, .page=LMDetail};
    LMLayout l = columns(944, mail);
    assert(NSWidth(l.navigation) == 224 && NSWidth(l.list) == 320 && NSWidth(l.detail) == 400);
    l = columns(930, mail);
    assert(NSWidth(l.navigation) == 210 && NSWidth(l.list) == 320);
    l = columns(872, mail);
    assert(NSWidth(l.navigation) == 192 && NSWidth(l.list) == 280);
    assert(NSIsEmptyRect(columns(871, mail).navigation));
    assert(NSWidth(columns(680, mail).list) == 280);
    assert(NSWidth(columns(679, mail).detail) == 679);
    mail.page = LMList;
    assert(NSWidth(columns(320, mail).list) == 320);
    mail.page = LMNavigation;
    assert(NSWidth(columns(320, mail).navigation) == 320);
    mail.navigationWidth = 999; mail.listWidth = 1;
    l = columns(1200, mail);
    assert(NSWidth(l.navigation) == 320 && NSWidth(l.list) == 280);
    mail.listMin = 500;
    assert(NSIsEmptyRect(columns(1091, mail).navigation));
    assert(NSWidth(columns(1092, mail).list) == 500);

    LMColumnOptions files = {.hasNavigation=YES, .page=LMDetail};
    assert(NSWidth(columns(592, files).navigation) == 192);
    assert(NSWidth(columns(591, files).detail) == 591);
    LMColumnOptions doc = {.inspector=YES, .page=LMDetail};
    assert(columns(559, doc).inspectorMode == LMInspectorPage);
    assert(NSIsEmptyRect(columns(559, doc).detail));
    assert(columns(560, doc).inspectorMode == LMInspectorOverlay);
    assert(NSWidth(columns(679, doc).detail) == 679);
    assert(columns(680, doc).inspectorMode == LMInspectorDocked);
    assert(NSWidth(columns(680, doc).detail) == 400);
    mail.inspector = YES;
    for (int w=320; w<=1700; w++) {
        mail.rtl = NO;
        l = columns(w, mail);
        mail.rtl = YES;
        LMLayout r = columns(w, mail);
        assert(NSWidth(l.navigation) + NSWidth(l.list) + NSWidth(l.detail) +
            (l.inspectorMode == LMInspectorOverlay ? 0 : NSWidth(l.inspector)) == w);
        NSRect left[] = {l.navigation, l.list, l.detail, l.inspector};
        NSRect right[] = {r.navigation, r.list, r.detail, r.inspector};
        for (int i=0; i<4; i++) {
            assert(NSWidth(left[i]) == NSWidth(right[i]));
            if (NSIsEmptyRect(left[i])) continue;
            assert(NSMinX(left[i]) + NSMaxX(right[i]) == w+20);
            assert(NSMinX(left[i]) >= 10 && NSMaxX(left[i]) <= 10+w);
        }
    }
}

@interface Contact : NSObject <LMFormDelegate> {
@public
    NSInteger submissions;
}
@end
@implementation Contact
- (BOOL)form:(LMForm *)form acceptsValue:(NSString *)value forKey:(NSString *)key {
    return ![key isEqual:@"email"] || [value containsString:@"@"];
}
- (void)submitForm:(LMForm *)form {
    submissions++;
    [form submit:nil]; // reentrant callback must not submit twice
}
@end

static NSInteger liveForms;
@interface TestForm : LMForm
@end
@implementation TestForm
- (void)dealloc { liveForms--; [super dealloc]; }
@end

static void forms(void) {
    Contact *contact = [Contact new];
    NSRect bounds = NSMakeRect(0,0,320,320);
    NSWindow *owner = [[NSWindow alloc] initWithContentRect:bounds
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    LMForm *form = [[LMForm alloc] initWithFrame:bounds title:@"New contact"
        action:@"Add" resultExample:@"Contact added" delegate:contact];
    [owner setContentView:form];
    NSTextField *name = [form addField:@"name" label:@"Name" required:YES value:@"  "
        help:@"Full name" remedy:@"Enter a first or last name."];
    NSTextField *email = [form addField:@"email" label:@"Email address" required:NO value:@"bad"
        help:@"Optional" remedy:@"Include the @ sign between the name and domain."];
    assert([name nextKeyView] == email && [[email nextKeyView] nextKeyView] == name);
    assert([[(LMFormInput *)name accessibilityLabel] isEqual:@"Name (required)"]);
    assert([(LMFormInput *)name accessibilityTitleUIElement]);
    assert(![form hasHorizontalScroller]);
    [form setTextScale:2 touch:YES];
    assert(NSHeight([name frame]) >= 44 && [form hasVerticalScroller]);
    NSRect original = [email frame], button = [[email nextKeyView] frame];
    [form submit:nil];
    assert(!contact->submissions && [name currentEditor]);
    assert([[(LMFormInput *)email accessibilityHelp] containsString:@"@"]);
    assert(NSEqualRects(button, [[email nextKeyView] frame]));
    [owner makeFirstResponder:nil];
    [name setStringValue:@"Mae"];
    [form submit:nil];
    assert(!contact->submissions && [email currentEditor]);
    assert(NSEqualRects(original, [email frame]));
    [owner makeFirstResponder:nil];
    [email setStringValue:@""];
    [form submit:nil];
    assert(contact->submissions == 1);
    assert([[(LMFormInput *)email accessibilityHelp] isEqual:@"Optional"]);
    [form setTextScale:1 touch:NO];
    assert([[form stringForKey:@"name"] isEqual:@"Mae"]);
    [form release]; [owner release];

    for (int i=0; i<32; i++) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        TestForm *temporary = [[TestForm alloc] initWithFrame:bounds title:@"Contact"
            action:@"Add" resultExample:@"" delegate:contact];
        liveForms++;
        [temporary addField:@"name" label:@"Name" required:YES value:@"" help:@"" remedy:@"Enter a name."];
        [temporary release];
        [pool drain];
    }
    assert(!liveForms);
    [contact release];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    layouts();
    forms();
    [pool drain];
    puts("LumenKit layout, form, focus and lifetime checks passed");
    return 0;
}
