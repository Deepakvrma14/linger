# Read instead of your own .zshenv, only inside Linger. It puts everything back, then adds Linger's hooks.
if [[ -n ${LINGER_ZDOTDIR-} ]]; then export ZDOTDIR=$LINGER_ZDOTDIR; else unset ZDOTDIR; fi
unset LINGER_ZDOTDIR
[[ -r ${ZDOTDIR:-$HOME}/.zshenv ]] && source "${ZDOTDIR:-$HOME}/.zshenv"
[[ -o interactive && -r ${LINGER_HOOKS-}/hooks.zsh ]] && source "$LINGER_HOOKS/hooks.zsh"
