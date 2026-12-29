// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNImport.h"
#include <archive.h>
#include <archive_entry.h>
#include <cairo-pdf.h>
#include <assert.h>

static NSString *folder;

static NSData *data(NSString *s) {
    return [s dataUsingEncoding:NSUTF8StringEncoding];
}

static NSDictionary *readImport(NSString *name, NSData *bytes, BOOL expected) {
    NSString *path=[folder stringByAppendingPathComponent:name];
    assert([bytes writeToFile:path atomically:YES]);
    LMLoad *load=[LMLoad open:path work:LNImportDocument context:nil in:nil target:nil action:NULL];
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:10];
    while (![load isFinished] && [deadline timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.015]];
    assert([load isFinished]);
    NSDictionary *result=[load result];
    if (expected && !result) NSLog(@"%@ failed: %@",name,[load failureMessage]);
    assert(expected ? (result && [[result objectForKey:@"pages"] count]) : (!result && [load failureCode]));
    // Keep the input intact. The result can be used after the original goes away.
    assert([[NSData dataWithContentsOfFile:path] isEqual:bytes]);
    assert([[NSFileManager defaultManager] removeItemAtPath:path error:NULL]);
    if (result) {
        assert([NSJSONSerialization isValidJSONObject:result]);
        NSString *uri=[[result objectForKey:@"capture"] objectForKey:@"uri"];
        assert([[[NSURL URLWithString:uri] path] isEqual:path]);
    }
    return result;
}

static NSString *firstText(NSDictionary *result) {
    return [[[result objectForKey:@"pages"] firstObject] objectForKey:@"text"];
}

static NSData *deck(NSDictionary *files) {
    struct archive *out=archive_write_new();
    NSMutableData *result=[NSMutableData dataWithLength:65536];
    size_t length;
    archive_write_set_format_zip(out);
    assert(archive_write_open_memory(out,[result mutableBytes],[result length],&length)==ARCHIVE_OK);
    for (NSString *key in files) {
        NSData *content=data([files objectForKey:key]);
        struct archive_entry *entry=archive_entry_new();
        archive_entry_set_pathname(entry,[key UTF8String]);
        archive_entry_set_filetype(entry,AE_IFREG);
        archive_entry_set_size(entry,[content length]);
        assert(archive_write_header(out,entry)==ARCHIVE_OK);
        assert(archive_write_data(out,[content bytes],[content length])==(long)[content length]);
        archive_entry_free(entry);
    }
    assert(archive_write_close(out)==ARCHIVE_OK);
    archive_write_free(out);
    [result setLength:length];
    return result;
}

static void presentations(void) {
    NSString *xml=@"<office xmlns:draw='urn:draw' xmlns:text='urn:text'><presentation>"
        "<draw:page><text:p>Agenda</text:p><notes><text:p>Secret speaker notes</text:p></notes></draw:page>"
        "<draw:page><text:p>Next steps</text:p></draw:page></presentation></office>";
    NSDictionary *slides=readImport(@"Pitch.odp",deck([NSDictionary dictionaryWithObject:xml forKey:@"content.xml"]),YES);
    assert([[slides objectForKey:@"pages"] count]==2 && [firstText(slides) isEqual:@"Agenda"]);
    NSDictionary *files=[NSDictionary dictionaryWithObjectsAndKeys:
        @"<presentation xmlns:r='urn:rel'><sldIdLst><sldId id='25' r:id='two'/><sldId id='8' r:id='one'/></sldIdLst></presentation>",@"ppt/presentation.xml",
        @"<Relationships><Relationship Id='one' Target='slides/slide1.xml'/><Relationship Id='two' Target='slides/slide2.xml'/></Relationships>",@"ppt/_rels/presentation.xml.rels",
        @"<spTree><p><t>Second</t></p></spTree>",@"ppt/slides/slide1.xml",
        @"<spTree><p><t>First</t></p></spTree>",@"ppt/slides/slide2.xml",
        @"<spTree><p><t>Removed</t></p></spTree>",@"ppt/slides/slide3.xml",nil];
    slides=readImport(@"Order.pptx",deck(files),YES);
    assert([[slides objectForKey:@"pages"] count]==2 && [firstText(slides) isEqual:@"First"]);
    readImport(@"Broken.odp",data(@"Not a slide deck."),NO);
    xml=@"<!DOCTYPE a [<!ENTITY a SYSTEM 'file:///tmp/hidden'>]><presentation><page>&a;</page></presentation>";
    readImport(@"Unsafe.odp",deck([NSDictionary dictionaryWithObject:xml forKey:@"content.xml"]),NO);
}

