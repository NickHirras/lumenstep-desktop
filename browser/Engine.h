// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

// One window, one browser. CEF and AppKit share the main thread.
enum Action { Back, Forward, Reload, Stop, Copy, Paste, Cut, SelectAll, Undo, Redo };
enum Modifiers { Shift = 1, Control = 2, Alt = 4 };
enum Pointer { Move, Leave, Down, Up, Wheel };
int engineStart(int argc, char **argv);
bool engineOpen(const char *url);
void enginePump(void);
void engineShutdown(void);
void engineLoad(const char *url);
void engineAction(enum Action action);
void engineResize(int width, int height);
void engineAppearance(bool dark);
void engineFocus(bool focus);
void enginePointer(enum Pointer type, int x, int y, int mods, int count, int dx, int dy);
void engineKey(bool down, int mods, int key, int character);

void pagePaint(const void *pixels, int width, int height, bool popup, int x, int y);
void pageCursor(bool text, bool link);
void pageTitle(const char *title);
void pageAddress(const char *url, bool committed);
void pageState(bool loading, bool back, bool forward);
void pageError(const char *message, const char *url);
#ifdef __cplusplus
}
#endif
