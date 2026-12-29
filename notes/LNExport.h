// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

// Pass an authorized snapshot. Only visible artwork leaves Notes, in layer order.
// png, svg and pdf crop to the artwork on an infinite canvas. Notebook
// PDFs retain individual sheets. SVG stacks them with transparent gutters.
// Both keep the templates. md includes a self-contained picture
// for mixed notes. json retains the editable objects in document coordinates.
// No file access or running application required.
NSData *LNExport(NSDictionary *note, NSString *format, NSError **error);

// Shared by the page renderer and the read-only presentation, including
// stroke widths and arrowheads crossing a page edge.
BOOL LNArtworkTouchesSheet(NSDictionary *object, NSRect sheet);

// Render only an already authorized projection of a selection.
NSData *LNRegionPNG(NSArray *objects);

// Editable notebooks share export's geometry and pixel budgets. Strip all
// original PNG metadata, including on pasted pictures, in either direction.
BOOL LNValidSnapshot(NSDictionary *note);
NSString *LNCleanPicture(NSString *base64, NSUInteger *pixels);
