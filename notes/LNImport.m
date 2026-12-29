// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNImport.h"
#import "../kit/LumenLoad.inc"
#import "../kit/LumenPhoto.h"
#include <poppler.h>
#include <archive.h>
#include <archive_entry.h>
#include <libxml/HTMLparser.h>
#include <libxml/parser.h>

enum {
    maxFile = 32 * 1024 * 1024, maxMarkup = 4 * 1024 * 1024,
    maxPages = 64, columns = 55, rows = 35, pageEdge = 1584
};

NSArray *LNImportExtensions(void) {
    return [@"pdf png jpg jpeg pptx odp html htm txt md markdown rst log csv json xml yaml yml toml m mm h c cc cpp hpp cs java kt swift rs go js jsx ts tsx css rb py sh sql php lua dart scala"
        componentsSeparatedByString:@" "];
}

static id refuse(LMDiskAsk *ask, NSString *reason) {
    [ask fail:EINVAL reason:reason];
    return nil;
}

static NSDictionary *picture(NSData *png, NSInteger w, NSInteger h) {
    if (![png length] || [png length] > maxFile || w<1 || h<1) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:[png base64EncodedStringWithOptions:0],@"png",
        [NSNumber numberWithInteger:w],@"w",[NSNumber numberWithInteger:h],@"h",nil];
}

static NSDictionary *photo(NSData *data) {
    const unsigned char *bytes=[data bytes];
    if ([data length]<26 || (memcmp(bytes,"\x89PNG\r\n\x1a\n",8) && memcmp(bytes,"\xff\xd8",2))) return nil;
    LMPhotoFacts facts=LMPhotoLook(data);
    if (facts.broken || facts.wide<1 || facts.high<1 || LMPhotoTooLarge(facts) ||
        (double)facts.wide*facts.high>48000000) return nil;
    NSBitmapImageRep *rep=LMPhotoUpright([NSBitmapImageRep imageRepWithData:data],facts.turn,2048);
    if (!rep || [rep pixelsWide]>2048 || [rep pixelsHigh]>2048) return nil;
    NSData *png=[rep representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]];
    NSMutableDictionary *page=[[picture(png,[rep pixelsWide],[rep pixelsHigh]) mutableCopy] autorelease];
    // The display copy can be downsampled. Keep the oriented source resolution
    // for measurements even when the original file is subsequently moved.
    [page setObject:[NSNumber numberWithLong:facts.wide] forKey:@"pixelWidth"];
    [page setObject:[NSNumber numberWithLong:facts.high] forKey:@"pixelHeight"];
    return page;
}

static cairo_status_t appendPNG(void *context, const unsigned char *bytes, unsigned length) {
    NSMutableData *png=context;
    if (length>maxFile-[png length]) return CAIRO_STATUS_WRITE_ERROR;
    [png appendBytes:bytes length:length];
    return CAIRO_STATUS_SUCCESS;
}

// Render from the read-only snapshot. Never open a PDF attachment, execute
// an action, look up a remote resource, or consult the path again.
static BOOL render(PopplerPage *page, NSMutableArray *pages, NSUInteger *left) {
    double w=0, h=0;
    poppler_page_get_size(page,&w,&h);
    if (!isfinite(w) || !isfinite(h) || w<1 || h<1 || MAX(w,h)>1000000) return NO;
    double factor=pageEdge/MAX(w,h);
    int width=ceil(w*factor), height=ceil(h*factor);
    cairo_surface_t *surface=cairo_image_surface_create(CAIRO_FORMAT_RGB24,width,height);
    cairo_t *cr=cairo_create(surface);
    cairo_set_source_rgb(cr,1,1,1);
    cairo_paint(cr);
    cairo_scale(cr,factor,factor);
    poppler_page_render(page,cr);
    BOOL ok=cairo_status(cr)==CAIRO_STATUS_SUCCESS;
    cairo_destroy(cr);
    NSMutableData *png=[NSMutableData data];
    ok=ok && cairo_surface_write_to_png_stream(surface,appendPNG,png)==CAIRO_STATUS_SUCCESS;
    cairo_surface_destroy(surface);
    if (!ok || ![png length] || [png length]>*left) return NO;
    *left-=[png length];
    [pages addObject:picture(png,width,height)];
    return YES;
}

