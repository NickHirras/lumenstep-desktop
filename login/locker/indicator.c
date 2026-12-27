// SPDX-License-Identifier: MIT
// Included in the pinned swaylock renderer. No access to typed characters.
#include <string.h>

static void rounded_path(cairo_t *cr, double x, double y, double w, double h, double r) {
    if (r > w * 0.5) r = w * 0.5;
    if (r > h * 0.5) r = h * 0.5;
    cairo_new_sub_path(cr);
    cairo_arc(cr, x + w - r, y + r, r, -M_PI / 2, 0);
    cairo_arc(cr, x + w - r, y + h - r, r, 0, M_PI / 2);
    cairo_arc(cr, x + r, y + h - r, r, M_PI / 2, M_PI);
    cairo_arc(cr, x + r, y + r, r, M_PI, 3 * M_PI / 2);
    cairo_close_path(cr);
}

static void rounded(cairo_t *cr, double x, double y, double w, double h,
        double r, uint32_t color) {
    rounded_path(cr, x, y, w, h, r);
    cairo_set_source_u32(cr, color);
    cairo_fill(cr);
}

static void rounded_border(cairo_t *cr, double x, double y, double w, double h,
        double r, uint32_t color) {
    rounded_path(cr, x + 0.5, y + 0.5, w - 1.0, h - 1.0, r > 0.5 ? r - 0.5 : 0.0);
    cairo_set_line_width(cr, 1.0);
    cairo_set_source_u32(cr, color);
    cairo_stroke(cr);
}

static double prepare_label(cairo_t *cr, const char *text, double size, bool bold,
        double max_width, cairo_text_extents_t *ext) {
    cairo_select_font_face(cr, size >= 20 ? "Google Sans Flex Display" : "Google Sans Flex", CAIRO_FONT_SLANT_NORMAL,
        bold ? CAIRO_FONT_WEIGHT_BOLD : CAIRO_FONT_WEIGHT_NORMAL);
    cairo_set_font_size(cr, size);
    cairo_text_extents(cr, text, ext);
    if (ext->x_advance > max_width && ext->x_advance > 0) {
        size = size * max_width / ext->x_advance;
        cairo_set_font_size(cr, size);
        cairo_text_extents(cr, text, ext);
    }
    return size;
}

static void label(cairo_t *cr, const char *text, double x, double baseline,
        double size, bool bold, uint32_t color) {
    cairo_text_extents_t ext;
    prepare_label(cr, text, size, bold, 336.0, &ext);
    cairo_move_to(cr, round(x - ext.x_advance / 2.0), baseline);
    cairo_set_source_u32(cr, color);
    cairo_show_text(cr, text);
}

// What to say when the system turned the try away without asking for the
// password. Where LumenStep's sign-in wait is installed that is its sentence,
// the one the sign-in screen shows. Anywhere else it is a plain one.
static const char *refusal(void) {
    static char said[96];
    FILE *notice = fopen("/usr/lib/lumenstep/protection/notice", "r");
    if (notice) {
        if (!fgets(said, sizeof(said), notice)) said[0] = 0;
        fclose(notice);
        said[strcspn(said, "\n")] = 0;
    }
    return said[0] ? said : "Too many tries. Wait, then try again.";
}

