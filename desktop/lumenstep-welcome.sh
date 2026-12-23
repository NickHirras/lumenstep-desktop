# SPDX-License-Identifier: GPL-2.0-or-later
# Greet interactive SSH logins. Create ~/.hushlogin to turn this off.
# This file is sourced by every POSIX login shell: set nothing, never fail.
case $- in
*i*)
    if [ -n "${SSH_TTY:-}" ] && [ -t 1 ] && [ "${SHLVL:-1}" -le 1 ] && [ -z "${TMUX:-}${STY:-}" ] &&
        [ "${TERM:-dumb}" != dumb ] && [ ! -e "$HOME/.hushlogin" ] &&
        [ -r /usr/lib/lumenstep/desktop/console_welcome.py ]; then
        timeout 2 /usr/bin/python3 -EsB /usr/lib/lumenstep/desktop/console_welcome.py 2>/dev/null || :
    fi
    ;;
esac
