// SPDX-License-Identifier: GPL-2.0-or-later
// A short-lived shell window. The query and previews die with this process.
#import "../kit/LumenUtility.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenMenu.h"
#include <signal.h>
#include <sys/prctl.h>
#include <sys/socket.h>

static ssize_t exchange(char action, uint64_t key, void *reply, size_t size) {
    char request[32];
    int length=snprintf(request,sizeof(request),"%c%llu",action,(unsigned long long)key);
    if (send(0,request,length,MSG_NOSIGNAL)!=length) _exit(0);
    ssize_t n=recv(0,reply,size,0);
    if (n<=0) _exit(0);
    return n;
}

@interface ClipList : LMRowList {
@public
    NSMutableArray *keys;
    NSMutableDictionary *texts;
    NSUInteger current;
}
@end

@interface Picker : NSView <NSTextFieldDelegate> {
    ClipList *list;
    LMScrollView *scroll;
    LMBarField *search;
    NSTextField *heading, *hint, *empty, *countLabel;
    NSString *beforeSearch;
    BOOL turningOff;
    LMBarButton *remove, *clear, *disable, *copyButton, *primary;
    char mode;
    uint64_t newest;
}
- (void)selected;
- (void)invoke:(id)sender;
- (void)commit:(id)sender;
- (BOOL)key:(NSEvent *)event;
@end

@interface PickerWindow : LMUtilityWindow
@end
@implementation PickerWindow
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && ![LMReview activeIn:self] &&
        [(Picker *)[self contentView] key:event]) return;
    [super sendEvent:event];
}
@end

