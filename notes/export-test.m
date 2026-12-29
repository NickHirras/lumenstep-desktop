// SPDX-License-Identifier: GPL-2.0-or-later
// Compile with LNExport.m, gnustep-config --gui-libs and pkg-config --cflags --libs cairo poppler-glib.
// No graphics session, network, or external test files.
#import "LNExport.h"
#import "LNPages.h"
#include <cairo.h>
#include <poppler.h>

#define CHECK(...) do { if (!(__VA_ARGS__)) { \
    fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #__VA_ARGS__); exit(1); } } while (0)

static NSMutableDictionary *sample(NSString *json) {
    NSData *bytes = [json dataUsingEncoding:NSUTF8StringEncoding];
    id result = [NSJSONSerialization JSONObjectWithData:bytes options:NSJSONReadingMutableContainers error:NULL];
    CHECK(result);
    return result;
}

static NSData *exportNote(NSDictionary *note, NSString *format) {
    NSError *error = nil;
    NSData *data = LNExport(note, format, &error);
    if (!data) NSLog(@"%@ failed: %@", format, error);
    CHECK([data length] && !error);
    return data;
}

static NSString *utf8(NSData *data) {
    return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
}

static cairo_status_t readPNG(void *context, unsigned char *data, unsigned length) {
    NSMutableData *bytes = context;
    if (length > [bytes length]) return CAIRO_STATUS_READ_ERROR;
    [bytes getBytes:data length:length];
    [bytes replaceBytesInRange:NSMakeRange(0, length) withBytes:NULL length:0];
    return CAIRO_STATUS_SUCCESS;
}

static cairo_surface_t *picture(NSDictionary *note) {
    NSMutableData *bytes = [NSMutableData dataWithData:exportNote(note, @"png")];
    cairo_surface_t *image = cairo_image_surface_create_from_png_stream(readPNG, bytes);
    CHECK(!cairo_surface_status(image));
    return image;
}

static unsigned pixel(cairo_surface_t *image, int x, int y) {
    CHECK(x < cairo_image_surface_get_width(image) && y < cairo_image_surface_get_height(image));
    unsigned char *row = cairo_image_surface_get_data(image) + y * cairo_image_surface_get_stride(image);
    return ((uint32_t *)row)[x] & 0xffffff;
}

static PopplerDocument *openPDF(NSDictionary *note, int count) {
    NSData *data = exportNote(note, @"pdf");
    GBytes *bytes = g_bytes_new([data bytes], [data length]);
    PopplerDocument *pdf = poppler_document_new_from_bytes(bytes, NULL, NULL);
    g_bytes_unref(bytes);
    CHECK(pdf && poppler_document_get_n_pages(pdf) == count);
    return pdf;
}

// Read the finished file back, including its physical media box and text layer.
static cairo_surface_t *sheet(PopplerDocument *pdf, int number, NSString **text) {
    PopplerPage *page = poppler_document_get_page(pdf, number-1);
    CHECK(page);
    double w, h;
    poppler_page_get_size(page, &w, &h);
    CHECK(w == NSWidth(LNPageRect(number)) && h == NSHeight(LNPageRect(number)));
    if (text) {
        char *s = poppler_page_get_text(page);
        *text = [NSString stringWithUTF8String:s ?: ""];
        g_free(s);
    }
    cairo_surface_t *image = cairo_image_surface_create(CAIRO_FORMAT_RGB24, w, h);
    cairo_t *cr = cairo_create(image);
    poppler_page_render(page, cr);
    CHECK(!cairo_status(cr));
    cairo_destroy(cr);
    cairo_surface_flush(image);
    g_object_unref(page);
    return image;
}

