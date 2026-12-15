// SPDX-License-Identifier: MIT
// Included in the pinned swaylock renderer. No access to typed characters.
#include <string.h>

static void rounded(cairo_t *cr, double x, double y, double w, double h,
        double r, uint32_t color) {
    cairo_new_sub_path(cr);
    cairo_arc(cr, x+w-r, y+r, r, -M_PI/2, 0);
    cairo_arc(cr, x+w-r, y+h-r, r, 0, M_PI/2);
    cairo_arc(cr, x+r, y+h-r, r, M_PI/2, M_PI);
    cairo_arc(cr, x+r, y+r, r, M_PI, 3*M_PI/2);
    cairo_close_path(cr);
    cairo_set_source_u32(cr, color);
    cairo_fill(cr);
}

static void label(cairo_t *cr, const char *text, double x, double baseline,
        double size, bool bold, uint32_t color) {
    cairo_select_font_face(cr, "Inter", CAIRO_FONT_SLANT_NORMAL,
        bold ? CAIRO_FONT_WEIGHT_BOLD : CAIRO_FONT_WEIGHT_NORMAL);
    cairo_set_font_size(cr, size);
    cairo_text_extents_t ext;
    cairo_text_extents(cr, text, &ext);
    if (ext.x_advance > 336) {
        cairo_set_font_size(cr, size * 336 / ext.x_advance);
        cairo_text_extents(cr, text, &ext);
    }
    cairo_move_to(cr, round(x - ext.x_advance/2), baseline);
    cairo_set_source_u32(cr, color);
    cairo_show_text(cr, text);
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

    for (int i=16;i>0;i--)
        rounded(cr,24-i,24-i+6,384+i*2,234+i*2,24+i,0x08173306);
    rounded(cr,24,24,384,234,24,0xf7f9ffff);
    rounded(cr,190,44,52,52,26,0xdceaffff);
    // Padlock
    cairo_set_source_u32(cr,0x1766d8ff);
    cairo_set_line_width(cr,3);
    cairo_arc(cr,216,67,7,M_PI,2*M_PI);
    cairo_line_to(cr,223,71);
    cairo_move_to(cr,209,67);
    cairo_line_to(cr,209,71);
    cairo_stroke(cr);
    rounded(cr,204,68,24,16,4,0x1766d8ff);
    rounded(cr,214.5,73,3,6,1.5,0xffffffff);
    label(cr,"Screen locked",216,124,22,true,0x142340ff);
    char identity[128];
    if (state->xkb.state && state->xkb.keymap &&
            xkb_keymap_num_layouts(state->xkb.keymap) > 1) {
        xkb_layout_index_t index = xkb_state_serialize_layout(state->xkb.state,
            XKB_STATE_LAYOUT_EFFECTIVE);
        const char *layout = xkb_keymap_layout_get_name(state->xkb.keymap, index);
        if (layout && *layout && strlen(layout) < 80) {
            snprintf(identity,sizeof(identity),"%s  ·  %s",user,layout);
            user = identity;
        }
    }
    label(cr,user,216,146,14,false,0x475c78ff);

    uint32_t edge = rejected ? 0xc44356ff : caps ? 0xbc6800ff : 0x347deaff;
    rounded(cr,54,162,324,44,12,edge);
    rounded(cr,56,164,320,40,10,0xffffffff);
    if (checking) {
        label(cr,"Checking…",216,190,15,true,0x30517aff);
    } else if (typed) {
        // A fixed mask avoids exposing the password length. Pulse one dot per edit.
        bool editing = state->input_state == INPUT_STATE_LETTER ||
            state->input_state == INPUT_STATE_BACKSPACE;
        for (int i=0;i<6;i++) {
            bool active = editing && i == (int)(state->highlight_start % 6);
            cairo_arc(cr,181+i*14,184,active ? 4.5 : 3.5,0,2*M_PI);
            cairo_set_source_u32(cr,active ? 0x1766d8ff : 0x243753ff);
            cairo_fill(cr);
        }
    } else {
        label(cr,"Type your password",216,190,15,false,0x536885ff);
    }
    const char *hint = checking ? "Please wait" :
        rejected ? (caps ? "Try again  ·  Caps Lock is on" : "Couldn’t unlock. Try again.") :
        caps ? "Caps Lock is on  ·  Enter to unlock" :
        cleared ? "Password cleared" :
        typed ? "Enter to unlock  ·  Esc to clear" : "Press Enter to unlock";
    label(cr,hint,216,234,13,rejected || caps,
        rejected ? 0xa12840ff : caps ? 0x904900ff : 0x475c78ff);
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
