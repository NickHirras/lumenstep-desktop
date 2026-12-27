#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""An X program for tests of who is asked whether they still respond.

By default it is of the old kind: its WM_PROTOCOLS lists WM_DELETE_WINDOW and nothing else, so it
never said that it answers _NET_WM_PING, and like xterm it would not. With a second argument it
lists _NET_WM_PING as well, and then hangs: it answers no ping until the line "answer" arrives.
Every line on its input is answered with how many pings it has been sent. It leaves when it is
asked to close."""
import ctypes
import select
import sys

CLIENT_MESSAGE = 33
SUBSTRUCTURE = 1 << 19 | 1 << 20  # SubstructureNotifyMask | SubstructureRedirectMask
Display, Window, Atom = ctypes.c_void_p, ctypes.c_ulong, ctypes.c_ulong


class ClientMessage(ctypes.Structure):
    _fields_ = [('type', ctypes.c_int), ('serial', ctypes.c_ulong), ('send_event', ctypes.c_int),
                ('display', Display), ('window', Window), ('message_type', Atom),
                ('format', ctypes.c_int), ('data', ctypes.c_long * 5)]


class Event(ctypes.Union):
    _fields_ = [('type', ctypes.c_int), ('message', ClientMessage), ('pad', ctypes.c_long * 24)]


class ClassHint(ctypes.Structure):
    _fields_ = [('name', ctypes.c_char_p), ('kind', ctypes.c_char_p)]


def library():
    x = ctypes.CDLL('libX11.so.6')
    for name, result, *arguments in (
            ('XOpenDisplay', Display, ctypes.c_char_p),
            ('XDefaultRootWindow', Window, Display),
            ('XCreateSimpleWindow', Window, Display, Window, ctypes.c_int, ctypes.c_int, ctypes.c_uint,
             ctypes.c_uint, ctypes.c_uint, ctypes.c_ulong, ctypes.c_ulong),
            ('XInternAtom', Atom, Display, ctypes.c_char_p, ctypes.c_int),
            ('XSetWMProtocols', ctypes.c_int, Display, Window, ctypes.POINTER(Atom), ctypes.c_int),
            ('XStoreName', ctypes.c_int, Display, Window, ctypes.c_char_p),
            ('XSetClassHint', ctypes.c_int, Display, Window, ctypes.POINTER(ClassHint)),
            ('XMapWindow', ctypes.c_int, Display, Window),
            ('XPending', ctypes.c_int, Display),
            ('XNextEvent', ctypes.c_int, Display, ctypes.POINTER(Event)),
            ('XConnectionNumber', ctypes.c_int, Display),
            ('XSendEvent', ctypes.c_int, Display, Window, ctypes.c_int, ctypes.c_long, ctypes.POINTER(Event)),
            ('XFlush', ctypes.c_int, Display)):
        getattr(x, name).restype, getattr(x, name).argtypes = result, arguments
    return x


def main(title, asked=False):
    x = library()
    display = x.XOpenDisplay(None)
    assert display, 'no X display'
    root = x.XDefaultRootWindow(display)
    window = x.XCreateSimpleWindow(display, root, 0, 0, 420, 260, 0, 0, 0xffffff)
    protocols, close, ping = (x.XInternAtom(display, name, 0)
                              for name in (b'WM_PROTOCOLS', b'WM_DELETE_WINDOW', b'_NET_WM_PING'))
    listed = (Atom * 2)(close, ping)
    x.XSetWMProtocols(display, window, listed, 2 if asked else 1)
    x.XStoreName(display, window, title.encode())
    x.XSetClassHint(display, window, ctypes.byref(ClassHint(b'plain-x-client', b'PlainXClient')))
    x.XMapWindow(display, window)
    x.XFlush(display)
    pings, answering, event, connection = 0, False, Event(), x.XConnectionNumber(display)
    while True:
        while x.XPending(display):
            x.XNextEvent(display, ctypes.byref(event))
            if event.type == CLIENT_MESSAGE and event.message.message_type == protocols:
                if event.message.data[0] == close:
                    return
                if event.message.data[0] == ping:
                    pings += 1
                    if answering:
                        # The answer is the same message, sent back to the root window.
                        event.message.window = root
                        x.XSendEvent(display, root, 0, SUBSTRUCTURE, ctypes.byref(event))
                        x.XFlush(display)
        ready = select.select([connection, sys.stdin], [], [])[0]
        if sys.stdin in ready:
            line = sys.stdin.readline()
            if not line:
                return
            answering = answering or line.strip() == 'answer'
            print(pings, flush=True)


if __name__ == '__main__':
    main(sys.argv[1] if len(sys.argv) > 1 else 'Plain X', asked=len(sys.argv) > 2)