static void testNotebook(NSString *png) {
    NSMutableDictionary *note = sample(@"{\"paper\":\"notebook:document\",\"pages\":4,"
        "\"capture\":{\"uri\":\"private-path\"},\"bookmarks\":[\"private-tag\"],\"objects\":["
        "{\"type\":\"text\",\"locked\":true,\"text\":\"Alpha\\nBeta\"},"
        "{\"type\":\"image\",\"locked\":true,\"source\":\"private-url\"},"
        "{\"type\":\"line\",\"width\":6,\"color\":\"#0077dd\"},"
        "{\"type\":\"reference\",\"id\":\"ref\",\"target\":\"private-id\",\"ids\":[\"private-stroke\"],"
        "\"text\":\"private-label\",\"x\":80,\"y\":240,\"w\":200,\"h\":60}]}");
    NSArray *items = [note objectForKey:@"objects"];
    LNSetFrame([items firstObject], LNPageContentRect(1));
    NSMutableDictionary *photo = [items objectAtIndex:1];
    NSMutableData *raw = [[[NSMutableData alloc] initWithBase64EncodedString:png options:0] autorelease];
    [raw appendData:[@"private-trailer" dataUsingEncoding:NSUTF8StringEncoding]];
    [photo setObject:[raw base64EncodedStringWithOptions:0] forKey:@"png"];
    CGFloat top = NSMinY(LNPageRect(3));
    LNSetFrame(photo, NSMakeRect(40,top+100,128,40));
    LNSetFrame([items objectAtIndex:2], NSMakeRect(104,top+90,0,60));
    PopplerDocument *pdf = openPDF(note, 4);
    NSString *text;
    cairo_surface_t *image = sheet(pdf, 1, &text);
    CHECK([text containsString:@"Alpha"] && [text containsString:@"Beta"]);
    CHECK([text containsString:@"Live excerpt"] && ![text containsString:@"private-"]);
    CHECK(pixel(image,104,120) == LMPaletteLightCanvas);
    cairo_surface_destroy(image);
    for (int i=2; i<=4; i++) {
        image = sheet(pdf, i, &text);
        CHECK(![text length]);
        CHECK(pixel(image,104,120) == (i==3 ? 0x0077dd : LMPaletteLightCanvas));
        CHECK(pixel(image,90,120) == (i==3 ? 0xea3010 : LMPaletteLightCanvas));
        cairo_surface_destroy(image);
    }
    g_object_unref(pdf);
    NSData *json = exportNote(note, @"json");
    CHECK(![utf8(json) containsString:@"private-"]);
    NSDictionary *copy = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    CHECK([[copy objectForKey:@"pages"] intValue] == 4);
    NSDictionary *saved = [[copy objectForKey:@"objects"] objectAtIndex:1];
    CHECK([[saved objectForKey:@"locked"] boolValue]);
    CHECK([[saved objectForKey:@"png"] isEqual:png]);
    CHECK(![[photo objectForKey:@"png"] isEqual:png]);
    // Pasted pictures are no more entitled to carry private metadata than
    // imported pages. Decode the derivative to check the canonical PNG.
    [photo removeObjectForKey:@"locked"];
    [photo setObject:@"private-ocr" forKey:@"text"];
    copy = [NSJSONSerialization JSONObjectWithData:exportNote(note,@"json") options:0 error:NULL];
    saved = [[copy objectForKey:@"objects"] objectAtIndex:1];
    CHECK([[saved objectForKey:@"png"] isEqual:png] && ![saved objectForKey:@"text"]);
    [photo setObject:[NSNumber numberWithBool:YES] forKey:@"locked"];
    [photo removeObjectForKey:@"text"];
    [note setObject:[NSNumber numberWithInt:1] forKey:@"pages"];
    g_object_unref(openPDF(note, 3)); // content beyond the explicit minimum
    [note setObject:@"plain" forKey:@"paper"];
    g_object_unref(openPDF(note, 1)); // freeform remains cropped
    [note setObject:@"notebook:document" forKey:@"paper"];
    [photo setObject:@"iVBORw0KGgo=" forKey:@"png"];
    NSError *error = nil;
    CHECK(!LNExport(note, @"pdf", &error) && error); // no partial PDF on a broken later sheet
    for (NSDictionary *invalid in sample(@"[{\"paper\":[]},{\"pages\":true},{\"pages\":-1},"
                                            "{\"pages\":1.5},{\"pages\":1000000}]")) {
        NSMutableDictionary *bad = sample(@"{\"paper\":\"notebook:plain\",\"objects\":[]}");
        [bad addEntriesFromDictionary:invalid];
        CHECK(!LNExport(bad, @"pdf", NULL));
    }

    // Blank sheets keep their own stationery, including after a page break.
    NSMutableDictionary *blank = sample(@"{\"pages\":2,\"objects\":[]}");
    for (NSString *style in [@"plain dots grid ruled cornell engineering music storyboard" componentsSeparatedByString:@" "]) {
        [blank setObject:[@"notebook:" stringByAppendingString:style] forKey:@"paper"];
        pdf = openPDF(blank, 2);
        image = sheet(pdf, 2, &text);
        int marks = 0;
        for (int y=0; y<LNPageHeight; y++) for (int x=0; x<LNPageWidth; x++)
            if (pixel(image,x,y) != LMPaletteLightCanvas) marks++;
        if ([style isEqual:@"plain"]) CHECK(!marks);
        else CHECK(marks > 500);
        if ([style isEqual:@"cornell"]) CHECK([text containsString:@"Summary"]);
        cairo_surface_destroy(image);
        g_object_unref(pdf);
    }

    // A stroke without a stored frame crosses the gutter. The ends belong
    // on different sheets, with the intervening space excluded from both.
    NSDictionary *crossing = sample([NSString stringWithFormat:@"{\"paper\":\"notebook:plain\",\"objects\":["
        "{\"type\":\"ink\",\"color\":\"#000000\",\"width\":8,\"points\":[[120,%d],[120,%d]]}]}",
        LNPageHeight-20,LNPageStride+20]);
    pdf = openPDF(crossing, 2);
    image = sheet(pdf, 1, NULL);
    CHECK(pixel(image,120,LNPageHeight-1) == 0 && pixel(image,120,4) == 0xffffff);
    cairo_surface_destroy(image);
    image = sheet(pdf, 2, NULL);
    CHECK(pixel(image,120,0) == 0 && pixel(image,120,30) == 0xffffff);
    cairo_surface_destroy(image);
    g_object_unref(pdf);

    // Imported rows have their own budget. A full document can exceed the
    // ordinary text limit before the first annotation is even added.
    NSMutableDictionary *book = sample(@"{\"paper\":\"notebook:document\",\"objects\":[]}");
    NSString *row = [@"line " stringByPaddingToLength:55 withString:@"x" startingAtIndex:0];
    NSString *rows = [row stringByPaddingToLength:35*56-1
        withString:[@"\n" stringByAppendingString:row] startingAtIndex:0];
    for (int n=1; n<=64; n++) {
        NSMutableDictionary *item = sample(@"{\"type\":\"text\",\"locked\":true}");
        LNSetFrame(item, LNPageContentRect(n));
        [item setObject:rows forKey:@"text"];
        [[book objectForKey:@"objects"] addObject:item];
    }
    pdf = openPDF(book, 64);
    image = sheet(pdf, 64, &text);
    CHECK([[text componentsSeparatedByString:row] count] == 36);
    cairo_surface_destroy(image);
    g_object_unref(pdf);
}

