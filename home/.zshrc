# Eight interactive Zsh settings.
if [[ -r "${XDG_CONFIG_HOME:-$HOME/.config}/shell/profile" ]]; then
    source "${XDG_CONFIG_HOME:-$HOME/.config}/shell/profile"
fi

unsetopt PROMPT_SP
if [[ -t 1 && ${TERM:-} == linux && -z ${SSH_CONNECTION:-} ]] && (( $+commands[tabs] )); then
    tabs -4
fi

history_dir=${XDG_STATE_HOME:-$HOME/.local/state}/zsh
if [[ -d $history_dir ]] || mkdir -m 700 -p -- "$history_dir"; then
    HISTFILE=$history_dir/history
else
    HISTFILE=${ZDOTDIR:-$HOME}/.zsh_history
fi
unset history_dir
HISTSIZE=5000
SAVEHIST=5000
setopt HIST_IGNORE_DUPS HIST_IGNORE_SPACE
bindkey -e

autoload -Uz compinit
completion_dir=${XDG_CACHE_HOME:-$HOME/.cache}/zsh
if [[ -d $completion_dir ]] || mkdir -m 700 -p -- "$completion_dir"; then
    compinit -d "$completion_dir/zcompdump-$ZSH_VERSION"
else
    compinit -D
fi
unset completion_dir

# Ctrl+R history, Ctrl+T files and Alt+C directories; ANSI colors follow the terminal palette.
if (( $+commands[fzf] )); then
    export FZF_DEFAULT_OPTS='--color=16 --height=40% --layout=reverse'
    source <(fzf --zsh)
fi
alias ls='ls --color=auto'

# Jump to a folder by part of its name (z eight, z dwl); zoxide learns from cd.
if (( $+commands[zoxide] )); then
    source <(zoxide init zsh)
fi
zstyle ':completion:*' list-colors ${(s.:.)LS_COLORS}

# [user@host dir]$ sits on a raised chip (palette role "raised", #242b31) so it
# stays distinct from the canvas: the user in teal (ANSI 6), brackets, @ and host
# muted (ANSI 8), the directory ivory. A failed command's status precedes $.
# The Linux console lacks 24-bit color.
if [[ ${TERM:-} == linux ]]; then
    PROMPT='%F{8}[%F{6}%n%F{8}@%m %F{15}%~%F{8}]%f%(?..%F{1}[%?]%f)%(!.#.$) '
else
    PROMPT='%K{#242b31}%F{8}[%F{6}%n%F{8}@%m %F{15}%~%F{8}]%f%k%(?..%F{1}[%?]%f)%(!.#.$) '
fi

# A grey suggestion from history as you type (accept it with the right arrow),
# and commands colored as typed: unknown ones red. Syntax highlighting must
# be loaded last.
plugins=/usr/share/zsh/plugins
if [[ -r $plugins/zsh-autosuggestions/zsh-autosuggestions.zsh ]]; then
    ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE='fg=8'
    source "$plugins/zsh-autosuggestions/zsh-autosuggestions.zsh"
    # Tab accepts a shown suggestion too; with none, it completes as before
    # (fzf's completion when fzf is installed).
    eight_tab_complete=${$(bindkey '^I')[2]:-expand-or-complete}
    eight-tab() {
        if [[ -n $POSTDISPLAY ]]; then
            zle autosuggest-accept
        else
            zle "$eight_tab_complete"
        fi
    }
    zle -N eight-tab
    bindkey '^I' eight-tab
    # Unwrapped, so the suggestion is still there when Tab looks for it.
    ZSH_AUTOSUGGEST_IGNORE_WIDGETS+=(eight-tab)
fi
if [[ -r $plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ]]; then
    source "$plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"
fi
unset plugins
