# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline plans via the session worker or a manually installed, single-use CPU model."""
from contextlib import ExitStack
import os
from pathlib import Path
import re
import select
import signal
import socket
import subprocess
import time

from console_intents import duration
from console_plans import decode_proposal, instructions, prompt

# This only constrains generation. All steps still go through the normal plan resolver.
_GRAMMAR = r'''
root ::= "?" | line ("\n" line){0,7} "\n```"
line ::= theme | audio | quiet | power | widgets | named | tile
theme ::= "/theme " ("dark" | "light" | "auto")
audio ::= "/audio " ("mute" | "unmute" | "volume " number | "use " name)
quiet ::= "/quiet " ("on" | "off" | number ("m" | "h"))
power ::= "/power " ("brightness " number | "awake " awake | "profile " profile | "saver " ("on" | "off"))
awake ::= "on" | "off" | "30m" | "1h" | "2h" | "agents"
profile ::= "power-saver" | "performance" | "balanced"
widgets ::= "/widgets " ("enable" | "disable" | "peek")
named ::= ("/open " | "/workspace switch " | "/scene apply " | "/run " | "/notes " | "/bluetooth connect " | "/bluetooth disconnect ") name
tile ::= "/windows tile " name " " side (" " name " " side)?
side ::= "left" | "right" | "top" | "bottom"
number ::= [0-9]{1,4}
name ::= [a-zA-Z0-9] [a-zA-Z0-9._-]{0,45} | "\"" [^"\n\r]{1,64} "\""
'''
_SETUP = 'Download a model in Actions & AI or see /help plan for manual setup.'


def managed_id():
    import local_models
    return next((p['defaultModel'] for p in local_models.providers() if p['id'] == 'local'), '')


def propose(model, request, cancelled):
    import local_models
    from console_intents import blocked
    if (not model or model != managed_id() or not request.isprintable() or blocked(request)
            or len(request.encode()) > 1200 or '<|' in request or '|>' in request):
        raise ValueError('Check the selected local model and use a short, direct request.')
    grammar = _GRAMMAR.replace('root ::= "?" | line', 'root ::= "?" | "```lumen\\n" line')
    return local_models.generate('local', model, [dict(role='user', content=prompt(request))],
                                 lambda _: None, cancelled, grammar=grammar)


def paths():
    root = Path(os.getenv('XDG_DATA_HOME') or Path.home()/'.local/share')/'lumenstep/console'
    runtime = root/'llama.cpp'
    model = root/'model.gguf'
    if (not root.is_absolute() or runtime.is_symlink() or model.is_symlink()
            or not model.is_file() or not os.access(runtime/'llama-completion', os.X_OK)):
        managed = managed_id()
        if managed:
            return None, managed
        raise ValueError(_SETUP)
    return runtime, model


def _start(request):
    runtime, model = paths()
    if len(request.encode()) > 1200 or '<|' in request or '|>' in request:
        raise ValueError('Try a shorter request in plain language.')
    if runtime is None:
        from console_cli import connect
        try:
            return connect(['_local_plan', model, request])
        except RuntimeError as exc:
            raise ValueError(str(exc)) from None
    prompt = ('<|im_start|>system\n' + instructions() +
              '\nReturn one ```lumen fenced block with up to eight slash commands. Reply with ? if the request is ambiguous, conditional, too long or unsupported.<|im_end|>\n'
              '<|im_start|>user\nI prefer dark mode.<|im_end|>\n<|im_start|>assistant\n```lumen\n/theme dark\n```<|im_end|>\n'
              '<|im_start|>user\nSet screen brightness at 29 percent and mute speakers<|im_end|>\n'
              '<|im_start|>assistant\n```lumen\n/power brightness 29\n/audio mute\n```<|im_end|>\n'
              '<|im_start|>user\nI want 34 minutes free of alerts.<|im_end|>\n'
              '<|im_start|>assistant\n```lumen\n/quiet 34m\n```<|im_end|>\n'
              '<|im_start|>user\n' + request + '<|im_end|>\n<|im_start|>assistant\n```lumen\n')
    # Mount only the runtime and model. The user input never appears in argv, the
    # environment or a file in the user's home. The process cannot contact a provider.
    with ExitStack() as stack:
        args = ['/usr/bin/nice', '-n', '15', '/usr/bin/bwrap', '--unshare-all', '--die-with-parent',
                '--ro-bind', '/usr', '/usr', '--symlink', 'usr/bin', '/bin', '--symlink', 'usr/lib', '/lib',
                '--symlink', 'usr/lib64', '/lib64', '--proc', '/proc', '--dev', '/dev', '--tmpfs', '/tmp',
                '--ro-bind', str(runtime), '/runtime', '--ro-bind', str(model), '/model.gguf',
                '--chdir', '/tmp', '--setenv', 'HOME', '/tmp', '--setenv', 'LD_LIBRARY_PATH', '/runtime']
        fds = []
        for name, data in (('request', prompt), ('grammar', _GRAMMAR)):
            fd = os.memfd_create(name)
            stack.callback(os.close, fd)
            os.write(fd, data.encode())
            os.lseek(fd, 0, os.SEEK_SET)
            args.extend(['--ro-bind-data', str(fd), '/' + name])
            fds.append(fd)
        args.extend(['/runtime/llama-completion', '-m', '/model.gguf', '-f', '/request',
                     '--grammar-file', '/grammar', '--no-display-prompt', '--no-conversation',
                     '--no-escape', '-ngl', '0', '-t', '4', '-tb', '4', '-c', '2048', '--temp', '0',
                     '-n', '256', '--offline', '--color', 'off'])
        return subprocess.Popen(args, pass_fds=fds, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, env={'PATH': '/usr/bin:/bin'}, start_new_session=True)


