// SPDX-License-Identifier: LGPL-2.1-or-later
// Opt-in search layers keep the lumenSearchRect/lumenCommit:preedit: path.
// Ordinary AppKit windows enable zwp_text_input_v3 whenever an editable
// NSText responder (or opt-in custom view via lumenTextInputPurpose) holds
// focus, marking a password field as PASSWORD | SENSITIVE_DATA with zero
// surrounding text. A field that asks for a code says so to its editor through
// lumenTextInputPurpose and is SENSITIVE_DATA too.
#include <AppKit/NSView.h>
#include <AppKit/NSWindow.h>
#include <AppKit/NSText.h>
#include <AppKit/NSTextView.h>
#include <AppKit/NSSecureTextField.h>
#include <Foundation/NSNotification.h>
#include "text-input-client.h"
#include "text-input-code.c"

@interface NSView (LumenSearchInput)
- (NSRect)lumenSearchRect;
- (void)lumenCommit:(NSString *)text preedit:(NSString *)marked;
@end

@interface NSResponder (LumenTextInput)
- (int)lumenTextInputPurpose;
- (void)lumenInsertCommittedText:(NSString *)text;
@end

static NSView *searchView(struct window *window)
{
  return window ? [GSWindowWithNumber(window->window_id) contentView] : nil;
}

// A password field is one by its class or, as in LumenKit's forms, by its cell
// alone. AppKit gives either the same editor, NSSecureTextView. Not static, so
// touch-test.m can ask.
BOOL LMWaylandSecureResponder(id resp)
{
  if ([resp isKindOfClass:NSClassFromString(@"NSSecureTextView")]) return YES;
  if ([resp isKindOfClass:[NSText class]])
    {
      id del = [(NSText *)resp delegate];
      if ([del isKindOfClass:[NSControl class]]
          && [[(NSControl *)del cell] isKindOfClass:[NSSecureTextFieldCell class]]) return YES;
    }
  if ([resp isKindOfClass:[NSView class]])
    {
      NSView *v;
      for (v = (NSView *)resp; v; v = [v superview])
        if ([v isKindOfClass:[NSControl class]]
            && [[(NSControl *)v cell] isKindOfClass:[NSSecureTextFieldCell class]]) return YES;
    }
  return NO;
}

// What the text in this editor is for: a password, what its field says, or anything.
int LMWaylandEditorPurpose(id resp)
{
  if (LMWaylandSecureResponder(resp)) return ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_PASSWORD;
  id field = [resp isKindOfClass:[NSText class]] ? [(NSText *)resp delegate] : nil;
  int purpose = [field respondsToSelector:@selector(lumenTextInputPurpose)] ? [field lumenTextInputPurpose] : 0;
  return MAX(purpose, ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_NORMAL);
}

static id activeEditableResponder(struct window *window, uint32_t *outHint, uint32_t *outPurpose)
{
  if (!window) return nil;
  NSWindow *nswin = GSWindowWithNumber(window->window_id);
  if (!nswin) return nil;
  id resp = [nswin firstResponder];
  if (!resp) return nil;
  if ([resp respondsToSelector:@selector(lumenTextInputPurpose)])
    {
      int p = [resp lumenTextInputPurpose];
      if (p < 0) return nil;
      if (outHint) *outHint = ZWP_TEXT_INPUT_V3_CONTENT_HINT_NONE;
      if (outPurpose) *outPurpose = (uint32_t)p;
      return resp;
    }
  if ([resp isKindOfClass:[NSText class]] && [(NSText *)resp isEditable])
    {
      int purpose = LMWaylandEditorPurpose(resp);
      BOOL kept = purpose != ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_PASSWORD
        && purpose != ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_PIN;
      if (outHint)
        *outHint = kept ? ZWP_TEXT_INPUT_V3_CONTENT_HINT_NONE
          : (ZWP_TEXT_INPUT_V3_CONTENT_HINT_SENSITIVE_DATA | ZWP_TEXT_INPUT_V3_CONTENT_HINT_LATIN);
      if (outPurpose) *outPurpose = purpose;
      return resp;
    }
  return nil;
}