// Bounded local previews. Never open links, interpret markup or retrieve icons.
static NSString *summary(NSString *value, unsigned *color) {
    NSString *s=[value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([s length]==7 && [s hasPrefix:@"#"] &&
        [[s substringFromIndex:1] rangeOfCharacterFromSet:[[NSCharacterSet
            characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet]].location==NSNotFound) {
        *color=strtoul([s UTF8String]+1,NULL,16);
        return @"Color";
    }
    if ([s hasPrefix:@"https://"] || [s hasPrefix:@"http://"]) return @"Link";
    NSUInteger lines=0;
    for (NSUInteger i=0; i<[value length]; ++lines)
        i=NSMaxRange([value lineRangeForRange:NSMakeRange(i,0)]);
    if (lines>1) return [NSString stringWithFormat:@"%lu lines",(unsigned long)lines];
    return [NSString stringWithFormat:@"%lu %@",(unsigned long)[value length],
        [value length]==1 ? @"character" : @"characters"];
}

static NSArray *preview(NSString *s) {
    if ([s length]>240) s=[[s substringToIndex:NSMaxRange([s rangeOfComposedCharacterSequenceAtIndex:239])]
                                stringByAppendingString:@"…"];
    NSMutableArray *lines=[NSMutableArray array];
    for (NSString *line in [s componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *part=[line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([part length]) [lines addObject:part];
        if ([lines count]==2) break;
    }
    if (![lines count]) [lines addObject:@"Blank text"];
    return lines;
}

@implementation ClipList
- (NSString *)accessibilityLabel { return @"Copied text"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i>=[keys count]) return nil;
    NSString *s=[texts objectForKey:[keys objectAtIndex:i]];
    unsigned color;
    return [NSString stringWithFormat:@"%@, %@",summary(s,&color),[preview(s) componentsJoinedByString:@" "]];
}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(0,i*LMSpace10,NSWidth([self bounds]),LMSpace10);
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i>=[keys count]) return NO;
    current=i;
    [self publishRows:keys selected:[keys objectAtIndex:i]];
    [self scrollRectToVisible:[self rectForRow:i]];
    [(Picker *)[[self window] contentView] selected];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    [(Picker *)[[self window] contentView] invoke:nil];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if (p.y<0) return;
    NSUInteger i=p.y/LMSpace10;
    if ([event clickCount]==2) [self activateRow:i];
    else [self selectRow:i];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    for (NSUInteger i=0;i<[keys count];i++) {
        NSRect row=[self rectForRow:i];
        if (!NSIntersectsRect(row,dirty)) continue;
        [self drawSelectionForRow:i inRect:NSInsetRect(row,LMSpace1,1)];
        NSString *s=[texts objectForKey:[keys objectAtIndex:i]];
        NSArray *lines=preview(s);
        unsigned color=0;
        NSString *detail=summary(s,&color);
        CGFloat x=LMSpace4, y=NSMinY(row)+LMSpace3;
        CGFloat width=NSWidth(row)-2*x;
        if ([detail isEqual:@"Color"]) {
            NSRect chip=NSMakeRect(x,y,LMSpace8,LMSpace8);
            NSBezierPath *shape=[NSBezierPath bezierPathWithRoundedRect:chip xRadius:LMRadiusControl yRadius:LMRadiusControl];
            [LMRawColor(color) set]; [shape fill]; [LMColorBorder() set]; [shape stroke];
            x+=LMSpace9; width-=LMSpace9;
        }
        LMLabel([lines firstObject],x,y,width,LMTypeBodySize,NO,p.ink);
        NSString *second=[lines count]>1 ? [NSString stringWithFormat:@"%@   ·   %@",detail,[lines lastObject]] : detail;
        LMLabel(second,x,y+LMTypeBodyHeight,width,LMTypeLabelSize,NO,p.muted);
    }
}
@end

@implementation Picker
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() set]; NSRectFill([self bounds]);
    if (scroll) LMFill([scroll frame],LMPaletteCurrent().controlBg,LMRadiusControl);
}
- (NSTextField *)label:(NSString *)text frame:(NSRect)frame heading:(BOOL)title {
    NSTextField *label=[[[NSTextField alloc] initWithFrame:frame] autorelease];
    [label setEditable:NO]; [label setSelectable:NO]; [label setBezeled:NO]; [label setDrawsBackground:NO];
    [label setFont:LMFont(title ? LMTypeHeadingSize : LMTypeLabelSize,title)];
    [label setTextColor:title ? LMColorInk() : LMColorMuted()];
    [label setStringValue:text]; [[label cell] setWraps:YES];
    [self addSubview:label];
    return label;
}
- (LMBarButton *)button:(NSString *)title x:(CGFloat)x y:(CGFloat)y width:(CGFloat)width main:(BOOL)main {
    LMBarButton *b=[[[LMBarButton alloc] initWithFrame:NSMakeRect(x,y,width,LMSizeRow)] autorelease];
    [b configure:title label:title selected:NO palette:LMPaletteCurrent()];
    [b setPrimary:main]; [b setTarget:self]; [b setAction:@selector(invoke:)];
    [self addSubview:b];
    return b;
}
- (void)selected {
    NSUInteger count=[list->keys count];
    BOOL any=count>0;
    [countLabel setStringValue:[NSString stringWithFormat:@"%lu %@",(unsigned long)count,
        count==1 ? @"item" : @"items"]];
    [remove setEnabled:any]; [primary setEnabled:any]; [copyButton setEnabled:any];
    [clear setEnabled:[list->texts count]>0];
    [empty setHidden:any];
    [empty setStringValue:[list->texts count] ? @"No matches. Try another word." :
        @"Copy or cut some text, then press Super+V to find it here."];
}
- (void)filter:(NSUInteger)index {
    NSString *query=[search stringValue];
    if ([query length] && !beforeSearch && [list->keys count])
        beforeSearch=[[list->keys objectAtIndex:list->current] copy];
    [list->keys removeAllObjects];
    NSArray *ordered=[[list->texts allKeys] sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *key in [ordered reverseObjectEnumerator]) {
        NSString *s=[list->texts objectForKey:key];
        if (![query length] || [s rangeOfString:query options:NSCaseInsensitiveSearch].location!=NSNotFound)
            [list->keys addObject:key];
    }
    NSUInteger count=[list->keys count];
    if (![query length] && beforeSearch) {
        NSUInteger old=[list->keys indexOfObject:beforeSearch];
        if (old!=NSNotFound) index=old;
        [beforeSearch release]; beforeSearch=nil;
    }
    [list setFrameSize:NSMakeSize([scroll contentSize].width,MAX(count*LMSpace10,[scroll contentSize].height))];
    if (!count) [list publishRows:list->keys selected:nil];
    else [list selectRow:MIN(index,count-1)];
    [self selected];
}
- (void)controlTextDidChange:(NSNotification *)note { [self filter:0]; }
- (void)find:(id)sender {
    if (search) { [[self window] makeFirstResponder:search]; [search selectText:nil]; }
}
- (void)close { [[self window] close]; }
- (void)windowDidResignKey:(NSNotification *)note { [self close]; }
- (void)reviewed:(LMReview *)review {
    if ([review confirmed]) [self commit:turningOff ? disable : clear];
}
- (void)invoke:(id)sender {
    if (sender && (sender==clear || sender==disable) && [list->texts count]) {
        turningOff=sender==disable;
        [LMReview presentIn:[self window] header:0
            title:turningOff ? @"Turn off Clipboard History?" : @"Clear Clipboard History?"
            explanation:turningOff ? @"This clears the list and stops remembering new copies. You can still paste what’s on the clipboard." :
                @"This removes all items from the list, including those outside your search. You can still paste what’s on the clipboard."
            confirm:turningOff ? @"Turn Off" : @"Clear History" target:self action:@selector(reviewed:)];
        return;
    }
    [self commit:sender];
}
- (void)commit:(id)sender {
    char action='?';
    uint64_t key=0;
    NSString *selected=nil;
    if (mode=='0') action='1';
    else if (mode=='X') { [self close]; return; }
    else if (sender && sender==disable) action='0';
    else if (sender && sender==clear) { action='A'; key=newest; }
    else {
        if (![list->keys count]) return;
        selected=[list->keys objectAtIndex:list->current];
        key=[selected longLongValue];
        action=sender && sender==remove ? 'D' : sender && sender==copyButton ? 'C' : mode;
    }
    char result=0;
    exchange(action,key,&result,1);
    if (result!='K') {
        if (result=='!') {
            if (list) { [self close]; return; }
            [hint setStringValue:@"Couldn’t save this setting. Check your home folder permissions."];
            return;
        }
        [hint setStringValue:@"That item is no longer available. Reopen history to refresh."];
        return;
    }
    if (action=='D' || action=='A') {
        if (action=='D') [list->texts removeObjectForKey:selected];
        else [list->texts removeAllObjects];
        [self filter:list->current];
        [[self window] makeFirstResponder:search];
    } else [self close];
}
- (BOOL)key:(NSEvent *)event {
    if ([[[self window] firstResponder] isKindOfClass:[NSTextView class]] &&
        [(NSTextView *)[[self window] firstResponder] hasMarkedText]) return NO;
    NSString *s=[event charactersIgnoringModifiers];
    if ([s length]!=1) return NO;
    unichar c=[s characterAtIndex:0];
    if (c==27) { [self close]; return YES; }
    id focus=[[self window] firstResponder];
    if (c=='\r' || c==3) {
        if ([focus isKindOfClass:[LMBarButton class]] || focus==list) return NO;
        if (![event isARepeat]) [self invoke:nil];
        return YES;
    }
    if (!list) return NO;
    if (c=='f' && [event modifierFlags]&(NSCommandKeyMask|NSControlKeyMask)) {
        [self find:nil]; return YES;
    }
    if (c==NSDeleteFunctionKey && ![LMReview activeIn:[self window]]) {
        if (![event isARepeat]) [self invoke:remove];
        return YES;
    }
    if (focus!=list && (c==NSDownArrowFunctionKey || c==NSUpArrowFunctionKey)) {
        [list selectRow:c==NSUpArrowFunctionKey ? list->current-1 : list->current+1];
        return YES;
    }
    return NO;
}
- (void)build:(char)state {
    mode=state;
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]), inset=LMSpace4, width=w-2*inset;
    if (mode=='0' || mode=='X') {
        heading=[self label:mode=='0' ? @"Use copied text again" : @"History is unavailable"
            frame:NSMakeRect(inset,inset,width,LMSizeTarget) heading:YES];
        hint=[self label:mode=='0'
            ? @"Keep the last 20 pieces of text you copy or cut. Press Super+V to find them until you lock the screen or log out.\n\nPasswords and other secrets can appear if an app doesn’t mark them as private."
            : @"This desktop can’t read the clipboard. You can still use Copy and Paste in your apps."
            frame:NSMakeRect(inset,LMSpace9,width,h-LMSpace9-LMSpace10) heading:NO];
        primary=[self button:mode=='0' ? @"Enable Clipboard History" : @"Close"
             x:w-inset-224 y:h-LMSpace9 width:224 main:YES];
        [[self window] makeFirstResponder:primary];
        return;
    }
    heading=[self label:@"Search copied text" frame:NSMakeRect(inset,LMSpace3,width-90,LMTypeBodyHeight) heading:YES];
    countLabel=[self label:@"" frame:NSMakeRect(w-inset-90,inset,90,LMTypeLabelHeight) heading:NO];
    [countLabel setAlignment:NSRightTextAlignment];
    search=[[[LMBarField alloc] initWithFrame:NSMakeRect(inset,LMSpace8,width,LMSizeRow)] autorelease];
    [search setFont:LMFont(LMTypeBodySize,NO)]; [search setToolTip:@"Search copied text"];
    [[search cell] setPlaceholderString:@"Search copied text"];
    [search setDelegate:self]; [self addSubview:search];
    scroll=[[[LMScrollView alloc] initWithFrame:NSMakeRect(inset,LMSpace10+LMSpace6,width,h-220)] autorelease];
    [scroll setBorderType:NSNoBorder]; [scroll setHasVerticalScroller:YES]; [scroll setDrawsBackground:NO];
    [scroll setVerticalLineScroll:LMSpace10];
    list=[[ClipList alloc] initWithFrame:NSZeroRect];
    list->keys=[NSMutableArray new]; list->texts=[NSMutableDictionary new];
    [scroll setDocumentView:list]; [self addSubview:scroll];
    empty=[self label:@"" frame:NSInsetRect([scroll frame],inset,inset) heading:NO];
    for (NSUInteger i=0;i<LMClipboardHistoryEntries;i++) {
        struct { uint64_t id; char text[65536]; } packet;
        ssize_t n=exchange('L',i,&packet,sizeof(packet));
        if (n<=sizeof(packet.id)) break;
        NSString *key=[NSString stringWithFormat:@"%020llu",(unsigned long long)packet.id];
        NSString *value=[[[NSString alloc] initWithBytes:packet.text length:n-sizeof(packet.id)
                              encoding:NSUTF8StringEncoding] autorelease];
        if (value) [list->texts setObject:value forKey:key];
        newest=MAX(newest,packet.id);
    }
    hint=[self label:mode=='P' ? @"Paste once without changing the clipboard." :
        @"Paste in the app with its usual shortcut." frame:NSMakeRect(inset,h-124,width,LMSizeTouchTarget) heading:NO];
    remove=[self button:@"Delete" x:inset y:h-88 width:80 main:NO];
    if (mode=='P') copyButton=[self button:@"Copy" x:w-inset-180 y:h-88 width:80 main:NO];
    primary=[self button:mode=='P' ? @"Paste" : @"Copy" x:w-inset-96 y:h-88 width:96 main:YES];
    clear=[self button:@"Clear History" x:inset y:h-48 width:128 main:NO];
    disable=[self button:@"Turn Off" x:w-inset-100 y:h-48 width:100 main:NO];
    [search setNextKeyView:list]; [list setNextKeyView:primary];
    [primary setNextKeyView:copyButton ?: remove]; [copyButton setNextKeyView:remove];
    [remove setNextKeyView:clear]; [clear setNextKeyView:disable]; [disable setNextKeyView:search];
    [self filter:0];
    [[self window] makeFirstResponder:search];
}
@end