// Compare what a reader sees, not just the source dictionaries. In object
// order the red line is last. In layer order translucent blue goes over it.
static void testLayers(void) {
    NSMutableDictionary *note = sample(@"{\"paper\":\"notebook:plain\",\"pages\":2,"
        "\"layers\":[{\"id\":\"base\"},{\"id\":\"proof\",\"title\":\"private-layer\",\"opacity\":0.5,\"locked\":true},"
        "{\"id\":\"draft\",\"hidden\":true},{\"id\":\"clear\",\"opacity\":0}],\"objects\":["
        "{\"type\":\"line\",\"x\":50,\"y\":100,\"w\":150,\"width\":10,\"color\":\"#0000ff\",\"layer\":\"proof\"},"
        "{\"type\":\"line\",\"x\":100,\"y\":100,\"w\":100,\"width\":10,\"color\":\"#ff0000\"},"
        "{\"type\":\"rect\",\"text\":\"Check stock\",\"x\":50,\"y\":220,\"w\":240,\"h\":100,\"layer\":\"proof\"},"
        "{\"type\":\"arrow\",\"text\":\"Order\",\"x\":170,\"y\":320,\"h\":100},"
        "{\"type\":\"text\",\"text\":\"private-text\",\"x\":45,\"y\":70,\"layer\":\"draft\"},"
        "{\"type\":\"text\",\"text\":\"private-clear\",\"x\":100,\"y\":70,\"layer\":\"clear\"},"
        "{\"type\":\"image\",\"png\":\"iVBORw0KGgo=\",\"y\":5000,\"layer\":\"draft\"}]}");
    PopplerDocument *pdf = openPDF(note,2);
    NSString *text;
    cairo_surface_t *image = sheet(pdf,1,&text);
    CHECK([text containsString:@"Check stock"] && [text containsString:@"Order"] && ![text containsString:@"private-"]);
    unsigned violet = pixel(image,140,100), blue = pixel(image,80,100);
    CHECK(abs((int)(violet>>16)-128)<=1 && (violet&0xff00)==0 && abs((int)(violet&255)-128)<=1);
    CHECK((blue&255)==255 && abs((int)(blue>>16)-128)<=1);
    cairo_surface_destroy(image);
    g_object_unref(pdf);

    NSData *data = exportNote(note,@"svg");
    CHECK([[[[NSXMLParser alloc] initWithData:data] autorelease] parse]);
    NSString *svg = utf8(data);
    CHECK([svg containsString:[NSString stringWithFormat:@"viewBox=\"0 0 %d %d\"",LNPageWidth,LNPageStride+LNPageHeight]]);
    CHECK([svg containsString:@"<path"] && [svg containsString:@"<use"] && [svg containsString:@"opacity"]);
    CHECK(![svg containsString:@"<image"] && ![svg containsString:@"private-"]);
    CHECK(![utf8(exportNote(note,@"md")) containsString:@"private-"]);
    CHECK(![utf8(exportNote(note,@"json")) containsString:@"private-"]);

    [note setObject:@"plain" forKey:@"paper"];
    image = picture(note);
    CHECK(cairo_image_surface_get_height(image)<400);
    cairo_surface_destroy(image);
    pdf = openPDF(note,1);
    PopplerPage *page = poppler_document_get_page(pdf,0);
    double w, h;
    poppler_page_get_size(page,&w,&h);
    CHECK(w<300 && h<400);
    char *extracted = poppler_page_get_text(page);
    CHECK(extracted && strstr(extracted,"Check stock") && strstr(extracted,"Order") && !strstr(extracted,"private-"));
    g_free(extracted);
    g_object_unref(page);
    g_object_unref(pdf);
    CHECK([[note objectForKey:@"objects"] count]==7);
    for (id invalid in sample(@"[{},[null],[{}],[{\"id\":\"a\"},{\"id\":\"a\"}],"
        "[{\"id\":\"a\",\"opacity\":-1}],[{\"id\":\"a\",\"hidden\":[]}]]")) {
        [note setObject:invalid forKey:@"layers"];
        CHECK(!LNExport(note,@"svg",NULL));
    }
}

