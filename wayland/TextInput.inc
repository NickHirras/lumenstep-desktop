// SPDX-License-Identifier: LGPL-2.1-or-later
// Opt-in search layers keep the lumenSearchRect/lumenCommit:preedit: path.
// Native editors advertise content type and caret geometry. They never send
// surrounding text. Password fields and one-time codes are marked sensitive.
#include <AppKit/NSView.h>
#include <AppKit/NSWindow.h>
#include <AppKit/NSText.h>
#include <AppKit/NSTextView.h>
#include <AppKit/NSLayoutManager.h>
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
- (int)lumenTextInputHints;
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

// AppKit can reuse one field editor for multiple controls. Its delegate is
// the control being edited, whereas a document view owns its own input state.
static id textInputOwner(id resp)
{
  if ([resp isKindOfClass:[NSText class]] && [(NSText *)resp isFieldEditor])
    return [(NSText *)resp delegate] ?: resp;
  return resp;
}

static BOOL textInputMetadata(id resp, uint32_t *outHint, uint32_t *outPurpose)
{
  BOOL text = [resp isKindOfClass:[NSText class]];
  id owner = textInputOwner(resp);
  if ((text && ![(NSText *)resp isEditable])
      || (!text && ([resp isKindOfClass:[NSTextField class]]
                    || ![owner respondsToSelector:@selector(lumenTextInputPurpose)])))
    return NO;

  int purpose = [owner respondsToSelector:@selector(lumenTextInputPurpose)] ? [owner lumenTextInputPurpose] : 0;
  if (purpose < 0) return NO;
  if (LMWaylandSecureResponder(resp)) purpose = ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_PASSWORD;
  if (purpose > ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_TERMINAL) purpose = ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_NORMAL;

  uint32_t hint = [owner respondsToSelector:@selector(lumenTextInputHints)] ? [owner lumenTextInputHints] : 0;
  if (purpose == ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_PASSWORD || purpose == ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_PIN)
    hint = ZWP_TEXT_INPUT_V3_CONTENT_HINT_SENSITIVE_DATA | ZWP_TEXT_INPUT_V3_CONTENT_HINT_LATIN;
  else if (hint & ZWP_TEXT_INPUT_V3_CONTENT_HINT_SENSITIVE_DATA)
    hint &= ~(ZWP_TEXT_INPUT_V3_CONTENT_HINT_COMPLETION | ZWP_TEXT_INPUT_V3_CONTENT_HINT_SPELLCHECK
              | ZWP_TEXT_INPUT_V3_CONTENT_HINT_AUTO_CAPITALIZATION);
  if (outHint) *outHint = hint;
  if (outPurpose) *outPurpose = purpose;
  return YES;
}

static id activeEditableResponder(struct window *window, uint32_t *outHint, uint32_t *outPurpose)
{
  id resp = window ? [GSWindowWithNumber(window->window_id) firstResponder] : nil;
  return textInputMetadata(resp, outHint, outPurpose) ? resp : nil;
}

static void clearTransaction(WaylandConfig *config);

static void commitTextInput(WaylandConfig *config)
{
  zwp_text_input_v3_commit(config->textInput);
  config->textCommitSerial++;
}

static void disableTextInput(WaylandConfig *config)
{
  zwp_text_input_v3_disable(config->textInput);
  commitTextInput(config);
  config->textEnabled = NO;
  config->textInputOwner = nil;
  clearTransaction(config);
  if (config->compose) xkb_compose_state_reset(config->compose);
}

static NSRect textCursorRect(id resp, struct window *window, BOOL reveal)
{
  if (![resp isKindOfClass:[NSView class]]) return NSZeroRect;
  NSView *view = resp;
  NSRect rect = [view visibleRect];
  if ([resp isKindOfClass:[NSTextView class]])
    {
      NSTextView *editor = resp;
      NSRange selection = [editor selectedRange];
      if (selection.location != NSNotFound && [editor textContainer])
        {
          if (reveal) [editor scrollRangeToVisible:NSMakeRange(selection.location, 0)];
          rect = [[editor layoutManager] insertionPointRectForCharacterIndex:selection.location
                                                           inTextContainer:[editor textContainer]];
          NSPoint origin = [editor textContainerOrigin];
          rect.origin.x += origin.x;
          rect.origin.y += origin.y;
          rect.size.width = MAX(1, rect.size.width);
          if (reveal) [editor scrollRectToVisible:rect];
        }
    }
  rect = [view convertRect:rect toView:nil];
  return NSMakeRect(floor(NSMinX(rect)), floor(window->height - NSMaxY(rect)),
                    MAX(1, ceil(NSWidth(rect))), MAX(1, ceil(NSHeight(rect))));
}

static void syncAppKitTextInput(WaylandConfig *config)
{
  if (!config || !config->textInput) return;
  struct window *window = config->textSurfaceWindow;
  // Shell search layers keep their existing cursor-rect protocol path.
  if ([searchView(window) respondsToSelector:@selector(lumenSearchRect)]) return;

  uint32_t hint = 0, purpose = 0;
  id resp = activeEditableResponder(window, &hint, &purpose);
  id owner = textInputOwner(resp);
  if (config->textEnabled && (!resp || config->textInputOwner != owner))
    {
      // Two commits make the focus change visible even if both fields use
      // the same editor, purpose, and hints.
      disableTextInput(config);
      if (!resp) wl_display_flush(config->display);
    }
  if (!resp) return;

  BOOL enabling = !config->textEnabled;
  NSSize size = NSMakeSize(window->width, window->height);
  BOOL shrank = size.width < config->textWindowSize.width || size.height < config->textWindowSize.height;
  NSRect rect = textCursorRect(resp, window, enabling || shrank);
  BOOL contentChanged = hint != config->textContentHint || purpose != config->textContentPurpose;
  BOOL rectChanged = !NSEqualRects(rect, config->textCursorRect);
  if (enabling || contentChanged || rectChanged)
    {
      if (enabling) zwp_text_input_v3_enable(config->textInput);
      if (enabling || contentChanged) zwp_text_input_v3_set_content_type(config->textInput, hint, purpose);
      if (enabling || rectChanged)
        zwp_text_input_v3_set_cursor_rectangle(config->textInput, rect.origin.x, rect.origin.y,
                                               rect.size.width, rect.size.height);
      commitTextInput(config);
      if (enabling) config->textFocusSerial = config->textCommitSerial;
      config->textEnabled = YES;
      config->textInputOwner = owner;
      config->textContentHint = hint;
      config->textContentPurpose = purpose;
      config->textCursorRect = rect;
      wl_display_flush(config->display);
    }
  config->textWindowSize = size;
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
  config->textInputOwner = nil;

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
      commitTextInput(config);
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
  config->textInputOwner = nil;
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
  (void)input;
  WaylandConfig *config = data;
  // Earlier serials still carry edits for this editor, but a batch from the
  // previous field must never land in the next one.
  if (config->textWindow)
    {
      if (config->compose) xkb_compose_state_reset(config->compose);
      [searchView(config->textWindow) lumenCommit:config->pendingText preedit:config->pendingMark];
    }
  else if (config->textEnabled && [config->pendingText length]
           && (int32_t)(serial - config->textFocusSerial) >= 0)
    {
      if (config->compose) xkb_compose_state_reset(config->compose);
      id resp = activeEditableResponder(config->textSurfaceWindow, NULL, NULL);
      if (textInputOwner(resp) != config->textInputOwner) resp = nil;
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