static void syncAppKitTextInput(WaylandConfig *config)
{
  if (!config || !config->textInput) return;
  struct window *window = config->textSurfaceWindow;
  if (!window)
    {
      if (config->textEnabled)
        {
          zwp_text_input_v3_disable(config->textInput);
          zwp_text_input_v3_commit(config->textInput);
          config->textEnabled = NO;
          config->textContentHint = 0;
          config->textContentPurpose = 0;
          wl_display_flush(config->display);
        }
      return;
    }
  // Shell search layers keep their existing cursor-rect protocol path.
  NSView *view = searchView(window);
  if ([view respondsToSelector:@selector(lumenSearchRect)]) return;

  uint32_t hint = 0, purpose = 0;
  id resp = activeEditableResponder(window, &hint, &purpose);
  if (resp)
    {
      if (!config->textEnabled || config->textContentHint != hint || config->textContentPurpose != purpose)
        {
          zwp_text_input_v3_enable(config->textInput);
          zwp_text_input_v3_set_content_type(config->textInput, hint, purpose);
          zwp_text_input_v3_commit(config->textInput);
          config->textEnabled = YES;
          config->textContentHint = hint;
          config->textContentPurpose = purpose;
          wl_display_flush(config->display);
        }
    }
  else if (config->textEnabled)
    {
      zwp_text_input_v3_disable(config->textInput);
      zwp_text_input_v3_commit(config->textInput);
      config->textEnabled = NO;
      config->textContentHint = 0;
      config->textContentPurpose = 0;
      wl_display_flush(config->display);
    }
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
  if (config->textWindow)
    {
      NSView *view = searchView(config->textWindow);
      config->textWindow = NULL;
      [view lumenCommit:nil preedit:nil];
      if (config->compose) xkb_compose_state_reset(config->compose);
    }
}

static void textEnter(void *data, struct zwp_text_input_v3 *input, struct wl_surface *surface)
{
  WaylandConfig *config = data;
  endSearchInput(config);
  struct window *window = surface ? wl_surface_get_user_data(surface) : NULL;
  config->textSurfaceWindow = window;
  config->textEnabled = NO;
  config->textContentHint = 0;
  config->textContentPurpose = 0;

  NSView *view = searchView(window);
  if ([view respondsToSelector:@selector(lumenSearchRect)])
    {
      NSRect rect = [view lumenSearchRect];
      if (NSIsEmptyRect(rect)) return;
      config->textWindow = window;
      config->textEnabled = YES;
      zwp_text_input_v3_enable(input);
      zwp_text_input_v3_set_cursor_rectangle(input, rect.origin.x, rect.origin.y,
                                             rect.size.width, rect.size.height);
      zwp_text_input_v3_commit(input);
      return;
    }
  syncAppKitTextInput(config);
}

static void textLeave(void *data, struct zwp_text_input_v3 *input, struct wl_surface *surface)
{
  (void)input; (void)surface;
  WaylandConfig *config = data;
  endSearchInput(config);
  config->textSurfaceWindow = NULL;
  config->textEnabled = NO;
  config->textContentHint = 0;
  config->textContentPurpose = 0;
}

static void textMark(void *data, struct zwp_text_input_v3 *input, const char *text,
                     int32_t begin, int32_t end)
{
  (void)input; (void)begin; (void)end;
  WaylandConfig *config = data;
  [config->pendingMark release];
  config->pendingMark = text ? [[NSString alloc] initWithUTF8String:text] : nil;
}

static void textCommit(void *data, struct zwp_text_input_v3 *input, const char *text)
{
  (void)input;
  WaylandConfig *config = data;
  [config->pendingText release];
  config->pendingText = text ? [[NSString alloc] initWithUTF8String:text] : nil;
}

static void textDelete(void *data, struct zwp_text_input_v3 *input, uint32_t before, uint32_t after)
{
  (void)data; (void)input; (void)before; (void)after;
  // No surrounding text was advertised.
}

static void textDone(void *data, struct zwp_text_input_v3 *input, uint32_t serial)
{
  (void)input; (void)serial;
  WaylandConfig *config = data;
  // Even an older serial carries valid edits. No protocol state is sent
  // from this callback. Leave clears the old surface and pending batch.
  if (config->textWindow)
    {
      if (config->compose) xkb_compose_state_reset(config->compose);
      [searchView(config->textWindow) lumenCommit:config->pendingText preedit:config->pendingMark];
    }
  else if (config->textSurfaceWindow && [config->pendingText length])
    {
      if (config->compose) xkb_compose_state_reset(config->compose);
      id resp = activeEditableResponder(config->textSurfaceWindow, NULL, NULL);
      if ([resp respondsToSelector:@selector(lumenInsertCommittedText:)])
        {
          [resp lumenInsertCommittedText:config->pendingText];
        }
      else if ([resp isKindOfClass:[NSTextView class]])
        {
          [(NSTextView *)resp insertText:config->pendingText];
        }
      else if ([resp isKindOfClass:[NSText class]])
        {
          NSText *tv = (NSText *)resp;
          [tv replaceCharactersInRange:[tv selectedRange] withString:config->pendingText];
          if ([tv respondsToSelector:@selector(didChangeText)])
            [(id)tv didChangeText];
        }
    }
  clearTransaction(config);
}

static const struct zwp_text_input_v3_listener textListener = {
  textEnter, textLeave, textMark, textCommit, textDelete, textDone
};
