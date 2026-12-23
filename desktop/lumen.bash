# SPDX-License-Identifier: GPL-2.0-or-later
_lumen_complete() {
    local word
    COMPREPLY=()
    # Leave file arguments to Readline. It quotes names and descends into folders.
    if [[ ${COMP_WORDS[1]} == widgets && ${COMP_WORDS[2]} =~ ^(validate|import)$ && $COMP_CWORD -ge 3 ]]; then
        return
    fi
    while IFS= read -r word; do
        COMPREPLY+=("$word")
    done < <(command lumen complete "${COMP_WORDS[@]:1:COMP_CWORD}" 2>/dev/null)
}
complete -o default -F _lumen_complete lumen
