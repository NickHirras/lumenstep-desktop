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
    if [ -n "${SSH_TTY:-}" ] && [ -t 1 ] && [ "${TERM:-dumb}" != dumb ] && [ -n "${BASH_VERSION:-}" ]; then
        eval '__lumenstep_osc7() {
            local status=$? LC_ALL=C pwd=${PWD-} out="" i ch hex host=${HOSTNAME-}
            [ -t 1 ] || return "$status"
            for ((i = 0; i < ${#pwd}; i++)); do
                ch=${pwd:i:1}
                case "$ch" in
                    [a-zA-Z0-9._~/-]) out+=$ch ;;
                    *) printf -v hex "%%%02X" "\"$ch"; out+=$hex ;;
                esac
            done
            printf "\033]7;file://%s%s\007" "$host" "$out"
            return "$status"
        }
        if [[ "$(declare -p PROMPT_COMMAND 2>/dev/null)" == "declare -a"* ]]; then
            case " ${PROMPT_COMMAND[*]} " in
                *" __lumenstep_osc7 "*) ;;
                *) PROMPT_COMMAND=(__lumenstep_osc7 "${PROMPT_COMMAND[@]}") ;;
            esac
        else
            case ";${PROMPT_COMMAND:-};" in
                *";__lumenstep_osc7;"*) ;;
                *) PROMPT_COMMAND="__lumenstep_osc7${PROMPT_COMMAND:+;$PROMPT_COMMAND}" ;;
            esac
        fi
        if [ -z "${TMUX:-}${STY:-}" ] && [ -z "$(trap -p EXIT)" ]; then
            trap '\''[ -t 1 ] && printf "\033]7;\007" || :'\'' EXIT
        fi' 2>/dev/null || :
    fi
    ;;
esac
