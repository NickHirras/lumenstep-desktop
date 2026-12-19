// SPDX-License-Identifier: GPL-2.0-or-later
// Presentation and editing fixes for the upstream source editor bundle.
#import "Core.h"

@interface NSObject (LPCEditor)
- (void)unhighlightCharacter:(NSTextView *)view;
- (id)editor;
- (void)_createInternalView;
- (BOOL)becomeFirstResponder:(id)view;
- (BOOL)resignFirstResponder:(id)view;
@end

static const CGFloat GutterWidth=52, LineHeight=19;

static LPCWorkspace *workspaceOf(NSView *view) {
    while (view && ![view isKindOfClass:[LPCWorkspace class]]) view=[view superview];
    return (LPCWorkspace *)view;
}

NSUInteger LPCIndentWidth(NSString *text) {
    // The first indented line of code decides between two and four spaces.
    NSUInteger length=MIN([text length],(NSUInteger)20000), spaces=0;
    BOOL start=YES;
    for (NSUInteger i=0; i<length; i++) {
        unichar c=[text characterAtIndex:i];
        if (c=='\n') { start=YES; spaces=0; }
        else if (start && c==' ') spaces++;
        else if (start) {
            start=NO;
            if (c!='*' && (spaces==2 || spaces==4)) return spaces;
        }
    }
    return 4;
}

// Applies a change through the undo-aware path that typing uses.
void LPCMarkEdited(NSTextView *view, NSRange range, NSString *replacement) {
    id editor=[view respondsToSelector:@selector(editor)] ? [(id)view editor] : nil;
    if ([editor respondsToSelector:@selector(unhighlightCharacter:)]) [editor unhighlightCharacter:view];
    if (![view shouldChangeTextInRange:range replacementString:replacement]) return;
    [view replaceCharactersInRange:range withString:replacement];
    [view didChangeText];
}

LPCGutter *LPCGutterFor(NSTextView *view) {
    for (NSView *one in [[[view enclosingScrollView] superview] subviews])
        if ([one isKindOfClass:[LPCGutter class]]) return (LPCGutter *)one;
    return nil;
}

@implementation LPCGutter

- (id)initWithFrame:(NSRect)frame textView:(NSTextView *)view path:(NSString *)file {
    if (!(self=[super initWithFrame:frame])) return nil;
    text=view;
    path=[file copy];
    NSClipView *clip=(NSClipView *)[view superview];
    [clip setPostsBoundsChangedNotifications:YES];
    NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(scrolled:) name:NSViewBoundsDidChangeNotification object:clip];
    [center addObserver:self selector:@selector(scrolled:) name:NSViewFrameDidChangeNotification object:view];
    [center addObserver:self selector:@selector(changed:) name:NSTextDidChangeNotification object:view];
    [center addObserver:self selector:@selector(moved:) name:NSTextViewDidChangeSelectionNotification object:view];
    [view setPostsFrameChangedNotifications:YES];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [path release]; [lineStarts release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)scrolled:(NSNotification *)note { [self setNeedsDisplay:YES]; }
- (void)invalidate { [lineStarts release]; lineStarts=nil; [self setNeedsDisplay:YES]; }
- (void)changed:(NSNotification *)note { [self invalidate]; [workspaceOf(self) editorTextChanged]; }
- (void)moved:(NSNotification *)note {
    [self setNeedsDisplay:YES];
    [text setNeedsDisplay:YES];
    [workspaceOf(self) selectionChanged];
}

- (NSMutableData *)starts {
    if (lineStarts) return lineStarts;
    NSString *string=[text string];
    NSUInteger length=[string length], zero=0;
    lineStarts=[[NSMutableData alloc] initWithBytes:&zero length:sizeof(zero)];
    unichar buffer[1024];
    for (NSUInteger base=0; base<length; base+=1024) {
        NSUInteger count=MIN((NSUInteger)1024,length-base);
        [string getCharacters:buffer range:NSMakeRange(base,count)];
        for (NSUInteger i=0; i<count; i++) if (buffer[i]=='\n') {
            NSUInteger next=base+i+1;
            [lineStarts appendBytes:&next length:sizeof(next)];
        }
    }
    return lineStarts;
}

- (NSInteger)lineForIndex:(NSUInteger)index {
    const NSUInteger *starts=[[self starts] bytes];
    NSUInteger low=0, high=[lineStarts length]/sizeof(NSUInteger);
    while (low+1<high) {
        NSUInteger middle=(low+high)/2;
        if (starts[middle]<=index) low=middle; else high=middle;
    }
    return low+1;
}

- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth([self bounds]);
    LMFill([self bounds],0xfbfcfe,0);
    LMFill(NSMakeRect(w-1,0,1,NSHeight([self bounds])),0xe9edf3,0);
    NSLayoutManager *layout=[text layoutManager];
    NSUInteger length=[[text string] length];
    NSRect visible=[text visibleRect];
    CGFloat inset=[text textContainerOrigin].y;
    const NSUInteger *starts=[[self starts] bytes];
    NSUInteger count=[lineStarts length]/sizeof(NSUInteger);
    NSUInteger first=0;
    if (length) {
        NSRange glyphs=[layout glyphRangeForBoundingRect:visible inTextContainer:[text textContainer]];
        first=[self lineForIndex:[layout characterRangeForGlyphRange:glyphs actualGlyphRange:NULL].location]-1;
    }
    NSInteger current=[self lineForIndex:[text selectedRange].location];
    NSMutableDictionary *marks=[NSMutableDictionary dictionary];
    for (LPCIssue *issue in [workspaceOf(self) issues])
        if (issue->level<2 && [issue->path isEqual:path]) {
            NSNumber *key=[NSNumber numberWithInteger:issue->line], *old=[marks objectForKey:key];
            if (!old || [old intValue]>issue->level) [marks setObject:[NSNumber numberWithInt:issue->level] forKey:key];
        }
    NSFont *font=[NSFont fontWithName:@"DejaVuSansMono" size:11] ?: [NSFont userFixedPitchFontOfSize:11];
    for (NSUInteger i=first; i<count; i++) {
        NSRect line;
        if (starts[i]<length)
            line=[layout lineFragmentRectForGlyphAtIndex:[layout glyphRangeForCharacterRange:NSMakeRange(starts[i],1)
                actualCharacterRange:NULL].location effectiveRange:NULL];
        else { line=[layout extraLineFragmentRect]; line.size.height=LineHeight; }
        CGFloat y=NSMinY(line)+inset-NSMinY(visible);
        if (y>NSHeight([self bounds])) break;
        NSNumber *mark=[marks objectForKey:[NSNumber numberWithUnsignedInteger:i+1]];
        if (mark) LPCDrawIcon([mark intValue]?IconWarning:IconError,5,y+(NSHeight(line)-12)/2+1,12,[mark intValue]?Amber:Red);
        NSString *number=[NSString stringWithFormat:@"%lu",(unsigned long)i+1];
        NSDictionary *style=[NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,
            LMColor((NSInteger)i+1==current?0x3a475b:0xa5afbe),NSForegroundColorAttributeName,nil];
        NSSize size=[number sizeWithAttributes:style];
        [number drawAtPoint:NSMakePoint(w-10-size.width,y+NSHeight(line)-size.height-1) withAttributes:style];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    p.y+=NSMinY([text visibleRect]);
    p.x=0;
    NSUInteger index=[text characterIndexForPoint:[[self window] convertBaseToScreen:
        [text convertPoint:p toView:nil]]];
    NSString *string=[text string];
    if (index>[string length]) index=[string length];
    [text setSelectedRange:[string lineRangeForRange:NSMakeRange(index,0)]];
    [[self window] makeFirstResponder:text];
}
@end

// Editor object ------------------------------------------------------------

static IMP createInternal, createView, openFile;

static NSParagraphStyle *lineSpacing(void) {
    static NSMutableParagraphStyle *style;
    if (!style) {
        style=[[NSParagraphStyle defaultParagraphStyle] mutableCopy];
        [style setMinimumLineHeight:LineHeight];
        [style setMaximumLineHeight:LineHeight];
    }
    return style;
}

static id openEditorFile(id self, SEL cmd, NSString *path, id manager, BOOL editable) {
    LPCSet(self,"highlightColor",[LMColor(0xffe39a) retain]);
    id result=((id(*)(id,SEL,id,id,BOOL))openFile)(self,cmd,path,manager,editable);
    // Upstream keeps this color without retaining it, and paints it behind
    // every character. A clear color lets the line highlight show through.
    LPCSet(self,"textBackgroundColor",[[NSColor clearColor] retain]);
    NSTextStorage *storage=LPCGet(self,"_storage");
    [storage removeAttribute:NSBackgroundColorAttributeName range:NSMakeRange(0,[storage length])];
    [storage addAttribute:NSParagraphStyleAttributeName value:lineSpacing() range:NSMakeRange(0,[storage length])];
    return result;
}

void LPCStyleEditor(NSTextView *view) {
    NSColor *back=[view isEditable] ? LMColorSurfaceBg() : LMColorWindowBg();
    [view setBackgroundColor:back];
    [[view enclosingScrollView] setBackgroundColor:back];
    [view setInsertionPointColor:LMColorAccentText()];
    [view setSelectedTextAttributes:[NSDictionary dictionaryWithObject:LMColor(0xcfe2fa) forKey:NSBackgroundColorAttributeName]];
    NSMutableDictionary *typing=[NSMutableDictionary dictionaryWithDictionary:[view typingAttributes]];
    [typing setObject:LPCTextColor(Ink) forKey:NSForegroundColorAttributeName];
    [view setTypingAttributes:typing];
}

static id createEditorView(id self, SEL cmd, NSRect frame) {
    NSTextView *view=((id(*)(id,SEL,NSRect))createView)(self,cmd,frame);
    [view setDrawsBackground:YES];
    [view setTextContainerInset:NSMakeSize(8,8)];
    [view setDefaultParagraphStyle:lineSpacing()];
    NSMutableDictionary *typing=[NSMutableDictionary dictionaryWithDictionary:[view typingAttributes]];
    [typing setObject:lineSpacing() forKey:NSParagraphStyleAttributeName];
    [typing removeObjectForKey:NSBackgroundColorAttributeName];
    [view setTypingAttributes:typing];
    LPCStyleEditor(view);
    return view;
}