@interface ClipboardApp : NSObject
@end
@implementation ClipboardApp
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    uint32_t info[3];
    if (exchange('?',0,info,sizeof(info))!=sizeof(info)) _exit(0);
    char state=info[0];
    // The shell knows the active output in logical units even when the
    // AppKit display server exposes physical pixels on a scaled output.
    NSRect screen=[[NSScreen mainScreen] visibleFrame];
    CGFloat w=info[1] ?: NSWidth(screen), h=info[2] ?: NSHeight(screen);
    h-=LMSizePanel+LMSizeHeader+LMSizeDockSlot+2*LMSizeDockMargin;
    NSRect r=NSMakeRect(0,0,MIN(LMLayoutListMax,w-LMSpace4),
        state=='0'||state=='X' ? 248 : MAX(286,MIN(540,h)));
    PickerWindow *window=[[PickerWindow alloc] initWithContentRect:r
        styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Clipboard History"];
    Picker *picker=[[Picker alloc] initWithFrame:r];
    [window setContentView:picker]; [window setDelegate:picker];
    NSMenu *menu=LMUtilityMenu([[NSProcessInfo processInfo] processName],@"History",YES);
    [[menu addItemWithTitle:@"Search Copied Text" action:@selector(find:) keyEquivalent:@"f"] setTarget:picker];
    [[[NSApp mainMenu] itemAtIndex:0] setTitle:@"Clipboard History"];
    [window center]; [window makeKeyAndOrderFront:nil];
    [picker build:state];
}
@end

int main(void) {
    prctl(PR_SET_PDEATHSIG,SIGKILL);
    struct timeval timeout={2,0};
    setsockopt(0,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp setDelegate:[ClipboardApp new]];
    [NSApp run];
    [pool drain];
    return 0;
}
