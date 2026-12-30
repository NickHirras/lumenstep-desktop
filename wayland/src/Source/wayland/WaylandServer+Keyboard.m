/*
   WaylandServer - Keyboard Handling

   Copyright (C) 2020 Free Software Foundation, Inc.

   Author: Riccardo Canalicchio <riccardo.canalicchio(at)gmail.com>
   Date: November 2021

   This file is part of the GNU Objective C Backend Library.

   This library is free software; you can redistribute it and/or
   modify it under the terms of the GNU Lesser General Public
   License as published by the Free Software Foundation; either
   version 2 of the License, or (at your option) any later version.

   This library is distributed in the hope that it will be useful,
   but WITHOUT ANY WARRANTY; without even the implied warranty of
   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
   Lesser General Public License for more details.

   You should have received a copy of the GNU Lesser General Public
   License along with this library; see the file COPYING.LIB.
   If not, see <http://www.gnu.org/licenses/> or write to the
   Free Software Foundation, 51 Franklin Street, Fifth Floor,
   Boston, MA 02110-1301, USA.
*/

#include "wayland/WaylandServer.h"
#include <AppKit/NSEvent.h>
#include <AppKit/NSApplication.h>
#include <AppKit/NSWindow.h>
#include <linux/input.h>
#include <locale.h>
#include <AppKit/NSText.h>
#include <sys/mman.h>
#include <unistd.h>
#include <Foundation/NSTimer.h>
#include <Foundation/NSRunLoop.h>
#include <time.h>

void
WLStopKeyRepeat(WaylandConfig *config)
{
  [config->repeatTimer invalidate];
  config->repeatTimer = nil;
}

static uint64_t
fnv1a64(const char *bytes, uint32_t len)
{
  uint64_t h = 14695981039346656037ULL;
  uint32_t i;
  for (i = 0; i < len; i++)
    {
      h ^= (uint8_t) bytes[i];
      h *= 1099511628211ULL;
    }
  return h;
}

static void
keyboard_handle_keymap(void *data, struct wl_keyboard *keyboard,
		       uint32_t format, int fd, uint32_t size)
{
  static struct { uint64_t hash; uint32_t size; struct xkb_keymap *km; } cache[2];
  static int cache_slot;
  NSDebugLog(@"keyboard_handle_keymap");
  WaylandConfig	*wlconfig = data;
  struct xkb_keymap *keymap = NULL;
  struct xkb_state  *state;
  char	       *map_str;

  if (!data)
    {
      close(fd);
      return;
    }

  if (format != WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1)
    {
      close(fd);
      return;
    }

  map_str = mmap(NULL, size, PROT_READ, MAP_SHARED, fd, 0);
  if (map_str == MAP_FAILED)
    {
      close(fd);
      return;
    }

  if (!wlconfig->xkb_context) wlconfig->xkb_context = xkb_context_new(0);
  if (wlconfig->xkb_context == NULL)
    {
      munmap(map_str, size);
      close(fd);
      fprintf(stderr, "Failed to create XKB context\n");
      return;
    }

  {
    uint32_t str_len = (size > 0 && map_str[size - 1] == '\0') ? (size - 1) : size;
    uint64_t h = fnv1a64(map_str, str_len);
    int i;
    for (i = 0; i < 2; i++)
      {
        if (cache[i].km && cache[i].size == str_len && cache[i].hash == h)
          {
            keymap = xkb_keymap_ref(cache[i].km);
            break;
          }
      }

    if (!keymap)
      {
        keymap = xkb_keymap_new_from_string(wlconfig->xkb_context, map_str,
                                            XKB_KEYMAP_FORMAT_TEXT_V1, 0);
        if (keymap)
          {
            if (cache[cache_slot].km)
              xkb_keymap_unref(cache[cache_slot].km);
            cache[cache_slot].hash = h;
            cache[cache_slot].size = str_len;
            cache[cache_slot].km = xkb_keymap_ref(keymap);
            cache_slot = (cache_slot + 1) & 1;
          }
      }
  }
  munmap(map_str, size);
  close(fd);

  if (!keymap)
    {
      fprintf(stderr, "failed to compile keymap\n");
      return;
    }

  state = xkb_state_new(keymap);
  if (!state)
    {
      fprintf(stderr, "failed to create XKB state\n");
      xkb_keymap_unref(keymap);
      return;
    }

  WLStopKeyRepeat(wlconfig);
  xkb_keymap_unref(wlconfig->xkb.keymap);
  xkb_state_unref(wlconfig->xkb.state);
  // Compose tables follow LC_CTYPE, independently of the selected layout.
  if (!wlconfig->compose)
    {
      struct xkb_compose_table *table = xkb_compose_table_new_from_locale(
        wlconfig->xkb_context, setlocale(LC_CTYPE, NULL), XKB_COMPOSE_COMPILE_NO_FLAGS);
      if (table)
        {
          wlconfig->compose = xkb_compose_state_new(table, XKB_COMPOSE_STATE_NO_FLAGS);
          xkb_compose_table_unref(table);
        }
    }
  else xkb_compose_state_reset(wlconfig->compose);
  wlconfig->xkb.keymap = keymap;
  wlconfig->xkb.state = state;

  wlconfig->xkb.control_mask
    = 1 << xkb_keymap_mod_get_index(wlconfig->xkb.keymap, "Control");
  wlconfig->xkb.alt_mask
    = 1 << xkb_keymap_mod_get_index(wlconfig->xkb.keymap, "Mod1");
  wlconfig->xkb.shift_mask
    = 1 << xkb_keymap_mod_get_index(wlconfig->xkb.keymap, "Shift");
}

