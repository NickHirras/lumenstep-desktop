/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef LUMEN_APP_ICONS_H
#define LUMEN_APP_ICONS_H

#include <ctype.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static inline int lm_str_contains_ci(const char *haystack, const char *needle) {
    if (!haystack || !needle || !*needle) return 0;
    size_t nlen = strlen(needle);
    for (const char *p = haystack; *p; p++) {
        size_t i = 0;
        while (i < nlen && p[i] && tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) {
            i++;
        }
        if (i == nlen) return 1;
    }
    return 0;
}

static const char lm_notes_icon[] = "M23 11V8H7v17h16v-3 M11 6v4 M18 6v4 M7 13h11 M15 22l1-4 8-8 3 3-8 8z";

static inline const char *lm_match_app_icon_path(const char *ident) {
    if (!ident || !*ident) return NULL;
    static const struct {
        const char *token;
        const char *path;
    } map[] = {
        { "settings",
          "M19.2 16a3.2 3.2 0 1 1-6.4 0 3.2 3.2 0 1 1 6.4 0 "
          "M22.8 16a6.8 6.8 0 1 1-13.6 0 6.8 6.8 0 1 1 13.6 0 "
          "M16 6.6v2.6 M16 22.8v2.6 M6.6 16h2.6 M22.8 16h2.6 "
          "M9.35 9.35l1.85 1.85 M20.8 20.8l1.85 1.85 "
          "M22.65 9.35l-1.85 1.85 M11.2 20.8l-1.85 1.85" },
        { "systempreferences",
          "M19.2 16a3.2 3.2 0 1 1-6.4 0 3.2 3.2 0 1 1 6.4 0 "
          "M22.8 16a6.8 6.8 0 1 1-13.6 0 6.8 6.8 0 1 1 13.6 0 "
          "M16 6.6v2.6 M16 22.8v2.6 M6.6 16h2.6 M22.8 16h2.6 "
          "M9.35 9.35l1.85 1.85 M20.8 20.8l1.85 1.85 "
          "M22.65 9.35l-1.85 1.85 M11.2 20.8l-1.85 1.85" },
        { "editor", "M7 8h18M7 13h11M7 18h7M7 23h5 M19 15h6m-3 0v10m-3 0h6" },
        { "assistant", "M15 6 Q15 15 24 15 Q15 15 15 24 Q15 15 6 15 Q15 15 15 6 Z M24 6v4m-2-2h4" },
        { "widgets", "M6 6h9v9H6z M17 6h9v9h-9z M6 17h9v9H6z M21.5 17v9M17 21.5h9" },
        { "textedit", "M7 8h18M7 13h11M7 18h7M7 23h5 M19 15h6m-3 0v10m-3 0h6" },
        { "mousepad", "M7 8h18M7 13h11M7 18h7M7 23h5 M19 15h6m-3 0v10m-3 0h6" },
        { "featherpad", "M7 8h18M7 13h11M7 18h7M7 23h5 M19 15h6m-3 0v10m-3 0h6" },
        { "terminal", "M8 10l6 6-6 6m8 0h8" },
        { "notes", lm_notes_icon },
        { "calculator", "M8 7h16v18H8zM8 13h16 M12 17h1m6 0h1m-8 4h1m6 0h1" },
        { "installer", "M16 6v12 M11 13l5 5 5-5 M7 20v5h18v-5" },
        { "virtualmachines", "M6 7h20v14H6z M12 25h8 M16 21v4 M11 11h10v6H11z" },
        { "virtual-machines", "M6 7h20v14H6z M12 25h8 M16 21v4 M11 11h10v6H11z" },
        { "virtual machines", "M6 7h20v14H6z M12 25h8 M16 21v4 M11 11h10v6H11z" },
        { "restore", "M9 12a9 9 0 1 1-2 6 M9 6v6h6 M16 11v6l4 2" },
        { "welcome", "M6 16l10-9 10 9 M9 14v11h14V14 M14 25v-6h4v6" },
        { "listen", "M13 22V10l11-3v12 M13 22a3 3 0 1 1-6 0 3 3 0 1 1 6 0 M24 19a3 3 0 1 1-6 0 3 3 0 1 1 6 0" },
        { "music", "M13 22V10l11-3v12 M13 22a3 3 0 1 1-6 0 3 3 0 1 1 6 0 M24 19a3 3 0 1 1-6 0 3 3 0 1 1 6 0" },
        { "nowplaying", "M13 22V10l11-3v12 M13 22a3 3 0 1 1-6 0 3 3 0 1 1 6 0 M24 19a3 3 0 1 1-6 0 3 3 0 1 1 6 0" },
        { "watch", "M6 9h20v13H6z M12 6l4 3 4-3 M11 25h10 M14 13l5 2.5-5 2.5z" },
        { "lumentv", "M6 9h20v13H6z M12 6l4 3 4-3 M11 25h10 M14 13l5 2.5-5 2.5z" },
        { "preview", "M6 8h20v16H6z M6 21l6-6 5 5 4-4 5 5 M20 12h1" },
        { "browser", "M26 16a10 10 0 1 1-20 0 10 10 0 0 1 20 0 M21 11l-3 7-7 3 3-7z M14 14l4 4" },
        { "chromium", "M26 16a10 10 0 1 1-20 0 10 10 0 0 1 20 0 M21 11l-3 7-7 3 3-7z M14 14l4 4" },
        { "firefox", "M26 16a10 10 0 1 1-20 0 10 10 0 0 1 20 0 M21 11l-3 7-7 3 3-7z M14 14l4 4" },
        { "reader", "M8 24h1 M8 17a7 7 0 0 1 7 7 M8 10a14 14 0 0 1 14 14" },
        { "recorder", "M13 10a3 3 0 0 1 6 0v5a3 3 0 0 1-6 0z M10 15a6 6 0 0 0 12 0 M16 21v4 M12.5 25h7 M7 13v4 M25 13v4" },
        { "store", "M8 12h16l1 13H7z M12 12v-2a4 4 0 0 1 8 0v2 M16 15v6m-3-3 3 3 3-3" },
        { "gallery", "M6 10h6m4 0h10M6 16h13m4 0h3M6 22h4m4 0h12 M14 8v4m7 2v4m-9 2v4" },
        { "controls", "M6 10h6m4 0h10M6 16h13m4 0h3M6 22h4m4 0h12 M14 8v4m7 2v4m-9 2v4" },
        { "dictionary", "M16 11q-5-4-10-2v14q5-2 10 2 5-4 10-2V9q-5-2-10 2v14" },
        { "fonts", "M7 24l8-17 8 17M10 18h10M6 24h5m8 0h6" },
        { "activity", "M5 17h5l3-9 5 16 3-10 2 3h4" },
        { "chess", "M9 7v6l3 3-1 6h10l-1-6 3-3V7h-4v4h-6V7zM8 25h16" },
        { "camera", "M6 12h5l2-3h6l2 3h5v11H6z M20 17a4 4 0 1 1-8 0 4 4 0 1 1 8 0" },
        { "capture", "M6 12h5l2-3h6l2 3h5v11H6z M20 17a4 4 0 1 1-8 0 4 4 0 1 1 8 0" },
        { "clip", "M6 12h5l2-3h6l2 3h5v11H6z M20 17a4 4 0 1 1-8 0 4 4 0 1 1 8 0" },
        { "files", "M6 23V9h8l2 3h10v11z M6 15h20" },
        { "gworkspace", "M6 23V9h8l2 3h10v11z M6 15h20" },
        { "calendar", "M7 10h18v15H7z M7 14h18 M11 7v4 M21 7v4 M12 18h1m5 0h1m-7 3h1" },
        { "simpleagenda", "M7 10h18v15H7z M7 14h18 M11 7v4 M21 7v4 M12 18h1m5 0h1m-7 3h1" },
        { "agenda", "M7 10h18v15H7z M7 14h18 M11 7v4 M21 7v4 M12 18h1m5 0h1m-7 3h1" },
        { "contacts", "M19 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0 M8 24q0-7 7-7t7 7 M25 10h2m-2 5h2m-2 5h2" },
        { "addressmanager", "M19 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0 M8 24q0-7 7-7t7 7 M25 10h2m-2 5h2m-2 5h2" },
        { "mail", "M6 10h20v13H6z M6 10l10 8 10-8" },
        { "gnumail", "M6 10h20v13H6z M6 10l10 8 10-8" },
        { "projectcenter", "M11 11l-5 5 5 5m10-10 5 5-5 5M18 8l-4 16" },
        { "appbuilder", "M6 8h20v16H6z M6 13h20 M12 19l3-3 3 3 M15 16v6 M21 16h2" },
        { "app-builder", "M6 8h20v16H6z M6 13h20 M12 19l3-3 3 3 M15 16v6 M21 16h2" },
        { "gorm", "M6 8h20v16H6zM6 13h20M13 13v11M17 17h5m-5 3h3" },
    };
    for (size_t i = 0; i < sizeof(map) / sizeof(map[0]); i++) {
        if (lm_str_contains_ci(ident, map[i].token)) return map[i].path;
    }
    return NULL;
}