static void testBrushes(void) {
    NSMutableDictionary *note = sample(@"{\"paper\":\"notebook:plain\",\"objects\":["
        "{\"type\":\"ink\",\"brush\":\"brush\",\"width\":24,\"smoothing\":0,\"color\":\"#000000\","
        "\"x\":40,\"y\":100,\"w\":200,\"h\":0,"
        "\"points\":[[40,100,0.5],[120,100,0.5],[160,100,1],[240,100,1]]}]}");
    NSMutableDictionary *stroke = [[note objectForKey:@"objects"] firstObject];
    PopplerDocument *pdf = openPDF(note, 1);
    cairo_surface_t *image = sheet(pdf, 1, NULL);
    CHECK(pixel(image,80,100) == 0 && pixel(image,80,106) == 0xffffff);
    CHECK(pixel(image,200,110) == 0 && pixel(image,240,110) == 0xffffff);
    cairo_surface_destroy(image);
    g_object_unref(pdf);
    CHECK([[NSJSONSerialization JSONObjectWithData:exportNote(note,@"json") options:0 error:NULL] isEqual:note]);
    NSData *brush = exportNote(note,@"png");
    [stroke removeObjectForKey:@"brush"];
    CHECK(![brush isEqual:exportNote(note,@"png")]);

    // Fixed nib orientation overrides device tilt without erasing it.
    [stroke setObject:@"fountain" forKey:@"brush"];
    [stroke setObject:sample(@"[[40,100,1,65,0],[140,100,1,65,0],[240,100,1,65,0]]") forKey:@"points"];
    for (NSNumber *degrees in sample(@"[0,90,90.5]")) {
        [stroke setObject:degrees forKey:@"nibAngle"];
        pdf = openPDF(note, 1);
        image = sheet(pdf, 1, NULL);
        CHECK(pixel(image,140,100) == 0);
        CHECK(pixel(image,140,108) == ([degrees intValue] ? 0 : 0xffffff));
        cairo_surface_destroy(image);
        g_object_unref(pdf);
        CHECK([[NSJSONSerialization JSONObjectWithData:exportNote(note,@"json") options:0 error:NULL] isEqual:note]);
        CHECK(![utf8(exportNote(note,@"svg")) containsString:@"<image"]);
    }
    for (id invalid in sample(@"[-1,180,true,null,\"90\",{}]")) {
        [stroke setObject:invalid forKey:@"nibAngle"];
        CHECK(!LNExport(note,@"png",NULL) && !LNExport(note,@"json",NULL));
    }
    [stroke setObject:[NSNumber numberWithInt:30] forKey:@"nibAngle"];
    [stroke setObject:@"pencil" forKey:@"brush"];
    CHECK(!LNExport(note,@"pdf",NULL));
}

