// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNCapture.h"
#import "LNLibrary.h"
#import "LNGeometry.h"
#import "LNDiagram.h"
#import "LNRecording.h"
#import <cairo.h>
#include <arpa/inet.h>

typedef struct { const unsigned char *bytes; NSUInteger left; } LNBytes;
static cairo_status_t consume(void *context, unsigned char *out, unsigned int count) {
    LNBytes *data = context;
    if (count > data->left) return CAIRO_STATUS_READ_ERROR;
    memcpy(out,data->bytes,count);
    data->bytes += count; data->left -= count;
    return CAIRO_STATUS_SUCCESS;
}
static NSSize picture(NSString *png, BOOL verify, NSMutableDictionary *item) {
    if (![png isKindOfClass:[NSString class]] || [png length]<32 || [png length]>22369624) return NSZeroSize;
    NSData *data = [[[NSData alloc] initWithBase64EncodedString:verify ? png : [png substringToIndex:32]
                                                        options:0] autorelease];
    if ([data length]<24 || [data length]>16*1024*1024 || memcmp([data bytes],"\x89PNG\r\n\x1a\n",8)) return NSZeroSize;
    uint32_t dimensions[2];
    [data getBytes:dimensions range:NSMakeRange(16,8)];
    unsigned w=ntohl(dimensions[0]), h=ntohl(dimensions[1]);
    if (!w || !h || w>16384 || h>16384 || w*h>24000000) return NSZeroSize;
    if (verify) {
        LNBytes stream = {[data bytes],[data length]};
        cairo_surface_t *surface = cairo_image_surface_create_from_png_stream(consume,&stream);
        BOOL ok = cairo_surface_status(surface)==CAIRO_STATUS_SUCCESS &&
            cairo_image_surface_get_width(surface)==w && cairo_image_surface_get_height(surface)==h;
        cairo_surface_destroy(surface);
        if (!ok) return NSZeroSize;
    }
    [item setObject:[NSNumber numberWithUnsignedInt:w] forKey:@"pixelWidth"];
    [item setObject:[NSNumber numberWithUnsignedInt:h] forKey:@"pixelHeight"];
    CGFloat scale = MIN(1.,900./w);
    return NSMakeSize(w*scale,h*scale);
}

NSString *LNCaptureDestination(NSString *uri) {
    if (![uri isKindOfClass:[NSString class]] || [uri length]>8192) return nil;
    if (LNIsRecordingURI(uri)) return uri;
    NSString *prefix = @"lumen-mail://message/";
    BOOL file = [uri hasPrefix:@"file:///"];
    if (!file && ![uri hasPrefix:prefix]) return nil;
    NSString *raw = [uri substringFromIndex:file ? 7 : [prefix length]];
    if ((!file && [raw containsString:@"/"]) || [raw containsString:@"?"] || [raw containsString:@"#"]) return nil;
    // GNUstep can truncate a percent-decoded path at an embedded NUL.
    if ([raw containsString:@"%00"]) return nil;
    NSString *value = [raw stringByRemovingPercentEncoding];
    if (![value length] || [value rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length) return nil;
    if (file) return [value hasPrefix:@"//"] ? nil : value;
    return [value hasPrefix:@"-"] ? nil : value;
}

BOOL LNValidCapture(NSDictionary *request) {
    id agent=[request objectForKey:@"agent"];
    if (![[request objectForKey:@"action"] isEqual:@"capture"] ||
        (agent && (![agent isKindOfClass:[NSNumber class]] || [agent boolValue]))) return NO;
    NSArray *fields=[@"action agent kind title source text uri png" componentsSeparatedByString:@" "];
    for (id key in request) if (![fields containsObject:key]) return NO;
    id kind=[request objectForKey:@"kind"], title=[request objectForKey:@"title"];
    id source=[request objectForKey:@"source"], uri=[request objectForKey:@"uri"];
    id text=[request objectForKey:@"text"], png=[request objectForKey:@"png"];
    if ((title && !LNDiagramLabel(title,200)) || (source && !LNDiagramLabel(source,512))) return NO;
    if ([kind isEqual:@"image"]) return !uri && !text && picture(png,YES,nil).width>0;
    if (png) return NO;
    if (text && (![text isKindOfClass:[NSString class]] || [text length]>65536 ||
        ![[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length] ||
        [text rangeOfString:[NSString stringWithFormat:@"%C",(unichar)0]].length)) return NO;
    if ([kind isEqual:@"reference"]) return title && source && LNCaptureDestination(uri);
    if (uri) return NO;
    if ([kind isEqual:@"text"]) return text!=nil;
    return !text && ([kind isEqual:@"quick"] || [kind isEqual:@"clipboard"]);
}

NSDictionary *LNInboxCapture(NSDictionary *request) {
    NSString *text=[request objectForKey:@"text"], *png=[request objectForKey:@"png"];
    NSString *uri=[request objectForKey:@"uri"], *title=[request objectForKey:@"title"];
    if (!title && text) {
        NSString *line=[[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]].firstObject;
        title=[line length]>64 ? [line substringToIndex:[line rangeOfComposedCharacterSequenceAtIndex:64].location] : line;
    }
    if (![title length]) title=png ? @"Screen area" : @"Quick Note";
    NSMutableDictionary *note=[NSMutableDictionary dictionaryWithDictionary:LNBlank(title,[NSArray arrayWithObject:@"Inbox"])];
    NSMutableDictionary *meta=[NSMutableDictionary dictionaryWithObjectsAndKeys:
        [request objectForKey:@"source"] ?: @"Notes",@"source",
        [NSNumber numberWithDouble:[[NSDate date] timeIntervalSince1970]],@"time",nil];
    if (uri) { [meta setObject:uri forKey:@"uri"]; if (!text) text=title; }
    [note setObject:meta forKey:@"capture"];
    if (png || text) {
        NSMutableDictionary *item=[NSMutableDictionary dictionaryWithObjectsAndKeys:LNID(),@"id",
            png ? @"image" : @"text",@"type",png ?: text,png ? @"png" : @"text",nil];
        NSSize size=png ? picture(png,NO,item) : NSMakeSize(460,LMTypeBodyHeight);
        if (png) {
            [item setObject:[NSNumber numberWithBool:YES] forKey:@"locked"];
            [note setObject:@"image" forKey:@"document"];
        }
        LNSetFrame(item,NSMakeRect(42,42,size.width,size.height));
        [note setObject:[NSArray arrayWithObject:item] forKey:@"objects"];
    }
    return note;
}
