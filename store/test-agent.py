#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Stand in for the person at polkit's password dialog, in a test container.

Runs polkit's own text agent (pkttyagent) for one process on a private
terminal, answers each request with the made-up account and password given,
and appends one line per request to a record: the message polkit showed and
the account it authenticated. Never use this outside a disposable container.
"""
import argparse
import os
import pty
import re
import select
import signal
import sys
import time


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--process', required=True, help='PID the agent answers for')
    parser.add_argument('--identity', required=True, help='administrator to authenticate as')
    parser.add_argument('--password', default='')
    parser.add_argument('--record', required=True, help='file that gets one line per request')
    parser.add_argument('--transcript', help='file that gets everything the agent printed')
    parser.add_argument('--dismiss', action='store_true', help='close the dialog instead of typing a password')
    args = parser.parse_args()

    pid, master = pty.fork()
    if pid == 0:
        os.execv('/usr/bin/pkttyagent', ['pkttyagent', '--process', args.process])
    seen = ''
    while True:
        try:
            ready, _, _ = select.select([master], [], [], 1.0)
            chunk = os.read(master, 4096).decode(errors='replace') if ready else ''
        except OSError:
            break
        if ready and not chunk:
            break
        if chunk and args.transcript:
            with open(args.transcript, 'a') as transcript:
                transcript.write(chunk)
        seen += re.sub(r'\x1b\[[0-9;]*m', '', chunk)
        choice = re.search(r'Choose identity to authenticate as \(1-\d+\):\s*$', seen)
        if choice:
            numbered = re.search(r'^\s*(\d+)\.\s+.*\b%s\b' % re.escape(args.identity), seen, re.M)
            time.sleep(0.2)
            os.write(master, ((numbered.group(1) if numbered else '0') + '\n').encode())
            seen = seen[:choice.start()] + '[chose %s]\n' % args.identity
        elif re.search(r'Password:\s*$', seen):
            message = re.search(r'==== AUTHENTICATING FOR (\S+) ====\s*(.*?)\r?\n', seen, re.S)
            who = re.search(r'Authenticating as: (.*?)\r?\n', seen)
            with open(args.record, 'a') as record:
                record.write('%s | %s | %s\n' % (
                    message.group(1) if message else '?',
                    ' '.join(message.group(2).split()) if message else '?',
                    who.group(1).strip() if who else args.identity))
            # The agent turns echo off after it prints the prompt and discards
            # what was typed before that.
            time.sleep(0.4)
            if args.dismiss:
                os.kill(pid, signal.SIGINT)
                break
            os.write(master, (args.password + '\n').encode())
            seen = ''
    return 0


if __name__ == '__main__':
    sys.exit(main())
