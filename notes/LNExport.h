// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

// Pass a snapshot with only the objects being shared, in paint order.
// png, svg and pdf crop to the artwork on an infinite canvas. Notebook
// PDFs retain individual sheets and include their templates. md includes a self-contained picture
// for mixed notes. json retains the editable objects in document coordinates.
// No file access or running application required.
NSData *LNExport(NSDictionary *note, NSString *format, NSError **error);

// Render only an already authorized projection of a selection.
NSData *LNRegionPNG(NSArray *objects);
