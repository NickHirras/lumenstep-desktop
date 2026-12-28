// SPDX-License-Identifier: LGPL-2.1-or-later
// Color emoji and supplementary characters for the Cairo backend.
//
// GNUstep GUI hands the backend one 16-bit character per glyph. Everything above
// U+FFFF therefore became "?", and joined emoji fell apart. The generator here
// maps each such cluster to one private glyph number above the Unicode range.
#import "cairo/CairoFontInfo.h"

BOOL LumenIsClusterGlyph(NSGlyph glyph);
// The advance in a font whose em is size wide.
CGFloat LumenClusterAdvance(NSGlyph glyph, CGFloat size);
// Draws and returns YES only when the run holds a cluster glyph.
BOOL LumenDrawClusters(CairoFontInfo *font, const NSGlyph *glyphs, int length, cairo_t *ct);
// Draws text with each glyph where the layout put it and leaves the point after
// it. The layout measures with the font at one pixel to a unit, where an advance
// is a whole number of pixels. A window drawn at two pixels to a unit gets a
// font of its own from Cairo, hinted to half pixels, and text shown with
// cairo_show_text spreads until the next run begins where it was laid out.
void LumenShowText(CairoFontInfo *font, const char *text, cairo_t *ct);