static void
keyboard_handle_enter(void *data, struct wl_keyboard *keyboard, uint32_t serial,
		      struct wl_surface *surface, struct wl_array *keys)
{
  struct window *window = surface ? wl_surface_get_user_data(surface) : NULL;
  WaylandConfig *wlconfig = data;
  WLStopKeyRepeat(wlconfig);
  if (wlconfig->keyboard_focus != window) WLNavigationEnd(&wlconfig->screen_navigation, NO);
  if (wlconfig->compose) xkb_compose_state_reset(wlconfig->compose);
  wlconfig->keyboard_focus = window;
  if (window)
    [GSCurrentServer() postEvent:[NSEvent otherEventWithType:NSAppKitDefined
      location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:window->window_id
      context:GSCurrentContext() subtype:GSAppKitWindowFocusIn data1:0 data2:0] atStart:NO];
  wlconfig->event_serial = serial;
}

static void
keyboard_handle_leave(void *data, struct wl_keyboard *keyboard, uint32_t serial,
		      struct wl_surface *surface)
{
  WaylandConfig	*wlconfig = data;
  wlconfig->event_serial = serial;
  WLStopKeyRepeat(wlconfig);
  WLScrollCancel(wlconfig);
  WLZoomCancel(wlconfig);
  WLNavigationEnd(&wlconfig->screen_navigation, NO);
  if (wlconfig->compose) xkb_compose_state_reset(wlconfig->compose);
  if (wlconfig->keyboard_focus)
    [GSCurrentServer() postEvent:[NSEvent otherEventWithType:NSAppKitDefined
      location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:wlconfig->keyboard_focus->window_id
      context:GSCurrentContext() subtype:GSAppKitWindowFocusOut data1:0 data2:0] atStart:NO];
  wlconfig->keyboard_focus = NULL;
  wlconfig->modifiers = 0;
}

static void
keyboard_handle_modifiers(void *data, struct wl_keyboard *keyboard,
			  uint32_t serial, uint32_t mods_depressed,
			  uint32_t mods_latched, uint32_t mods_locked,
			  uint32_t group)
{
  // NSDebugLog(@"keyboard_handle_modifiers");
  WaylandConfig *wlconfig = data;
  wlconfig->event_serial = serial;
  xkb_mod_mask_t mask;

  /* If we're not using a keymap, then we don't handle PC-style modifiers */
  if (!wlconfig->xkb.keymap)
    return;

  xkb_state_update_mask(wlconfig->xkb.state, mods_depressed, mods_latched,
			mods_locked, 0, 0, group);
  mask
    = xkb_state_serialize_mods(wlconfig->xkb.state, XKB_STATE_MODS_DEPRESSED
						      | XKB_STATE_MODS_LATCHED);
  wlconfig->modifiers = 0;
  if (mask & wlconfig->xkb.control_mask)
    wlconfig->modifiers |= NSCommandKeyMask;
  if (mask & wlconfig->xkb.alt_mask)
    wlconfig->modifiers |= NSAlternateKeyMask;
  if (mask & wlconfig->xkb.shift_mask)
    wlconfig->modifiers |= NSShiftKeyMask;
  extern void WLDragModifiersChanged(WaylandConfig *);
  WLDragModifiersChanged(wlconfig);
}

// A guest screen owns its layout, Compose and key repeat. Only the actual
// focused responder may opt in. The compositor still owns global shortcuts.
@interface NSResponder (LumenPhysicalKeys)
- (BOOL)lumenWantsPhysicalKeys;
- (BOOL)lumenRecordsShortcut;
@end

