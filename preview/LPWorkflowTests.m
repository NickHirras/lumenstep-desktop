// SPDX-License-Identifier: GPL-2.0-or-later
// Native integration probe. The caller gives us a disposable state directory.
#import "LPViews.h"
#include <assert.h>

static void waitForIdle(void) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:20];
    while ([[[LMLifetime shared] activities] count] && [limit timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    assert(![[[LMLifetime shared] activities] count]);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LPWindowController *owner = [LPWindowController new];
    [owner startApplication];
    NSString *file = @"/tmp/preview-fixtures/Large.png";
    assert([owner openDocumentAtPath:file]);
    LPDocument *doc = [owner document];
    assert([doc imageWidth]==6000 && [doc imageHeight]==4000);
    LPDocumentCanvasView *canvas = [owner canvasView];
    CGFloat fit = [owner zoomScale];
    assert(fit<.25);
    [owner zoomIn:nil];
    assert(fabs([owner zoomScale]-fit*1.1)<1e-6);
    [owner zoomOut:nil];
    assert(fabs([owner zoomScale]-fit)<1e-6);
    [owner zoomActualSize:nil];
    [canvas scrollPoint:NSMakePoint(300,400)];
    [owner zoomSteps:1 at:NSMakePoint(100,140)];
    NSRect visible = [canvas visibleRect];
    NSRect rect = [canvas rectForPage:0];
    assert(fabs((visible.origin.x+100-rect.origin.x)/1.1-(400-16))<1);
    assert(fabs((visible.origin.y+140-rect.origin.y)/1.1-(540-16))<1);
    [owner setStatusBanner:@"Copied" isError:NO];
    assert(NSEqualRects(visible,[canvas visibleRect]));
    [owner setStatusBanner:nil isError:NO];
    assert(NSEqualRects(visible,[canvas visibleRect]));
    [owner zoomToFit:nil];
    [owner beginAdjustment];
    LPImageAdjustments value = LPDefaultAdjustments();
    for (int i=1;i<=100;i++) {
        value.brightness=i/100.f;
        [owner previewAdjustment:value];
    }
    [owner endAdjustment];
    assert([doc isDirty] && [doc imageAdjustments].brightness==1);
    [owner undoAction:nil];
    assert(![doc canUndo] && ![doc isDirty] && LPAdjustmentsAreIdentity([doc imageAdjustments]));
    [owner redoAction:nil];
    assert([doc imageAdjustments].brightness==1);
    assert(![owner openDocumentAtPath:@"/tmp/preview-fixtures/broken.pdf"]);
    assert([owner document]==doc);
    NSString *out = @"/tmp/preview-fixtures/replace.png";
    NSData *sentinel = [@"previous" dataUsingEncoding:NSUTF8StringEncoding];
    assert([sentinel writeToFile:out atomically:YES]);
    assert([owner startExport:out format:LPExportFormatPNG save:NO]);
    assert(![owner startExport:out format:LPExportFormatPNG save:NO]);
    assert(![owner canLeave]);
    NSString *pending = @"/tmp/preview-fixtures/CoastalStudio.png";
    assert([owner openDocumentAtPath:pending] && [owner document]==doc);
    [[[[LMLifetime shared] activities] firstObject] stop:owner];
    waitForIdle();
    assert([[NSData dataWithContentsOfFile:out] isEqual:sentinel] && [doc isDirty]);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
    assert([[[owner document] filePath] isEqual:pending]);
    [owner closeTab:nil];
    assert([owner document]==doc);
    [owner undoAction:nil];
    assert([owner openDocumentAtPath:@"/tmp/preview-fixtures/LumenFieldManual.pdf"]);
    LPDocument *manual = [owner document];
    [owner cycleTab:NO];
    assert([owner document]==doc && [owner zoomScale]<.25);
    assert([owner openDocumentAtPath:@"/tmp/preview-fixtures/LumenFieldManual.pdf"]);
    assert([owner document]==manual);
    [owner rotateRight:nil];
    NSString *pdf = @"/tmp/preview-fixtures/saved.pdf";
    assert([owner startExport:pdf format:LPExportFormatPDF save:YES]);
    [owner rotateRight:nil];
    waitForIdle();
    assert([[owner document] isDirty]);
    LPDocument *saved = [[LPDocument alloc] initWithFilePath:pdf password:nil error:NULL];
    assert(saved && [saved displaySizeForPage:0].width==792);
    [saved release];
    [owner undoAction:nil];
    assert(![[owner document] isDirty]);
    [owner closeTab:nil];
    assert([owner document]==doc);
    fprintf(stderr,"Preview workflow checks passed\n");
    [owner release];
    [pool drain];
    return 0;
}
