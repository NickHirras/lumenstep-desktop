// SPDX-License-Identifier: GPL-2.0-or-later
// Persistent Wayland virtual keyboard & non-grabbing input-method helper for
// the LumenStep on-screen keyboard. Reads JSON commands on stdin and emits IME
// focus/content-type events on stdout.
//
// `lumen-vkbd --type` is for a program that has text to type, such as Voice
// Dictation: it leaves the input method alone, types the commands on stdin a
// key at a time and exits at their end, 0 when the compositor took them all.
// Every character goes on the key a keyboard of the layout has for it, so an
// app that looks at which key was pressed sees Space for a space.
#define _GNU_SOURCE
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>
#include <xkbcommon/xkbcommon-keysyms.h>

#include "virtual-keyboard-client.h"
#include "input-method-client.h"

#define MOD_SHIFT 1u
#define MOD_CAPS  2u
#define MOD_CTRL  4u
#define MOD_ALT   8u
#define MOD_SUPER 64u

/* The key a character of no key is typed on: KEY_RO, which a browser knows (it drops a key it has
 * no name for) and which no layout of ours and no page gives a meaning. */
#define UNICODE_EVDEV_KEY 89u
#define UNICODE_XKB_KEY   (UNICODE_EVDEV_KEY + 8u)
#define MAX_CMD_LINE      65536
#define MAX_TEXT_BUF      16384
#define MAX_SURROUNDING   4000
/* input-method-v2 uses text-input-v3 content and change-cause values. */
#define PRIVATE_TEXT_HINTS 0xc0u
#define PURPOSE_PASSWORD 8u
#define PURPOSE_PIN      9u
#define PURPOSE_TERMINAL 13u
#define CHANGE_CAUSE_OTHER 1u

struct surrounding {
	char text[MAX_SURROUNDING + 1];
	uint32_t cursor, anchor;
	bool valid;
};

struct sym_entry {
	xkb_keysym_t sym;
	uint32_t evdev;
	uint32_t mods;
};

struct state {
	struct wl_display *display;
	struct wl_registry *registry;
	struct wl_seat *seat;
	struct zwp_virtual_keyboard_manager_v1 *vkbd_mgr;
	struct zwp_virtual_keyboard_v1 *vkbd;
	struct zwp_input_method_manager_v2 *im_mgr;
	struct zwp_input_method_v2 *im;

	struct xkb_context *xkb_ctx;
	struct xkb_keymap *keymap;
	char layout[64];
	char variant[64];
	struct sym_entry *sym_map;
	size_t sym_count;
	size_t sym_cap;
	bool unicode_slot_loaded;
	xkb_keysym_t unicode_slot_sym;

	uint32_t mod_shift;
	uint32_t mod_caps;
	uint32_t mod_ctrl;
	uint32_t mod_alt;
	uint32_t mod_super;
	uint32_t base_depressed;
	uint32_t base_latched;
	uint32_t base_locked;

	bool im_available;
	bool im_pending_active;
	bool im_pending_activation;
	bool im_pending_external_change;
	uint32_t im_pending_hint;
	uint32_t im_pending_purpose;
	bool im_active;
	uint32_t im_hint;
	uint32_t im_purpose;
	uint32_t im_serial;
	bool im_ever_reported;
	uint32_t im_focus_serial;
	struct surrounding pending_surrounding, surrounding;
	struct surrounding swipe_expected;
	uint32_t swipe_bytes;
	bool swipe_confirmed;
	bool running;
	long pace_ns; /* --type: the wait after each key, for apps that lose keys sent all at once */
};

static void
pace(struct state *st)
{
	if (st->pace_ns > 0) {
		wl_display_flush(st->display);
		nanosleep(&(struct timespec){ .tv_nsec = st->pace_ns }, NULL);
	}
}

static uint32_t
now_ms(void)
{
	struct timespec ts = {0};
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint32_t)((uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000L));
}

static uint32_t
map_mods(const struct state *st, uint32_t mask)
{
	uint32_t out = 0;
	if (mask & MOD_SHIFT) out |= st->mod_shift;
	if (mask & MOD_CAPS)  out |= st->mod_caps;
	if (mask & MOD_CTRL)  out |= st->mod_ctrl;
	if (mask & MOD_ALT)   out |= st->mod_alt;
	if (mask & MOD_SUPER) out |= st->mod_super;
	return out;
}

static int
sym_entry_cmp(const void *a, const void *b)
{
	const struct sym_entry *ea = a;
	const struct sym_entry *eb = b;
	if (ea->sym < eb->sym) return -1;
	if (ea->sym > eb->sym) return 1;
	/* The lowest key first: Shift+4 for a dollar and not the key some keyboards have for it, far
	 * from the letters, which a browser has no name for and drops. */
	if (ea->evdev < eb->evdev) return -1;
	if (ea->evdev > eb->evdev) return 1;
	if (ea->mods < eb->mods) return -1;
	if (ea->mods > eb->mods) return 1;
	return 0;
}

static void
sym_map_clear(struct state *st)
{
	free(st->sym_map);
	st->sym_map = NULL;
	st->sym_count = 0;
	st->sym_cap = 0;
}

