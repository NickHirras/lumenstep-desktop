// SPDX-License-Identifier: GPL-2.0-or-later
#import "Core.h"
#import <LumenStep/LumenBar.inc>
#import <LumenStep/LumenForm.inc>
#import <LumenStep/LumenTabStrip.inc>
#import <LumenStep/LumenProgress.inc>
#import <LumenStep/LumenTransition.inc>
#import <LumenStep/LumenSelection.inc>
#import <LumenStep/LumenRowList.inc>

id LPCGet(id object, const char *name) {
    Ivar slot=object ? class_getInstanceVariable(object_getClass(object),name) : NULL;
    return slot ? object_getIvar(object,slot) : nil;
}

void LPCSet(id object, const char *name, id value) {
    Ivar slot=object ? class_getInstanceVariable(object_getClass(object),name) : NULL;
    if (slot) object_setIvar(object,slot,value);
}

IMP LPCHook(Class target, SEL action, IMP replacement) {
    Method method=class_getInstanceMethod(target,action);
    if (!method) {
        NSLog(@"ProjectCenter interface: %@ has no %@",NSStringFromClass(target),NSStringFromSelector(action));
        return NULL;
    }
    IMP previous=method_getImplementation(method);
    if (!class_addMethod(target,action,replacement,method_getTypeEncoding(method)))
        method_setImplementation(method,replacement);
    return previous;
}

NSString *LPCTakeString(NSMutableData *buffer) {
    const unsigned char *bytes=[buffer bytes];
    NSUInteger length=[buffer length], take=length;
    for (NSUInteger back=1; back<=3 && back<=length; back++) {
        unsigned char c=bytes[length-back];
        if ((c&0xc0)==0x80) continue;
        NSUInteger need=c>=0xf0 ? 4 : c>=0xe0 ? 3 : c>=0xc0 ? 2 : 1;
        if (need>back) take=length-back;
        break;
    }
    NSData *part=[buffer subdataWithRange:NSMakeRange(0,take)];
    NSString *text=[[[NSString alloc] initWithData:part encoding:NSUTF8StringEncoding] autorelease];
    if (!text) text=[[[NSString alloc] initWithData:part encoding:NSISOLatin1StringEncoding] autorelease];
    [buffer replaceBytesInRange:NSMakeRange(0,take) withBytes:NULL length:0];
    return text;
}

static NSBezierPath *line(CGFloat scale, CGFloat x, CGFloat y, int count, const CGFloat *points) {
    NSBezierPath *path=[NSBezierPath bezierPath];
    for (int i=0; i<count; i++) {
        NSPoint p=NSMakePoint(x+points[2*i]*scale,y+points[2*i+1]*scale);
        if (i) [path lineToPoint:p]; else [path moveToPoint:p];
    }
    [path setLineWidth:1.5*scale];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    return path;
}
#define STROKE(...) do { const CGFloat p_[]={__VA_ARGS__}; [line(s,x,y,sizeof(p_)/(2*sizeof(*p_)),p_) stroke]; } while (0)
#define SHAPE(...) do { const CGFloat p_[]={__VA_ARGS__}; NSBezierPath *b_=line(s,x,y,sizeof(p_)/(2*sizeof(*p_)),p_); \
    [b_ closePath]; [b_ fill]; } while (0)
#define RING(cx,cy,r) do { NSBezierPath *b_=[NSBezierPath bezierPathWithOvalInRect: \
    NSMakeRect(x+((cx)-(r))*s,y+((cy)-(r))*s,2*(r)*s,2*(r)*s)]; [b_ setLineWidth:1.5*s]; [b_ stroke]; } while (0)

