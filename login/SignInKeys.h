// SPDX-License-Identifier: MIT
// Shared by the greeter and the lock client. These keys describe what can be
// pressed. Only the existing prompt handles the resulting text.
#pragma once
#include <stdbool.h>
#include <string.h>
#include "../kit/LumenTokens.h"

enum {
    SignInWidth = LMSizeOskSignInWidth,
    SignInShift = 128, SignInDelete, SignInPage, SignInHide, SignInEnter, SignInShow,
    SignInCapacity = 42
};

struct sign_in_keys {
    bool open, symbols, shift;
};

struct sign_in_key {
    int code;
    char title[12];
    double x, y, w, h;
};

static inline int sign_in_rows(struct sign_in_keys keys, bool password) {
    return password && !keys.symbols ? 5 : 4;
}

static inline int sign_in_height(int rows, int key_height) {
    return rows * key_height + (rows - 1) * LMSizeOskGap + 2 * LMSpace3;
}

static inline int sign_in_layout(struct sign_in_keys keys, bool password, double width, double height,
        const char *submit, struct sign_in_key *out) {
    const char *rows[] = {"qwertyuiop", "asdfghjkl", "zxcvbnm"};
    if (keys.symbols) {
        rows[0] = keys.shift ? "~`|\\^%+=<>" : "1234567890";
        rows[1] = keys.shift ? "[]{}#%*&()" : "-/:;()$&@\"";
        rows[2] = keys.shift ? ".,?!'_\"" : ".,?!'_#";
    }
    double gap = LMSizeOskGap, step = (width - 2 * LMSpace3 + gap) / 10;
    int row_count = sign_in_rows(keys, password);
    double pitch = (height - 2 * LMSpace3 + gap) / row_count;
    int n = 0;
    if (row_count == 5) {
        double x = LMSpace3;
        for (const char *p = "1234567890"; *p; p++, x += step)
            out[n++] = (struct sign_in_key){*p, {*p, 0}, x, LMSpace3, step - gap, pitch - gap};
    }
    for (int row = 0; row < 4; row++) {
        double x = LMSpace3, y = LMSpace3 + (row + row_count - 4) * pitch;
        if (row == 1) x += (10 - strlen(rows[1])) * step / 2;
        if (row == 2) {
            out[n++] = (struct sign_in_key){SignInShift, "", x, y, 1.5 * step - gap, pitch - gap};
            strcpy(out[n-1].title, keys.symbols ? (keys.shift ? "123" : "#+=") : "Shift");
            x += 1.5 * step;
        }
        if (row < 3) {
            for (const char *p = rows[row]; *p; p++, x += step) {
                char ch = !keys.symbols && keys.shift ? *p - 'a' + 'A' : *p;
                out[n++] = (struct sign_in_key){ch, {ch, 0}, x, y, step - gap, pitch - gap};
            }
            if (row == 2)
                out[n++] = (struct sign_in_key){SignInDelete, "Delete", x, y, 1.5 * step - gap, pitch - gap};
        } else {
            out[n++] = (struct sign_in_key){SignInPage, "", x, y, 1.5 * step - gap, pitch - gap};
            strcpy(out[n-1].title, keys.symbols ? "ABC" : "?123");
            out[n++] = (struct sign_in_key){' ', "Space", x + 1.5 * step, y, 5 * step - gap, pitch - gap};
            out[n++] = (struct sign_in_key){SignInHide, "Hide", x + 6.5 * step, y, 1.5 * step - gap, pitch - gap};
            out[n++] = (struct sign_in_key){SignInEnter, "", x + 8 * step, y, 2 * step - gap, pitch - gap};
            strncpy(out[n-1].title, submit, sizeof(out[n-1].title) - 1);
        }
    }
    return n;
}

// Shift lasts for one letter. Symbol pages stay put for runs of punctuation.
static inline bool sign_in_action(struct sign_in_keys *keys, int code) {
    switch (code) {
    case SignInShow: case SignInHide:
        *keys = (struct sign_in_keys){.open = code == SignInShow};
        return true;
    case SignInPage: keys->shift = false; keys->symbols = !keys->symbols; return true;
    case SignInShift: keys->shift = !keys->shift; return true;
    case SignInEnter: keys->shift = keys->symbols = false; break;
    default: if (code != SignInDelete && !(code >= '0' && code <= '9') && !keys->symbols) keys->shift = false;
    }
    return false;
}