static void
sym_map_add(struct state *st, xkb_keysym_t sym, uint32_t evdev, uint32_t mods)
{
	if (sym == XKB_KEY_NoSymbol) {
		return;
	}
	if (st->sym_count == st->sym_cap) {
		size_t next = st->sym_cap ? st->sym_cap * 2 : 512;
		struct sym_entry *buf = realloc(st->sym_map, next * sizeof(*buf));
		if (!buf) {
			return;
		}
		st->sym_map = buf;
		st->sym_cap = next;
	}
	st->sym_map[st->sym_count++] = (struct sym_entry){
		.sym = sym,
		.evdev = evdev,
		.mods = mods,
	};
}

static const struct sym_entry *
sym_map_find(const struct state *st, xkb_keysym_t sym)
{
	size_t lo = 0, hi = st->sym_count;
	while (lo < hi) {
		size_t mid = lo + (hi - lo) / 2;
		if (st->sym_map[mid].sym < sym) {
			lo = mid + 1;
		} else {
			hi = mid;
		}
	}
	if (lo < st->sym_count && st->sym_map[lo].sym == sym) {
		return &st->sym_map[lo];
	}
	return NULL;
}

static void
upload_keymap_string(struct state *st, const char *str)
{
	if (!st->vkbd || !str) {
		return;
	}
	size_t len = strlen(str) + 1;
	int fd = memfd_create("lumen-vkbd-keymap", MFD_CLOEXEC);
	if (fd < 0) {
		return;
	}
	if (ftruncate(fd, (off_t)len) != 0) {
		close(fd);
		return;
	}
	size_t off = 0;
	while (off < len) {
		ssize_t w = write(fd, str + off, len - off);
		if (w <= 0) {
			if (w < 0 && errno == EINTR) continue;
			close(fd);
			return;
		}
		off += (size_t)w;
	}
	zwp_virtual_keyboard_v1_keymap(st->vkbd, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd, (uint32_t)len);
	close(fd);
	wl_display_flush(st->display);
}

static void
build_sym_map(struct state *st)
{
	sym_map_clear(st);
	if (!st->keymap) {
		return;
	}
	xkb_keycode_t min_kc = xkb_keymap_min_keycode(st->keymap);
	xkb_keycode_t max_kc = xkb_keymap_max_keycode(st->keymap);
	for (xkb_keycode_t kc = min_kc; kc <= max_kc; kc++) {
		if (kc < 8 || kc == UNICODE_XKB_KEY) {
			continue;
		}
		uint32_t evdev = kc - 8;
		if (xkb_keymap_num_layouts_for_key(st->keymap, kc) < 1) {
			continue;
		}
		xkb_level_index_t levels = xkb_keymap_num_levels_for_key(st->keymap, kc, 0);
		if (levels > 2) levels = 2;
		for (xkb_level_index_t lv = 0; lv < levels; lv++) {
			const xkb_keysym_t *syms = NULL;
			int n = xkb_keymap_key_get_syms_by_level(st->keymap, kc, 0, lv, &syms);
			if (n == 1 && syms[0] != XKB_KEY_NoSymbol) {
				sym_map_add(st, syms[0], evdev, lv == 1 ? MOD_SHIFT : 0u);
			}
		}
	}
	if (st->sym_count > 1) {
		qsort(st->sym_map, st->sym_count, sizeof(*st->sym_map), sym_entry_cmp);
	}
	size_t w = 0;
	for (size_t i = 0; i < st->sym_count; i++) {
		if (w == 0 || st->sym_map[i].sym != st->sym_map[w - 1].sym) {
			st->sym_map[w++] = st->sym_map[i];
		}
	}
	st->sym_count = w;
}