static inline int lm_safe_svg_path(const char *s) {
    if (!s || !*s) return 0;
    size_t n = 0;
    for (const unsigned char *p = (const unsigned char *)s; *p; p++, n++) {
        if (n >= 512) return 0;
        if (strchr("MmLlHhVvCcQqSsTtAaZz0123456789.,+- ", (int)*p) == NULL) return 0;
    }
    return n > 0;
}

static inline const char *lm_resolve_app_icon_path(const char *primary, const char *fallback_name) {
    const char *env_path = getenv("LUMEN_USERAPP_ICON_PATH");
    if (env_path && lm_safe_svg_path(env_path)) return env_path;
    const char *path = lm_match_app_icon_path(primary);
    if (path) return path;
    path = lm_match_app_icon_path(fallback_name);
    if (path) return path;
    return "M6 9h20v15H6z M6 14h20";
}

static inline int lm_str_eq_ci(const char *a, const char *b) {
    if (!a || !b) return 0;
    while (*a && *b) {
        if (tolower((unsigned char)*a) != tolower((unsigned char)*b)) return 0;
        a++; b++;
    }
    return *a == '\0' && *b == '\0';
}

static inline const char *lm_match_builtin_ssd_icon_path(const char *app_id) {
    if (!app_id || !*app_id) return NULL;
    static const struct {
        const char *id;
        const char *path;
    } builtins[] = {
        { "lumensettings",
          "M19.2 16a3.2 3.2 0 1 1-6.4 0 3.2 3.2 0 1 1 6.4 0 "
          "M22.8 16a6.8 6.8 0 1 1-13.6 0 6.8 6.8 0 1 1 13.6 0 "
          "M16 6.6v2.6 M16 22.8v2.6 M6.6 16h2.6 M22.8 16h2.6 "
          "M9.35 9.35l1.85 1.85 M20.8 20.8l1.85 1.85 "
          "M22.65 9.35l-1.85 1.85 M11.2 20.8l-1.85 1.85" },
        { "systempreferences",
          "M19.2 16a3.2 3.2 0 1 1-6.4 0 3.2 3.2 0 1 1 6.4 0 "
          "M22.8 16a6.8 6.8 0 1 1-13.6 0 6.8 6.8 0 1 1 13.6 0 "
          "M16 6.6v2.6 M16 22.8v2.6 M6.6 16h2.6 M22.8 16h2.6 "
          "M9.35 9.35l1.85 1.85 M20.8 20.8l1.85 1.85 "
          "M22.65 9.35l-1.85 1.85 M11.2 20.8l-1.85 1.85" },
        { "org.lumenstep.settings",
          "M19.2 16a3.2 3.2 0 1 1-6.4 0 3.2 3.2 0 1 1 6.4 0 "
          "M22.8 16a6.8 6.8 0 1 1-13.6 0 6.8 6.8 0 1 1 13.6 0 "
          "M16 6.6v2.6 M16 22.8v2.6 M6.6 16h2.6 M22.8 16h2.6 "
          "M9.35 9.35l1.85 1.85 M20.8 20.8l1.85 1.85 "
          "M22.65 9.35l-1.85 1.85 M11.2 20.8l-1.85 1.85" },
        { "lumeneditor", "M7 8h18M7 13h11M7 18h7M7 23h5 M19 15h6m-3 0v10m-3 0h6" },
        { "org.lumenstep.editor", "M7 8h18M7 13h11M7 18h7M7 23h5 M19 15h6m-3 0v10m-3 0h6" },
        { "lumenassistant", "M15 6 Q15 15 24 15 Q15 15 15 24 Q15 15 6 15 Q15 15 15 6 Z M24 6v4m-2-2h4" },
        { "org.lumenstep.assistant", "M15 6 Q15 15 24 15 Q15 15 15 24 Q15 15 6 15 Q15 15 15 6 Z M24 6v4m-2-2h4" },
        { "lumenwidgets", "M6 6h9v9H6z M17 6h9v9h-9z M6 17h9v9H6z M21.5 17v9M17 21.5h9" },
        { "org.lumenstep.widgets", "M6 6h9v9H6z M17 6h9v9h-9z M6 17h9v9H6z M21.5 17v9M17 21.5h9" },
        { "lumenclipboard", "M11 9H8v17h16V9h-3 M12 6h8v5h-8z M12 16h8 M12 21h5" },
        { "lumenterminal", "M8 10l6 6-6 6m8 0h8" },
        { "org.lumenstep.terminal", "M8 10l6 6-6 6m8 0h8" },
        { "lumennotes", lm_notes_icon },
        { "org.lumenstep.notes", lm_notes_icon },
        { "lumencalculator", "M8 7h16v18H8zM8 13h16 M12 17h1m6 0h1m-8 4h1m6 0h1" },
        { "org.lumenstep.calculator", "M8 7h16v18H8zM8 13h16 M12 17h1m6 0h1m-8 4h1m6 0h1" },
        { "lumeninstaller", "M16 6v12 M11 13l5 5 5-5 M7 20v5h18v-5" },
        { "org.lumenstep.installer", "M16 6v12 M11 13l5 5 5-5 M7 20v5h18v-5" },
        { "lumenvirtualmachines", "M6 7h20v14H6z M12 25h8 M16 21v4 M11 11h10v6H11z" },
        { "org.lumenstep.virtual-machines", "M6 7h20v14H6z M12 25h8 M16 21v4 M11 11h10v6H11z" },
        { "lumenrestore", "M9 12a9 9 0 1 1-2 6 M9 6v6h6 M16 11v6l4 2" },
        { "org.lumenstep.restore", "M9 12a9 9 0 1 1-2 6 M9 6v6h6 M16 11v6l4 2" },
        { "lumenwelcome", "M6 16l10-9 10 9 M9 14v11h14V14 M14 25v-6h4v6" },
        { "org.lumenstep.welcome", "M6 16l10-9 10 9 M9 14v11h14V14 M14 25v-6h4v6" },
        { "lumenlisten", "M13 22V10l11-3v12 M13 22a3 3 0 1 1-6 0 3 3 0 1 1 6 0 M24 19a3 3 0 1 1-6 0 3 3 0 1 1 6 0" },
        { "lumenmusic", "M13 22V10l11-3v12 M13 22a3 3 0 1 1-6 0 3 3 0 1 1 6 0 M24 19a3 3 0 1 1-6 0 3 3 0 1 1 6 0" },
        { "lumennowplaying", "M13 22V10l11-3v12 M13 22a3 3 0 1 1-6 0 3 3 0 1 1 6 0 M24 19a3 3 0 1 1-6 0 3 3 0 1 1 6 0" },
        { "org.lumenstep.music", "M13 22V10l11-3v12 M13 22a3 3 0 1 1-6 0 3 3 0 1 1 6 0 M24 19a3 3 0 1 1-6 0 3 3 0 1 1 6 0" },
        { "lumenwatch", "M6 9h20v13H6z M12 6l4 3 4-3 M11 25h10 M14 13l5 2.5-5 2.5z" },
        { "lumentv", "M6 9h20v13H6z M12 6l4 3 4-3 M11 25h10 M14 13l5 2.5-5 2.5z" },
        { "org.lumenstep.tv", "M6 9h20v13H6z M12 6l4 3 4-3 M11 25h10 M14 13l5 2.5-5 2.5z" },
        { "lumenpreview", "M6 8h20v16H6z M6 21l6-6 5 5 4-4 5 5 M20 12h1" },
        { "org.lumenstep.preview", "M6 8h20v16H6z M6 21l6-6 5 5 4-4 5 5 M20 12h1" },
        { "lumenreader", "M8 24h1 M8 17a7 7 0 0 1 7 7 M8 10a14 14 0 0 1 14 14" },
        { "org.lumenstep.reader", "M8 24h1 M8 17a7 7 0 0 1 7 7 M8 10a14 14 0 0 1 14 14" },
        { "lumenrecorder", "M13 10a3 3 0 0 1 6 0v5a3 3 0 0 1-6 0z M10 15a6 6 0 0 0 12 0 M16 21v4 M12.5 25h7 M7 13v4 M25 13v4" },
        { "org.lumenstep.recorder", "M13 10a3 3 0 0 1 6 0v5a3 3 0 0 1-6 0z M10 15a6 6 0 0 0 12 0 M16 21v4 M12.5 25h7 M7 13v4 M25 13v4" },
        { "lumenstore", "M8 12h16l1 13H7z M12 12v-2a4 4 0 0 1 8 0v2 M16 15v6m-3-3 3 3 3-3" },
        { "org.lumenstep.store", "M8 12h16l1 13H7z M12 12v-2a4 4 0 0 1 8 0v2 M16 15v6m-3-3 3 3 3-3" },
        { "lumendictionary", "M16 11q-5-4-10-2v14q5-2 10 2 5-4 10-2V9q-5-2-10 2v14" },
        { "org.lumenstep.dictionary", "M16 11q-5-4-10-2v14q5-2 10 2 5-4 10-2V9q-5-2-10 2v14" },
        { "lumenfonts", "M7 24l8-17 8 17M10 18h10M6 24h5m8 0h6" },
        { "org.lumenstep.fonts", "M7 24l8-17 8 17M10 18h10M6 24h5m8 0h6" },
        { "lumenactivity", "M5 17h5l3-9 5 16 3-10 2 3h4" },
        { "org.lumenstep.activity", "M5 17h5l3-9 5 16 3-10 2 3h4" },
        { "lumenchess", "M9 7v6l3 3-1 6h10l-1-6 3-3V7h-4v4h-6V7zM8 25h16" },
        { "org.lumenstep.chess", "M9 7v6l3 3-1 6h10l-1-6 3-3V7h-4v4h-6V7zM8 25h16" },
        { "lumencamera", "M6 12h5l2-3h6l2 3h5v11H6z M20 17a4 4 0 1 1-8 0 4 4 0 1 1 8 0" },
        { "lumencapture", "M6 12h5l2-3h6l2 3h5v11H6z M20 17a4 4 0 1 1-8 0 4 4 0 1 1 8 0" },
        { "lumenclip", "M6 12h5l2-3h6l2 3h5v11H6z M20 17a4 4 0 1 1-8 0 4 4 0 1 1 8 0" },
        { "org.lumenstep.camera", "M6 12h5l2-3h6l2 3h5v11H6z M20 17a4 4 0 1 1-8 0 4 4 0 1 1 8 0" },
        { "gallery", "M6 10h6m4 0h10M6 16h13m4 0h3M6 22h4m4 0h12 M14 8v4m7 2v4m-9 2v4" },
        { "lumencontrols", "M6 10h6m4 0h10M6 16h13m4 0h3M6 22h4m4 0h12 M14 8v4m7 2v4m-9 2v4" },
        { "org.lumenstep.controls", "M6 10h6m4 0h10M6 16h13m4 0h3M6 22h4m4 0h12 M14 8v4m7 2v4m-9 2v4" },
        { "lumenfiles", "M6 23V9h8l2 3h10v11z M6 15h20" },
        { "gworkspace", "M6 23V9h8l2 3h10v11z M6 15h20" },
        { "org.lumenstep.files", "M6 23V9h8l2 3h10v11z M6 15h20" },
        { "lumencalendar", "M7 10h18v15H7z M7 14h18 M11 7v4 M21 7v4 M12 18h1m5 0h1m-7 3h1" },
        { "simpleagenda", "M7 10h18v15H7z M7 14h18 M11 7v4 M21 7v4 M12 18h1m5 0h1m-7 3h1" },
        { "org.lumenstep.calendar", "M7 10h18v15H7z M7 14h18 M11 7v4 M21 7v4 M12 18h1m5 0h1m-7 3h1" },
        { "lumencontacts", "M19 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0 M8 24q0-7 7-7t7 7 M25 10h2m-2 5h2m-2 5h2" },
        { "addressmanager", "M19 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0 M8 24q0-7 7-7t7 7 M25 10h2m-2 5h2m-2 5h2" },
        { "org.lumenstep.contacts", "M19 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0 M8 24q0-7 7-7t7 7 M25 10h2m-2 5h2m-2 5h2" },
        { "gnumail", "M6 10h20v13H6z M6 10l10 8 10-8" },
        { "lumenmail", "M6 10h20v13H6z M6 10l10 8 10-8" },
        { "org.lumenstep.mail", "M6 10h20v13H6z M6 10l10 8 10-8" },
        { "projectcenter", "M11 11l-5 5 5 5m10-10 5 5-5 5M18 8l-4 16" },
        { "org.lumenstep.projectcenter", "M11 11l-5 5 5 5m10-10 5 5-5 5M18 8l-4 16" },
        { "lumenappbuilder", "M6 8h20v16H6z M6 13h20 M12 19l3-3 3 3 M15 16v6 M21 16h2" },
        { "org.lumenstep.app-builder", "M6 8h20v16H6z M6 13h20 M12 19l3-3 3 3 M15 16v6 M21 16h2" },
        { "interfacebuilder", "M6 8h20v16H6zM6 13h20M13 13v11M17 17h5m-5 3h3" },
        { "org.lumenstep.interface-builder", "M6 8h20v16H6zM6 13h20M13 13v11M17 17h5m-5 3h3" },
        { "gorm", "M6 8h20v16H6zM6 13h20M13 13v11M17 17h5m-5 3h3" },
        { "org.lumenstep.gorm", "M6 8h20v16H6zM6 13h20M13 13v11M17 17h5m-5 3h3" },
    };
    for (size_t i = 0; i < sizeof(builtins) / sizeof(builtins[0]); i++) {
        if (lm_str_eq_ci(app_id, builtins[i].id)) return builtins[i].path;
    }
    return NULL;
}