// Icons are drawn on a 16 point grid in a flipped view.
void LPCDrawIconColor(IconName name, CGFloat x, CGFloat y, CGFloat size, NSColor *ink) {
    CGFloat s=size/16;
    [ink set];
    #define FILL_BOX(rx,ry,rw,rh,rr) do { [ink setFill]; \
        if ((rr)<=0) NSRectFill(NSMakeRect(rx,ry,rw,rh)); \
        else [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(rx,ry,rw,rh) xRadius:(rr) yRadius:(rr)] fill]; } while (0)
    switch (name) {
        case IconPlay: SHAPE(4.5,2.5, 13,8, 4.5,13.5); break;
        case IconStop: FILL_BOX(x+3.5*s,y+3.5*s,9*s,9*s,2*s); break;
        case IconBuild:
            SHAPE(3,2.5, 10,2.5, 13.2,5.2, 13.2,6.6, 3,6.6);
            FILL_BOX(x+6.1*s,y+6*s,2.8*s,8.2*s,1.2*s); break;
        case IconPlus: STROKE(8,3, 8,13); STROKE(3,8, 13,8); break;
        case IconMinus: STROKE(3,8, 13,8); break;
        case IconPanel: {
            NSBezierPath *frame=[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x+2*s,y+3*s,12*s,10*s)
                xRadius:2*s yRadius:2*s];
            [frame setLineWidth:1.5*s]; [frame stroke];
            FILL_BOX(x+4*s,y+9*s,8*s,2.3*s,.8*s); break;
        }
        case IconInfo: RING(8,8,6); STROKE(8,7.6, 8,11); FILL_BOX(x+7.1*s,y+4.4*s,1.8*s,1.8*s,.9*s); break;
        case IconSearch: RING(7,7,4.3); STROKE(10.3,10.3, 13.5,13.5); break;
        case IconClose: STROKE(4.5,4.5, 11.5,11.5); STROKE(11.5,4.5, 4.5,11.5); break;
        case IconRight: STROKE(6.3,4, 10.3,8, 6.3,12); break;
        case IconDown: STROKE(4,6.3, 8,10.3, 12,6.3); break;
        case IconPrevious: STROKE(4,9.7, 8,5.7, 12,9.7); break;
        case IconNext: STROKE(4,6.3, 8,10.3, 12,6.3); break;
        case IconError:
            FILL_BOX(x+1.5*s,y+1.5*s,13*s,13*s,6.5*s);
            [[NSColor whiteColor] set]; STROKE(8,4.6, 8,8.6);
            LMFill(NSMakeRect(x+7.1*s,y+10.3*s,1.8*s,1.8*s),0xffffff,.9*s); break;
        case IconWarning:
            SHAPE(8,1.8, 15,14, 1,14);
            [[NSColor whiteColor] set]; STROKE(8,6.2, 8,9.6);
            LMFill(NSMakeRect(x+7.2*s,y+11*s,1.6*s,1.6*s),0xffffff,.8*s); break;
        case IconCheck:
            FILL_BOX(x+1.5*s,y+1.5*s,13*s,13*s,6.5*s);
            [[NSColor whiteColor] set]; STROKE(5,8.2, 7.2,10.4, 11.2,5.9); break;
        case IconFolder:
            SHAPE(1.8,3.4, 6.2,3.4, 7.8,5, 14.2,5, 14.2,12.8, 1.8,12.8); break;
        case IconTrash: STROKE(3,4.5, 13,4.5); STROKE(6,4.5, 6.4,2.8, 9.6,2.8, 10,4.5);
            STROKE(4.3,4.5, 5,13.2, 11,13.2, 11.7,4.5); break;
        case IconLibrary: STROKE(4,3, 4,13); STROKE(7.5,3, 7.5,13); STROKE(10.5,3.4, 13,12.8); break;
        case IconNote: RING(8,8,5.5); break;
    }
    #undef FILL_BOX
}

void LPCDrawIcon(IconName name, CGFloat x, CGFloat y, CGFloat size, int color) {
    LPCDrawIconColor(name, x, y, size, LMColor(color));
}