static void createInternalView(id self, SEL cmd) {
    ((void(*)(id,SEL))createInternal)(self,cmd);
    NSView *container=LPCGet(self,"_containerView");
    NSTextView *view=LPCGet(self,"_intEditorView");
    NSScrollView *scroll=[view enclosingScrollView];
    [LPCGet(self,"_intStatusField") setHidden:YES];
    NSSize size=[container bounds].size;
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:YES];
    [scroll setBackgroundColor:[view backgroundColor]];
    [scroll setFrame:NSMakeRect(GutterWidth,0,size.width-GutterWidth,size.height)];
    LPCGutter *gutter=[[[LPCGutter alloc] initWithFrame:NSMakeRect(0,0,GutterWidth,size.height)
        textView:view path:[self path]] autorelease];
    [gutter setAutoresizingMask:NSViewHeightSizable];
    [container addSubview:gutter];
}

// Text view ----------------------------------------------------------------

static IMP drawBackground;

static void drawEditorBackground(NSTextView *self, SEL cmd, NSRect rect) {
    ((void(*)(id,SEL,NSRect))drawBackground)(self,cmd,rect);
    LPCGutter *gutter=LPCGutterFor(self);
    NSString *string=[self string];
    if (!gutter || ![string length]) return;
    NSLayoutManager *layout=[self layoutManager];
    CGFloat inset=[self textContainerOrigin].y, w=NSWidth([self bounds]);
    NSRange selection=[self selectedRange];
    NSMutableArray *bands=[NSMutableArray array];
    if (!selection.length) [bands addObject:[NSArray arrayWithObjects:
        [NSNumber numberWithUnsignedInteger:selection.location],[NSNumber numberWithInt:0xf1f6fd],nil]];
    NSString *path=[[(id)self editor] path];
    for (LPCIssue *issue in [workspaceOf(self) issues]) {
        if (issue->level>1 || ![issue->path isEqual:path]) continue;
        NSUInteger at=0;
        for (NSInteger n=1; n<issue->line && at<[string length]; n++) at=NSMaxRange([string lineRangeForRange:NSMakeRange(at,0)]);
        [bands addObject:[NSArray arrayWithObjects:[NSNumber numberWithUnsignedInteger:at],
            [NSNumber numberWithInt:issue->level?0xfef7e8:0xfdeeee],nil]];
    }
    for (NSArray *band in bands) {
        NSUInteger index=[[band objectAtIndex:0] unsignedIntegerValue];
        NSRect line;
        if (index<[string length]) {
            NSRange contents=[string lineRangeForRange:NSMakeRange(index,0)];
            NSRange glyphs=[layout glyphRangeForCharacterRange:contents actualCharacterRange:NULL];
            line=[layout lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL];
            NSRect last=[layout lineFragmentRectForGlyphAtIndex:NSMaxRange(glyphs)-1 effectiveRange:NULL];
            line.size.height=NSMaxY(last)-NSMinY(line);
        } else { line=[layout extraLineFragmentRect]; line.size.height=LineHeight; }
        line=NSMakeRect(0,NSMinY(line)+inset,w,NSHeight(line));
        if (NSIntersectsRect(line,rect)) LMFill(line,[[band objectAtIndex:1] intValue],0);
    }
}

static NSString *spaces(NSUInteger count) {
    return [@"" stringByPaddingToLength:count withString:@" " startingAtIndex:0];
}

