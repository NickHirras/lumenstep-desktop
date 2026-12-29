// SPDX-License-Identifier: GPL-2.0-or-later
// Presentation and editing fixes for the upstream source editor bundle.
#import "Core.h"

@interface NSObject (LPCEditor)
- (void)unhighlightCharacter:(NSTextView *)view;
- (id)editor;
- (void)_createInternalView;
- (BOOL)becomeFirstResponder:(id)view;
- (BOOL)resignFirstResponder:(id)view;
- (NSFont *)editorFont;
- (void)setNormalFont:(NSFont *)font;
@end

static const CGFloat GutterWidth=52, LineHeight=19;
static NSParagraphStyle *lineSpacing(CGFloat scale);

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
    zoom=1;
    NSTextStorage *storage=[view textStorage];
    NSFont *font=[storage length] ? [storage attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] : [view font];
    normalFont=[(font ?: [(id)view editorFont]) retain];
    NSClipView *clip=(NSClipView *)[view superview];
    [clip setPostsBoundsChangedNotifications:YES];
    NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(scrolled:) name:NSViewBoundsDidChangeNotification object:clip];
    [center addObserver:self selector:@selector(scrolled:) name:NSViewFrameDidChangeNotification object:view];
    [center addObserver:self selector:@selector(changed:) name:NSTextDidChangeNotification object:view];
    [center addObserver:self selector:@selector(moved:) name:NSTextViewDidChangeSelectionNotification object:view];
    [center addObserver:self selector:@selector(storageChanging:) name:NSTextStorageWillProcessEditingNotification object:storage];
    [view setPostsFrameChangedNotifications:YES];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [path release]; [lineStarts release]; [normalFont release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)scrolled:(NSNotification *)note { [self setNeedsDisplay:YES]; }
