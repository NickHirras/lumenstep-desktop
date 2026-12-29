// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNPagesCairo.h"
#include <assert.h>

typedef struct {
    NSUInteger marks[LNGuideTitle+1];
    NSRect sheet, margin;
} TestPage;

static void record(void *context, LNGuide style, NSRect rect, NSString *label) {
    TestPage *p = context;
    assert(NSMinX(rect)>=NSMinX(p->sheet) && NSMaxX(rect)<=NSMaxX(p->sheet));
    assert(NSMinY(rect)>=NSMinY(p->sheet) && NSMaxY(rect)<=NSMaxY(p->sheet));
    assert((style==LNGuideTitle)==([label length]>0));
    if (style==LNMarginRule) p->margin = rect;
    p->marks[style]++;
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    assert(!LNNotebook(@"plain") && !LNNotebook(nil) && LNNotebook(@"notebook:plain"));
    assert(LNPageCount(nil,0)==1 && LNPageCount(nil,8)==8);
    NSRect first = LNPageRect(1), third = LNPageRect(3);
    assert(NSMinY(first)==0 && NSWidth(first)==612 && NSHeight(first)==792);
    assert(NSMinY(third)-NSMaxY(LNPageRect(2))==LMSpace6);
    assert(NSContainsRect(third,LNPageContentRect(3)));
    assert(LNPageAtY(-1000)==1 && LNPageAtY(NSMaxY(first))==1 && LNPageAtY(NSMinY(third))==3);
    assert(LNPageAtY(NSMinY(third)-1)==3 && LNPageAtY(NSMaxY(first)+1)==1);
    NSMutableDictionary *mark = [NSMutableDictionary dictionary];
    LNSetFrame(mark,LNPageContentRect(3));
    NSArray *objects = [NSArray arrayWithObject:mark];
    assert(LNPageCount(objects,0)==3 && LNPageCount(objects,4)==4);
    LNSetFrame(mark,NSMakeRect(20,NSMaxY(first)-4,2,LMSpace6+8));
    assert(LNPageCount(objects,0)==2);

    NSArray *names = [NSArray arrayWithObjects:@"dots",@"ruled",@"grid",@"engineering",
        @"music",@"storyboard",@"cornell",@"plain",@"document",nil];
    for (NSString *name in names) {
        NSString *paper = [@"notebook:" stringByAppendingString:name];
        TestPage p = {.sheet=third};
        LNPageGuides(paper,3,1,&p,record);
        if ([name isEqual:@"ruled"]) {
            TestPage overview = {.sheet=third};
            LNPageGuides(paper,3,.25,&overview,record);
            assert(overview.marks[LNMinorRule]<p.marks[LNMinorRule]);
            assert(p.marks[LNMarginRule]==1 && NSEqualRects(p.margin,overview.margin));
        }
        if ([name isEqual:@"music"]) assert(p.marks[LNMajorRule]==50);
        if ([name isEqual:@"engineering"]) assert(p.marks[LNMajorRule]==44 && p.marks[LNMinorRule]==168);
        if ([name isEqual:@"storyboard"]) assert(p.marks[LNMajorRule]==24 && p.marks[LNGuideTitle]==6);
        if ([name isEqual:@"cornell"]) assert(p.marks[LNMarginRule]==3 && p.marks[LNGuideTitle]==5);
        cairo_surface_t *surface = cairo_recording_surface_create(CAIRO_CONTENT_COLOR_ALPHA,NULL);
        cairo_t *cr = cairo_create(surface);
        cairo_translate(cr,0,-NSMinY(third));
        LNDrawPageGuidesCairo(cr,paper,3,1);
        double x,y,w,h;
        cairo_recording_surface_ink_extents(surface,&x,&y,&w,&h);
        assert(!cairo_status(cr));
        if ([name isEqual:@"plain"] || [name isEqual:@"document"]) assert(w==0 && h==0);
        else assert(w>0 && h>0 && x>=0 && y>=0 && x+w<=NSWidth(third) && y+h<=NSHeight(third));
        cairo_destroy(cr);
        cairo_surface_destroy(surface);
    }
    [pool drain];
    puts("Notes page bounds, automatic extension, templates and printed guide placement passed");
    return 0;
}
