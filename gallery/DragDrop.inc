// SPDX-License-Identifier: GPL-2.0-or-later
// Ordinary AppKit views. No Wayland, X11 or clipboard helpers in the app.
static NSArray *dropTypes(void) {
    return [NSArray arrayWithObjects:NSFilenamesPboardType, NSStringPboardType, nil];
}

@interface SampleDrag : NSView {
    NSString *value;
    BOOL file;
    BOOL dragging;
}
- (void)setValue:(NSString *)sample file:(BOOL)isFile;
@end
@implementation SampleDrag
- (BOOL)isFlipped { return YES; }
- (void)setValue:(NSString *)sample file:(BOOL)isFile {
    value=[sample copy]; file=isFile;
}
- (void)dealloc { [value release]; [super dealloc]; }
- (void)drawRect:(NSRect)dirty {
    unsigned tint=file?accent:0x008574;
    fill([self bounds],12,dragging?0xe2eaff:0xf4f7fc);
    fill(R(14,14,48,48),12,file?0xe1e9ff:0xd9f4ee);
    icon(file?7:2,28,28,tint);
    [(file?[value lastPathComponent]:value) drawAtPoint:P(75,16) withAttributes:attrs(15,YES,ink)];
    [(file?@"Local file":@"Plain text") drawAtPoint:P(75,40) withAttributes:attrs(13,NO,muted)];
    for (int x=0;x<2;x++) for (int y=0;y<3;y++) fill(R(305+x*6,30+y*6,3,3),1,0x8d9bb1);
}
- (void)mouseDown:(NSEvent *)event { dragging=NO; }
- (NSDragOperation)draggingSourceOperationMaskForLocal:(BOOL)local { return NSDragOperationCopy; }
- (void)mouseDragged:(NSEvent *)event {
    if (dragging) return;
    dragging=YES;
    [self setNeedsDisplay:YES];
    NSPasteboard *pb=[NSPasteboard pasteboardWithName:NSDragPboard];
    NSString *type=file?NSFilenamesPboardType:NSStringPboardType;
    [pb declareTypes:[NSArray arrayWithObject:type] owner:nil];
    if (file) [pb setPropertyList:[NSArray arrayWithObject:value] forType:type];
    else [pb setString:value forType:type];
    [self dragImage:[NSImage imageNamed:NSImageNameMultipleDocuments] at:NSZeroPoint
        offset:NSZeroSize event:event pasteboard:pb source:self slideBack:YES];
}
- (void)draggedImage:(NSImage *)img endedAt:(NSPoint)point operation:(NSDragOperation)op {
    dragging=NO;
    [self setNeedsDisplay:YES];
    if (getenv("LUMEN_TEST")) NSLog(@"Drag ended %@",op==NSDragOperationCopy?@"copy":@"cancel");
}
@end

@interface SampleDrop : NSView {
    BOOL hover;
    NSArray *files;
    NSString *text;
}
@end
@implementation SampleDrop
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) [self registerForDraggedTypes:dropTypes()];
    return self;
}
- (void)dealloc { [files release]; [text release]; [super dealloc]; }
- (void)drawRect:(NSRect)dirty {
    NSRect box=NSInsetRect([self bounds],1,1);
    fill(box,14,hover?0xe0eaff:0xf4f7ff);
    NSBezierPath *edge=[NSBezierPath bezierPathWithRoundedRect:box xRadius:14 yRadius:14];
    CGFloat dash[]={6,5};
    [edge setLineDash:dash count:2 phase:0]; [edge setLineWidth:1.5];
    [color(hover?accent:0x9fb4ee) set]; [edge stroke];
    fill(R(138,35,56,56),20,hover?accent:0xe0e9ff);
    stroke("166 48 166 69|157 61 166 70 175 61|152 69 152 77 180 77 180 69",hover?paper:accent,2.6);
    NSString *title=hover?@"Release to copy":files?@"Files received":text?@"Text received":@"Drop files or text here";
    NSDictionary *style=attrs(17,YES,ink);
    [title drawAtPoint:P(floor((332-[title sizeWithAttributes:style].width)/2),108) withAttributes:style];
    NSString *detail=hover?@"The original stays in place.":files?[[files valueForKey:@"lastPathComponent"] componentsJoinedByString:@"\n"]:text?:@"Try a sample from the left.";
    NSMutableParagraphStyle *center=[[[NSMutableParagraphStyle alloc] init] autorelease];
    [center setAlignment:NSCenterTextAlignment];
    NSMutableDictionary *details=[NSMutableDictionary dictionaryWithDictionary:attrs(14,NO,muted)];
    [details setObject:center forKey:NSParagraphStyleAttributeName];
    [detail drawInRect:R(14,141,304,92) withAttributes:details];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info {
    hover=([[info draggingPasteboard] availableTypeFromArray:dropTypes()] != nil);
    [self setNeedsDisplay:YES];
    return hover?NSDragOperationCopy:NSDragOperationNone;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return hover?NSDragOperationCopy:NSDragOperationNone; }
- (void)draggingExited:(id<NSDraggingInfo>)info { hover=NO; [self setNeedsDisplay:YES]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    NSPasteboard *pb=[info draggingPasteboard];
    NSString *type=[pb availableTypeFromArray:dropTypes()];
    [files release]; files=nil; [text release]; text=nil;
    if ([type isEqual:NSFilenamesPboardType]) files=[[pb propertyListForType:type] copy];
    else if (type) text=[[pb stringForType:type] copy];
    [self draggingExited:info];
    if (getenv("LUMEN_TEST")) NSLog(@"Drop received %@",files?[files componentsJoinedByString:@" | "]:text);
    return files!=nil || text!=nil;
}
@end

static void dragPage(NSView *page) {
    Card *samples=card(page,@"Drag a sample",39,120,380,335);
    NSString *path=@"/tmp/FieldNotes.rtf";
    if (!getenv("LUMEN_NATIVE") || ![[NSFileManager defaultManager] fileExistsAtPath:path])
        path=[[NSBundle mainBundle] pathForResource:@"FieldNotes" ofType:@"rtf"];
    [add(samples,[SampleDrag class],R(24,70,332,76)) setValue:path file:YES];
    [add(samples,[SampleDrag class],R(24,158,332,76)) setValue:@"North Shore — Café" file:NO];
    label(samples,@"Drag a row to the target or another app.",24,269,336,14,NO,muted);
    Card *target=card(page,@"Drop target",439,120,380,335);
    add(target,[SampleDrop class],R(24,66,332,245));
    Card *note=card(page,@"Try another app",39,475,780,155);
    label(note,@"Drag the text sample into a document, or drag a selection back here.",22,64,730,15,NO,ink);
    label(note,@"Dropping files here shows their names. It never opens or installs them.",22,98,732,15,NO,muted);
}
