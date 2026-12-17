# Linger's hooks for zsh. They tell Linger the folder, the running command and how it ended,
# and mark where typing starts. Nothing is written to your own files.
[[ -n ${LINGER_TOKEN-} && -z ${_linger_code-} ]] || return 0
typeset -g _linger_code=0 _linger_running=

# Into REPLY, with everything unusual as %XX.
_linger_encode() {
  emulate -L zsh
  setopt extended_glob no_multibyte
  local LC_ALL=C
  REPLY=${1//(#m)[^a-zA-Z0-9\/:_.,@=+ -]/%${(l:2::0:)$(([##16] #MATCH))}}
}

_linger_say() { builtin printf '\e]6973;%s;%s\a' "$LINGER_TOKEN" "$1" }

_linger_where() {
  local up=$PWD git= head= branch=
  while [[ -n $up ]]; do
    if [[ -e $up/.git ]]; then
      git=$up/.git
      if [[ -f $git ]]; then   # a worktree or submodule points to the real folder
        read -r head < "$git" 2>/dev/null; git=${head#gitdir: }; [[ $git == /* ]] || git=$up/$git
      fi
      head=; [[ -r $git/HEAD ]] && read -r head < "$git/HEAD"
      if [[ $head == 'ref: refs/heads/'* ]]; then branch=${head#ref: refs/heads/}; else branch=${head[1,7]}; fi
      break
    fi
    up=${up%/*}
  done
  local REPLY; _linger_encode "$PWD"; local folder=$REPLY; _linger_encode "$branch"
  local -a jobs; jobs=(${(M)jobstates:#(running|suspended)*})   # what goes on behind the prompt
  _linger_say "at;$folder;$REPLY;${#jobs}"
  builtin printf '\e]7;file://%s%s\a' "$HOST" "${folder// /%20}"
}

# Runs before anything else looks at $?.
_linger_first() { _linger_code=$? }

_linger_prompt() {
  if [[ $precmd_functions[-1] != _linger_prompt ]]; then precmd_functions=(_linger_first ${precmd_functions:#_linger_*} _linger_prompt); fi
  if [[ -n $_linger_running ]]; then builtin printf '\e]133;D;%s\a' "$_linger_code"; _linger_say "end;$_linger_code"; fi
  _linger_running=
  if [[ -n ${LINGER_ZDOTDIR+x} ]]; then   # see _linger_run
    if [[ -n $LINGER_ZDOTDIR ]]; then export ZDOTDIR=$LINGER_ZDOTDIR; else unset ZDOTDIR; fi
    unset LINGER_ZDOTDIR
  fi
  _linger_where
  # Put back each time, because some themes build the prompt anew.
  [[ $PS1 == *'133;B'* ]] || PS1=$'%{\e]133;A\a%}'$PS1$'%{\e]133;B\a%}'
  [[ $PS2 == *'133;B'* ]] || PS2=$'%{\e]133;A;k=s\a%}'$PS2$'%{\e]133;B\a%}'
  [[ -z ${RPS1-} || $RPS1 == *'133;B'* ]] || RPS1=$'%{\e]133;P;k=r\a%}'$RPS1$'%{\e]133;B\a%}'
}

# `exec zsh` puts a new shell in the place of this one.
_linger_replaces() {
  emulate -L zsh; setopt extended_glob
  [[ $1 == (|*[\;\&\|\(\{])[[:space:]]#exec[[:space:]]* || $1 == omz[[:space:]]##reload* ]]
}

_linger_run() {
  _linger_running=1
  local REPLY; _linger_encode "${1[1,2000]}${1[2001]:+…}"
  builtin printf '\e]133;C\a'
  _linger_say "run;$REPLY"
  # It finds the hooks the same way as this one did. Put back at the next prompt if there was no new shell.
  if _linger_replaces "$3"; then export LINGER_ZDOTDIR=${ZDOTDIR-}; export ZDOTDIR=$LINGER_HOOKS/zsh; fi
}

precmd_functions=(_linger_first ${precmd_functions-} _linger_prompt)
preexec_functions+=(_linger_run)

# Commands are kept as soon as they run, so a Mac that loses power doesn't lose them.
[[ -o share_history ]] || setopt inc_append_history

# `ssh name` opens a terminal that survives a lost connection. Every other use is the real ssh.
_linger_plain_ssh() {
  while (( $# )); do
    case $1 in
      -[piloJFbcmB]) (( $# > 1 )) || return 1; shift 2 ;;
      -[piloJFbcmB]?*|-[46AaCqkKXxYtv]|-tt|-vv|-vvv) shift ;;
      -*) return 1 ;;
      *) (( $# == 1 )); return ;;
    esac
  done
  return 1
}

if (( ! $+functions[ssh] && ! $+aliases[ssh] )); then
  ssh() {
    if [[ -t 0 && -t 1 && -z ${LINGER_MACHINE-} ]] && _linger_plain_ssh "$@"; then
      local part said=ssh REPLY
      for part in "$@"; do _linger_encode "$part"; said+=";$REPLY"; done
      _linger_say "$said"
    else
      command ssh "$@"
    fi
  }
fi