// Shifts every line of the selection by one level.
static void shiftLines(NSTextView *view, BOOL outward) {
    NSString *string=[view string];
    NSUInteger width=LPCIndentWidth(string);
    NSRange range=[view selectedRange];
    if (range.length && [string characterAtIndex:NSMaxRange(range)-1]=='\n') range.length--;
    NSRange lines=[string lineRangeForRange:range];
    NSMutableString *result=[NSMutableString string];
    for (NSUInteger at=lines.location; at<NSMaxRange(lines);) {
        NSRange one=[string lineRangeForRange:NSMakeRange(at,0)];
        NSString *text=[string substringWithRange:one];
        if (!outward) {
            if ([[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length])
                [result appendString:spaces(width)];
        } else {
            NSUInteger drop=0;
            while (drop<width && drop<[text length] && [text characterAtIndex:drop]==' ') drop++;
            if (!drop && [text hasPrefix:@"\t"]) drop=1;
            text=[text substringFromIndex:drop];
        }
        [result appendString:text];
        at=NSMaxRange(one);
    }
    if ([result isEqual:[string substringWithRange:lines]]) return;
    LPCMarkEdited(view,lines,result);
    [view setSelectedRange:NSMakeRange(lines.location,[result length])];
}

static void insertTab(NSTextView *self, SEL cmd, id sender) {
    if (![self isEditable]) return;
    NSRange range=[self selectedRange];
    NSString *string=[self string];
    if (range.length && [[string substringWithRange:range] rangeOfString:@"\n"].length) { shiftLines(self,NO); return; }
    NSUInteger width=LPCIndentWidth(string);
    NSUInteger column=range.location-[string lineRangeForRange:NSMakeRange(range.location,0)].location;
    [self insertText:spaces(width-column%width)];
}
static void insertBacktab(NSTextView *self, SEL cmd, id sender) {
    if ([self isEditable]) shiftLines(self,YES);
}

static void insertNewline(NSTextView *self, SEL cmd, id sender) {
    NSString *string=[self string];
    NSUInteger at=[self selectedRange].location, width=LPCIndentWidth(string);
    NSUInteger start=[string lineRangeForRange:NSMakeRange(at,0)].location, text=start;
    while (text<at && ([string characterAtIndex:text]==' ' || [string characterAtIndex:text]=='\t')) text++;
    NSString *indent=[string substringWithRange:NSMakeRange(start,text-start)];
    unichar before=0;
    for (NSUInteger i=at; i>start && !before; i--)
        if (![[NSCharacterSet whitespaceCharacterSet] characterIsMember:[string characterAtIndex:i-1]])
            before=[string characterAtIndex:i-1];
    if (before=='{') indent=[indent stringByAppendingString:spaces(width)];
    [self insertText:[@"\n" stringByAppendingString:indent]];
}

static IMP insertPlain;
static void insertText(NSTextView *self, SEL cmd, id value) {
    // A closing brace on a blank line steps back to its block.
    if ([value isKindOfClass:[NSString class]] && [value isEqual:@"}"] && ![self selectedRange].length) {
        NSString *string=[self string];
        NSUInteger at=[self selectedRange].location, width=LPCIndentWidth(string);
        NSUInteger start=[string lineRangeForRange:NSMakeRange(at,0)].location;
        NSString *lead=[string substringWithRange:NSMakeRange(start,at-start)];
        if ([lead length]>=width && ![[lead stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] length])
            [self setSelectedRange:NSMakeRange(at-width,width)];
    }
    ((void(*)(id,SEL,id))insertPlain)(self,cmd,value);
}

static void escape(NSTextView *self, SEL cmd, id sender) {
    // Escape normally completes a word through a popup window, which Wayland
    // does not show, so the text would change unseen.
    [workspaceOf(self) hideFind:self];
}
static void toggleComment(NSTextView *self, SEL cmd, id sender) {
    if (![self isEditable]) return;
    NSString *string=[self string];
    NSRange range=[self selectedRange];
    if (range.length && [string characterAtIndex:NSMaxRange(range)-1]=='\n') range.length--;
    NSRange lines=[string lineRangeForRange:range];
    NSMutableArray *parts=[NSMutableArray arrayWithArray:[[string substringWithRange:lines] componentsSeparatedByString:@"\n"]];
    NSCharacterSet *blank=[NSCharacterSet whitespaceCharacterSet];
    BOOL commented=YES, any=NO;
    NSUInteger margin=NSNotFound;
    for (NSString *line in parts) {
        NSString *body=[line stringByTrimmingCharactersInSet:blank];
        if (![body length]) continue;
        any=YES;
        if (![body hasPrefix:@"//"]) commented=NO;
        NSUInteger lead=0;
        while ([blank characterIsMember:[line characterAtIndex:lead]]) lead++;
        margin=MIN(margin,lead);
    }
    if (!any) return;
    for (NSUInteger i=0; i<[parts count]; i++) {
        NSString *line=[parts objectAtIndex:i];
        if (![[line stringByTrimmingCharactersInSet:blank] length]) continue;
        if (commented) {
            NSRange mark=[line rangeOfString:@"//"];
            if (NSMaxRange(mark)<[line length] && [line characterAtIndex:NSMaxRange(mark)]==' ') mark.length++;
            line=[line stringByReplacingCharactersInRange:mark withString:@""];
        } else line=[NSString stringWithFormat:@"%@// %@",[line substringToIndex:margin],[line substringFromIndex:margin]];
        [parts replaceObjectAtIndex:i withObject:line];
    }
    NSString *result=[parts componentsJoinedByString:@"\n"];
    BOOL caret=!range.length;
    LPCMarkEdited(self,lines,result);
    [self setSelectedRange:caret ? NSMakeRange(MIN(range.location+(commented?-3:3),[[self string] length]),0)
        : NSMakeRange(lines.location,[result length])];
}

static BOOL becomeFirst(id self, SEL cmd) {
    // Upstream skips NSTextView here, which leaves the caret hidden.
    IMP base=class_getMethodImplementation([NSTextView class],cmd);
    ((BOOL(*)(id,SEL))base)(self,cmd);
    return [(id)[self editor] becomeFirstResponder:self];
}
static BOOL resignFirst(id self, SEL cmd) {
    IMP base=class_getMethodImplementation([NSTextView class],cmd);
    if (!((BOOL(*)(id,SEL))base)(self,cmd)) return NO;
    return [(id)[self editor] resignFirstResponder:self];
}

// Syntax colors ------------------------------------------------------------

static IMP contextColor, keywordColor, storageEdited;

static void highlightEdit(id self, SEL cmd, NSNotification *note) {
    // Upstream remembers only the last edit, so fast typing left stale colors.
    // Join the edits that wait for the timer and start at a line boundary.
    Ivar slot=class_getInstanceVariable(object_getClass(self),"delayedProcessedRange");
    NSTextStorage *storage=[note object];
    NSRange *pending=slot ? (NSRange *)((char *)self+ivar_getOffset(slot)) : NULL, before=pending ? *pending : NSMakeRange(0,0);
    ((void(*)(id,SEL,id))storageEdited)(self,cmd,note);
    if (!pending || !([storage editedMask]&NSTextStorageEditedCharacters)) return;
    NSUInteger length=[storage length], start=pending->location, end=NSMaxRange(*pending);
    if (before.length) {
        start=MIN(start,before.location);
        end=MAX(end,(NSUInteger)MAX((NSInteger)0,(NSInteger)NSMaxRange(before)+[storage changeInLength]));
    }
    start=MIN(start,length);
    end=MAX(start,MIN(end,length));
    NSRange lines=length ? [[storage string] lineRangeForRange:NSMakeRange(start,end-start)] : NSMakeRange(0,0);
    *pending=lines;
    Ivar reached=class_getInstanceVariable(object_getClass(self),"lastProcessedContextIndex");
    if (lines.length<2000 || !reached) return;
    // A large paste or replacement starts over from its first line. Upstream
    // would color comments and strings again but skip the keywords.
    NSUInteger *index=(NSUInteger *)((char *)self+ivar_getOffset(reached));
    *index=MIN(*index,lines.location);
    *pending=NSMakeRange(0,0);
    [storage addAttribute:@"KNF" value:[NSNull null] range:NSMakeRange(lines.location,length-lines.location)];
}

static NSColor *recolor(NSColor *color) {
    static const struct { float r,g,b; int to; } table[]={
        {.6,.45,.75,0x9b2d8e}, {.18,.55,.34,0x1f7a8c}, {1,0,1,0xa8477f}, {.65,.16,.16,0x9b2d8e},
        {.16,.16,.65,0x9b2d8e}, {.8,0,0,0xb5472f}, {0,1,0,0x8a6a1f}, {.2,.2,.8,0x1c5bb5},
        {.63,.13,.94,0x8a5a24}, {0,0,1,0x7b8798}, {.4,.4,.4,0x7b8798}, {0,.7,0,0xb5472f}, {0,0,0,Ink},
    };
    NSColor *rgb=[color colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
    if (!rgb) return LPCTextColor(Ink);
    for (unsigned i=0; i<sizeof(table)/sizeof(*table); i++)
        if (fabs([rgb redComponent]-table[i].r)<.03 && fabs([rgb greenComponent]-table[i].g)<.03 &&
            fabs([rgb blueComponent]-table[i].b)<.03) return LPCTextColor(table[i].to);
    return color;
}
static id colorForContext(id self, SEL cmd, NSUInteger context) {
    return recolor(((id(*)(id,SEL,NSUInteger))contextColor)(self,cmd,context));
}
static id colorForKeyword(id self, SEL cmd, NSUInteger keyword, NSUInteger context) {
    NSColor *color=((id(*)(id,SEL,NSUInteger,NSUInteger))keywordColor)(self,cmd,keyword,context);
    return color ? recolor(color) : nil;
}
static id noColor1(id self, SEL cmd, NSUInteger a) { return nil; }
static id noColor2(id self, SEL cmd, NSUInteger a, NSUInteger b) { return nil; }
static BOOL plain1(id self, SEL cmd, NSUInteger a) { return NO; }
static BOOL plain2(id self, SEL cmd, NSUInteger a, NSUInteger b) { return NO; }

void LPCInstallEditorHooks(void) {
    static BOOL done;
    Class editor=NSClassFromString(@"PCEditor"), view=NSClassFromString(@"PCEditorView");
    Class syntax=NSClassFromString(@"SyntaxDefinition");
    if (done || !editor || !view || !syntax) return;
    done=YES;
    openFile=LPCHook(editor,@selector(openFileAtPath:editorManager:editable:),(IMP)openEditorFile);
    createView=LPCHook(editor,NSSelectorFromString(@"_createEditorViewWithFrame:"),(IMP)createEditorView);
    createInternal=LPCHook(editor,@selector(_createInternalView),(IMP)createInternalView);
    drawBackground=LPCHook(view,@selector(drawViewBackgroundInRect:),(IMP)drawEditorBackground);
    insertPlain=LPCHook(view,@selector(insertText:),(IMP)insertText);
    LPCHook(view,@selector(insertTab:),(IMP)insertTab);
    LPCHook(view,@selector(insertBacktab:),(IMP)insertBacktab);
    LPCHook(view,@selector(insertNewline:),(IMP)insertNewline);
    LPCHook(view,@selector(becomeFirstResponder),(IMP)becomeFirst);
    LPCHook(view,@selector(resignFirstResponder),(IMP)resignFirst);
    LPCHook(view,@selector(complete:),(IMP)escape);
    class_addMethod(view,@selector(toggleComment:),(IMP)toggleComment,"v@:@");
    storageEdited=LPCHook(NSClassFromString(@"SyntaxHighlighter"),@selector(textStorageWillProcessEditing:),(IMP)highlightEdit);
    contextColor=LPCHook(syntax,@selector(foregroundColorForContext:),(IMP)colorForContext);
    keywordColor=LPCHook(syntax,@selector(foregroundColorForKeyword:inContext:),(IMP)colorForKeyword);
    LPCHook(syntax,@selector(backgroundColorForContext:),(IMP)noColor1);
    LPCHook(syntax,@selector(backgroundColorForKeyword:inContext:),(IMP)noColor2);
    LPCHook(syntax,@selector(isBoldFontForContext:),(IMP)plain1);
    LPCHook(syntax,@selector(isBoldFontForKeyword:inContext:),(IMP)plain2);
}

// Tabs ---------------------------------------------------------------------

@implementation LPCTabs
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)value {
    if ((self=[super initWithFrame:frame])) {
        workspace=value;
        pressed=hover=-1;
        mark=[[[LMBarMark alloc] initWithFrame:[self bounds]] autorelease];
        [mark setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
        [self addSubview:mark];
    }
    return self;
}
- (void)dealloc {
    if (tracking) [self removeTrackingRect:tracking];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (void)refreshTracking {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        tracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    if (tracking) [self refreshTracking];
    [self syncMarkAnimated:[mark isAnimating]];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (tracking) [self refreshTracking];
    [self syncMarkAnimated:[mark isAnimating]];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshTracking];
    hover=-1;
}
- (NSRect)rectForTab:(NSUInteger)index {
    NSArray *files=[workspace files];
    NSUInteger count=[files count], active=[files indexOfObject:[workspace activePath] ?: @""];
    CGFloat widths[MAX(1,count)], total=0, space=NSWidth([self bounds]);
    for (NSUInteger i=0; i<count; i++) {
        widths[i]=MIN(220,ceil([[[files objectAtIndex:i] lastPathComponent] sizeWithAttributes:
            [NSDictionary dictionaryWithObject:LMFont(12.5,NO) forKey:NSFontAttributeName]].width)+66);
        total+=widths[i];
    }
    if (total>space) for (NSUInteger i=0; i<count; i++) widths[i]=MAX(84,floor(widths[i]*space/total));
    CGFloat x=0, offset=0, end=0;
    for (NSUInteger i=0; i<count; i++) { end+=widths[i]; if (i==active) offset=MAX(0,end-space); }
    for (NSUInteger i=0; i<index; i++) x+=widths[i];
    return NSMakeRect(x-offset,0,widths[index],NSHeight([self bounds]));
}
- (NSInteger)tabAt:(NSPoint)p {
    for (NSUInteger i=0; i<[[workspace files] count]; i++) if (NSPointInRect(p,[self rectForTab:i])) return i;
    return -1;
}
- (void)updateHover:(NSEvent *)event {
    NSInteger next=[self tabAt:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (next!=hover) { hover=next; [self setNeedsDisplay:YES]; }
}
- (void)mouseEntered:(NSEvent *)event { [self updateHover:event]; }
- (void)mouseMoved:(NSEvent *)event { [self updateHover:event]; }
- (void)mouseExited:(NSEvent *)event { if (hover>=0) { hover=-1; [self setNeedsDisplay:YES]; } }

- (void)syncMarkAnimated:(BOOL)animated {
    NSArray *files=[workspace files];
    NSUInteger active=[files indexOfObject:[workspace activePath] ?: @""];
    if (active==NSNotFound || ![files count]) {
        [mark setHidden:YES];
        return;
    }
    [mark setHidden:NO];
    NSRect r=[self rectForTab:active];
    [mark selectRect:NSMakeRect(NSMinX(r),0,MAX(0,NSWidth(r)-1),NSHeight([self bounds]))
               color:LMPaletteCurrent().accentText animated:animated];
}
- (void)applyColors {
    [self syncMarkAnimated:NO];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]);
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.surfaceAltBg) setFill];
    NSRectFill([self bounds]);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0,h-1,w,1));
    NSArray *files=[workspace files];
    PCProjectEditor *editors=[[workspace project] projectEditor];
    for (NSUInteger i=0; i<[files count]; i++) {
        NSString *path=[files objectAtIndex:i];
        NSRect r=[self rectForTab:i];
        if (NSMinX(r)>w || NSMaxX(r)<0) continue;
        BOOL active=[path isEqual:[workspace activePath]];
        if (active) {
            [LMRawColor(p.controlBg) setFill];
            NSRectFill(NSMakeRect(NSMinX(r),0,NSWidth(r)-1,h));
        } else if (hover==(NSInteger)i && [[self window] isKeyWindow]) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:LMOpacityHover] setFill];
            NSRectFillUsingOperation(NSMakeRect(NSMinX(r),0,NSWidth(r)-1,h-1),NSCompositeSourceOver);
        }
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(NSMaxX(r)-1,active?0:8,1,active?h:h-16));
        LPCDrawFileTile(path,NSMinX(r)+12,11,14);
        LMDrawLabel([path lastPathComponent],NSMakeRect(NSMinX(r)+33,8,MAX(0,NSWidth(r)-60),20),
            LMFont(12.5,active),LMRawColor(active ? p.ink : p.mutedStrong));
        BOOL dirtyFile=[[editors editorForFile:path] isEdited];
        if (dirtyFile && hover!=(NSInteger)i && pressed!=(NSInteger)i) {
            [LMRawColor(p.accentText) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMaxX(r)-21,14,8,8)] fill];
        } else {
            LPCDrawIconColor(IconClose,NSMaxX(r)-24,11,14,
                LMRawColor(active || hover==(NSInteger)i ? p.mutedStrong : p.outline));
        }
    }
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger index=[self tabAt:p];
    if (index<0) return;
    NSString *path=[[[[workspace files] objectAtIndex:index] retain] autorelease];
    if (p.x>NSMaxX([self rectForTab:index])-28) [workspace closePath:path];
    else [workspace activatePath:path];
}
- (void)otherMouseDown:(NSEvent *)event {
    NSInteger index=[self tabAt:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (index>=0) [workspace closePath:[[[[workspace files] objectAtIndex:index] retain] autorelease]];
}
@end

// Find bar -----------------------------------------------------------------

@implementation LPCFindBar
- (LMBarField *)fieldAt:(CGFloat)x width:(CGFloat)width placeholder:(NSString *)text {
    LMBarField *field=[[[LMBarField alloc] initWithFrame:NSMakeRect(x,5,width,LMSizeControl)] autorelease];
    [[field cell] setPlaceholderString:text];
    [field setToolTip:text];
    [field setFont:LMFont(12.5,NO)];
    [field setDelegate:(id)self];
    [self addSubview:field];
    return field;
}
- (LMBarButton *)buttonAt:(CGFloat)x width:(CGFloat)width name:(NSString *)name
                    label:(NSString *)label outlined:(BOOL)outlined action:(SEL)action {
    LMBarButton *button=[[[LMBarButton alloc] initWithFrame:NSMakeRect(x,5,width,LMSizeControl)] autorelease];
    [button setFont:LMFont(12.5,NO)];
    [button setOutlined:outlined];
    [button configure:name label:label selected:NO palette:LMPaletteCurrent()];
    [button setTarget:self];
    [button setAction:action];
    [self addSubview:button];
    return button;
}
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)value {
    if (!(self=[super initWithFrame:frame])) return nil;
    workspace=value;
    query=[self fieldAt:12 width:190 placeholder:@"Find"];
    prevButton=[self buttonAt:208 width:LMSizeControl name:@"Find Previous (Ctrl+Shift+G)"
        label:@"" outlined:YES action:@selector(findPrevious:)];
    [prevButton setIcon:LMIconUp];
    nextButton=[self buttonAt:244 width:LMSizeControl name:@"Find Next (Ctrl+G)"
        label:@"" outlined:YES action:@selector(findNext:)];
    [nextButton setIcon:LMIconDown];
    count=[[[NSTextField alloc] initWithFrame:NSMakeRect(282,12,82,18)] autorelease];
    [count setBezeled:NO]; [count setEditable:NO]; [count setSelectable:NO]; [count setDrawsBackground:NO];
    [count setFont:LMFont(11,NO)];
    [self addSubview:count];
    replacement=[self fieldAt:370 width:170 placeholder:@"Replace with"];
    replaceButton=[self buttonAt:546 width:76 name:@"Replace" label:@"Replace" outlined:YES action:@selector(replace:)];
    replaceAllButton=[self buttonAt:628 width:48 name:@"Replace All" label:@"All" outlined:YES action:@selector(replaceAll:)];
    closeButton=[self buttonAt:NSWidth(frame)-38 width:LMSizeControl name:@"Close Find (Esc)"
        label:@"" outlined:NO action:@selector(closeFind:)];
    [closeButton setIcon:LMIconClose];
    [closeButton setAutoresizingMask:NSViewMinXMargin];
    [self applyColors];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)closeFind:(id)sender { [workspace hideFind:sender]; }
