// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import "wayland/WaylandServer.h"
#include <assert.h>
#include <errno.h>
#include <sys/socket.h>
#include <unistd.h>

static NSWindow *testWindow;
#define GSWindowWithNumber(number) testWindow
#include "TextInput.inc"

@interface TestField : NSTextField {
@public
  int purpose, hints;
}
@end
@implementation TestField
- (int)lumenTextInputPurpose { return purpose; }
- (int)lumenTextInputHints { return hints; }
@end

static NSText *focus(NSWindow *window, NSTextField *field)
{
  assert([window makeFirstResponder:field]);
  NSText *editor = [field currentEditor];
  assert(editor && [window firstResponder] == editor);
  return editor;
}

static void expectRequests(int socket, const uint16_t *requests, size_t count,
                           uint32_t hints, uint32_t purpose)
{
  uint32_t wire[128];
  ssize_t size = recv(socket, wire, sizeof(wire), MSG_DONTWAIT);
  if (!count)
    {
      assert(size == -1 && (errno == EAGAIN || errno == EWOULDBLOCK));
      return;
    }
  assert(size > 0 && size % 4 == 0);
  size_t word = 0;
  for (size_t i = 0; i < count; i++)
    {
      assert(word + 1 < size / 4 && (uint16_t)wire[word + 1] == requests[i]);
      if (requests[i] == ZWP_TEXT_INPUT_V3_SET_CONTENT_TYPE)
        {
          assert(word + 3 < size / 4);
          assert(wire[word + 2] == hints && wire[word + 3] == purpose);
        }
      word += (wire[word + 1] >> 16) / 4;
    }
  assert(word == size / 4);
}

int main(void)
{
  NSAutoreleasePool *pool = [NSAutoreleasePool new];
  [NSApplication sharedApplication];
  testWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 320, 240)
                                           styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
  TestField *first = [[[TestField alloc] initWithFrame:NSMakeRect(10, 30, 200, 24)] autorelease];
  TestField *second = [[[TestField alloc] initWithFrame:NSMakeRect(10, 70, 200, 24)] autorelease];
  NSSecureTextField *password = [[[NSSecureTextField alloc] initWithFrame:NSMakeRect(10, 110, 200, 24)] autorelease];
  for (NSTextField *field in [NSArray arrayWithObjects:first, second, password, nil])
    {
      [field setEditable:YES];
      [[testWindow contentView] addSubview:field];
    }
  first->hints = second->hints = ZWP_TEXT_INPUT_V3_CONTENT_HINT_AUTO_CAPITALIZATION;

  int sockets[2];
  assert(socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) == 0);
  WaylandConfig config = {0};
  struct window window = {.width = 320, .height = 240};
  config.display = wl_display_connect_to_fd(sockets[0]);
  assert(config.display);
  config.textInput = (void *)wl_proxy_create((struct wl_proxy *)config.display, &zwp_text_input_v3_interface);
  assert(config.textInput);
  config.textSurfaceWindow = &window;

  const uint16_t start[] = {ZWP_TEXT_INPUT_V3_ENABLE, ZWP_TEXT_INPUT_V3_SET_CONTENT_TYPE,
                            ZWP_TEXT_INPUT_V3_SET_CURSOR_RECTANGLE, ZWP_TEXT_INPUT_V3_COMMIT};
  const uint16_t change[] = {ZWP_TEXT_INPUT_V3_DISABLE, ZWP_TEXT_INPUT_V3_COMMIT,
                             ZWP_TEXT_INPUT_V3_ENABLE, ZWP_TEXT_INPUT_V3_SET_CONTENT_TYPE,
                             ZWP_TEXT_INPUT_V3_SET_CURSOR_RECTANGLE, ZWP_TEXT_INPUT_V3_COMMIT};
  NSText *editor = focus(testWindow, first);
  syncAppKitTextInput(&config);
  expectRequests(sockets[1], start, 4, 4, 0);
  const uint32_t previous = config.textFocusSerial;
  syncAppKitTextInput(&config);
  expectRequests(sockets[1], NULL, 0, 0, 0);

  assert(focus(testWindow, second) == editor);
  syncAppKitTextInput(&config);
  expectRequests(sockets[1], change, 6, 4, 0);
  textCommit(&config, config.textInput, "old");
  textDone(&config, config.textInput, previous);
  assert(![[editor string] length]);
  textCommit(&config, config.textInput, "new");
  textDone(&config, config.textInput, config.textFocusSerial);
  assert([[editor string] isEqual:@"new"]);

  uint32_t hint, purpose;
  second->purpose = ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_EMAIL;
  second->hints |= ZWP_TEXT_INPUT_V3_CONTENT_HINT_SENSITIVE_DATA;
  syncAppKitTextInput(&config);
  assert(textInputMetadata(editor, &hint, &purpose));
  // The cursor moved when the current batch inserted text.
  const uint16_t updateCaret[] = {ZWP_TEXT_INPUT_V3_SET_CONTENT_TYPE,
                                  ZWP_TEXT_INPUT_V3_SET_CURSOR_RECTANGLE, ZWP_TEXT_INPUT_V3_COMMIT};
  expectRequests(sockets[1], updateCaret, 3, 128, 6);
  second->purpose = ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_PIN;
  assert(textInputMetadata(editor, &hint, &purpose));
  assert(purpose == 9 && hint == (128 | 256));

  focus(testWindow, password);
  syncAppKitTextInput(&config);
  expectRequests(sockets[1], change, 6, 128 | 256, 8);

  assert([testWindow makeFirstResponder:nil]);
  syncAppKitTextInput(&config);
  expectRequests(sockets[1], change, 2, 0, 0);
  // Closing an active shell search surface clears the surface pointer before
  // synchronizing. That path has enabled input without a native editor owner.
  config.textEnabled = YES;
  config.textSurfaceWindow = NULL;
  syncAppKitTextInput(&config);
  expectRequests(sockets[1], change, 2, 0, 0);

  zwp_text_input_v3_destroy(config.textInput);
  wl_display_disconnect(config.display);
  close(sockets[1]);
  [testWindow release];
  [pool release];
  puts("Wayland field metadata, same-editor focus transitions, and stale commits passed");
  return 0;
}