static bool
load_layout(struct state *st, const char *layout, const char *variant)
{
	if (!st->xkb_ctx) {
		return false;
	}
	struct xkb_rule_names names = {
		.rules = "evdev",
		.model = "pc105",
		.layout = (layout && *layout) ? layout : "us",
		.variant = (variant && *variant) ? variant : "",
		.options = "",
	};
	struct xkb_keymap *km = xkb_keymap_new_from_names(
		st->xkb_ctx, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
	if (!km) {
		names.layout = "us";
		names.variant = "";
		km = xkb_keymap_new_from_names(st->xkb_ctx, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
		if (!km) {
			return false;
		}
	}
	char *str = xkb_keymap_get_as_string(km, XKB_KEYMAP_FORMAT_TEXT_V1);
	if (!str) {
		xkb_keymap_unref(km);
		return false;
	}
	if (st->keymap) {
		xkb_keymap_unref(st->keymap);
	}
	st->keymap = km;
	snprintf(st->layout, sizeof(st->layout), "%s", names.layout);
	snprintf(st->variant, sizeof(st->variant), "%s", names.variant);

	xkb_mod_index_t idx;
	idx = xkb_keymap_mod_get_index(km, XKB_MOD_NAME_SHIFT);
	st->mod_shift = idx != XKB_MOD_INVALID ? (1u << idx) : (1u << 0);
	idx = xkb_keymap_mod_get_index(km, XKB_MOD_NAME_CAPS);
	st->mod_caps = idx != XKB_MOD_INVALID ? (1u << idx) : (1u << 1);
	idx = xkb_keymap_mod_get_index(km, XKB_MOD_NAME_CTRL);
	st->mod_ctrl = idx != XKB_MOD_INVALID ? (1u << idx) : (1u << 2);
	idx = xkb_keymap_mod_get_index(km, XKB_MOD_NAME_ALT);
	st->mod_alt = idx != XKB_MOD_INVALID ? (1u << idx) : (1u << 3);
	idx = xkb_keymap_mod_get_index(km, XKB_MOD_NAME_LOGO);
	st->mod_super = idx != XKB_MOD_INVALID ? (1u << idx) : (1u << 6);

	build_sym_map(st);
	st->unicode_slot_loaded = false;
	upload_keymap_string(st, str);
	free(str);
	return true;
}

static void
send_unicode_fallback(struct state *st, uint32_t cp)
{
	if (!st->vkbd || cp == 0) {
		return;
	}
	xkb_keysym_t sym = xkb_utf32_to_keysym(cp);
	if (sym == XKB_KEY_NoSymbol) {
		return;
	}
	char sym_name[32];
	if (cp <= 0xFFFF) {
		snprintf(sym_name, sizeof(sym_name), "U%04X", cp);
	} else {
		snprintf(sym_name, sizeof(sym_name), "U%08X", cp);
	}
	char km_buf[1024];
	int n = snprintf(km_buf, sizeof(km_buf),
		"xkb_keymap {\n"
		"xkb_keycodes \"(unnamed)\" {\n"
		"  minimum = 8;\n"
		"  maximum = 255;\n"
		"  <UNI> = %u;\n"
		"};\n"
		"xkb_types \"(unnamed)\" { include \"complete\" };\n"
		"xkb_compatibility \"(unnamed)\" { include \"complete\" };\n"
		"xkb_symbols \"(unnamed)\" {\n"
		"  key <UNI> { [ %s ] };\n"
		"};\n"
		"};\n", UNICODE_XKB_KEY, sym_name);
	if (n <= 0 || n >= (int)sizeof(km_buf)) {
		return;
	}
	upload_keymap_string(st, km_buf);
	uint32_t t = now_ms();
	zwp_virtual_keyboard_v1_modifiers(st->vkbd, 0, 0, 0, 0);
	zwp_virtual_keyboard_v1_key(st->vkbd, t, UNICODE_EVDEV_KEY, WL_KEYBOARD_KEY_STATE_PRESSED);
	zwp_virtual_keyboard_v1_key(st->vkbd, t + 1, UNICODE_EVDEV_KEY, WL_KEYBOARD_KEY_STATE_RELEASED);
	pace(st);
	/* Restore primary XKB keymap so subsequent regular keys work cleanly. */
	if (st->keymap) {
		char *str = xkb_keymap_get_as_string(st->keymap, XKB_KEYMAP_FORMAT_TEXT_V1);
		if (str) {
			upload_keymap_string(st, str);
			free(str);
		}
	}
	zwp_virtual_keyboard_v1_modifiers(st->vkbd,
		map_mods(st, st->base_depressed),
		map_mods(st, st->base_latched),
		map_mods(st, st->base_locked), 0);
}

static void
tap_evdev_with_mods(struct state *st, uint32_t evdev, uint32_t mods)
{
	if (!st->vkbd) {
		return;
	}
	uint32_t t = now_ms();
	uint32_t dep = map_mods(st, st->base_depressed | mods);
	uint32_t lat = map_mods(st, st->base_latched);
	uint32_t lck = map_mods(st, st->base_locked);
	if (dep != map_mods(st, st->base_depressed)) {
		zwp_virtual_keyboard_v1_modifiers(st->vkbd, dep, lat, lck, 0);
	}
	zwp_virtual_keyboard_v1_key(st->vkbd, t, evdev, WL_KEYBOARD_KEY_STATE_PRESSED);
	zwp_virtual_keyboard_v1_key(st->vkbd, t + 1, evdev, WL_KEYBOARD_KEY_STATE_RELEASED);
	if (dep != map_mods(st, st->base_depressed)) {
		zwp_virtual_keyboard_v1_modifiers(st->vkbd,
			map_mods(st, st->base_depressed), lat, lck, 0);
	}
	pace(st);
}

static void
tap_sym_with_mods(struct state *st, const char *sym_name, uint32_t extra_mods)
{
	if (!sym_name || !*sym_name || !st->vkbd) {
		return;
	}
	/* Standalone modifier tap (e.g. Super_L to toggle All Apps). */
	if (!strcmp(sym_name, "Super_L") || !strcmp(sym_name, "Super_R")) {
		uint32_t t = now_ms();
		uint32_t ev = !strcmp(sym_name, "Super_R") ? 126u : 125u;
		zwp_virtual_keyboard_v1_modifiers(st->vkbd, map_mods(st, extra_mods), 0, map_mods(st, st->base_locked), 0);
		zwp_virtual_keyboard_v1_key(st->vkbd, t, ev, WL_KEYBOARD_KEY_STATE_PRESSED);
		zwp_virtual_keyboard_v1_key(st->vkbd, t + 1, ev, WL_KEYBOARD_KEY_STATE_RELEASED);
		zwp_virtual_keyboard_v1_modifiers(st->vkbd,
			map_mods(st, st->base_depressed),
			map_mods(st, st->base_latched),
			map_mods(st, st->base_locked), 0);
		wl_display_flush(st->display);
		return;
	}
	xkb_keysym_t sym = xkb_keysym_from_name(sym_name, XKB_KEYSYM_NO_FLAGS);
	if (sym == XKB_KEY_NoSymbol && strlen(sym_name) == 1) {
		sym = xkb_utf32_to_keysym((unsigned char)sym_name[0]);
	}
	if (sym != XKB_KEY_NoSymbol) {
		const struct sym_entry *e = sym_map_find(st, sym);
		if (e) {
			tap_evdev_with_mods(st, e->evdev, e->mods | extra_mods);
			wl_display_flush(st->display);
			return;
		}
		uint32_t cp = xkb_keysym_to_utf32(sym);
		if (cp > 0 && extra_mods == 0) {
			send_unicode_fallback(st, cp);
			wl_display_flush(st->display);
		}
	}
}

static uint32_t
utf8_next(const char **p)
{
	const unsigned char *s = (const unsigned char *)*p;
	if (!*s) return 0;
	if (s[0] < 0x80) {
		*p += 1;
		return s[0];
	}
	if ((s[0] & 0xE0) == 0xC0 && (s[1] & 0xC0) == 0x80) {
		*p += 2;
		return ((uint32_t)(s[0] & 0x1F) << 6) | (uint32_t)(s[1] & 0x3F);
	}
	if ((s[0] & 0xF0) == 0xE0 && (s[1] & 0xC0) == 0x80 && (s[2] & 0xC0) == 0x80) {
		*p += 3;
		return ((uint32_t)(s[0] & 0x0F) << 12) | ((uint32_t)(s[1] & 0x3F) << 6)
			| (uint32_t)(s[2] & 0x3F);
	}
	if ((s[0] & 0xF8) == 0xF0 && (s[1] & 0xC0) == 0x80
			&& (s[2] & 0xC0) == 0x80 && (s[3] & 0xC0) == 0x80) {
		*p += 4;
		return ((uint32_t)(s[0] & 0x07) << 18) | ((uint32_t)(s[1] & 0x3F) << 12)
			| ((uint32_t)(s[2] & 0x3F) << 6) | (uint32_t)(s[3] & 0x3F);
	}
	*p += 1;
	return 0;
}

static bool
has_non_ascii(const char *s)
{
	for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
		if (*p >= 0x80) return true;
	}
	return false;
}

static void
send_text(struct state *st, const char *text, bool prefer_ime)
{
	if (!text || !*text) {
		return;
	}
	if (st->im && st->im_active && prefer_ime
			&& st->base_depressed == 0 && st->base_latched == 0
			&& (has_non_ascii(text) || strlen(text) > 1)) {
		zwp_input_method_v2_commit_string(st->im, text);
		zwp_input_method_v2_commit(st->im, st->im_serial);
		wl_display_flush(st->display);
		return;
	}
	const char *p = text;
	uint32_t cp;
	while ((cp = utf8_next(&p)) != 0) {
		if (cp == '\n') {
			tap_sym_with_mods(st, "Return", 0);
			continue;
		}
		if (cp == '\t') {
			tap_sym_with_mods(st, "Tab", 0);
			continue;
		}
		xkb_keysym_t sym = xkb_utf32_to_keysym(cp);
		const struct sym_entry *e = sym != XKB_KEY_NoSymbol ? sym_map_find(st, sym) : NULL;
		if (e) {
			tap_evdev_with_mods(st, e->evdev, e->mods);
		} else if (st->im && st->im_active && st->base_depressed == 0 && st->base_latched == 0) {
			char mb[8] = {0};
			if (cp < 0x80) {
				mb[0] = (char)cp;
			} else if (cp < 0x800) {
				mb[0] = (char)(0xC0 | (cp >> 6));
				mb[1] = (char)(0x80 | (cp & 0x3F));
			} else if (cp < 0x10000) {
				mb[0] = (char)(0xE0 | (cp >> 12));
				mb[1] = (char)(0x80 | ((cp >> 6) & 0x3F));
				mb[2] = (char)(0x80 | (cp & 0x3F));
			} else {
				mb[0] = (char)(0xF0 | (cp >> 18));
				mb[1] = (char)(0x80 | ((cp >> 12) & 0x3F));
				mb[2] = (char)(0x80 | ((cp >> 6) & 0x3F));
				mb[3] = (char)(0x80 | (cp & 0x3F));
			}
			zwp_input_method_v2_commit_string(st->im, mb);
			zwp_input_method_v2_commit(st->im, st->im_serial);
		} else {
			send_unicode_fallback(st, cp);
		}
	}
	wl_display_flush(st->display);
}

static void
forget_swipe(struct state *st)
{
	st->swipe_bytes = 0;
	st->swipe_confirmed = false;
	memset(&st->swipe_expected, 0, sizeof(st->swipe_expected));
}

static bool
im_private(uint32_t hint, uint32_t purpose)
{
	return (hint & PRIVATE_TEXT_HINTS) || purpose == PURPOSE_PASSWORD
		|| purpose == PURPOSE_PIN || purpose == PURPOSE_TERMINAL;
}

static bool
same_surrounding(const struct surrounding *a, const struct surrounding *b)
{
	return a->valid && b->valid && a->cursor == b->cursor && a->anchor == b->anchor
		&& !strcmp(a->text, b->text);
}

static void
send_swipe(struct state *st, const char *text)
{
	forget_swipe(st);
	if (st->im_active && im_private(st->im_hint, st->im_purpose)) return;
	struct surrounding *from = &st->surrounding;
	size_t bytes = strlen(text);
	if (st->im_active && !st->base_depressed && !st->base_latched
			&& from->valid && from->cursor == from->anchor && bytes
			&& bytes + strlen(from->text) <= MAX_SURROUNDING) {
		struct surrounding *expected = &st->swipe_expected;
		memcpy(expected->text, from->text, from->cursor);
		memcpy(expected->text + from->cursor, text, bytes);
		strcpy(expected->text + from->cursor + bytes, from->text + from->cursor);
		expected->cursor = expected->anchor = from->cursor + bytes;
		expected->valid = true;
		st->swipe_bytes = bytes;
	}
	memset(from, 0, sizeof(*from));
	// Use a single IM commit even for a one-letter swipe. Virtual keystrokes
	// cannot acknowledge that the whole insertion reached this field.
	if (st->im_active && !st->base_depressed && !st->base_latched) {
		zwp_input_method_v2_commit_string(st->im, text);
		zwp_input_method_v2_commit(st->im, st->im_serial);
		wl_display_flush(st->display);
	} else {
		send_text(st, text, false);
	}
}

static void
undo_swipe(struct state *st)
{
	bool confirmed = st->im_active && st->swipe_confirmed
		&& same_surrounding(&st->surrounding, &st->swipe_expected);
	uint32_t bytes = st->swipe_bytes;
	forget_swipe(st);
	memset(&st->surrounding, 0, sizeof(st->surrounding));
	if (confirmed) {
		zwp_input_method_v2_delete_surrounding_text(st->im, bytes, 0);
		zwp_input_method_v2_commit(st->im, st->im_serial);
		wl_display_flush(st->display);
	} else {
		tap_sym_with_mods(st, "BackSpace", 0);
		printf("{\"type\":\"swipeFallback\",\"focus\":%u}\n", st->im_focus_serial);
		fflush(stdout);
	}
}

/* ---- Input method v2 callbacks (never grabs physical keyboard!) ---- */

static void
im_activate(void *data, struct zwp_input_method_v2 *im)
{
	(void)im;
	struct state *st = data;
	forget_swipe(st);
	memset(&st->pending_surrounding, 0, sizeof(st->pending_surrounding));
	memset(&st->surrounding, 0, sizeof(st->surrounding));
	st->im_pending_hint = 0;
	st->im_pending_purpose = 0;
	st->im_pending_active = true;
	st->im_pending_activation = true;
}

static void
im_deactivate(void *data, struct zwp_input_method_v2 *im)
{
	(void)im;
	struct state *st = data;
	forget_swipe(st);
	memset(&st->pending_surrounding, 0, sizeof(st->pending_surrounding));
	memset(&st->surrounding, 0, sizeof(st->surrounding));
	st->im_pending_active = false;
	st->im_pending_activation = false;
	st->im_pending_hint = 0;
	st->im_pending_purpose = 0;
}

static void
im_surrounding(void *data, struct zwp_input_method_v2 *im,
	const char *text, uint32_t cursor, uint32_t anchor)
{
	(void)im;
	struct state *st = data;
	struct surrounding *pending = &st->pending_surrounding;
	memset(pending, 0, sizeof(*pending));
	size_t bytes = strlen(text);
	if (bytes > MAX_SURROUNDING || cursor > bytes || anchor > bytes
			|| ((unsigned char)text[cursor] & 0xc0) == 0x80
			|| ((unsigned char)text[anchor] & 0xc0) == 0x80) return;
	memcpy(pending->text, text, bytes + 1);
	pending->cursor = cursor;
	pending->anchor = anchor;
	pending->valid = true;
}

static void
im_cause(void *data, struct zwp_input_method_v2 *im, uint32_t cause)
{
	(void)im;
	struct state *st = data;
	st->im_pending_external_change = cause == CHANGE_CAUSE_OTHER;
}

static void
im_content_type(void *data, struct zwp_input_method_v2 *im, uint32_t hint, uint32_t purpose)
{
	(void)im;
	struct state *st = data;
	st->im_pending_hint = hint;
	st->im_pending_purpose = purpose;
}

static void
im_done(void *data, struct zwp_input_method_v2 *im)
{
	(void)im;
	struct state *st = data;
	st->im_serial++;
	bool changed = !st->im_ever_reported || st->im_pending_activation
		|| st->im_active != st->im_pending_active
		|| st->im_hint != st->im_pending_hint
		|| st->im_purpose != st->im_pending_purpose;
	if (changed) {
		forget_swipe(st);
		st->im_focus_serial = st->im_serial;
	}
	struct surrounding *next = &st->pending_surrounding;
	if (!st->im_pending_active || im_private(st->im_pending_hint, st->im_pending_purpose))
		memset(next, 0, sizeof(*next));
	if (st->swipe_bytes) {
		struct surrounding *expected = &st->swipe_expected;
		if (!st->im_pending_external_change && same_surrounding(next, expected))
			st->swipe_confirmed = true;
		else if (!st->swipe_confirmed && !st->im_pending_external_change
				&& next->valid && !*next->text && expected->cursor > st->swipe_bytes
				&& !expected->text[expected->cursor]) {
			// A native editor drops its previous IM insertion first. This
			// empty update cannot authorize deletion. Wait for the exact
			// new insertion at the end of the new, empty context.
			memmove(expected->text, expected->text + expected->cursor - st->swipe_bytes,
				st->swipe_bytes + 1);
			expected->cursor = expected->anchor = st->swipe_bytes;
		} else {
			forget_swipe(st);
		}
	}
	st->surrounding = *next;
	memset(next, 0, sizeof(*next));
	st->im_active = st->im_pending_active;
	st->im_hint = st->im_pending_hint;
	st->im_purpose = st->im_pending_purpose;
	st->im_ever_reported = true;
	if (changed) {
		printf("{\"type\":\"ime\",\"available\":true,\"active\":%s,\"hint\":%u,\"purpose\":%u,\"serial\":%u,\"activated\":%s}\n",
			st->im_active ? "true" : "false", st->im_hint, st->im_purpose, st->im_serial,
			st->im_pending_activation ? "true" : "false");
		fflush(stdout);
	}
	st->im_pending_activation = false;
	st->im_pending_external_change = false;
}

static void
im_unavailable(void *data, struct zwp_input_method_v2 *im)
{
	struct state *st = data;
	if (st->im == im) {
		zwp_input_method_v2_destroy(im);
		st->im = NULL;
	}
	forget_swipe(st);
	memset(&st->pending_surrounding, 0, sizeof(st->pending_surrounding));
	memset(&st->surrounding, 0, sizeof(st->surrounding));
	st->im_available = false;
	st->im_active = false;
	printf("{\"type\":\"ime\",\"available\":false,\"active\":false}\n");
	fflush(stdout);
}

static const struct zwp_input_method_v2_listener im_listener = {
	.activate = im_activate,
	.deactivate = im_deactivate,
	.surrounding_text = im_surrounding,
	.text_change_cause = im_cause,
	.content_type = im_content_type,
	.done = im_done,
	.unavailable = im_unavailable,
};

/* ---- Wayland registry ---- */

static void
reg_global(void *data, struct wl_registry *reg, uint32_t name,
	const char *iface, uint32_t version)
{
	struct state *st = data;
	if (!strcmp(iface, wl_seat_interface.name) && !st->seat) {
		st->seat = wl_registry_bind(reg, name, &wl_seat_interface, version < 5 ? version : 5);
	} else if (!strcmp(iface, zwp_virtual_keyboard_manager_v1_interface.name) && !st->vkbd_mgr) {
		st->vkbd_mgr = wl_registry_bind(reg, name, &zwp_virtual_keyboard_manager_v1_interface, 1);
	} else if (!strcmp(iface, zwp_input_method_manager_v2_interface.name) && !st->im_mgr) {
		st->im_mgr = wl_registry_bind(reg, name, &zwp_input_method_manager_v2_interface, 1);
	}
}

static void
reg_remove(void *data, struct wl_registry *reg, uint32_t name)
{
	(void)data; (void)reg; (void)name;
}

static const struct wl_registry_listener reg_listener = {
	.global = reg_global,
	.global_remove = reg_remove,
};

/* ---- Minimal JSON helpers for stdin commands ---- */

static const char *
json_find(const char *json, const char *key)
{
	char pat[64];
	int n = snprintf(pat, sizeof(pat), "\"%s\"", key);
	if (n <= 0 || n >= (int)sizeof(pat)) return NULL;
	const char *p = json;
	while ((p = strstr(p, pat)) != NULL) {
		p += n;
		while (*p && isspace((unsigned char)*p)) p++;
		if (*p != ':') continue;
		p++;
		while (*p && isspace((unsigned char)*p)) p++;
		return p;
	}
	return NULL;
}

static int
hex_val(char c)
{
	if (c >= '0' && c <= '9') return c - '0';
	if (c >= 'a' && c <= 'f') return c - 'a' + 10;
	if (c >= 'A' && c <= 'F') return c - 'A' + 10;
	return -1;
}

static int
parse_hex4(const char *p)
{
	int v = 0;
	for (int i = 0; i < 4; i++) {
		int d = hex_val(p[i]);
		if (d < 0) return -1;
		v = (v << 4) | d;
	}
	return v;
}

static void
append_utf8(char *out, size_t cap, size_t *pos, uint32_t cp)
{
	if (cp < 0x80) {
		if (*pos + 1 < cap) out[(*pos)++] = (char)cp;
	} else if (cp < 0x800) {
		if (*pos + 2 < cap) {
			out[(*pos)++] = (char)(0xC0 | (cp >> 6));
			out[(*pos)++] = (char)(0x80 | (cp & 0x3F));
		}
	} else if (cp < 0x10000) {
		if (*pos + 3 < cap) {
			out[(*pos)++] = (char)(0xE0 | (cp >> 12));
			out[(*pos)++] = (char)(0x80 | ((cp >> 6) & 0x3F));
			out[(*pos)++] = (char)(0x80 | (cp & 0x3F));
		}
	} else if (cp <= 0x10FFFF) {
		if (*pos + 4 < cap) {
			out[(*pos)++] = (char)(0xF0 | (cp >> 18));
			out[(*pos)++] = (char)(0x80 | ((cp >> 12) & 0x3F));
			out[(*pos)++] = (char)(0x80 | ((cp >> 6) & 0x3F));
			out[(*pos)++] = (char)(0x80 | (cp & 0x3F));
		}
	}
}

static bool
json_get_str(const char *json, const char *key, char *out, size_t cap)
{
	const char *p = json_find(json, key);
	if (!p || *p != '"') return false;
	p++;
	size_t pos = 0;
	while (*p && *p != '"') {
		if (*p == '\\') {
			p++;
			if (!*p) break;
			if (*p == 'n') append_utf8(out, cap, &pos, '\n');
			else if (*p == 't') append_utf8(out, cap, &pos, '\t');
			else if (*p == 'r') append_utf8(out, cap, &pos, '\r');
			else if (*p == 'b') append_utf8(out, cap, &pos, '\b');
			else if (*p == 'f') append_utf8(out, cap, &pos, '\f');
			else if (*p == 'u') {
				int hi = parse_hex4(p + 1);
				if (hi >= 0) {
					p += 4;
					uint32_t cp = (uint32_t)hi;
					if (cp >= 0xD800 && cp <= 0xDBFF && p[1] == '\\' && p[2] == 'u') {
						int lo = parse_hex4(p + 3);
						if (lo >= 0xDC00 && lo <= 0xDFFF) {
							cp = 0x10000 + (((cp - 0xD800) << 10) | ((uint32_t)lo - 0xDC00));
							p += 6;
						}
					}
					append_utf8(out, cap, &pos, cp);
				}
			} else {
				append_utf8(out, cap, &pos, (unsigned char)*p);
			}
			p++;
		} else {
			if (pos + 1 < cap) out[pos++] = *p;
			p++;
		}
	}
	out[pos] = '\0';
	return true;
}

static bool
json_get_uint(const char *json, const char *key, uint32_t *out)
{
	const char *p = json_find(json, key);
	if (!p || !isdigit((unsigned char)*p)) return false;
	char *end = NULL;
	unsigned long v = strtoul(p, &end, 10);
	if (end == p) return false;
	*out = (uint32_t)v;
	return true;
}

static bool
json_get_bool(const char *json, const char *key, bool *out)
{
	const char *p = json_find(json, key);
	if (!p) return false;
	if (!strncmp(p, "true", 4)) { *out = true; return true; }
	if (!strncmp(p, "false", 5)) { *out = false; return true; }
	return false;
}

static void
handle_command(struct state *st, const char *line)
{
	char op[32] = {0};
	if (!json_get_str(line, "cmd", op, sizeof(op))) {
		return;
	}
	if (!strcmp(op, "undoSwipe") || !strcmp(op, "swipe")) {
		uint32_t focus;
		if (json_get_uint(line, "focus", &focus) && focus != st->im_focus_serial) return;
	}
	if (!strcmp(op, "undoSwipe")) {
		undo_swipe(st);
		return;
	}
	if (!strcmp(op, "swipe")) {
		char text[MAX_TEXT_BUF] = {0};
		if (json_get_str(line, "text", text, sizeof(text))) send_swipe(st, text);
		return;
	}
	forget_swipe(st);
	if (!strcmp(op, "key") || !strcmp(op, "text") || !strcmp(op, "replace"))
		memset(&st->surrounding, 0, sizeof(st->surrounding));
	if (!strcmp(op, "key")) {
		char sym[64] = {0};
		uint32_t mods = 0;
		json_get_uint(line, "mods", &mods);
		if (json_get_str(line, "key", sym, sizeof(sym))) {
			tap_sym_with_mods(st, sym, mods);
		}
	} else if (!strcmp(op, "mods")) {
		uint32_t dep = 0, lat = 0, lck = 0;
		json_get_uint(line, "depressed", &dep);
		json_get_uint(line, "latched", &lat);
		json_get_uint(line, "locked", &lck);
		st->base_depressed = dep;
		st->base_latched = lat;
		st->base_locked = lck;
		if (st->vkbd) {
			zwp_virtual_keyboard_v1_modifiers(st->vkbd,
				map_mods(st, dep), map_mods(st, lat), map_mods(st, lck), 0);
			wl_display_flush(st->display);
		}
	} else if (!strcmp(op, "text")) {
		char text[MAX_TEXT_BUF] = {0};
		bool prefer_ime = true;
		json_get_bool(line, "prefer_ime", &prefer_ime);
		if (json_get_str(line, "text", text, sizeof(text))) {
			send_text(st, text, prefer_ime);
		}
	} else if (!strcmp(op, "replace")) {
		uint32_t bs = 0;
		char text[MAX_TEXT_BUF] = {0};
		bool prefer_ime = false;
		json_get_uint(line, "bs", &bs);
		json_get_bool(line, "prefer_ime", &prefer_ime);
		if (bs > 256) bs = 256;
		const struct sym_entry *e = sym_map_find(st, XKB_KEY_BackSpace);
		if (e && bs > 0) {
			for (uint32_t i = 0; i < bs; i++) {
				tap_evdev_with_mods(st, e->evdev, 0);
			}
			wl_display_flush(st->display);
		}
		if (json_get_str(line, "text", text, sizeof(text)) && text[0]) {
			send_text(st, text, prefer_ime);
		}
	} else if (!strcmp(op, "layout")) {
		char layout[64] = {0};
		char variant[64] = {0};
		json_get_str(line, "layout", layout, sizeof(layout));
		json_get_str(line, "variant", variant, sizeof(variant));
		load_layout(st, layout, variant);
	} else if (!strcmp(op, "quit")) {
		st->running = false;
	}
}

int
main(int argc, char **argv)
{
	bool typing = argc > 1 && !strcmp(argv[1], "--type");
	struct state st = { .running = true, .pace_ns = typing ? 2000000L : 0 };
	st.display = wl_display_connect(NULL);
	if (!st.display) {
		fprintf(stderr, "lumen-vkbd: cannot connect to Wayland display\n");
		return 1;
	}
	st.registry = wl_display_get_registry(st.display);
	wl_registry_add_listener(st.registry, &reg_listener, &st);
	wl_display_roundtrip(st.display);
	if (!st.seat || !st.vkbd_mgr) {
		fprintf(stderr, "lumen-vkbd: missing wl_seat or virtual keyboard manager\n");
		return 1;
	}
	st.vkbd = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(st.vkbd_mgr, st.seat);
	st.xkb_ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
	const char *env_layout = getenv("XKB_DEFAULT_LAYOUT");
	const char *env_variant = getenv("XKB_DEFAULT_VARIANT");
	char first_layout[64] = "us";
	if (env_layout && *env_layout) {
		const char *comma = strchr(env_layout, ',');
		size_t n = comma ? (size_t)(comma - env_layout) : strlen(env_layout);
		if (n >= sizeof(first_layout)) n = sizeof(first_layout) - 1;
		memcpy(first_layout, env_layout, n);
		first_layout[n] = '\0';
	}
	load_layout(&st, first_layout, env_variant ? env_variant : "");

	if (st.im_mgr && !typing) {
		st.im = zwp_input_method_manager_v2_get_input_method(st.im_mgr, st.seat);
		zwp_input_method_v2_add_listener(st.im, &im_listener, &st);
		st.im_available = true;
	}
	wl_display_roundtrip(st.display);

	if (!typing) {
		printf("{\"type\":\"ready\",\"layout\":\"%s\",\"ime\":%s}\n",
			st.layout, st.im ? "true" : "false");
		fflush(stdout);
	}

	int wl_fd = wl_display_get_fd(st.display);
	char *line_buf = malloc(MAX_CMD_LINE);
	if (!line_buf) return 1;
	size_t line_len = 0;

	while (st.running) {
		while (wl_display_prepare_read(st.display) != 0) {
			if (wl_display_dispatch_pending(st.display) < 0) {
				st.running = false;
				break;
			}
		}
		if (!st.running) {
			wl_display_cancel_read(st.display);
			break;
		}
		if (wl_display_flush(st.display) < 0 && errno != EAGAIN) {
			wl_display_cancel_read(st.display);
			break;
		}
		struct pollfd fds[2] = {
			{ .fd = wl_fd, .events = POLLIN },
			{ .fd = STDIN_FILENO, .events = POLLIN },
		};
		int pr = poll(fds, 2, -1);
		if (pr < 0) {
			wl_display_cancel_read(st.display);
			if (errno == EINTR) continue;
			break;
		}
		if (fds[0].revents & (POLLIN | POLLERR | POLLHUP)) {
			if (wl_display_read_events(st.display) < 0) {
				break;
			}
			wl_display_dispatch_pending(st.display);
		} else {
			wl_display_cancel_read(st.display);
		}
		if (fds[1].revents & (POLLIN | POLLERR | POLLHUP)) {
			char chunk[4096];
			ssize_t r = read(STDIN_FILENO, chunk, sizeof(chunk));
			if (r <= 0) {
				if (r < 0 && errno == EINTR) continue;
				break;
			}
			for (ssize_t i = 0; i < r; i++) {
				if (chunk[i] == '\n') {
					line_buf[line_len] = '\0';
					if (line_len > 0) handle_command(&st, line_buf);
					line_len = 0;
				} else if (line_len + 1 < MAX_CMD_LINE) {
					line_buf[line_len++] = chunk[i];
				}
			}
		}
	}

	/* Nothing typed is lost to leaving early, and a compositor that went away is reported. */
	bool delivered = wl_display_roundtrip(st.display) >= 0;
	free(line_buf);
	sym_map_clear(&st);
	if (st.im) zwp_input_method_v2_destroy(st.im);
	if (st.im_mgr) zwp_input_method_manager_v2_destroy(st.im_mgr);
	if (st.vkbd) zwp_virtual_keyboard_v1_destroy(st.vkbd);
	if (st.vkbd_mgr) zwp_virtual_keyboard_manager_v1_destroy(st.vkbd_mgr);
	if (st.keymap) xkb_keymap_unref(st.keymap);
	if (st.xkb_ctx) xkb_context_unref(st.xkb_ctx);
	if (st.seat) wl_seat_destroy(st.seat);
	if (st.registry) wl_registry_destroy(st.registry);
	wl_display_disconnect(st.display);
	return typing && !delivered ? 1 : 0;
}
