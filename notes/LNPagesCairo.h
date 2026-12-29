// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LNPageGuides.h"
#include <cairo.h>

static inline void LNCairoGuide(void *context, LNGuide style, NSRect line, NSString *label) {
    cairo_t *cr = context;
    unsigned rgb = style==LNMarginRule ? LMPaletteLightAccentText : LMPaletteLightSecondary;
    cairo_set_source_rgba(cr, (rgb>>16)/255., ((rgb>>8)&255)/255., (rgb&255)/255., LNGuideOpacity(style));
    if (label) {
        cairo_move_to(cr,NSMinX(line),NSMinY(line)+LMTypeCaptionSize);
        cairo_show_text(cr,[label UTF8String]);
    } else {
        cairo_set_line_width(cr,LNGuideWidth(style,1));
        cairo_move_to(cr,NSMinX(line),NSMinY(line));
        cairo_line_to(cr,NSMaxX(line),NSMaxY(line));
        cairo_stroke(cr);
    }
}

// Invoke after translating to the same document space as the page's objects.
// The caller supplies the sheet background and clips to LNPageRect(page).
static inline void LNDrawPageGuidesCairo(cairo_t *cr, NSString *paper, NSUInteger page, CGFloat scale) {
    cairo_save(cr);
    cairo_set_line_cap(cr,CAIRO_LINE_CAP_ROUND);
    cairo_select_font_face(cr,"Google Sans Flex",CAIRO_FONT_SLANT_NORMAL,CAIRO_FONT_WEIGHT_BOLD);
    cairo_set_font_size(cr,LMTypeCaptionSize);
    LNPageGuides(paper,page,scale,cr,LNCairoGuide);
    cairo_restore(cr);
}
