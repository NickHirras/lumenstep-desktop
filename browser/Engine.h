// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

// Each tab has a stable ID. CEF and AppKit share the main thread.
enum Action { Back, Forward, Reload, Stop, Copy, Paste, Cut, SelectAll, Undo, Redo };
enum Modifiers { Shift = 1, Control = 2, Alt = 4 };
enum Pointer { Move, Leave, Down, Up, Wheel };
int engineStart(int argc, char **argv);
const char *engineInitialURL(void);
bool engineOpen(int key, const char *url);
void engineSelect(int key);
void engineClose(int key);
void enginePump(void);
void engineShutdown(void);
void engineLoad(const char *url);
void engineAction(enum Action action);
void engineResize(int width, int height);
void engineAppearance(bool dark);
void engineFocus(bool focus);
void enginePointer(enum Pointer type, int x, int y, int mods, int count, int dx, int dy);
void engineKey(bool down, int mods, int key, int character);

void pageOpen(const char *url);
void pagePaint(const void *pixels, int width, int height, bool popup, int x, int y);
void pageCursor(bool text, bool link);
void pageIconStart(int key, const char *url, bool history);
void pageIcon(int key, const void *rgba, int width, int height);
void pageTitle(int key, const char *title);
void pageAddress(int key, const char *url, bool committed);
void pageProgress(int key, double progress);
void pageState(int key, bool loading, bool back, bool forward);
void pageError(int key, const char *message, const char *url);
#ifdef __cplusplus
}
#endif