static BOOL
wants_physical_keys(struct window *window)
{
  id responder = [[NSApp windowWithWindowNumber:window->window_id] firstResponder];
  return [responder respondsToSelector:@selector(lumenWantsPhysicalKeys)] &&
         [responder lumenWantsPhysicalKeys];
}

static void
post_key(WaylandConfig *wlconfig, uint32_t time, uint32_t key, uint32_t state_w,
         BOOL repeat, BOOL physical)
{
  struct window *window = wlconfig->keyboard_focus;
  if (!window || !wlconfig->xkb.state) return;

  enum wl_keyboard_key_state state = state_w;
  uint32_t code = key + 8;
  xkb_keysym_t sym = xkb_state_key_get_one_sym(wlconfig->xkb.state, code);
  unichar special = 0;
  switch (sym)
    {
      case XKB_KEY_Return: case XKB_KEY_KP_Enter: special = NSCarriageReturnCharacter; break;
      case XKB_KEY_BackSpace: special = NSDeleteCharacter; break;
      case XKB_KEY_Delete: case XKB_KEY_KP_Delete: special = NSDeleteFunctionKey; break;
      case XKB_KEY_Insert: case XKB_KEY_KP_Insert: special = NSInsertFunctionKey; break;
      case XKB_KEY_Tab: case XKB_KEY_ISO_Left_Tab: special = NSTabCharacter; break;
      case XKB_KEY_Escape: special = 27; break;
      case XKB_KEY_Menu: special = NSMenuFunctionKey; break;
      case XKB_KEY_Left: case XKB_KEY_KP_Left: special = NSLeftArrowFunctionKey; break;
      case XKB_KEY_Right: case XKB_KEY_KP_Right: special = NSRightArrowFunctionKey; break;
      case XKB_KEY_Up: case XKB_KEY_KP_Up: special = NSUpArrowFunctionKey; break;
      case XKB_KEY_Down: case XKB_KEY_KP_Down: special = NSDownArrowFunctionKey; break;
      case XKB_KEY_Home: case XKB_KEY_KP_Home: special = NSHomeFunctionKey; break;
      case XKB_KEY_End: case XKB_KEY_KP_End: special = NSEndFunctionKey; break;
      case XKB_KEY_Page_Up: case XKB_KEY_KP_Page_Up: special = NSPageUpFunctionKey; break;
      case XKB_KEY_Page_Down: case XKB_KEY_KP_Page_Down: special = NSPageDownFunctionKey; break;
      default:
        if (sym >= XKB_KEY_F1 && sym <= XKB_KEY_F35)
          special = NSF1FunctionKey + sym - XKB_KEY_F1;
    }
  char utf8[16];
  NSString *s = nil;
  struct xkb_compose_state *compose = wlconfig->compose;
  if (compose && physical)
    xkb_compose_state_reset(compose);
  else if (compose && state == WL_KEYBOARD_KEY_STATE_PRESSED && !repeat)
    {
      if (special || (wlconfig->modifiers & (NSCommandKeyMask | NSAlternateKeyMask)))
        {
          BOOL pending = xkb_compose_state_get_status(compose) == XKB_COMPOSE_COMPOSING;
          xkb_compose_state_reset(compose);
          if (pending && (special == 27 || special == NSDeleteCharacter))
            {
              WLStopKeyRepeat(wlconfig);
              return;
            }
        }
      else if (xkb_compose_state_feed(compose, sym) == XKB_COMPOSE_FEED_ACCEPTED)
        {
          enum xkb_compose_status status = xkb_compose_state_get_status(compose);
          if (status == XKB_COMPOSE_COMPOSING)
            {
              WLStopKeyRepeat(wlconfig);
              return;
            }
          if (status == XKB_COMPOSE_COMPOSED)
            {
              int n = xkb_compose_state_get_utf8(compose, NULL, 0);
              if (n > 0)
                {
                  NSMutableData *buffer = [NSMutableData dataWithLength:n + 1];
                  xkb_compose_state_get_utf8(compose, [buffer mutableBytes], n + 1);
                  s = [NSString stringWithUTF8String:[buffer bytes]];
                }
              WLStopKeyRepeat(wlconfig);
            }
          if (status != XKB_COMPOSE_NOTHING) xkb_compose_state_reset(compose);
        }
    }
  if (!s)
    {
      if (special)
        s = [NSString stringWithCharacters:&special length:1];
      else if (xkb_keysym_to_utf8(sym, utf8, sizeof(utf8)) > 0)
        s = [NSString stringWithUTF8String:utf8];
      else if (physical)
        s = @""; // Non-printing keys, including each modifier down and up.
      else
        return;
    }
  NSEventType eventType;

  if (state == WL_KEYBOARD_KEY_STATE_PRESSED)
    {
      eventType = NSKeyDown;
    }
  else
    {
      eventType = NSKeyUp;
    }

  // Only a focused recorder needs the base XKB name and Logo modifier.
  // Keep normal AppKit equivalents, Compose and guest key events unchanged.
  NSString *base = s;
  NSUInteger flags = wlconfig->modifiers;
  if (physical && window->shortcutsInhibited)
    {
      id responder = [[NSApp windowWithWindowNumber:window->window_id] firstResponder];
      if ([responder respondsToSelector:@selector(lumenRecordsShortcut)] &&
          [responder lumenRecordsShortcut])
        {
          const xkb_keysym_t *syms;
          xkb_layout_index_t layout = xkb_state_key_get_layout(wlconfig->xkb.state, code);
          char name[96];
          if (xkb_keymap_key_get_syms_by_level(wlconfig->xkb.keymap, code, layout, 0, &syms) == 1
              && xkb_keysym_get_name(syms[0], name, sizeof(name)) > 0)
            base = [NSString stringWithUTF8String:name];
          if (xkb_state_mod_name_is_active(wlconfig->xkb.state, XKB_MOD_NAME_LOGO,
                                          XKB_STATE_MODS_EFFECTIVE) > 0)
            flags |= NSControlKeyMask;
        }
    }
  NSEvent *ev = [NSEvent keyEventWithType:eventType
				 location:NSZeroPoint
			    modifierFlags:flags | (special >= 0xf700 ? NSFunctionKeyMask : 0)
				timestamp:time / 1000.0
			     windowNumber:window->window_id
				  context:GSCurrentContext()
			       characters:s
	      charactersIgnoringModifiers:base
				isARepeat:repeat
				  keyCode:code];

  [GSCurrentServer() postEvent:ev atStart:NO];

  // NSDebugLog(@"keyboard_handle_key: %@", s);
}