static inline void lm_sanitize_icon_key(const char *raw, char *out, size_t cap) {
    if (!out || cap == 0) return;
    out[0] = '\0';
    if (!raw || !*raw) return;
    while (*raw == '.') raw++;
    size_t max_len = cap - 1;
    if (max_len > 96) max_len = 96;
    size_t n = 0;
    for (const unsigned char *p = (const unsigned char *)raw; *p && n < max_len; p++) {
        unsigned char c = *p;
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-') {
            out[n++] = (char)c;
        } else if (c >= 'A' && c <= 'Z') {
            out[n++] = (char)(c - 'A' + 'a');
        } else {
            out[n++] = '_';
        }
    }
    out[n] = '\0';
}

typedef struct {
    void (*move_to)(void *ctx, double x, double y);
    void (*line_to)(void *ctx, double x, double y);
    void (*curve_to)(void *ctx, double x1, double y1, double x2, double y2, double x3, double y3);
    void (*close_path)(void *ctx);
} lm_path_sink;

static inline void lm_svg_skip_ws(const char **p) {
    while (**p && (isspace((unsigned char)**p) || **p == ',')) (*p)++;
}

static inline int lm_svg_read_num(const char **p, double *out) {
    lm_svg_skip_ws(p);
    if (!**p) return 0;
    char *end = NULL;
    *out = strtod(*p, &end);
    if (end == *p) return 0;
    *p = end;
    return 1;
}