- (void)invalidate { [lineStarts release]; lineStarts=nil; [self setNeedsDisplay:YES]; }
- (CGFloat)zoom { return zoom; }
- (NSFont *)sourceFont {
    return [[NSFontManager sharedFontManager] convertFont:normalFont toSize:[normalFont pointSize]*zoom] ?: normalFont;
}
- (void)styleRange:(NSRange)range {
    NSTextStorage *storage=[text textStorage];
    [storage addAttribute:NSFontAttributeName value:[self sourceFont] range:range];
    [storage addAttribute:NSParagraphStyleAttributeName value:lineSpacing(zoom) range:range];
}
- (void)storageChanging:(NSNotification *)note {
    NSTextStorage *storage=[note object];
    if (zoom==1 || !([storage editedMask]&NSTextStorageEditedCharacters)) return;
    NSRange range=NSIntersectionRange([storage editedRange],NSMakeRange(0,[storage length]));
    if (range.length)
        [self styleRange:[[storage string] paragraphRangeForRange:range]];
}
- (void)setZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase {
    NSClipView *clip=[[text enclosingScrollView] contentView];
    if (phase==LMZoomBegin) {
        zoomStart=zoom;
        zoomOrigin=[text convertPoint:[clip bounds].origin fromView:clip];
        zoomAnchor=LMTextAnchorAtPoint(text,point);
        return;
    }
    if (phase==LMZoomEnd || ((phase==LMZoomChange || phase==LMZoomCancel) && !zoomStart)) {
        zoomStart=0;
        return;
    }
    LMTextAnchor anchor=phase==LMZoomStep ? LMTextAnchorAtPoint(text,point) : zoomAnchor;
    scale=LMZoomTextScale(phase==LMZoomCancel ? zoomStart : scale);
    if (scale!=zoom) {
        zoom=scale;
        NSTextStorage *storage=[text textStorage];
        // The syntax highlighter reuses this font when recoloring visible lines.
        [LPCGet(text,"highlighter") setNormalFont:[self sourceFont]];
        [storage beginEditing];
        [self styleRange:NSMakeRange(0,[storage length])];
        [storage endEditing];
        [text setDefaultParagraphStyle:lineSpacing(zoom)];
        NSMutableDictionary *typing=[NSMutableDictionary dictionaryWithDictionary:[text typingAttributes]];
        [typing setObject:[self sourceFont] forKey:NSFontAttributeName];
        [typing setObject:lineSpacing(zoom) forKey:NSParagraphStyleAttributeName];
        [text setTypingAttributes:typing];
        LMTextRestore(text,&anchor);
        [self setNeedsDisplay:YES];
        [workspaceOf(self) editorZoomChanged];
    }
    if (phase==LMZoomCancel) {
        [text scrollPoint:zoomOrigin];
        zoomStart=0;
    }
}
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
    NSFont *font=LMCodeFont(11, NO);
    for (NSUInteger i=first; i<count; i++) {
        NSRect line;
        if (starts[i]<length)
            line=[layout lineFragmentRectForGlyphAtIndex:[layout glyphRangeForCharacterRange:NSMakeRange(starts[i],1)
                actualCharacterRange:NULL].location effectiveRange:NULL];
        else { line=[layout extraLineFragmentRect]; line.size.height=LineHeight*zoom; }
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

static NSParagraphStyle *lineSpacing(CGFloat scale) {
    NSMutableParagraphStyle *style=[[[NSParagraphStyle defaultParagraphStyle] mutableCopy] autorelease];
    [style setMinimumLineHeight:LineHeight*scale];
    [style setMaximumLineHeight:LineHeight*scale];
    return style;
}

static id openEditorFile(id self, SEL cmd, NSString *path, id manager, BOOL editable) {
    LPCSet(self,"highlightColor",[LMColor(0xffe39a) retain]);
    NSString *older=LPCOlderText(path);
    id result=((id(*)(id,SEL,id,id,BOOL))openFile)(self,cmd,path,manager,editable && !older);
    // Upstream keeps this color without retaining it, and paints it behind
    // every character. A clear color lets the line highlight show through.
    LPCSet(self,"textBackgroundColor",[[NSColor clearColor] retain]);
    NSTextStorage *storage=LPCGet(self,"_storage");
    if (older) {
        [storage replaceCharactersInRange:NSMakeRange(0,[storage length]) withString:older];
        [storage setAttributes:[NSDictionary dictionaryWithObjectsAndKeys:[NSFont userFixedPitchFontOfSize:0],NSFontAttributeName,
            LPCGet(self,"textColor"),NSForegroundColorAttributeName,nil] range:NSMakeRange(0,[storage length])];
        [path performSelector:@selector(LPCExplainOlderText) withObject:nil afterDelay:0];
    }
    [storage removeAttribute:NSBackgroundColorAttributeName range:NSMakeRange(0,[storage length])];
    [storage addAttribute:NSParagraphStyleAttributeName value:lineSpacing(1) range:NSMakeRange(0,[storage length])];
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
    [view setDefaultParagraphStyle:lineSpacing(1)];
    NSMutableDictionary *typing=[NSMutableDictionary dictionaryWithDictionary:[view typingAttributes]];
    [typing setObject:lineSpacing(1) forKey:NSParagraphStyleAttributeName];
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

static CGFloat editorZoom(NSTextView *view, SEL cmd) { return [LPCGutterFor(view) zoom]; }
static void setEditorZoom(NSTextView *view, SEL cmd, CGFloat scale, NSPoint point, NSInteger phase) {
    [LPCGutterFor(view) setZoom:scale at:point phase:phase];
}

void LPCZoomEditor(NSTextView *view, NSInteger steps) {
    if (![view respondsToSelector:@selector(lumenZoomScale)] || ![view lumenZoomScale]) return;
    NSRect visible=[view visibleRect];
    NSPoint point=NSMakePoint(NSMidX(visible),NSMidY(visible));
    NSRange selection=[view selectedRange];
    if (!selection.length) {
        NSRect caret=[[view layoutManager] insertionPointRectForCharacterIndex:selection.location
            inTextContainer:[view textContainer]];
        NSPoint inset=[view textContainerOrigin];
        NSPoint center=NSMakePoint(NSMidX(caret)+inset.x,NSMidY(caret)+inset.y);
        if (NSPointInRect(center,visible)) point=center;
    }
    [view lumenSetZoom:steps ? LMZoomBySteps([view lumenZoomScale],steps) : 1 at:point phase:LMZoomStep];
}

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
        } else { line=[layout extraLineFragmentRect]; line.size.height=LineHeight*[gutter zoom]; }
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
    LPCInstallSafeEditor();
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
    class_addMethod(view,@selector(lumenZoomScale),(IMP)editorZoom,
        [[NSString stringWithFormat:@"%s@:",@encode(CGFloat)] UTF8String]);
    class_addMethod(view,@selector(lumenSetZoom:at:phase:),(IMP)setEditorZoom,
        [[NSString stringWithFormat:@"v@:%s%s%s",@encode(CGFloat),@encode(NSPoint),@encode(NSInteger)] UTF8String]);
    storageEdited=LPCHook(NSClassFromString(@"SyntaxHighlighter"),@selector(textStorageWillProcessEditing:),(IMP)highlightEdit);
    contextColor=LPCHook(syntax,@selector(foregroundColorForContext:),(IMP)colorForContext);
    keywordColor=LPCHook(syntax,@selector(foregroundColorForKeyword:inContext:),(IMP)colorForKeyword);
    LPCHook(syntax,@selector(backgroundColorForContext:),(IMP)noColor1);
    LPCHook(syntax,@selector(backgroundColorForKeyword:inContext:),(IMP)noColor2);
    LPCHook(syntax,@selector(isBoldFontForContext:),(IMP)plain1);
    LPCHook(syntax,@selector(isBoldFontForKeyword:inContext:),(IMP)plain2);
}