@implementation LPCBarButton
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) customIcon = -1;
    return self;
}
- (void)setCustomIcon:(NSInteger)symbol { customIcon = symbol; [self setNeedsDisplay:YES]; }
- (NSInteger)customIcon { return customIcon; }
- (void)drawRect:(NSRect)dirtyRect {
    if (customIcon < 0) { [super drawRect:dirtyRect]; return; }
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    LMControlUpdate(&motion, self, enabled, hover, held || [[self cell] isHighlighted], marked);
    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    CGFloat press = MAX(0, motion.press.value);
    CGFloat baseRadius = marked ? LMRadiusControlSelected : LMRadiusControl;
    CGFloat activeRadius = marked ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    BOOL fillSelected = marked && !hideSelectedBg;
    if (primary && enabled) {
        [LMRawColor(barDestructive ? palette.criticalFill : palette.accentFill) setFill]; [path fill];
        if (motion.wash.value > 0.0) {
            [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] setFill]; [path fill];
        }
    } else {
        if (barOutlined && !fillSelected) {
            [LMRawColor(enabled ? palette.controlBg : palette.disabledButtonBg) setFill]; [path fill];
        } else if (fillSelected) {
            [LMRawColor(palette.accentSoft) setFill]; [path fill];
        }
        if (motion.wash.value > 0.0) {
            unsigned washHex = barDestructive ? palette.critical : palette.ink;
            [[LMRawColor(washHex) colorWithAlphaComponent:motion.wash.value] setFill]; [path fill];
        }
        if (barOutlined && !fillSelected) {
            unsigned edgeHex = !enabled ? palette.disabledButtonBorder :
                (barDestructive ? LMMixHex(palette.outline, palette.critical, 0.35) : palette.outline);
            [LMRawColor(edgeHex) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
        }
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        NSBezierPath *ring = primary ? [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 1, 1)
            xRadius:LMRadiusControl yRadius:LMRadiusControl] : path;
        [LMRawColor(primary ? palette.ink : (barDestructive ? palette.critical : palette.accentText)) setStroke];
        [ring setLineWidth:LMStrokeFocus]; [ring stroke];
    }
    unsigned inkHex = !enabled ? palette.disabledText : (primary ? palette.onAccent :
        (barDestructive ? palette.critical : (marked ? palette.accentText : palette.ink)));
    NSColor *inkColor = LMRawColor(inkHex);
    CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    NSString *title = [self title] ?: @"";
    if (![title length]) {
        CGFloat baseSide = 16.0, side = baseSide * iconScale;
        LPCDrawIconColor((IconName)customIcon, NSMidX(box) - side / 2.0, NSMidY(box) - side / 2.0, side, inkColor);
        return;
    }
    NSFont *font = (primary || marked) ? LMFont([[self font] pointSize], YES) : [self font];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName,
        inkColor, NSForegroundColorAttributeName, nil];
    CGFloat baseSide = 14.0, iconReserve = baseSide + LMSpace2;
    NSString *s = LMFit(title, MAX(0, NSWidth(box) - iconReserve - LMSpace1), attrs);
    NSSize sz = [s sizeWithAttributes:attrs];
    CGFloat totalW = iconReserve + sz.width;
    CGFloat startX = round(NSMidX(box) - totalW / 2.0);
    BOOL rtl = LMViewIsRTL(self);
    NSRect slot = LMLogicalRect(box, NSMakeRect(startX, NSMidY(box) - baseSide / 2.0, baseSide, baseSide), rtl);
    CGFloat side = baseSide * iconScale;
    LPCDrawIconColor((IconName)customIcon, NSMidX(slot) - side / 2.0, NSMidY(slot) - side / 2.0, side, inkColor);
    NSRect labelRect = LMLogicalRect(box, NSMakeRect(startX + iconReserve, round(NSMidY(box) - sz.height / 2.0), sz.width, sz.height), rtl);
    [s drawAtPoint:labelRect.origin withAttributes:attrs];
}
@end

void LPCDrawFileTile(NSString *file, CGFloat x, CGFloat y, CGFloat size) {
    static const struct { const char *extensions, *letter; int color; } kinds[]={
        {" m mm ","m",0x3a7bd5}, {" h hh hpp ","h",0x8a63c8}, {" c cc cpp ","c",0x2b9188},
        {" png tiff tif jpg jpeg gif svg ","i",0xc7772b}, {" gorm gmodel nib gsmarkup ","G",0xbf5b87},
        {" md txt rtf html ","t",0x5f7389}, {" plist strings ","p",0x8c8452},
        {" preamble postamble ","M",0x7a8494},
    };
    NSString *extension=[[file pathExtension] lowercaseString];
    NSString *letter=@"·";
    int color=0x7a8494;
    if ([[file lastPathComponent] hasPrefix:@"GNUmakefile"] || [[file lastPathComponent] hasPrefix:@"Makefile"]) letter=@"M";
    for (unsigned i=0; [extension length] && i<sizeof(kinds)/sizeof(*kinds); i++) {
        NSString *list=[NSString stringWithUTF8String:kinds[i].extensions];
        if ([list rangeOfString:[NSString stringWithFormat:@" %@ ",extension]].length) {
            letter=[NSString stringWithUTF8String:kinds[i].letter];
            color=kinds[i].color;
            break;
        }
    }
    LMFill(NSMakeRect(x,y,size,size),color,size*.26);
    NSDictionary *style=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(size*.66,YES),NSFontAttributeName,
        [NSColor whiteColor],NSForegroundColorAttributeName,nil];
    NSSize text=[letter sizeWithAttributes:style];
    [letter drawAtPoint:NSMakePoint(x+(size-text.width)/2,y+(size-text.height)/2-.3) withAttributes:style];
}