static BOOL pdf(NSData *data, NSMutableArray *pages, LMDiskAsk *ask) {
    GBytes *bytes=g_bytes_new_static([data bytes],[data length]);
    PopplerDocument *doc=poppler_document_new_from_bytes(bytes,NULL,NULL);
    g_bytes_unref(bytes);
    if (!doc) return NO;
    int count=poppler_document_get_n_pages(doc);
    BOOL ok=count>0 && count<=maxPages;
    NSUInteger left=maxFile;
    for (int i=0;ok && i<count && ![ask isCancelled];i++) {
        NSAutoreleasePool *pool=[NSAutoreleasePool new];
        PopplerPage *page=poppler_document_get_page(doc,i);
        ok=page && render(page,pages,&left);
        if (page) g_object_unref(page);
        [pool drain];
    }
    g_object_unref(doc);
    return ok && ![ask isCancelled];
}

static NSString *trim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

// Break prose at a word where possible and hard-wrap long identifiers at
// grapheme boundaries. Expand tabs before counting display columns. Build
// one substring per line instead of one temporary object per character.
static BOOL paginate(NSString *text, NSMutableArray *pages, BOOL prose) {
    if ([text length]>columns*rows*maxPages*2 || ![trim(text) length]) return NO;
    NSMutableString *page=[NSMutableString string];
    text=[[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSUInteger line=0;
    for (NSUInteger start=0;start<[text length];) {
        if (line) [page appendString:@"\n"];
        NSUInteger column=0, lastGap=NSNotFound, i=start, run=start;
        NSUInteger breakAt=0;
        BOOL forcePage=NO;
        while (i<[text length]) {
            unichar c=[text characterAtIndex:i];
            if (c=='\n' || c=='\f') { forcePage=c=='\f'; break; }
            if (c<32 && c!='\t') return NO;
            if (prose && c==' ' && i>start) {
                lastGap=i;
                breakAt=[page length]+i-run;
            }
            NSRange range=[text rangeOfComposedCharacterSequenceAtIndex:i];
            gunichar scalar=c;
            if (c>=0xd800 && c<=0xdfff) {
                const char *sequence=[[text substringWithRange:range] UTF8String];
                if (!sequence) return NO;
                scalar=g_utf8_get_char(sequence);
            }
            NSUInteger width=c=='\t' ? 4-column%4 : (g_unichar_iswide(scalar) ? 2 : 1);
            if (column+width>columns) {
                if (lastGap!=NSNotFound) i=lastGap;
                break;
            }
            if (c=='\t') {
                [page appendString:[text substringWithRange:NSMakeRange(run,i-run)]];
                [page appendString:[@"    " substringToIndex:width]];
                run=NSMaxRange(range);
            }
            i=NSMaxRange(range);
            column+=width;
        }
        if (i>=run) [page appendString:[text substringWithRange:NSMakeRange(run,i-run)]];
        else [page deleteCharactersInRange:NSMakeRange(breakAt,[page length]-breakAt)];
        if (i<[text length] && ([text characterAtIndex:i]=='\n' || forcePage || lastGap==i)) i++;
        start=i;
        if (++line==rows || forcePage || start==[text length]) {
            if ([pages count]>=maxPages) return NO;
            [pages addObject:[NSDictionary dictionaryWithObject:[NSString stringWithString:page] forKey:@"text"]];
            [page setString:@""];
            line=0;
        }
    }
    return YES;
}

static BOOL named(xmlNodePtr node,const char *name) {
    return node && node->type==XML_ELEMENT_NODE && xmlStrEqual(node->name,BAD_CAST name);
}
static xmlNodePtr findNode(xmlNodePtr node, const char *name) {
    for (;node;node=node->next) {
        if (named(node,name)) return node;
        if (node->type!=XML_ELEMENT_NODE) continue;
        xmlNodePtr found=findNode(node->children,name);
        if (found) return found;
    }
    return NULL;
}
static NSString *attribute(xmlNodePtr node, const char *name) {
    xmlChar *s=xmlGetProp(node,BAD_CAST name);
    if (!s) return nil;
    NSString *result=[NSString stringWithUTF8String:(const char *)s];
    xmlFree(s);
    return result;
}

// Collect text only. No browser, external entities, CSS, images or scripts.
static void collect(xmlNodePtr node, NSMutableString *out, BOOL slide) {
    for (;node;node=node->next) {
        if (node->type==XML_TEXT_NODE && node->content) {
            NSString *part=[NSString stringWithUTF8String:(const char *)node->content];
            if ([part length] && (!slide || [trim(part) length])) [out appendString:part];
        }
        if (node->type!=XML_ELEMENT_NODE || named(node,"script") || named(node,"style") ||
            named(node,"template") || named(node,"form") || named(node,"nav") ||
            named(node,"noscript") || named(node,"iframe") || named(node,"notes") ||
            xmlHasProp(node,BAD_CAST "hidden")) continue;
        BOOL block=named(node,"p") || named(node,"div") || named(node,"li") || named(node,"h") ||
            named(node,"br") || named(node,"tr") || named(node,"line-break") ||
            (node->name[0]=='h' && node->name[1]>='1' && node->name[1]<='6');
        if (block && [out length] && ![out hasSuffix:@"\n"]) [out appendString:@"\n"];
        collect(node->children,out,slide);
        if (block && ![out hasSuffix:@"\n"]) [out appendString:@"\n"];
    }
}

// Use the same boundary for a supplied clip and a saved page's canonical
// address. Only a plain web destination can be recorded. No userinfo,
// scheme-relative paths, escaped control characters or browser backslashes.
static NSString *webHost(NSString *url) {
    if (![url isKindOfClass:[NSString class]] || ![url length] || [url length]>4096 ||
        [url rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length ||
        [url rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length) return nil;
    NSString *decoded=[url stringByRemovingPercentEncoding];
    if (![decoded length] || [decoded containsString:@"\\"] || [url containsString:@"%00"] ||
        [decoded rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length) return nil;
    GUri *uri=g_uri_parse([url UTF8String],G_URI_FLAGS_NONE,NULL);
    if (!uri) return nil;
    const char *scheme=g_uri_get_scheme(uri), *name=g_uri_get_host(uri);
    NSString *host=nil;
    if (scheme && name && *name && !g_uri_get_userinfo(uri) &&
        (!g_ascii_strcasecmp(scheme,"https") || !g_ascii_strcasecmp(scheme,"http"))) {
        NSString *value=[NSString stringWithUTF8String:name];
        if (![value rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"@/?# %"]].length)
            host=value;
    }
    g_uri_unref(uri);
    return host;
}

NSDictionary *LNArticle(NSString *title, NSString *text, NSString *url) {
    NSString *host=webHost(url);
    if (!host || (title && ![title isKindOfClass:[NSString class]]) || [title length]>255 ||
        (title && [title rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length) ||
        ![text isKindOfClass:[NSString class]]) return nil;
    NSMutableArray *pages=[NSMutableArray array];
    if (!paginate(text,pages,YES)) return nil;
    title=trim(title);
    NSDictionary *meta=[NSDictionary dictionaryWithObjectsAndKeys:@"Web article",@"source",url,@"url",
        [NSNumber numberWithDouble:[[NSDate date] timeIntervalSince1970]],@"time",nil];
    return [NSDictionary dictionaryWithObjectsAndKeys:[title length] ? title : host,@"title",
        @"article",@"kind",meta,@"capture",pages,@"pages",nil];
}

static BOOL article(NSData *data, NSMutableArray *pages, NSMutableDictionary *meta) {
    if ([data length]>maxMarkup) return NO;
    xmlDocPtr doc=htmlReadMemory([data bytes],[data length],NULL,"UTF-8",
        HTML_PARSE_NOERROR | HTML_PARSE_NOWARNING | HTML_PARSE_NONET);
    if (!doc) return NO;
    xmlNodePtr root=xmlDocGetRootElement(doc), head=findNode(root,"head");
    for (xmlNodePtr node=head ? head->children : NULL;node;node=node->next) {
        if (!named(node,"link") || ![[attribute(node,"rel") lowercaseString] isEqual:@"canonical"]) continue;
        NSString *url=attribute(node,"href");
        if (webHost(url)) [meta setObject:url forKey:@"url"];
    }
    xmlNodePtr content=findNode(root,"article") ?: findNode(root,"main") ?: findNode(root,"body");
    NSMutableString *text=[NSMutableString string];
    if (content) collect(content->children,text,NO);
    xmlFreeDoc(doc);
    return paginate(trim(text),pages,YES);
}

// Extract only slide XML, never files, embedded objects or relationships to
// external resources. Bound the expanded bytes independently of the archive.
static NSDictionary *parts(NSData *data, BOOL odp, LMDiskAsk *ask) {
    struct archive *archive=archive_read_new();
    archive_read_support_format_zip(archive);
    BOOL ok=archive_read_open_memory(archive,[data bytes],[data length])==ARCHIVE_OK;
    struct archive_entry *entry;
    NSMutableDictionary *found=[NSMutableDictionary dictionary];
    NSUInteger remaining=maxMarkup, entries=0;
    while (ok && ![ask isCancelled]) {
        int status=archive_read_next_header(archive,&entry);
        if (status==ARCHIVE_EOF) break;
        if (status!=ARCHIVE_OK || ++entries>4096) { ok=NO; break; }
        const char *path=archive_entry_pathname_utf8(entry);
        if (!path || archive_entry_filetype(entry)!=AE_IFREG) continue;
        NSString *name=[NSString stringWithUTF8String:path];
        if (odp ? ![name isEqual:@"content.xml"] :
            !([name isEqual:@"ppt/presentation.xml"] || [name isEqual:@"ppt/_rels/presentation.xml.rels"] ||
            ([name hasPrefix:@"ppt/slides/slide"] && [name hasSuffix:@".xml"]))) continue;
        if ([found objectForKey:name] || [found count]>maxPages+2) { ok=NO; break; }
        NSMutableData *part=[NSMutableData data];
        unsigned char buffer[16384];
        for (;;) {
            la_ssize_t size=archive_read_data(archive,buffer,sizeof(buffer));
            if (!size) break;
            if (size<0 || (NSUInteger)size>remaining || [ask isCancelled]) { ok=NO; break; }
            [part appendBytes:buffer length:size]; remaining-=size;
        }
        [found setObject:part forKey:name];
    }
    archive_read_free(archive);
    return ok && ![ask isCancelled] ? found : nil;
}

static xmlDocPtr xmlPart(NSDictionary *parts, NSString *name) {
    NSData *data=name ? [parts objectForKey:name] : nil;
    if (![data length]) return NULL;
    xmlDocPtr doc=xmlReadMemory([data bytes],[data length],NULL,NULL,
        XML_PARSE_NO_XXE | XML_PARSE_NOERROR | XML_PARSE_NOWARNING);
    if (doc && (doc->intSubset || doc->extSubset)) { xmlFreeDoc(doc); return NULL; }
    return doc;
}

static BOOL transcript(xmlNodePtr slide, NSMutableArray *pages) {
    NSMutableString *text=[NSMutableString string];
    collect(slide->children,text,YES);
    if (![trim(text) length]) {
        [pages addObject:[NSDictionary dictionaryWithObject:@"Slide without text. Import a PDF to see the artwork." forKey:@"text"]];
        return [pages count]<=maxPages;
    }
    return paginate(trim(text),pages,YES);
}

static BOOL slides(NSData *data, BOOL odp, NSMutableArray *pages, LMDiskAsk *ask) {
    NSDictionary *files=parts(data,odp,ask);
    xmlDocPtr doc=xmlPart(files,odp ? @"content.xml" : @"ppt/presentation.xml");
    if (!doc) return NO;
    xmlNodePtr list=findNode(xmlDocGetRootElement(doc),odp ? "presentation" : "sldIdLst");
    NSMutableDictionary *links=[NSMutableDictionary dictionary];
    if (!odp) {
        // Follow the deck's explicit order. slide10.xml may be the first
        // slide, and deleted slides can still exist in the archive.
        xmlDocPtr rels=xmlPart(files,@"ppt/_rels/presentation.xml.rels");
        xmlNodePtr root=rels ? xmlDocGetRootElement(rels) : NULL;
        for (xmlNodePtr link=root ? root->children : NULL;link;link=link->next) {
            if (!named(link,"Relationship")) continue;
            NSString *key=attribute(link,"Id"), *target=attribute(link,"Target");
            if ([target hasPrefix:@"slides/slide"]) target=[@"ppt/" stringByAppendingString:target];
            else if ([target hasPrefix:@"/ppt/slides/slide"]) target=[target substringFromIndex:1];
            else continue;
            if (key && ![attribute(link,"TargetMode") isEqual:@"External"]) [links setObject:target forKey:key];
        }
        xmlFreeDoc(rels);
    }
    BOOL ok=YES;
    for (xmlNodePtr node=list ? list->children : NULL;ok && node;node=node->next) {
        if ([ask isCancelled]) { ok=NO; break; }
        if (odp) {
            if (named(node,"page")) ok=transcript(node,pages);
        } else if (named(node,"sldId")) {
            NSString *key=nil;
            for (xmlAttrPtr prop=node->properties;prop;prop=prop->next) {
                if (prop->ns && xmlStrEqual(prop->name,BAD_CAST "id") && prop->children && prop->children->content)
                    key=[NSString stringWithUTF8String:(const char *)prop->children->content];
            }
            xmlDocPtr slide=xmlPart(files,key ? [links objectForKey:key] : nil);
            xmlNodePtr content=slide ? findNode(xmlDocGetRootElement(slide),"spTree") : NULL;
            ok=content && transcript(content,pages);
            xmlFreeDoc(slide);
        }
    }
    xmlFreeDoc(doc);
    return ok && [pages count];
}

// Read only local Git metadata. Do not run commands or interpret repository
// configuration. A missing or unusual layout simply omits the revision.
static NSString *gitFile(int dir, NSString *path, size_t limit) {
    int fd=dup(dir);
    for (NSString *part in [path pathComponents]) {
        if (fd<0) return nil;
        if ([part isEqual:@".."] || [part isEqual:@"/"]) { close(fd); return nil; }
        int child=openat(fd,[part fileSystemRepresentation],O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW);
        close(fd);
        fd=child;
    }
    if (fd<0) return nil;
    struct stat st;
    NSString *result=nil;
    if (!fstat(fd,&st) && S_ISREG(st.st_mode) && st.st_size>0 && (size_t)st.st_size<=limit) {
        NSMutableData *bytes=[NSMutableData dataWithLength:st.st_size];
        if (read(fd,[bytes mutableBytes],st.st_size)==st.st_size)
            result=trim([[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] autorelease]);
    }
    close(fd);
    return result;
}

static NSString *revision(NSString *path, LMDiskAsk *ask) {
    NSString *dir=[path stringByDeletingLastPathComponent];
    for (int i=0;i<32 && [dir length]>1 && ![ask isCancelled];i++,dir=[dir stringByDeletingLastPathComponent]) {
        int git=open([[dir stringByAppendingPathComponent:@".git"] fileSystemRepresentation],
            O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW|O_RDONLY);
        if (git<0) {
            if (errno==ENOENT) continue;
            return nil;
        }
        NSString *head=gitFile(git,@"HEAD",1024);
        if ([head hasPrefix:@"ref: refs/heads/"]) {
            NSString *ref=[head substringFromIndex:5];
            head=gitFile(git,ref,128);
            if (!head) {
                NSString *ending=[@" " stringByAppendingString:ref];
                for (NSString *line in [gitFile(git,@"packed-refs",262144) componentsSeparatedByString:@"\n"])
                    if ([line hasSuffix:ending]) { head=[line substringToIndex:[line length]-[ending length]]; break; }
            }
        }
        close(git);
        if ([head length]!=40 && [head length]!=64) return nil;
        NSCharacterSet *hex=[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"];
        return [head rangeOfCharacterFromSet:[hex invertedSet]].length ? nil : head;
    }
    return nil;
}

id LNImportDocument(NSString *path, id context, LMDiskAsk *ask) {
    NSString *extension=[[path pathExtension] lowercaseString];
    if (![path isAbsolutePath] || ![LNImportExtensions() containsObject:extension])
        return refuse(ask,@"Choose a PDF, picture, slide deck, saved article or text file.");
    NSData *data=LMLoadBytes(path,[NSNumber numberWithUnsignedInteger:maxFile],ask);
    if (!data || [ask isCancelled]) return nil;
    NSString *kind, *source;
    NSMutableArray *pages=[NSMutableArray array];
    NSMutableDictionary *meta=[NSMutableDictionary dictionary];
    if ([extension isEqual:@"pdf"]) {
        kind=@"pdf"; source=@"PDF";
        if (!pdf(data,pages,ask))
            return refuse(ask,@"Choose an unlocked PDF of up to 64 pages, or export a smaller range.");
    } else if ([extension isEqual:@"png"] || [extension isEqual:@"jpg"] || [extension isEqual:@"jpeg"]) {
        kind=@"image"; source=@"Picture";
        NSDictionary *page=photo(data);
        if (!page) return refuse(ask,@"Choose a readable JPEG or PNG of up to 48 megapixels.");
        [pages addObject:page];
    } else if ([extension isEqual:@"html"] || [extension isEqual:@"htm"]) {
        kind=@"article"; source=@"Saved article";
        if (!article(data,pages,meta)) return refuse(ask,@"Choose a saved HTML article with readable text.");
    } else if ([extension isEqual:@"odp"] || [extension isEqual:@"pptx"]) {
        kind=@"slides"; source=@"Slide text";
        if (!slides(data,[extension isEqual:@"odp"],pages,ask))
            return refuse(ask,@"Choose a smaller slide deck, or export it as PDF to preserve the layout.");
    } else {
        BOOL code=![[@"txt md markdown rst log csv" componentsSeparatedByString:@" "] containsObject:extension];
        kind=code ? @"code" : @"text"; source=code ? @"Source code" : @"Text";
        NSString *text=[data length]<=maxMarkup ? [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] : nil;
        if (!paginate(text,pages,!code)) return refuse(ask,@"Choose UTF-8 text that fits on up to 64 pages.");
        NSString *sha=code ? revision(path,ask) : nil;
        if (sha) [meta setObject:sha forKey:@"revision"];
    }
    if ([ask isCancelled]) return nil;
    [meta setObject:source forKey:@"source"];
    [meta setObject:[NSNumber numberWithDouble:[[NSDate date] timeIntervalSince1970]] forKey:@"time"];
    [meta setObject:[[NSURL fileURLWithPath:path] absoluteString] forKey:@"uri"];
    NSString *title=[[path lastPathComponent] stringByDeletingPathExtension];
    return [NSDictionary dictionaryWithObjectsAndKeys:title,@"title",kind,@"kind",meta,@"capture",pages,@"pages",nil];
}