static void
keyboard_handle_key(void *data, struct wl_keyboard *keyboard, uint32_t serial,
                    uint32_t time, uint32_t key, uint32_t state)
{
  WaylandConfig *config = data;
  config->event_serial = serial;
  if (state == WL_KEYBOARD_KEY_STATE_RELEASED && key == config->repeatKey)
    WLStopKeyRepeat(config);
  if (state == WL_KEYBOARD_KEY_STATE_PRESSED)
    WLScrollCancel(config);
  if (!config->keyboard_focus || !config->xkb.state) return;
  BOOL physical = wants_physical_keys(config->keyboard_focus);
  if (physical)
    WLStopKeyRepeat(config);
  else if (state == WL_KEYBOARD_KEY_STATE_PRESSED &&
      xkb_keymap_key_repeats(config->xkb.keymap, key + 8))
    {
      WLStopKeyRepeat(config);
      if (config->repeatRate > 0)
        {
          config->repeatKey = key;
          NSTimer *timer = [NSTimer timerWithTimeInterval:1.0 / config->repeatRate
              target:GSCurrentServer() selector:@selector(lumenRepeatKey:)
              userInfo:nil repeats:YES];
          [timer setFireDate:[NSDate dateWithTimeIntervalSinceNow:config->repeatDelay / 1000.0]];
          config->repeatTimer = timer;
          NSRunLoop *loop = [NSRunLoop currentRunLoop];
          NSString *repeatMode = ([NSApp modalWindow] != nil)
              ? NSModalPanelRunLoopMode
              : NSDefaultRunLoopMode;
          [loop addTimer:timer forMode:repeatMode];
        }
    }
  post_key(config, time, key, state, NO, physical);
}

static void
keyboard_handle_repeat_info(void *data, struct wl_keyboard *keyboard,
			    int32_t rate, int32_t delay)
{
  WaylandConfig *config = data;
  WLStopKeyRepeat(config);
  config->repeatRate = rate;
  config->repeatDelay = MAX(0, delay);
}

const struct wl_keyboard_listener keyboard_listener
  = {keyboard_handle_keymap,	keyboard_handle_enter,
     keyboard_handle_leave,	keyboard_handle_key,
     keyboard_handle_modifiers, keyboard_handle_repeat_info};

@implementation
WaylandServer (KeyboardOps)

- (void)lumenRepeatKey:(NSTimer *)timer
{
  if (timer != wlconfig->repeatTimer) return;
  if (!wlconfig->keyboard_focus || wants_physical_keys(wlconfig->keyboard_focus))
    {
      WLStopKeyRepeat(wlconfig);
      return;
    }
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  post_key(wlconfig, now.tv_sec * 1000ULL + now.tv_nsec / 1000000,
           wlconfig->repeatKey, WL_KEYBOARD_KEY_STATE_PRESSED, YES, NO);
}

@end