@implementation LPCIssue
- (void)dealloc { [path release]; [message release]; [super dealloc]; }

+ (LPCIssue *)issueFromCompilerLine:(NSString *)text directory:(NSString *)directory {
    static const struct { NSString *mark; int level; } marks[]={
        {@": fatal error: ",0}, {@": error: ",0}, {@": warning: ",1}, {@": note: ",2},
    };
    text=[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    for (int i=0; i<4; i++) {
        NSRange mark=[text rangeOfString:marks[i].mark];
        if (!mark.length) continue;
        NSArray *place=[[text substringToIndex:mark.location] componentsSeparatedByString:@":"];
        LPCIssue *issue=[[self new] autorelease];
        issue->level=marks[i].level;
        issue->message=[[text substringFromIndex:NSMaxRange(mark)] copy];
        NSString *file=[place objectAtIndex:0];
        if ([place count]>1) issue->line=[[place objectAtIndex:1] integerValue];
        if ([place count]>2) issue->column=[[place objectAtIndex:2] integerValue];
        // Linker and driver messages name a tool instead of a source line.
        if (issue->line>0) issue->path=[([file isAbsolutePath] ? file :
            [directory stringByAppendingPathComponent:file]) copy];
        return issue;
    }
    BOOL linker=[text rangeOfString:@": undefined reference to "].length>0 ||
        [text rangeOfString:@"multiple definition of "].length>0 || [text rangeOfString:@"cannot find -l"].length>0;
    BOOL make=[text rangeOfString:@"*** No rule to make target"].length>0 || [text rangeOfString:@"*** missing separator"].length>0;
    if (!linker && !make) return nil;
    LPCIssue *issue=[[self new] autorelease];
    NSRange split=[text rangeOfString:linker ? @": " : @"*** "];
    issue->message=[(split.length ? [text substringFromIndex:NSMaxRange(split)] : text) copy];
    return issue;
}
@end

@implementation LPCSymbol
- (void)dealloc { [name release]; [super dealloc]; }

+ (NSArray *)symbolsInString:(NSString *)text {
    NSMutableArray *found=[NSMutableArray array];
    NSCharacterSet *blank=[NSCharacterSet whitespaceCharacterSet];
    NSUInteger length=[text length], start=0;
    NSInteger number=0;
    BOOL comment=NO;
    while (start<length) {
        NSUInteger end, contents;
        [text getLineStart:NULL end:&end contentsEnd:&contents forRange:NSMakeRange(start,0)];
        NSRange range=NSMakeRange(start,contents-start);
        NSString *line=[text substringWithRange:range];
        number++;
        start=end;
        if (comment) { comment=![line rangeOfString:@"*/"].length; continue; }
        if (![line length]) continue;
        if ([line hasPrefix:@"/*"]) { comment=![line rangeOfString:@"*/"].length; continue; }
        unichar first=[line characterAtIndex:0];
        NSString *label=nil;
        int kind=1;
        if ([line hasPrefix:@"#pragma mark"]) {
            label=[[line substringFromIndex:12] stringByTrimmingCharactersInSet:
                [NSCharacterSet characterSetWithCharactersInString:@" -\t"]];
            kind=3;
        } else if ([line hasPrefix:@"@interface "] || [line hasPrefix:@"@implementation "] || [line hasPrefix:@"@protocol "]) {
            if ([line hasSuffix:@";"]) continue;
            NSUInteger gap=[line rangeOfString:@" "].location;
            label=[line substringFromIndex:gap+1];
            NSRange stop=[label rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@":{<"]];
            if (stop.length) label=[label substringToIndex:stop.location];
            kind=0;
        } else if (first=='-' || first=='+') {
            // Drop the argument types and names, and keep the selector.
            NSMutableString *selector=[NSMutableString stringWithFormat:@"%C ",first];
            NSString *rest=[line substringFromIndex:1];
            int depth=0;
            NSMutableString *flat=[NSMutableString string];
            for (NSUInteger i=0; i<[rest length]; i++) {
                unichar c=[rest characterAtIndex:i];
                if (c=='(') depth++;
                else if (c==')') { depth--; if ([flat length]) [flat appendString:@"\x01"]; }
                else if (!depth && (c=='{' || c==';')) break;
                else if (!depth) [flat appendFormat:@"%C",c];
            }
            if ([flat rangeOfString:@":"].length) {
                NSArray *parts=[flat componentsSeparatedByString:@":"];
                for (NSUInteger i=0; i+1<[parts count]; i++) {
                    NSArray *words=[[[parts objectAtIndex:i] stringByTrimmingCharactersInSet:blank]
                        componentsSeparatedByCharactersInSet:blank];
                    NSString *word=[words lastObject];
                    // "name second" follows an argument, "\1name second" a typed one.
                    NSRange one=[word rangeOfString:@"\x01"];
                    if (one.length) word=i ? @"" : [word substringFromIndex:NSMaxRange(one)];
                    [selector appendFormat:@"%@:",word];
                }
            } else [selector appendString:[flat stringByTrimmingCharactersInSet:
                [NSCharacterSet characterSetWithCharactersInString:@" \t\x01"]]];
            if ([selector length]<3) continue;
            label=selector;
        } else if ((first=='_' || (first<128 && isalpha(first))) && ![line hasSuffix:@";"] && ![line hasSuffix:@","]) {
            NSRange open=[line rangeOfString:@"("];
            if (!open.length || open.location==0 || [line rangeOfString:@"="].location<open.location) continue;
            NSString *before=[[line substringToIndex:open.location] stringByTrimmingCharactersInSet:blank];
            NSString *word=[[before componentsSeparatedByCharactersInSet:
                [NSCharacterSet characterSetWithCharactersInString:@" *\t"]] lastObject];
            if (![word length] || [word isEqual:before] || [word hasPrefix:@"__"]) continue;
            label=[word stringByAppendingString:@"()"];
            kind=2;
        }
        if (![label length]) continue;
        LPCSymbol *symbol=[[self new] autorelease];
        symbol->name=[[label stringByTrimmingCharactersInSet:blank] copy];
        symbol->range=range;
        symbol->line=number;
        symbol->kind=kind;
        [found addObject:symbol];
    }
    return found;
}
@end