// Tabs ---------------------------------------------------------------------

@interface NSObject (LPCFileActions)
- (void)fileNew:(id)sender;
- (void)fileOpen:(id)sender;
@end

@interface LPCTabButton : LMTabItemButton {
@public
    NSString *filePath;
    LPCTabs *stripOwner;
}
@end

@implementation LPCTabButton
- (void)dealloc {
    [filePath release];
    [super dealloc];
}
- (NSRect)lumenContextMenuAnchor { return [self bounds]; }
- (CGFloat)leadingSlotWidthForScale:(CGFloat)scale {
    CGFloat s = scale > 0 ? scale : 1.0;
    return dirty ? round(36.0 * s) : round(30.0 * s);
}
- (void)drawLeadingInRect:(NSRect)slot
                  palette:(LMPalette)colors
                    scale:(CGFloat)scale
                    press:(CGFloat)press
                      rtl:(BOOL)rtl {
    (void)press;
    CGFloat s = scale > 0 ? scale : 1.0;
    CGFloat tileSide = round(14.0 * s);
    CGFloat pad = round(9.0 * s);
    CGFloat tx = rtl ? (NSMaxX(slot) - pad - tileSide) : (NSMinX(slot) + pad);
    CGFloat ty = round(NSMidY(slot) - tileSide * 0.5);
    if (filePath) LPCDrawFileTile(filePath, tx, ty, tileSide);
    if (dirty) {
        CGFloat dot = round(6.0 * s);
        CGFloat dx = rtl ? (tx - dot - round(3.0 * s)) : (tx + tileSide + round(3.0 * s));
        [LMRawColor(colors.accentText) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(dx, round(NSMidY(slot) - dot * 0.5), dot, dot)] fill];
    }
}
- (NSString *)counterpartPath {
    if (![filePath length]) return nil;
    NSString *ext = [filePath pathExtension];
    NSArray *others = [ext isEqual:@"h"]
        ? [NSArray arrayWithObjects:@"m", @"mm", @"c", nil]
        : [NSArray arrayWithObjects:@"h", nil];
    for (NSString *other in others) {
        NSString *cand = [[filePath stringByDeletingPathExtension] stringByAppendingPathExtension:other];
        if (![other isEqual:ext] && [[NSFileManager defaultManager] fileExistsAtPath:cand]) return cand;
    }
    return nil;
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    (void)event;
    LPCWorkspace *ws = [LPCWorkspace current];
    if (!ws || !filePath || LPCReviewing([self window])) return nil;
    NSArray *files = [ws files];
    NSUInteger idx = [files indexOfObject:filePath];
    if (idx == NSNotFound) return nil;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Tab"] autorelease];
    NSMenuItem *newItem = [menu addItemWithTitle:@"New File…" action:@selector(contextNewFile:) keyEquivalent:@""];
    [newItem setTarget:self];
    NSString *counter = [self counterpartPath];
    if (counter) {
        NSMenuItem *pairItem = [menu addItemWithTitle:@"Switch Header and Source"
                                               action:@selector(contextOpenCounterpart:)
                                        keyEquivalent:@""];
        [pairItem setTarget:self];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *leftItem = [menu addItemWithTitle:@"Move Tab Left" action:@selector(contextMoveLeft:) keyEquivalent:@""];
    [leftItem setTarget:self];
    [leftItem setEnabled:(idx > 0)];
    NSMenuItem *rightItem = [menu addItemWithTitle:@"Move Tab Right" action:@selector(contextMoveRight:) keyEquivalent:@""];
    [rightItem setTarget:self];
    [rightItem setEnabled:(idx + 1 < [files count])];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *closeItem = [menu addItemWithTitle:@"Close Tab" action:@selector(contextClose:) keyEquivalent:@""];
    [closeItem setTarget:self];
    return menu;
}
- (void)contextNewFile:(id)sender {
    (void)sender;
    [NSApp sendAction:@selector(fileNew:) to:LPCMenuController() from:self];
}
- (void)contextOpenCounterpart:(id)sender {
    (void)sender;
    NSString *counter = [self counterpartPath];
    if (counter) [[LPCWorkspace current] openPath:counter line:0 column:0];
}
- (void)contextMoveLeft:(id)sender {
    (void)sender;
    LPCWorkspace *ws = [LPCWorkspace current];
    NSUInteger idx = [[ws files] indexOfObject:filePath];
    if (idx != NSNotFound && idx > 0) [ws moveFile:filePath toIndex:idx - 1];
}
- (void)contextMoveRight:(id)sender {
    (void)sender;
    LPCWorkspace *ws = [LPCWorkspace current];
    NSArray *files = [ws files];
    NSUInteger idx = [files indexOfObject:filePath];
    if (idx != NSNotFound && idx + 1 < [files count]) [ws moveFile:filePath toIndex:idx + 1];
}
- (void)contextClose:(id)sender {
    (void)sender;
    if (filePath) [[LPCWorkspace current] closePath:[[filePath copy] autorelease]];
}
@end

@implementation LPCTabs
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)value {
    if ((self = [super initWithFrame:frame])) {
        workspace = value;
        hoveredIndex = -1;
        dropIndex = -1;
        tabButtons = [NSMutableArray new];
        closeButtons = [NSMutableArray new];
        tabScroll = [[[LMTabScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        docView = (LMTabDocumentView *)[tabScroll documentView];
        [self addSubview:tabScroll];
        mark = [[[LMPillMark alloc] initWithFrame:NSZeroRect] autorelease];
        [docView addSubview:mark positioned:NSWindowBelow relativeTo:nil];
        plusButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [plusButton setIcon:LMIconPlus];
        [plusButton setTonal:YES];
        [plusButton setTarget:self];
        [plusButton setAction:@selector(newFilePressed:)];
        [self addSubview:plusButton];
        allTabsButton = [[[LMTabOverflowButton alloc] initWithFrame:NSZeroRect] autorelease];
        [allTabsButton setTarget:self];
        [allTabsButton setAction:@selector(openAllTabsMenu:)];
        [self addSubview:allTabsButton];
    }
    return self;
}
- (void)dealloc {
    [tabButtons release];
    [closeButtons release];
    [lastActivePath release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
- (BOOL)cancelTabDrag {
    BOOL canceled = NO;
    for (LPCTabButton *tb in tabButtons) {
        if ([tb cancelActiveDrag]) canceled = YES;
    }
    return canceled;
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self syncMarkAnimated:[mark isAnimating]];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    [self syncMarkAnimated:[mark isAnimating]];
}
- (NSString *)displayTitleForPath:(NSString *)path inFiles:(NSArray *)files {
    NSString *name = [path lastPathComponent] ?: @"Untitled";
    for (NSString *other in files) {
        if ([other isEqual:path] || ![[other lastPathComponent] isEqual:name]) continue;
        NSString *parent = [[path stringByDeletingLastPathComponent] lastPathComponent];
        if ([parent length]) return [NSString stringWithFormat:@"%@ · %@", name, parent];
    }
    return name;
}
- (void)tabButtonPressed:(LPCTabButton *)sender {
    if (LPCReviewing([self window]) || !sender->filePath) return;
    [workspace activatePath:[[sender->filePath copy] autorelease]];
}
- (void)tabClosePressed:(LMBarButton *)sender {
    if (LPCReviewing([self window])) return;
    NSArray *files = [workspace files];
    NSInteger idx = [sender tag];
    if (idx >= 0 && (NSUInteger)idx < [files count]) {
        [workspace closePath:[[[files objectAtIndex:(NSUInteger)idx] copy] autorelease]];
    }
}
- (void)newFilePressed:(id)sender {
    (void)sender;
    if (LPCReviewing([self window])) return;
    [NSApp sendAction:@selector(fileNew:) to:LPCMenuController() from:self];
}
- (void)openFilePressed:(id)sender {
    (void)sender;
    if (LPCReviewing([self window])) return;
    [NSApp sendAction:@selector(fileOpen:) to:LPCMenuController() from:self];
}
- (void)selectTabFromMenu:(NSMenuItem *)sender {
    NSString *path = [sender representedObject];
    if (path && [[workspace files] containsObject:path]) {
        [workspace activatePath:path];
    }
}
- (void)openAllTabsMenu:(id)sender {
    (void)sender;
    if (LPCReviewing([self window])) return;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Tabs"] autorelease];
    NSMenuItem *newItem = [menu addItemWithTitle:@"New File…" action:@selector(newFilePressed:) keyEquivalent:@""];
    [newItem setTarget:self];
    NSMenuItem *openItem = [menu addItemWithTitle:@"Open File…" action:@selector(openFilePressed:) keyEquivalent:@""];
    [openItem setTarget:self];
    NSArray *files = [workspace files];
    if ([files count] > 0) {
        [menu addItem:[NSMenuItem separatorItem]];
        PCProjectEditor *editors = [[workspace project] projectEditor];
        NSString *activePath = [workspace activePath];
        for (NSString *path in files) {
            NSString *label = [self displayTitleForPath:path inFiles:files];
            if ([[editors editorForFile:path] isEdited]) {
                label = [@"• " stringByAppendingString:label];
            }
            NSMenuItem *entry = [menu addItemWithTitle:label action:@selector(selectTabFromMenu:) keyEquivalent:@""];
            [entry setTarget:self];
            [entry setRepresentedObject:path];
            [entry setState:[path isEqual:activePath] ? NSOnState : NSOffState];
        }
    }
    [allTabsButton showMenu:menu];
}
- (LMTabScrollView *)tabStripScrollViewForButton:(LMTabItemButton *)button {
    (void)button;
    return tabScroll;
}
- (CGFloat)tabStripStrideForButton:(LMTabItemButton *)button {
    (void)button;
    return stride;
}
- (NSUInteger)tabStripCountForButton:(LMTabItemButton *)button {
    (void)button;
    return [[workspace files] count];
}
- (BOOL)tabStripCanInteractWithButton:(LMTabItemButton *)button {
    (void)button;
    return !LPCReviewing([self window]);
}
- (BOOL)tabStripCanReorderButton:(LMTabItemButton *)button {
    (void)button;
    return [[workspace files] count] > 1;
}
- (BOOL)tabStripCanDetachButton:(LMTabItemButton *)button {
    (void)button;
    return NO;
}
- (void)tabStripPreviewDropIndex:(NSInteger)slot forButton:(LMTabItemButton *)button {
    (void)button;
    NSInteger count = (NSInteger)[[workspace files] count];
    NSInteger next = (slot >= 0 && slot < count) ? slot : -1;
    if (dropIndex == next) return;
    dropIndex = next;
    [self syncMarkAnimated:YES];
}
- (void)tabStripMoveButton:(LMTabItemButton *)button toIndex:(NSUInteger)index {
    LPCTabButton *tb = (LPCTabButton *)button;
    if (tb->filePath) [workspace moveFile:tb->filePath toIndex:index];
}
- (void)tabStripButton:(LMTabItemButton *)button hovered:(BOOL)hovered {
    NSUInteger idx = [tabButtons indexOfObjectIdenticalTo:button];
    NSInteger next = (hovered && idx != NSNotFound)
        ? (NSInteger)idx
        : ((idx != NSNotFound && hoveredIndex == (NSInteger)idx) ? -1 : hoveredIndex);
    if (hoveredIndex == next) return;
    hoveredIndex = next;
    NSArray *files = [workspace files];
    NSUInteger activeIdx = [files indexOfObject:[workspace activePath] ?: @""];
    [docView setDividerSlots:[files count]
                      stride:stride
                         gap:LMSpace1
                 activeIndex:(activeIdx == NSNotFound ? -1 : (NSInteger)activeIdx)
                hoveredIndex:hoveredIndex
                   dropIndex:dropIndex
                         rtl:LMViewIsRTL(self)
                     palette:LMPaletteCurrent()];
}
- (void)syncMarkAnimated:(BOOL)animated {
    NSArray *files = [workspace files];
    NSUInteger count = [files count];
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    BOOL rtl = LMViewIsRTL(self);
    LMPalette p = LMPaletteCurrent();

    BOOL addedTab = NO;
    while ([tabButtons count] < count) {
        LPCTabButton *tb = [[[LPCTabButton alloc] initWithFrame:NSZeroRect] autorelease];
        tb->stripOwner = self;
        [tb setDragDelegate:self];
        [tb setTarget:self];
        [tb setAction:@selector(tabButtonPressed:)];
        [docView addSubview:tb];
        [tabButtons addObject:tb];

        LMTabCloseButton *cb = [[[LMTabCloseButton alloc] initWithFrame:NSZeroRect] autorelease];
        [cb setTarget:self];
        [cb setAction:@selector(tabClosePressed:)];
        [tb setCloseControl:cb];
        [docView addSubview:cb];
        [closeButtons addObject:cb];
        addedTab = YES;
    }
    while ([tabButtons count] > count) {
        [[tabButtons lastObject] removeFromSuperview];
        [tabButtons removeLastObject];
        [[closeButtons lastObject] removeFromSuperview];
        [closeButtons removeLastObject];
    }
    if (addedTab) {
        [mark retain];
        [mark removeFromSuperview];
        [docView addSubview:mark positioned:NSWindowBelow relativeTo:nil];
        [mark release];
    }

    if (!count || w <= 0 || h <= 0) {
        [mark setHidden:YES];
        [plusButton setHidden:YES];
        [allTabsButton setHidden:YES];
        return;
    }

    CGFloat leadPad = LMSpace2;
    CGFloat trailPad = LMSpace2;
    CGFloat side = MIN((CGFloat)LMSizeTarget, MAX(28.0, h - 6.0));
    CGFloat buttonY = floor((h - side) * 0.5);
    BOOL showAll = (count > 1);
    CGFloat allReserve = 0.0;
    if (showAll) {
        [allTabsButton configureTabCount:count overflowing:NO active:NO palette:p textScale:1.0];
        allReserve = LMSizeTarget + LMSpace1;
    }

    CGFloat avail = MAX(0.0, w - leadPad - trailPad - LMSpace3 - side - allReserve);
    LMTabStripMetrics m = LMTabStripMeasure(avail, count, 1.0);
    if (showAll && m.overflows) {
        [allTabsButton configureTabCount:count overflowing:YES active:NO palette:p textScale:1.0];
        allReserve = [allTabsButton preferredWidthForScale:1.0] + LMSpace1;
        avail = MAX(0.0, w - leadPad - trailPad - LMSpace3 - side - allReserve);
        m = LMTabStripMeasure(avail, count, 1.0);
    }
    stride = m.stride;

    [tabScroll setRTL:rtl];
    [tabScroll setFadeSurfaceColor:LMRawColor(p.surfaceAltBg)];
    [tabScroll setFrame:LMLogicalRect(bounds, NSMakeRect(leadPad, 0.0, m.viewportWidth, h), rtl)];
    CGFloat docW = MAX(m.viewportWidth, m.contentWidth);
    [docView setFrameSize:NSMakeSize(docW, h)];
    NSRect docBounds = [docView bounds];

    NSString *activePath = [workspace activePath];
    NSUInteger activeIdx = activePath ? [files indexOfObject:activePath] : NSNotFound;
    NSInteger activeSlot = (activeIdx == NSNotFound) ? -1 : (NSInteger)activeIdx;
    NSInteger targetSlot = (dropIndex >= 0 && (NSUInteger)dropIndex < count) ? dropIndex : activeSlot;
    [docView setDividerSlots:count
                      stride:m.stride
                         gap:m.gap
                 activeIndex:activeSlot
                hoveredIndex:hoveredIndex
                   dropIndex:dropIndex
                         rtl:rtl
                     palette:p];

    PCProjectEditor *editors = [[workspace project] projectEditor];
    NSRect activeRect = NSZeroRect;
    NSRect targetRect = NSZeroRect;
    for (NSUInteger i = 0; i < count; i++) {
        NSString *path = [files objectAtIndex:i];
        LPCTabButton *tb = [tabButtons objectAtIndex:i];
        LMTabCloseButton *cb = [closeButtons objectAtIndex:i];
        if (![tb->filePath isEqual:path]) {
            [tb->filePath release];
            tb->filePath = [path copy];
        }
        [tb setTag:(NSInteger)i];
        [cb setTag:(NSInteger)i];
        BOOL on = ((NSInteger)i == activeSlot);
        BOOL dirtyFile = [[editors editorForFile:path] isEdited];
        NSString *title = [self displayTitleForPath:path inFiles:files];
        NSString *tip = [NSString stringWithFormat:@"%@, %lu of %lu%@",
            title, (unsigned long)(i + 1), (unsigned long)count, dirtyFile ? @", Modified" : @""];
        CGFloat x = (CGFloat)i * m.stride;
        NSRect slotRect = LMLogicalRect(docBounds, NSMakeRect(x, buttonY, m.tabWidth, side), rtl);
        NSRect closeRect = LMLogicalRect(docBounds,
            NSMakeRect(x + MAX(0.0, m.tabWidth - side - 2.0), buttonY, side, side), rtl);
        [tb setHidden:NO];
        [tb setTabDirty:dirtyFile];
        [tb setReservesCloseSlot:YES];
        [tb setFont:LMFont(12.5, NO)];
        [tb setFrame:slotRect];
        [tb configure:tip label:title selected:on palette:p];
        [tb setToolTip:tip];
        [cb setHidden:NO];
        [cb setTabActive:on];
        [cb setTextScale:1.0];
        [cb setFrame:closeRect];
        [cb configure:[@"Close " stringByAppendingString:title] label:@"" selected:NO palette:p];
        if ((NSInteger)i == activeSlot) activeRect = slotRect;
        if ((NSInteger)i == targetSlot) targetRect = slotRect;
    }

    CGFloat afterScroll = leadPad + m.viewportWidth + LMSpace3;
    [plusButton setHidden:NO];
    [plusButton configure:@"New File… (Ctrl+N)" label:@"" selected:NO palette:p];
    [plusButton setFrame:LMLogicalRect(bounds,
        NSMakeRect(MIN(MAX(0.0, w - trailPad - side), afterScroll), buttonY, side, side), rtl)];

    [allTabsButton setHidden:!showAll];
    if (showAll) {
        CGFloat allH = MIN((CGFloat)LMSizeTarget, h - 4.0);
        CGFloat allY = floor((h - allH) * 0.5);
        CGFloat allW = m.overflows ? [allTabsButton preferredWidthForScale:1.0] : allH;
        CGFloat allX = MIN(MAX(0.0, w - trailPad - allW), afterScroll + side + LMSpace1);
        [allTabsButton setFrame:LMLogicalRect(bounds, NSMakeRect(allX, allY, allW, allH), rtl)];
    }

    BOOL sameWidth = (lastWidth > 0 && fabs(lastWidth - w) < 0.5);
    BOOL shouldAnimate = animated && sameWidth && [[self window] isVisible];
    [mark setFrame:docBounds];
    if (!NSIsEmptyRect(targetRect)) {
        [mark setHidden:NO];
        [mark selectRect:targetRect palette:p animated:shouldAnimate];
    } else {
        [mark setHidden:YES];
    }

    [tabScroll clampScrollOffset];
    BOOL activeChanged = !(activePath == lastActivePath || [activePath isEqual:lastActivePath]);
    BOOL shouldReveal = activeChanged || (count != lastTabCount) || !sameWidth || (dropIndex >= 0);
    if (shouldReveal) {
        NSRect reveal = (dropIndex >= 0 && !NSIsEmptyRect(targetRect)) ? targetRect : activeRect;
        if (!NSIsEmptyRect(reveal)) {
            [tabScroll revealRect:reveal animated:(shouldAnimate && (activeChanged || count != lastTabCount))];
        }
    }
    if (activePath != lastActivePath) {
        [lastActivePath release];
        lastActivePath = [activePath copy];
    }
    lastTabCount = count;
    lastWidth = w;
    [self setNeedsDisplay:YES];
}
- (void)applyColors {
    [self syncMarkAnimated:NO];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.surfaceAltBg) setFill];
    NSRectFill([self bounds]);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0, h - 1, w, 1));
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
// A temporarily opened navigator can leave less than the usual 720 units.
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    CGFloat deficit=MAX(0,720-NSWidth([self bounds])), first=ceil(deficit/2);
    [query setFrameSize:NSMakeSize(190-first,LMSizeControl)];
    [prevButton setFrameOrigin:NSMakePoint(208-first,5)];
    [nextButton setFrameOrigin:NSMakePoint(244-first,5)];
    [count setFrameOrigin:NSMakePoint(282-first,12)];
    [replacement setFrame:NSMakeRect(370-first,5,170-(deficit-first),LMSizeControl)];
    [replaceButton setFrameOrigin:NSMakePoint(546-deficit,5)];
    [replaceAllButton setFrameOrigin:NSMakePoint(628-deficit,5)];
}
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