static cairo_status_t append(void *buffer,const unsigned char *bytes,unsigned length) {
    [(NSMutableData *)buffer appendBytes:bytes length:length];
    return CAIRO_STATUS_SUCCESS;
}

static NSData *document(int count) {
    NSMutableData *file=[NSMutableData data];
    cairo_surface_t *surface=cairo_pdf_surface_create_for_stream(append,file,600,800);
    cairo_t *cr=cairo_create(surface);
    for (int i=0;i<count;i++) {
        if (i==1) cairo_pdf_surface_set_size(surface,800,600);
        cairo_move_to(cr,50,50);
        cairo_show_text(cr,"Field notes");
        cairo_show_page(cr);
    }
    cairo_destroy(cr);
    cairo_surface_destroy(surface);
    return file;
}

static void images(void) {
    NSArray *pages=[readImport(@"Field notes.pdf",document(2),YES) objectForKey:@"pages"];
    assert([pages count]==2);
    assert([[[pages firstObject] objectForKey:@"h"] intValue]==1584);
    assert([[[pages lastObject] objectForKey:@"w"] intValue]==1584);
    NSString *png=[[pages lastObject] objectForKey:@"png"];
    NSData *picture=[[[NSData alloc] initWithBase64EncodedString:png options:0] autorelease];
    readImport(@"Screen.png",picture,YES);
    NSBitmapImageRep *image=[NSBitmapImageRep imageRepWithData:picture];
    NSData *jpeg=[image representationUsingType:NSJPEGFileType properties:[NSDictionary dictionary]];
    readImport(@"Photo.jpg",jpeg,YES);
    // EXIF orientation 6, a landscape camera frame held upright.
    unsigned char exif[]={0xff,0xe1,0,34,'E','x','i','f',0,0,'I','I',42,0,8,0,0,0,
        1,0,0x12,1,3,0,1,0,0,0,6,0,0,0,0,0,0,0};
    NSMutableData *rotated=[NSMutableData dataWithData:jpeg];
    [rotated replaceBytesInRange:NSMakeRange(2,0) withBytes:exif length:sizeof(exif)];
    NSDictionary *upright=[[readImport(@"Portrait.jpeg",rotated,YES) objectForKey:@"pages"] firstObject];
    assert([[upright objectForKey:@"h"] intValue]==1584 && [[upright objectForKey:@"w"] intValue]==1188);
    NSMutableData *huge=[NSMutableData dataWithData:picture];
    memset((unsigned char *)[huge mutableBytes]+16,255,8);
    readImport(@"Oversized.png",huge,NO);
    readImport(@"Too long.pdf",document(65),NO);
    readImport(@"Broken.pdf",data(@"%PDF-1.3\n"),NO);
    readImport(@"Broken.jpg",data(@"Nonsense"),NO);
}

static void clips(void) {
    NSString *url=@"https://example.org/notes%20page?chapter=1#start";
    NSDictionary *clip=LNArticle(@"  Hiking   ",@"Text from the browser",url);
    assert([firstText(clip) isEqual:@"Text from the browser"]);
    assert([[clip objectForKey:@"title"] isEqual:@"Hiking"]);
    assert([[[clip objectForKey:@"capture"] objectForKey:@"url"] isEqual:url]);
    assert(![[clip objectForKey:@"capture"] objectForKey:@"uri"]);
    assert([[LNArticle(nil,@"Line",@"http://example.org") objectForKey:@"title"] isEqual:@"example.org"]);
    assert(!LNArticle(@"Title",@" ",url));
    assert(!LNArticle(@"Title\nSecond line",@"Text",url));
    for (NSString *bad in [NSArray arrayWithObjects:@"file:///private", @"javascript:void(0)",@"https://",
        @"https://name:password@example.org",@"https://name@example.org",@"https://@example.org",
        @"https://example.org/%00",@"https://example.org/%0a",@"https://example.org/foo bar",
        @"https://example.org\\@other.org",@"//example.org",@"https://ex%40ample.org",
        @"https://example.org:99999",nil])
        assert(!LNArticle(@"Title",@"Text",bad));
}