// Appearance ---------------------------------------------------------------

// Text keeps the colors it was given, so remember which palette entry made each.
static NSMutableDictionary *used;
static BOOL sameColor(NSColor *a, NSColor *b) {
    a=[a colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
    b=[b colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
    return a && b && fabs([a redComponent]-[b redComponent])<.004 && fabs([a greenComponent]-[b greenComponent])<.004 &&
        fabs([a blueComponent]-[b blueComponent])<.004;
}
NSColor *LPCTextColor(int hex) {
    if (!used) used=[NSMutableDictionary new];
    NSNumber *key=[NSNumber numberWithInt:hex];
    NSColor *color=LMColor(hex);
    if (![used objectForKey:key]) [used setObject:color forKey:key];
    return color;
}
void LPCRecolorText(NSTextStorage *text) {
    NSUInteger length=[text length];
    if (!length) return;
    [text beginEditing];
    for (NSUInteger i=0; i<length;) {
        NSRange run;
        NSColor *old=[text attribute:NSForegroundColorAttributeName atIndex:i effectiveRange:&run];
        for (NSNumber *key in old ? used : nil)
            if (sameColor(old,[used objectForKey:key])) {
                [text addAttribute:NSForegroundColorAttributeName value:LMColor([key intValue]) range:run];
                break;
            }
        i=NSMaxRange(run);
    }
    [text endEditing];
}
void LPCRememberColors(void) {
    for (NSNumber *key in [used allKeys]) [used setObject:LMColor([key intValue]) forKey:key];
}

// Upstream panels ----------------------------------------------------------

void LPCPolish(NSView *view) {
    if ([view isKindOfClass:[LPCWorkspace class]] || [view isKindOfClass:[NSScrollView class]]) return;
    if ([view isKindOfClass:[NSBox class]] && [(NSBox *)view borderType]!=NSNoBorder) {
        NSBox *box=(NSBox *)view;
        BOOL rule=NSHeight([box frame])<6 || NSWidth([box frame])<6;
        [box setBoxType:NSBoxCustom];
        [box setBorderType:rule ? NSNoBorder : NSLineBorder];
        [box setBorderColor:LMColorBorder()];
        [box setFillColor:rule ? LMColorBorder() : [NSColor clearColor]];
        [box setTransparent:NO];
        if (rule) [box setFrameSize:NSMakeSize(MAX(1,NSWidth([box frame])<6?1:NSWidth([box frame])),
            NSHeight([box frame])<6?1:NSHeight([box frame]))];
    } else if ([view isKindOfClass:[NSTextField class]]) {
        NSTextField *field=(NSTextField *)view;
        if (![field isEditable] && ![field isBezeled] && [field drawsBackground]) [field setDrawsBackground:NO];
    }
    for (NSView *child in [view subviews]) LPCPolish(child);
}