def _supported(step, text):
    """Reject invented targets and common mismatches before even looking up a target."""
    def mentions(value):
        return re.search(r'(?<!\w)' + re.escape(value.casefold()) + r'(?!\w)', text)

    def timed(value):
        amounts = re.findall(r'\b(?:half an? |[a-z-]+ |[0-9]+ *)(?:h(?:ours?|rs?)?|m(?:inutes?|ins?)?)\b', text)
        if amounts:
            return any(duration(amount) == value for amount in amounts)
        return value in ('on', 'off') or value == 'agents' and mentions('agents')

    match step:
        case ['theme', mode]:
            words = {'dark': r'dark(?:er)?|night', 'light': r'light(?:er)?|day', 'auto': r'auto(?:matic)?'}
            return mode in words and re.search(r'\b(?:' + words[mode] + r')\b', text)
        case ['quiet', value]:
            return (re.search(r'\b(notifications?|alerts?|interruptions?|disturb|distractions?|pings?|quiet|dnd)\b', text)
                    and timed(value))
        case ['power', 'awake', value]:
            return (re.search(r'\b(awake|sleep|sleeping|suspend|suspending)\b', text)
                    and timed(value))
        case ['power', 'brightness', value]:
            return mentions(value) and re.search(r'\b(brightness|dim|brighten|display|panel|screen)\b', text)
        case ['power', 'profile' | 'saver', _]:
            return re.search(r'\b(power|battery|performance|balanced|energy)\b', text)
        case ['audio', 'volume', value]:
            return mentions(value) and re.search(r'\b(volume|speakers?|audio|sound|loudness)\b', text)
        case ['audio', 'mute' | 'unmute']:
            return re.search(r'\b(mute|unmute|speakers?|audio|sound|volume|silent)\b', text)
        case ['widgets', _]:
            return re.search(r'\bwidgets?\b', text)
        case ['windows', 'tile', *_]:
            return len(step) in (4, 6) and all(mentions(word) for word in step[2:])
        case ['open' | 'notes', name]:
            return mentions(name) and re.search(r'\b(open|start|launch|bring|show|load|pull|need|see)\b', text)
        case ['run', name]:
            return mentions(name) and re.search(r'\b(workflow|run)\b', text)
        case ['scene', 'apply', name]:
            return mentions(name) and re.search(r'\b(scene|layout|environment|restore)\b', text)
        case ['workspace', 'switch', name]:
            return mentions(name) and re.search(r'\b(workspace|desk|desktop)\b', text)
        case ['audio', 'use', name]:
            return mentions(name) and re.search(r'\b(audio|output|sound|speakers?|headphones?)\b', text)
        case ['bluetooth', action, name]:
            return mentions(name) and (mentions(action) or action == 'connect' and mentions('reconnect'))
    return False


class Generation:
    def __init__(self, request):
        self.request = request.casefold()
        self.output = bytearray()
        self.end = time.monotonic() + 60
        self.proc = _start(request)
        self.managed = isinstance(self.proc, socket.socket)
        if not self.managed:
            os.set_blocking(self.proc.stdout.fileno(), False)

    def close(self):
        if self.managed:
            self.proc.close()
            return
        if self.proc.poll() is None:
            try:
                os.killpg(self.proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        self.proc.wait()
        self.proc.stdout.close()
        self.output.clear()

    def poll(self):
        if self.managed:
            from console_cli import receive
            if time.monotonic() >= self.end:
                raise ValueError('Local model stopped at the time limit.')
            if not select.select([self.proc], [], [], 0)[0]:
                return
            try:
                reply = receive(self.proc)
            except RuntimeError as exc:
                raise ValueError(str(exc)) from None
            return self._validate(reply)
        chunk = self.proc.stdout.read(8192)
        if chunk:
            self.output.extend(chunk)
        if len(self.output) > 16384 or time.monotonic() >= self.end:
            raise ValueError('Local model stopped at the time or output limit.')
        if chunk != b'' or self.proc.poll() is None:
            return
        if self.proc.returncode:
            raise ValueError('Local model failed. Check Bubblewrap, llama-completion and model.gguf.')
        return self._validate('```lumen\n' + self.output.decode().strip().removesuffix(' [end of text]'))

    def _validate(self, text):
        try:
            steps = decode_proposal(text)
        except ValueError:
            raise ValueError('No complete local proposal. Try naming the app or setting.') from None
        if len(steps) > 8 or not all(_supported(step, self.request) for step in steps):
            raise ValueError('The local proposal did not match your request. Try rephrasing it.')
        return steps