static void testReferences(NSString *png) {
    NSMutableDictionary *note = sample(@"{\"wikiLinks\":{\"origin\":\"private-note\"},\"objects\":["
        "{\"id\":\"page\",\"type\":\"reference\",\"target\":\"private-note\",\"ids\":[],"
        "\"x\":-20,\"y\":30,\"w\":180,\"h\":60},"
        "{\"id\":\"excerpt\",\"type\":\"reference\",\"target\":\"private-note\",\"ids\":[\"private-stroke\"],"
        "\"x\":-20,\"y\":110,\"w\":180,\"h\":60}]}");
    NSMutableArray *objects = [note objectForKey:@"objects"];
    NSMutableDictionary *excerpt = [objects lastObject];
    // Copy and Assistant use this same PNG. A change of source or any cached
    // content, including a real thumbnail, must leave every pixel identical.
    NSData *before = exportNote(note,@"png");
    [excerpt setObject:@"private-replacement" forKey:@"target"];
    [excerpt setObject:[NSArray arrayWithObjects:@"private-a",@"private-b",nil] forKey:@"ids"];
    [excerpt setObject:@"private-title" forKey:@"text"];
    [excerpt setObject:@"#ff0000" forKey:@"color"];
    [excerpt setObject:png forKey:@"png"];
    CHECK([before isEqual:exportNote(note,@"png")]);
    cairo_surface_t *image = picture(note);
    CHECK(cairo_image_surface_get_width(image)==180+2*LMSpace3);
    CHECK(cairo_image_surface_get_height(image)==140+2*LMSpace3);
    CHECK(pixel(image,LMSpace3+90,LMSpace3+70)==LMPaletteLightCanvas);
    int different = 0;
    for (int y=LMSpace3; y<LMSpace3+60; ++y)
        for (int x=LMSpace3; x<LMSpace3+180; ++x)
            if (pixel(image,x,y)!=pixel(image,x,y+80)) ++different;
    CHECK(different>50);
    cairo_surface_destroy(image);
    CHECK([utf8(exportNote(note,@"md")) isEqual:@"Linked note\n\nLive excerpt\n\n"]);
    NSDictionary *expected = sample(@"{\"objects\":["
        "{\"type\":\"text\",\"text\":\"Linked note\",\"id\":\"page\",\"x\":-20,\"y\":30,\"w\":180,\"h\":60},"
        "{\"type\":\"text\",\"text\":\"Live excerpt\",\"id\":\"excerpt\",\"x\":-20,\"y\":110,\"w\":180,\"h\":60}]}");
    CHECK([[NSJSONSerialization JSONObjectWithData:exportNote(note,@"json") options:0 error:NULL] isEqual:expected]);
    NSString *svg = utf8(exportNote(note,@"svg"));
    CHECK([svg containsString:@"<path"] && ![svg containsString:@"<image"] && ![svg containsString:@"private-"]);
    NSData *pdf = exportNote(note,@"pdf");
    CHECK([pdf length]>500 && !memcmp([pdf bytes],"%PDF-",5));
    CHECK([[excerpt objectForKey:@"text"] isEqual:@"private-title"] && [[excerpt objectForKey:@"png"] isEqual:png]);

    [objects addObject:sample(@"{\"type\":\"rect\",\"w\":10,\"h\":10}")];
    NSString *md = utf8(exportNote(note,@"md"));
    CHECK([md hasPrefix:@"Linked note\n\nLive excerpt\n\n"]);
    CHECK([md containsString:[exportNote(note,@"png") base64EncodedStringWithOptions:0]]);
    for (NSDictionary *invalid in sample(@"[{\"ids\":null},{\"ids\":\"private\"},{\"ids\":[{}]},"
        "{\"target\":[]},{\"id\":null},{\"x\":1e25},{\"y\":true},{\"w\":0},{\"h\":-1}]")) {
        NSMutableDictionary *broken = [NSMutableDictionary dictionaryWithDictionary:excerpt];
        [broken addEntriesFromDictionary:invalid];
        NSDictionary *bad = [NSDictionary dictionaryWithObject:[NSArray arrayWithObject:broken] forKey:@"objects"];
        CHECK(!LNExport(bad,@"png",NULL) && !LNExport(bad,@"json",NULL));
    }
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSDictionary *arrow = sample(@"{\"objects\":[{\"type\":\"arrow\",\"x\":-5000,\"y\":-9000,"
        "\"w\":-100,\"h\":0,\"width\":4,\"color\":\"#ea3010\"}]}");
    cairo_surface_t *image = picture(arrow);
    CHECK(cairo_image_surface_get_width(image) == 128);
    int center = cairo_image_surface_get_height(image) / 2;
    CHECK(pixel(image, 64, center) == 0xea3010);
    CHECK(pixel(image, 25, center - 6) == 0xea3010);
    CHECK(pixel(image, 104, center - 6) == 0xffffff);
    cairo_surface_destroy(image);

    NSMutableDictionary *note = sample(@"{\"title\":\"Planning\",\"revision\":\"85462B67-195B-41ED-B9D8-2B36B2DF935C\",\"collections\":[\"Home\"],"
        "\"paper\":\"plain\",\"objects\":["
        "{\"type\":\"image\",\"x\":0,\"y\":90,\"w\":128,\"h\":40},"
        "{\"type\":\"text\",\"text\":\"Café & <img src='file:///private'>\\nNext line\",\"w\":420},"
        "{\"type\":\"check\",\"y\":54,\"text\":\"Send sketch\",\"checked\":true},"
        "{\"type\":\"check\",\"x\":190,\"y\":54,\"text\":\"Print\"},"
        "{\"type\":\"rect\",\"x\":140,\"y\":90,\"w\":90,\"h\":40},"
        "{\"type\":\"ellipse\",\"x\":240,\"y\":90,\"w\":100,\"h\":40},"
        "{\"type\":\"ink\",\"points\":[[10,160,0],[80,146,0.5],[160,160,1]],\"width\":16,"
        "\"marker\":true,\"color\":\"#0066cc\"}]}");
    NSMutableDictionary *photo = [[note objectForKey:@"objects"] objectAtIndex:0];
    [photo setObject:[exportNote(arrow, @"png") base64EncodedStringWithOptions:0] forKey:@"png"];
    testReferences([photo objectForKey:@"png"]);
    testNotebook([photo objectForKey:@"png"]);
    testBrushes();
    testLayers();
    NSDictionary *roundTrip = [NSJSONSerialization JSONObjectWithData:exportNote(note, @"json")
                                                           options:0 error:NULL];
    CHECK([roundTrip isEqual:note]);
    NSString *md = utf8(exportNote(note, @"md"));
    CHECK([md hasPrefix:@"# Planning\n\nCafé"]);
    CHECK([md containsString:@"- [x] Send sketch\n- [ ] Print"]);
    CHECK([md containsString:@"![Canvas](data:image/png;base64,"]);
    CHECK([md containsString:@"\\<img"]);
    NSData *svg = exportNote(note, @"svg");
    CHECK([[[[NSXMLParser alloc] initWithData:svg] autorelease] parse]);
    CHECK([utf8(svg) containsString:@"<path"] && [utf8(svg) containsString:@"data:image/png"]);
    CHECK(![utf8(svg) containsString:@"file:///"]);
    NSData *pdf = exportNote(note, @"pdf");
    CHECK([pdf length] > 500 && !memcmp([pdf bytes], "%PDF-", 5));
    CHECK([note isEqual:roundTrip]);
    [note setObject:@"Private source" forKey:@"source"];
    [note setObject:[NSNumber numberWithBool:YES] forKey:@"shared"];
    [note setObject:sample(@"{\"source\":\"Recorder\",\"uri\":\"lumen-recording:private\"}") forKey:@"capture"];
    [note setObject:sample(@"[{\"ids\":[\"pen\"],\"text\":\"Private index\"}]") forKey:@"handwriting"];
    [photo setObject:@"file:///local" forKey:@"path"];
    CHECK([[NSJSONSerialization JSONObjectWithData:exportNote(note, @"json") options:0 error:NULL] isEqual:roundTrip]);

    image = picture(sample(@"{\"objects\":[{\"type\":\"ink\",\"width\":20,\"marker\":true,"
        "\"color\":\"#000000\",\"points\":[[0,0,0],[50,0,1],[100,0,1]]}]}"));
    center = cairo_image_surface_get_height(image)/2;
    CHECK(pixel(image, 18, center+6) == 0xffffff);
    unsigned shade = pixel(image, 90, center+6) & 255;
    CHECK(shade > 100 && shade < 220);
    cairo_surface_destroy(image);

    // Fineliner ignores pressure when drawing but the editable copy retains it.
    NSDictionary *fine = sample(@"{\"objects\":[{\"type\":\"ink\",\"width\":16,\"brush\":\"fineliner\","
        "\"color\":\"#000000\",\"points\":[[0,0,0],[50,0,0.5],[100,0,1]]}]}");
    image = picture(fine);
    center = cairo_image_surface_get_height(image)/2;
    CHECK(pixel(image, 25, center+6) == 0 && pixel(image, 95, center+6) == 0);
    CHECK(pixel(image, 25, center+9) == 0xffffff && pixel(image, 95, center+9) == 0xffffff);
    cairo_surface_destroy(image);
    CHECK([[NSJSONSerialization JSONObjectWithData:exportNote(fine, @"json") options:0 error:NULL] isEqual:fine]);

    // At equal pressure the side of the pencil casts a wider, textured mark.
    NSDictionary *pencil = sample(@"{\"objects\":[{\"type\":\"ink\",\"width\":8,\"brush\":\"pencil\","
        "\"color\":\"#000000\",\"points\":[[0,0,1,0,0],[30,0,1,0,0],[70,0,1,65,0],[100,0,1,65,0]]}]}");
    image = picture(pencil);
    center = cairo_image_surface_get_height(image)/2;
    CHECK(pixel(image, 23, center+6) == 0xffffff && pixel(image, 100, center+6) != 0xffffff);
    unsigned light = 0, dark = 255;
    for (int x=22; x<114; ++x) for (int y=center-3; y<center+3; ++y) {
        unsigned value = pixel(image,x,y) & 255;
        light = MAX(light,value); dark = MIN(dark,value);
    }
    CHECK(light < 200 && dark > 0 && light-dark > 32);
    cairo_surface_destroy(image);
    CHECK([exportNote(pencil, @"png") isEqual:exportNote(pencil, @"png")]);
    CHECK([[NSJSONSerialization JSONObjectWithData:exportNote(pencil, @"json") options:0 error:NULL] isEqual:pencil]);
    CHECK([utf8(exportNote(pencil, @"svg")) containsString:@"<path"]);
    CHECK(!LNExport(sample(@"{\"objects\":[{\"type\":\"ink\",\"brush\":\"pencil\","
        "\"points\":[[0,0,1,99,0]]}]}"), @"json", NULL));

    // One tilted nib at constant pressure. The second horizontal pass is
    // wider. Both ends taper and the editable record retains every tilt.
    NSMutableDictionary *fountain = sample(@"{\"objects\":[{\"type\":\"ink\",\"width\":20,"
        "\"color\":\"#000000\",\"brush\":\"fountain\",\"smoothing\":2,"
        "\"points\":[[0,0,1,-38,0],[50,0,1,-38,0],[100,0,1,65,0],[150,0,1,65,0]]}]}");
    image = picture(fountain);
    center = cairo_image_surface_get_height(image)/2;
    CHECK(pixel(image, 48, center+5) == 0xffffff && pixel(image, 138, center+5) == 0);
    cairo_surface_destroy(image);
    CHECK([[NSJSONSerialization JSONObjectWithData:exportNote(fountain, @"json") options:0 error:NULL] isEqual:fountain]);
    NSString *inkSVG = utf8(exportNote(fountain, @"svg"));
    CHECK([inkSVG containsString:@"<path"] && ![inkSVG containsString:@"<image"]);
    CHECK([exportNote(fountain, @"pdf") length] > 500);
    NSMutableDictionary *stroke = [[fountain objectForKey:@"objects"] firstObject];
    for (id invalid in [NSArray arrayWithObjects:@"1", [NSNull null], [NSNumber numberWithInt:-1],
                        [NSNumber numberWithDouble:1.5], [NSNumber numberWithInt:3], nil]) {
        [stroke setObject:invalid forKey:@"smoothing"];
        CHECK(!LNExport(fountain, @"json", NULL));
    }
    [stroke setObject:[NSNumber numberWithInt:0] forKey:@"smoothing"];
    CHECK([[NSJSONSerialization JSONObjectWithData:exportNote(fountain, @"json") options:0 error:NULL] isEqual:fountain]);

    // Recreate a huge IHDR and a corrupt payload without allocating a large bitmap.
    NSMutableData *huge = [[[NSMutableData alloc] initWithBase64EncodedString:[photo objectForKey:@"png"]
                                                                     options:0] autorelease];
    memset((char *)[huge mutableBytes] + 16, 0xff, 8);
    [photo setObject:[huge base64EncodedStringWithOptions:0] forKey:@"png"];
    CHECK(!LNExport(note, @"png", NULL));
    [photo setObject:@"iVBORw0KGgo=" forKey:@"png"];
    CHECK(!LNExport(note, @"md", NULL));
    [photo setObject:@"file:///not-a-picture" forKey:@"png"];
    NSError *error = nil;
    CHECK(!LNExport(note, @"svg", &error) && error);
    CHECK(!LNExport(arrow, @"html", NULL));
    CHECK(!LNExport(sample(@"{\"objects\":[{\"type\":\"ink\",\"points\":[[]]}]}"), @"png", NULL));
    CHECK(!LNExport(sample(@"{\"objects\":[{\"type\":\"rect\",\"w\":1e25}]}"), @"pdf", NULL));
    image = picture(sample(@"{\"objects\":[{\"type\":\"rect\",\"w\":100000,\"h\":500}]}"));
    CHECK(cairo_image_surface_get_width(image) <= 8192);
    cairo_surface_destroy(image);
    NSMutableDictionary *paper = sample(@"{\"objects\":[{\"type\":\"rect\",\"x\":0,\"y\":0,\"w\":60,\"h\":60}]}");
    for (NSString *style in [NSArray arrayWithObjects:@"grid", @"ruled", @"dots", nil]) {
        [paper setObject:style forKey:@"paper"];
        image = picture(paper);
        CHECK(pixel(image, 37, 37) != 0xffffff);
        CHECK((pixel(image, 37, 42) != 0xffffff) == [style isEqual:@"grid"]);
        CHECK((pixel(image, 42, 37) == 0xffffff) == [style isEqual:@"dots"]);
        cairo_surface_destroy(image);
    }
    NSDictionary *words = sample(@"{\"objects\":[{\"type\":\"text\",\"w\":48,\"text\":\"unbreakableword\"}]}");
    image = picture(words);
    CHECK(cairo_image_surface_get_width(image) <= 74 && cairo_image_surface_get_height(image) > 70);
    cairo_surface_destroy(image);
    CHECK([utf8(exportNote(words, @"md")) isEqual:@"unbreakableword\n\n"]);
    CHECK(!LNExport(sample(@"{\"objects\":[{}]}"), @"png", NULL));
    CHECK(!LNExport(sample(@"{\"objects\":[{\"type\":\"image\",\"png\":null}]}"), @"png", NULL));
    CHECK(!LNExport(sample(@"{\"objects\":[{\"type\":\"text\",\"text\":42}]}"), @"md", NULL));
    CHECK(!LNExport(sample(@"{\"objects\":[],\"title\":[]}"), @"md", NULL));
    NSDictionary *selection = sample(@"{\"objects\":[{\"type\":\"rect\",\"id\":\"visible\"},"
        "{\"type\":\"arrow\",\"from\":\"visible\",\"to\":\"hidden\"}]}");
    NSDictionary *exported = [NSJSONSerialization JSONObjectWithData:exportNote(selection, @"json") options:0 error:NULL];
    NSDictionary *line = [[exported objectForKey:@"objects"] lastObject];
    CHECK([[line objectForKey:@"from"] isEqual:@"visible"] && ![line objectForKey:@"to"]);
    NSMutableDictionary *diagram = sample(@"{\"objects\":[{\"type\":\"diamond\",\"id\":\"node\",\"w\":50,\"h\":50,"
        "\"sourceFrame\":\"private\",\"sourceInk\":{\"points\":[[1,2]]}},"
        "{\"type\":\"line\",\"from\":\"node\",\"w\":90,\"h\":20},"
        "{\"type\":\"arrow\",\"route\":\"elbow\",\"from\":\"node\",\"w\":75,\"h\":100}]}");
    NSArray *parts = [[NSJSONSerialization JSONObjectWithData:exportNote(diagram,@"json")
        options:0 error:NULL] objectForKey:@"objects"];
    CHECK(![[parts firstObject] objectForKey:@"sourceInk"] && ![[parts firstObject] objectForKey:@"sourceFrame"]);
    CHECK([[[parts objectAtIndex:1] objectForKey:@"from"] isEqual:@"node"]);
    CHECK([[[parts lastObject] objectForKey:@"route"] isEqual:@"elbow"]);
    CHECK([exportNote(diagram,@"pdf") length] && [exportNote(diagram,@"svg") length]);
    CHECK(!LNExport(sample(@"{\"objects\":[{\"type\":\"arrow\",\"route\":[]}] }"), @"json", NULL));

    // A multi-line node label stays centered inside the shape, rendered
    // without an AppKit session. Look for both lines well inside its outline.
    NSDictionary *label = sample(@"{\"objects\":[{\"type\":\"rect\",\"w\":180,\"h\":100,"
        "\"text\":\"Deposit funds and confirm\"}]}");
    image = picture(label);
    int cx = cairo_image_surface_get_width(image)/2, cy = cairo_image_surface_get_height(image)/2;
    int top = 0, bottom = 0;
    for (int y=cy-45; y<cy+45; y++) for (int x=cx-82; x<cx+82; x++) {
        if (pixel(image,x,y)==0xffffff) continue;
        CHECK(abs(x-cx)<=75 && abs(y-cy)<=26);
        if (y<cy-6) top++; else if (y>cy+6) bottom++;
    }
    CHECK(top>20 && bottom>20);
    cairo_surface_destroy(image);
    CHECK(![utf8(exportNote(label,@"svg")) containsString:@"<image"]);
    CHECK([exportNote(label,@"pdf") length]>500);

    // The return arrow's lane survives editable export and the line behind
    // its caption is covered. It resumes just outside the caption.
    NSDictionary *loop = sample(@"{\"objects\":[{\"type\":\"arrow\",\"track\":-80,\"h\":120,\"text\":\"Retry\"}]}");
    CHECK([[NSJSONSerialization JSONObjectWithData:exportNote(loop,@"json") options:0 error:NULL] isEqual:loop]);
    image = picture(loop);
    NSRect caption = LNDiagramLabelRect([[loop objectForKey:@"objects"] firstObject]);
    cx = LMSpace3+NSWidth(caption)/2;
    cy = LMSpace3+1+NSMidY(caption);    // margin and half the 2pt stroke
    CHECK(pixel(image,cx,cy-20)!=0xffffff && pixel(image,cx,cy-10)==0xffffff);
    cairo_surface_destroy(image);
    CHECK(!LNExport(sample(@"{\"objects\":[{\"type\":\"arrow\",\"track\":true}]}"),@"json",NULL));
    CHECK(!LNExport(sample(@"{\"objects\":[{\"type\":\"arrow\",\"track\":1e25}]}"),@"png",NULL));
    CHECK(!LNExport(sample(@"{\"objects\":[{\"type\":\"rect\",\"track\":40}]}"),@"pdf",NULL));
    [pool drain];
    puts("Notes export passed");
    return 0;
}
