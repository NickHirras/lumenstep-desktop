// SPDX-License-Identifier: LGPL-2.1-or-later
// Opt in only for shell search surfaces. Never forward surrounding text or
// enable an input method on unrelated layers (in particular secure fields).
#include <AppKit/NSView.h>
#include "text-input-client.h"
#include "text-input-code.c"

@interface NSView (LumenSearchInput)
- (NSRect)lumenSearchRect;
- (void)lumenCommit:(NSString *)text preedit:(NSString *)marked;
@end

static NSView *searchView(struct window *window)
{
  return window ? [GSWindowWithNumber(window->window_id) contentView] : nil;
}

static void clearTransaction(WaylandConfig *config)
{
  [config->pendingText release];
  [config->pendingMark release];
  config->pendingText = config->pendingMark = nil;
}

static void endSearchInput(WaylandConfig *config)
{
  clearTransaction(config);
  if (!config->textWindow) return;
  NSView *view = searchView(config->textWindow);
  config->textWindow = NULL;
  [view lumenCommit:nil preedit:nil];
  if (config->compose) xkb_compose_state_reset(config->compose);
}

static void textEnter(void *data, struct zwp_text_input_v3 *input, struct wl_surface *surface)
{
  WaylandConfig *config = data;
  endSearchInput(config);
  struct window *window = surface ? wl_surface_get_user_data(surface) : NULL;
  NSView *view = searchView(window);
  if (![view respondsToSelector:@selector(lumenSearchRect)]) return;
  NSRect rect = [view lumenSearchRect];
  if (NSIsEmptyRect(rect)) return;
  config->textWindow = window;
  zwp_text_input_v3_enable(input);
  zwp_text_input_v3_set_cursor_rectangle(input, rect.origin.x, rect.origin.y,
                                         rect.size.width, rect.size.height);
  zwp_text_input_v3_commit(input);
}

static void textLeave(void *data, struct zwp_text_input_v3 *input, struct wl_surface *surface)
{
  endSearchInput(data);
}

static void textMark(void *data, struct zwp_text_input_v3 *input, const char *text,
                     int32_t begin, int32_t end)
{
  WaylandConfig *config = data;
  [config->pendingMark release];
  config->pendingMark = text ? [[NSString alloc] initWithUTF8String:text] : nil;
}

static void textCommit(void *data, struct zwp_text_input_v3 *input, const char *text)
{
  WaylandConfig *config = data;
  [config->pendingText release];
  config->pendingText = text ? [[NSString alloc] initWithUTF8String:text] : nil;
}

static void textDelete(void *data, struct zwp_text_input_v3 *input, uint32_t before, uint32_t after)
{
  // No surrounding text was advertised.
}

static void textDone(void *data, struct zwp_text_input_v3 *input, uint32_t serial)
{
  WaylandConfig *config = data;
  // Even an older serial carries valid edits. No protocol state is sent
  // from this callback. Leave clears the old surface and pending batch.
  if (config->textWindow)
    {
      if (config->compose) xkb_compose_state_reset(config->compose);
      [searchView(config->textWindow) lumenCommit:config->pendingText preedit:config->pendingMark];
    }
  clearTransaction(config);
}

static const struct zwp_text_input_v3_listener textListener = {
  textEnter, textLeave, textMark, textCommit, textDelete, textDone
};