static void writing(void) {
    NSString *article=@"<html><head><link rel='canonical' href='https://example.org/notes'></head>"
        "<body><nav>Menu</nav><article><h1>Trail</h1><script>Secret</script><p>Sky &amp; mountain.</p></article></body></html>";
    NSDictionary *result=readImport(@"Trail #2.html",data(article),YES);
    assert([firstText(result) isEqual:@"Trail\nSky & mountain."]);
    assert([[[result objectForKey:@"capture"] objectForKey:@"url"] isEqual:@"https://example.org/notes"]);
    NSString *javascript=[article stringByReplacingOccurrencesOfString:@"https://example.org/notes" withString:@"javascript:bad"];
    result=readImport(@"Untrusted.htm",data(javascript),YES);
    assert(![[result objectForKey:@"capture"] objectForKey:@"url"]);
    NSString *git=[folder stringByAppendingPathComponent:@".git"];
    assert([[NSFileManager defaultManager] createDirectoryAtPath:[git stringByAppendingPathComponent:@"refs/heads"]
        withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSString *sha=@"abcdef1234567890abcdef1234567890abcdef12";
    assert([data(@"ref: refs/heads/main\n") writeToFile:[git stringByAppendingPathComponent:@"HEAD"] atomically:YES]);
    assert([data(sha) writeToFile:[git stringByAppendingPathComponent:@"refs/heads/main"] atomically:YES]);
    result=readImport(@"Code.m",data(@"void run() {\r\n\twork();\r\n}\r\n"),YES);
    assert([firstText(result) isEqual:@"void run() {\n    work();\n}"]);
    assert([[[result objectForKey:@"capture"] objectForKey:@"revision"] isEqual:sha]);
    NSMutableString *text=[NSMutableString string];
    for (int i=0;i<36;i++) [text appendString:@"Writing\n"];
    result=readImport(@"Notes.txt",data(text),YES);
    assert([[result objectForKey:@"pages"] count]==2);
    assert([[[[result objectForKey:@"pages"] lastObject] objectForKey:@"text"] isEqual:@"Writing"]);
    NSString *unicode=@"Café 🏔️ — 山の中";
    assert([firstText(readImport(@"Unicode.txt",data(unicode),YES)) isEqual:unicode]);
    result=readImport(@"Tabs.py",data(@"a\tb\tc\t\td"),YES);
    assert([firstText(result) isEqual:@"a   b   c       d"]);
    result=readImport(@"Wrap.md",data(@"At the edge of the forest you can look across the plateau."),YES);
    assert([firstText(result) hasSuffix:@"the\nplateau."]);
    NSString *wide=[@"" stringByPaddingToLength:55 withString:@"a" startingAtIndex:0];
    result=readImport(@"Wrap.c",data([wide stringByAppendingString:@"b"]),YES);
    assert([firstText(result) isEqual:[wide stringByAppendingString:@"\nb"]]);
    readImport(@"Blank.txt",data(@"   "),NO);
    readImport(@"Binary.txt",[NSData dataWithBytes:"test\0bad" length:8],NO);
    readImport(@"Unknown.xyz",data(@"Unsupported format"),NO);
}

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    folder=[NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    assert([[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL]);
    writing(); clips(); presentations(); images();
    assert([[NSFileManager defaultManager] removeItemAtPath:folder error:NULL]);
    [pool drain];
    puts("Notes imported PDF, PNG, JPEG, articles, code and slide text, and rejected invalid documents.");
    return 0;
}
