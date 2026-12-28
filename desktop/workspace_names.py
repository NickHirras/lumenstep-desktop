# SPDX-License-Identifier: GPL-2.0-or-later
"""What a workspace is called, on its own so that anything can import it."""
import re


def default_name(index: int) -> str:
    """What a workspace is called until somebody names it."""
    return f'Workspace {index + 1}'


def current_name(name: str) -> str:
    """A saved name, with the default of LumenStep 0.8 and before (“Desk 2”) as it is now."""
    return re.sub(r'\ADesk ([1-9])\Z', r'Workspace \1', name)