static void draw_card(cairo_t *cr, struct swaylock_state *state) {
    bool checking = state->auth_state == AUTH_STATE_VALIDATING;
    bool typed = state->password.len != 0;
    bool rejected = state->auth_state == AUTH_STATE_INVALID && !typed;
    bool cleared = state->input_state == INPUT_STATE_CLEAR;
    bool caps = state->xkb.caps_lock;
    const char *user = getenv("USER");
    if (!user || !*user || strlen(user) > 28 ||
            strspn(user, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-") != strlen(user))
        user = "LumenStep";

    for (int i = 16; i > 0; i--)
        rounded(cr, 24 - i, 24 - i + 6, 384 + i * 2, 234 + i * 2, 24 + i, 0x08173306);
    rounded(cr, 24, 24, 384, 234, 24, 0xf7f9ffff);
    rounded_border(cr, 25, 25, 382, 232, 23, 0xffffffd8);
    rounded_border(cr, 24, 24, 384, 234, 24, 0xd4dff2ff);

    // 52×52 tonal squircle padlock badge (r = 16)
    rounded(cr, 190, 44, 52, 52, 16, 0xdceaffff);
    rounded_border(cr, 190, 44, 52, 52, 16, 0xb9d3fbff);

    cairo_save(cr);
    cairo_set_source_u32(cr, 0x1766d8ff);
    cairo_set_line_width(cr, 2.8);
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND);
    cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND);
    cairo_new_sub_path(cr);
    cairo_arc(cr, 216, 67, 7, M_PI, 2 * M_PI);
    cairo_line_to(cr, 223, 71);
    cairo_move_to(cr, 209, 67);
    cairo_line_to(cr, 209, 71);
    cairo_stroke(cr);
    cairo_restore(cr);
    rounded(cr, 204, 68, 24, 16, 4.5, 0x1766d8ff);
    rounded(cr, 214.5, 73, 3, 6, 1.5, 0xffffffff);

    label(cr, "Screen locked", 216, 124, 22, true, 0x142340ff);
    char identity[128];
    if (state->xkb.state && state->xkb.keymap &&
            xkb_keymap_num_layouts(state->xkb.keymap) > 1) {
        xkb_layout_index_t index = xkb_state_serialize_layout(state->xkb.state,
            XKB_STATE_LAYOUT_EFFECTIVE);
        const char *layout = xkb_keymap_layout_get_name(state->xkb.keymap, index);
        if (layout && *layout && strlen(layout) < 80) {
            snprintf(identity, sizeof(identity), "%s  ·  %s", user, layout);
            user = identity;
        }
    }
    label(cr, user, 216, 146, 14, false, 0x475c78ff);

    uint32_t edge = rejected ? 0xc44356ff : caps ? 0xbc6800ff : 0x347deaff;
    rounded(cr, 54, 162, 324, 44, 10, edge);
    rounded(cr, 56, 164, 320, 40, 8, 0xffffffff);
    if (checking) {
        label(cr, "Checking…", 216, 190, 15, true, 0x30517aff);
    } else if (typed) {
        // A fixed mask avoids exposing the password length. Pulse one dot per edit.
        bool editing = state->input_state == INPUT_STATE_LETTER ||
            state->input_state == INPUT_STATE_BACKSPACE;
        for (int i = 0; i < 6; i++) {
            double cx = 181 + i * 14, cy = 184;
            bool active = editing && i == (int)(state->highlight_start % 6);
            if (active) {
                cairo_new_sub_path(cr);
                cairo_arc(cr, cx, cy, 8.6, 0, 2 * M_PI);
                cairo_set_source_u32(cr, 0x347dea24);
                cairo_fill(cr);
                cairo_new_sub_path(cr);
                cairo_arc(cr, cx, cy, 6.4, 0, 2 * M_PI);
                cairo_set_source_u32(cr, 0x1766d842);
                cairo_fill(cr);
            }
            cairo_new_sub_path(cr);
            cairo_arc(cr, cx, cy, active ? 4.5 : 3.5, 0, 2 * M_PI);
            cairo_set_source_u32(cr, active ? 0x1766d8ff : 0x243753ff);
            cairo_fill(cr);
        }
    } else {
        label(cr, "Type your password", 216, 190, 15, false, 0x536885ff);
    }

    const char *hint = checking ? "Please wait" :
        rejected && state->refused ? refusal() :
        rejected ? (caps ? "Try again  ·  Caps Lock is on" : "Couldn’t unlock. Try again.") :
        caps ? "Caps Lock is on  ·  Enter to unlock" :
        cleared ? "Password cleared" :
        typed ? "Enter to unlock  ·  Esc to clear" : "Press Enter to unlock";
    uint32_t hint_fg = rejected ? 0xa12840ff : caps ? 0x904900ff : 0x475c78ff;

    if (rejected || caps) {
        cairo_text_extents_t ext;
        prepare_label(cr, hint, 12.5, true, 312.0, &ext);
        double pill_w = fmin(340.0, fmax(128.0, ceil(ext.x_advance) + 26.0));
        double pill_h = 24.0;
        double pill_x = round(216.0 - pill_w / 2.0);
        double pill_y = 218.0;
        rounded(cr, pill_x, pill_y, pill_w, pill_h, 12.0,
            rejected ? 0xffe8ebff : 0xfff3dfff);
        rounded_border(cr, pill_x, pill_y, pill_w, pill_h, 12.0,
            rejected ? 0xf1b5beff : 0xf0c98dff);
        double text_mid = ext.y_bearing + ext.height / 2.0;
        double baseline = round(pill_y + pill_h / 2.0 - text_mid);
        cairo_move_to(cr, round(216.0 - ext.x_advance / 2.0), baseline);
        cairo_set_source_u32(cr, hint_fg);
        cairo_show_text(cr, hint);
    } else {
        label(cr, hint, 216, 234, 13, false, hint_fg);
    }
}

static bool render_frame(struct swaylock_surface *surface) {
    int scale = surface->scale;
    int width = surface->width < 432 ? surface->width : 432;
    int height = surface->height < 288 ? surface->height : 288;
    int subsurf_xpos = (surface->width-width)/2;
    int subsurf_ypos = (surface->height-height)/2;
    struct pool_buffer *buffer = get_next_buffer(surface->state->shm,
        surface->indicator_buffers, width*scale, height*scale);
    if (!buffer) return false;
    cairo_t *cr = buffer->cairo;
    cairo_save(cr);
    cairo_set_operator(cr, CAIRO_OPERATOR_CLEAR);
    cairo_paint(cr);
    cairo_set_operator(cr, CAIRO_OPERATOR_OVER);
    double fit = fmin(width/432., height/288.);
    cairo_scale(cr,scale,scale);
    cairo_translate(cr,(width-432*fit)/2,(height-288*fit)/2);
    cairo_scale(cr,fit,fit);
    draw_card(cr,surface->state);
    cairo_restore(cr);