static inline int lm_svg_read_flag(const char **p, int *out) {
    lm_svg_skip_ws(p);
    if (**p == '0' || **p == '1') {
        *out = **p - '0';
        (*p)++;
        return 1;
    }
    return 0;
}

static inline double lm_svg_vec_angle(double ux, double uy, double vx, double vy) {
    double dot = ux * vx + uy * vy;
    double len = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy));
    if (len == 0.0) return 0.0;
    double c = dot / len;
    if (c < -1.0) c = -1.0;
    if (c > 1.0) c = 1.0;
    double ang = acos(c);
    return (ux * vy - uy * vx < 0.0) ? -ang : ang;
}

static inline void lm_svg_arc_to(double x1, double y1, double rx, double ry, double x_rot_deg,
                                 int large_arc, int sweep, double x2, double y2,
                                 double cx_out, double cy_out, double scale,
                                 const lm_path_sink *sink, void *ctx) {
    const double pi = 3.14159265358979323846;
    if (fabs(x1 - x2) < 1e-9 && fabs(y1 - y2) < 1e-9) return;
    rx = fabs(rx);
    ry = fabs(ry);
    if (rx < 1e-9 || ry < 1e-9) {
        sink->line_to(ctx, cx_out + (x2 - 16.0) * scale, cy_out + (y2 - 16.0) * scale);
        return;
    }
    double phi = x_rot_deg * pi / 180.0;
    double cosp = cos(phi), sinp = sin(phi);
    double dx2 = (x1 - x2) * 0.5, dy2 = (y1 - y2) * 0.5;
    double x1p = cosp * dx2 + sinp * dy2;
    double y1p = -sinp * dx2 + cosp * dy2;
    double rx2 = rx * rx, ry2 = ry * ry;
    double x1p2 = x1p * x1p, y1p2 = y1p * y1p;
    double lam = x1p2 / rx2 + y1p2 / ry2;
    if (lam > 1.0) {
        double s = sqrt(lam);
        rx *= s; ry *= s;
        rx2 = rx * rx; ry2 = ry * ry;
    }
    double num = rx2 * ry2 - rx2 * y1p2 - ry2 * x1p2;
    double den = rx2 * y1p2 + ry2 * x1p2;
    double factor = (den > 0.0 && num > 0.0) ? sqrt(num / den) : 0.0;
    if (large_arc == sweep) factor = -factor;
    double cxp = factor * (rx * y1p / ry);
    double cyp = factor * (-ry * x1p / rx);
    double acx = cosp * cxp - sinp * cyp + (x1 + x2) * 0.5;
    double acy = sinp * cxp + cosp * cyp + (y1 + y2) * 0.5;
    double ux = (x1p - cxp) / rx, uy = (y1p - cyp) / ry;
    double vx = (-x1p - cxp) / rx, vy = (-y1p - cyp) / ry;
    double theta1 = lm_svg_vec_angle(1.0, 0.0, ux, uy);
    double dtheta = lm_svg_vec_angle(ux, uy, vx, vy);
    if (!sweep && dtheta > 0.0) dtheta -= 2.0 * pi;
    else if (sweep && dtheta < 0.0) dtheta += 2.0 * pi;
    int segs = (int)ceil(fabs(dtheta) / (pi * 0.5));
    if (segs < 1) segs = 1;
    double step = dtheta / segs;
    double alpha = (4.0 / 3.0) * tan(step * 0.25);
    for (int i = 0; i < segs; i++) {
        double t0 = theta1 + i * step;
        double t1 = t0 + step;
        double ct0 = cos(t0), st0 = sin(t0);
        double ct1 = cos(t1), st1 = sin(t1);
        double p1x = ct0 - alpha * st0, p1y = st0 + alpha * ct0;
        double p2x = ct1 + alpha * st1, p2y = st1 - alpha * ct1;
        double q1x = acx + cosp * rx * p1x - sinp * ry * p1y;
        double q1y = acy + sinp * rx * p1x + cosp * ry * p1y;
        double q2x = acx + cosp * rx * p2x - sinp * ry * p2y;
        double q2y = acy + sinp * rx * p2x + cosp * ry * p2y;
        double q3x = acx + cosp * rx * ct1 - sinp * ry * st1;
        double q3y = acy + sinp * rx * ct1 + cosp * ry * st1;
        sink->curve_to(ctx,
            cx_out + (q1x - 16.0) * scale, cy_out + (q1y - 16.0) * scale,
            cx_out + (q2x - 16.0) * scale, cy_out + (q2y - 16.0) * scale,
            cx_out + (q3x - 16.0) * scale, cy_out + (q3y - 16.0) * scale);
    }
}

