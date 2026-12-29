// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenLoad.h"

// Pass LNImportDocument as LMLoad's work function. The completed result has
// title, kind, capture (private provenance), and pages in reading order.
// A page is either {png:base64,w:pixelWidth,h:pixelHeight} or {text:string}
// ready for a 55-column, 35-line monospaced writing area.
NSArray *LNImportExtensions(void);
id LNImportDocument(NSString *path, id context, LMDiskAsk *ask);

// Explicit plain-text clipping. A blank title falls back to the host.
// Never fetches the supplied URL. Invalid or oversized clips return nil.
NSDictionary *LNArticle(NSString *title, NSString *text, NSString *url);