- (void)applyColors {
    LMPalette p=LMPaletteCurrent();
    [query setBackgroundColor:LMColorSurfaceBg()];
    [query setTextColor:LMColorInk()];
    [replacement setBackgroundColor:LMColorSurfaceBg()];
    [replacement setTextColor:LMColorInk()];
    [count setTextColor:LMRawColor(p.muted)];
    [prevButton configure:@"Find Previous (Ctrl+Shift+G)" label:@"" selected:NO palette:p];
    [nextButton configure:@"Find Next (Ctrl+G)" label:@"" selected:NO palette:p];
    [replaceButton configure:@"Replace" label:@"Replace" selected:NO palette:p];
    [replaceAllButton configure:@"Replace All" label:@"All" selected:NO palette:p];
    [closeButton configure:@"Close Find (Esc)" label:@"" selected:NO palette:p];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth([self bounds]);
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill([self bounds]);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0,NSHeight([self bounds])-1,w,1));
}

- (void)focus {
    NSTextView *view=[workspace textView];
    NSRange range=[view selectedRange];
    if (range.length && range.length<80 && ![[[view string] substringWithRange:range] rangeOfString:@"\n"].length)
        [query setStringValue:[[view string] substringWithRange:range]];
    [[self window] makeFirstResponder:query];
    [query selectText:nil];
    [self updateCount];
}
// Finding ignores case. Replacing does not, so "label" leaves "setLabel:" alone.
- (NSArray *)rangesExactly:(BOOL)exact {
    NSString *text=[[workspace textView] string], *word=[query stringValue];
    NSMutableArray *found=[NSMutableArray array];
    if (![word length]) return found;
    for (NSUInteger at=0; at<[text length];) {
        NSRange hit=[text rangeOfString:word options:exact ? NSLiteralSearch : NSCaseInsensitiveSearch range:NSMakeRange(at,[text length]-at)];
        if (!hit.length) break;
        [found addObject:[NSValue valueWithRange:hit]];
        at=NSMaxRange(hit);
    }
    return found;
}
- (NSArray *)ranges { return [self rangesExactly:NO]; }
- (void)updateCount {
    NSArray *ranges=[self ranges];
    NSRange selected=[[workspace textView] selectedRange];
    NSUInteger at=[ranges indexOfObject:[NSValue valueWithRange:selected]];
    [count setStringValue:![[query stringValue] length] ? @"" : ![ranges count] ? @"No matches" :
        at!=NSNotFound ? [NSString stringWithFormat:@"%lu of %lu",(unsigned long)at+1,(unsigned long)[ranges count]] :
        [NSString stringWithFormat:@"%lu found",(unsigned long)[ranges count]]];
}
- (void)move:(BOOL)forward from:(NSUInteger)location {
    NSArray *ranges=[self ranges];
    NSValue *pick=nil;
    if (forward) {
        for (NSValue *value in ranges) if ([value rangeValue].location>=location) { pick=value; break; }
        if (!pick && [ranges count]) pick=[ranges objectAtIndex:0];
    } else {
        for (NSValue *value in ranges) if ([value rangeValue].location<location) pick=value;
        if (!pick) pick=[ranges lastObject];
    }
    if (pick) {
        NSTextView *view=[workspace textView];
        [view setSelectedRange:[pick rangeValue]];
        [view scrollRangeToVisible:[pick rangeValue]];
    }
    [self updateCount];
}
- (void)findNext:(id)sender {
    if (sender!=nextButton) [nextButton acknowledgePress];
    [self move:YES from:NSMaxRange([[workspace textView] selectedRange])];
}
- (void)findPrevious:(id)sender {
    if (sender!=prevButton) [prevButton acknowledgePress];
    [self move:NO from:[[workspace textView] selectedRange].location];
}
- (void)replace:(id)sender {
    if (sender!=replaceButton) [replaceButton acknowledgePress];
    NSTextView *view=[workspace textView];
    if (![view isEditable]) return;
    NSRange range=[view selectedRange];
    if ([[self rangesExactly:YES] containsObject:[NSValue valueWithRange:range]]) {
        LPCMarkEdited(view,range,[replacement stringValue]);
        [view setSelectedRange:NSMakeRange(range.location+[[replacement stringValue] length],0)];
    }
    [self move:YES from:[view selectedRange].location];
}
- (void)replaceAll:(id)sender {
    if (sender!=replaceAllButton) [replaceAllButton acknowledgePress];
    NSTextView *view=[workspace textView];
    NSArray *ranges=[self rangesExactly:YES];
    if (![view isEditable] || ![ranges count]) return;
    // Leaving a find field later would clear the undo history it shares.
    [[self window] makeFirstResponder:view];
    // One edit keeps the whole replacement in a single undo step.
    NSMutableString *text=[[[view string] mutableCopy] autorelease];
    for (NSValue *value in [ranges reverseObjectEnumerator])
        [text replaceCharactersInRange:[value rangeValue] withString:[replacement stringValue]];
    NSUInteger at=[[ranges objectAtIndex:0] rangeValue].location;
    LPCMarkEdited(view,NSMakeRange(0,[[view string] length]),text);
    [view setSelectedRange:NSMakeRange(at,0)];
    [count setStringValue:[NSString stringWithFormat:@"%lu replaced",(unsigned long)[ranges count]]];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object]==query) [self move:YES from:[[workspace textView] selectedRange].location];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)action {
    if (LPCIsCancel(action)) { [workspace hideFind:self]; return YES; }
    if (sel_isEqual(action,@selector(insertNewline:))) {
        if (control==replacement) [self replace:self]; else [self findNext:self];
        return YES;
    }
    return NO;
}
@end