static inline void lm_app_icon_trace(const char *d, double cx, double cy, double scale,
                                     const lm_path_sink *sink, void *ctx) {
    if (!d || !sink) return;
    const char *p = d;
    char cmd = 0, prev_cmd = 0;
    double x = 0.0, y = 0.0, sx = 0.0, sy = 0.0;
    double qx = 0.0, qy = 0.0;
    while (*p) {
        lm_svg_skip_ws(&p);
        if (!*p) break;
        if (isalpha((unsigned char)*p)) {
            cmd = *p++;
        } else if (!cmd) {
            break;
        }
        int rel = islower((unsigned char)cmd);
        char up = (char)toupper((unsigned char)cmd);
        if (up == 'Z') {
            sink->close_path(ctx);
            x = sx; y = sy;
            prev_cmd = up;
            cmd = 0;
        } else if (up == 'M') {
            double nx, ny;
            if (!lm_svg_read_num(&p, &nx) || !lm_svg_read_num(&p, &ny)) break;
            if (rel) { nx += x; ny += y; }
            x = sx = nx; y = sy = ny;
            sink->move_to(ctx, cx + (x - 16.0) * scale, cy + (y - 16.0) * scale);
            prev_cmd = up;
            cmd = rel ? 'l' : 'L';
        } else if (up == 'L') {
            double nx, ny;
            if (!lm_svg_read_num(&p, &nx) || !lm_svg_read_num(&p, &ny)) break;
            if (rel) { nx += x; ny += y; }
            x = nx; y = ny;
            sink->line_to(ctx, cx + (x - 16.0) * scale, cy + (y - 16.0) * scale);
            prev_cmd = up;
        } else if (up == 'H') {
            double nx;
            if (!lm_svg_read_num(&p, &nx)) break;
            x = rel ? (x + nx) : nx;
            sink->line_to(ctx, cx + (x - 16.0) * scale, cy + (y - 16.0) * scale);
            prev_cmd = up;
        } else if (up == 'V') {
            double ny;
            if (!lm_svg_read_num(&p, &ny)) break;
            y = rel ? (y + ny) : ny;
            sink->line_to(ctx, cx + (x - 16.0) * scale, cy + (y - 16.0) * scale);
            prev_cmd = up;
        } else if (up == 'Q') {
            double c1x, c1y, nx, ny;
            if (!lm_svg_read_num(&p, &c1x) || !lm_svg_read_num(&p, &c1y) ||
                !lm_svg_read_num(&p, &nx) || !lm_svg_read_num(&p, &ny)) break;
            if (rel) { c1x += x; c1y += y; nx += x; ny += y; }
            double b1x = x + (2.0 / 3.0) * (c1x - x);
            double b1y = y + (2.0 / 3.0) * (c1y - y);
            double b2x = nx + (2.0 / 3.0) * (c1x - nx);
            double b2y = ny + (2.0 / 3.0) * (c1y - ny);
            sink->curve_to(ctx,
                cx + (b1x - 16.0) * scale, cy + (b1y - 16.0) * scale,
                cx + (b2x - 16.0) * scale, cy + (b2y - 16.0) * scale,
                cx + (nx - 16.0) * scale, cy + (ny - 16.0) * scale);
            qx = c1x; qy = c1y;
            x = nx; y = ny;
            prev_cmd = up;
        } else if (up == 'T') {
            double nx, ny;
            if (!lm_svg_read_num(&p, &nx) || !lm_svg_read_num(&p, &ny)) break;
            if (rel) { nx += x; ny += y; }
            double c1x = (prev_cmd == 'Q' || prev_cmd == 'T') ? (2.0 * x - qx) : x;
            double c1y = (prev_cmd == 'Q' || prev_cmd == 'T') ? (2.0 * y - qy) : y;
            double b1x = x + (2.0 / 3.0) * (c1x - x);
            double b1y = y + (2.0 / 3.0) * (c1y - y);
            double b2x = nx + (2.0 / 3.0) * (c1x - nx);
            double b2y = ny + (2.0 / 3.0) * (c1y - ny);
            sink->curve_to(ctx,
                cx + (b1x - 16.0) * scale, cy + (b1y - 16.0) * scale,
                cx + (b2x - 16.0) * scale, cy + (b2y - 16.0) * scale,
                cx + (nx - 16.0) * scale, cy + (ny - 16.0) * scale);
            qx = c1x; qy = c1y;
            x = nx; y = ny;
            prev_cmd = up;
        } else if (up == 'A') {
            double rx, ry, xrot, nx, ny;
            int large_arc, sweep;
            if (!lm_svg_read_num(&p, &rx) || !lm_svg_read_num(&p, &ry) ||
                !lm_svg_read_num(&p, &xrot) || !lm_svg_read_flag(&p, &large_arc) ||
                !lm_svg_read_flag(&p, &sweep) || !lm_svg_read_num(&p, &nx) ||
                !lm_svg_read_num(&p, &ny)) break;
            if (rel) { nx += x; ny += y; }
            lm_svg_arc_to(x, y, rx, ry, xrot, large_arc, sweep, nx, ny, cx, cy, scale, sink, ctx);
            x = nx; y = ny;
            prev_cmd = up;
        } else {
            break;
        }
    }
}

#endif /* LUMEN_APP_ICONS_H */
