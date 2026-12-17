# Linger's hooks for bash, used as its rc file. First everything your shell would read anyway, then the hooks.
# Nothing is written to your own files.
if [ -n "${LINGER_INNER-}" ]; then
  # A shell opened from another one, such as `sudo -s`. It finds the secret of this terminal in a file.
  if [ -f "$LINGER_INNER" ]; then read -r LINGER_TOKEN < "$LINGER_INNER"; rm -f "$LINGER_INNER"; export LINGER_TOKEN; fi
  [ -r /etc/bash.bashrc ] && . /etc/bash.bashrc
  [ -r ~/.bashrc ] && . ~/.bashrc
else
  [ -r /etc/profile ] && . /etc/profile
  if [ -r ~/.bash_profile ]; then . ~/.bash_profile; elif [ -r ~/.bash_login ]; then . ~/.bash_login; elif [ -r ~/.profile ]; then . ~/.profile; fi
  logout() { exit "$@"; }
fi
unset LINGER_INNER

if [ -n "${LINGER_TOKEN-}" ] && [ -z "${_linger_code-}" ]; then
  _linger_code=0 _linger_ran=0 _linger_number= _linger_jobs=0 _linger_known= _linger_waits= _linger_none=
  _linger_version=$((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1]))

  # Into _linger_out, with everything unusual as %XX.
  _linger_encode() {
    local LC_ALL=C text=$1 i c n
    _linger_out=
    for ((i = 0; i < ${#text}; i++)); do
      c=${text:i:1}
      case $c in
        [a-zA-Z0-9/:_.,@=+\ -]) _linger_out+=$c ;;
        *) printf -v n '%d' "'$c"; printf -v c '%%%02X' $((n & 255)); _linger_out+=$c ;;
      esac
    done
  }

  _linger_say() { printf '\033]6973;%s;%s\007' "$LINGER_TOKEN" "$1"; }

  _linger_where() {
    local up=$PWD git= head= branch= folder
    while [ -n "$up" ]; do
      if [ -e "$up/.git" ]; then
        git=$up/.git
        if [ -f "$git" ]; then read -r head < "$git"; git=${head#gitdir: }; case $git in /*) ;; *) git=$up/$git ;; esac; fi
        head=; [ -r "$git/HEAD" ] && read -r head < "$git/HEAD"
        case $head in 'ref: refs/heads/'*) branch=${head#ref: refs/heads/} ;; *) branch=${head:0:7} ;; esac
        break
      fi
      up=${up%/*}
    done
    _linger_encode "$PWD"; folder=$_linger_out; _linger_encode "$branch"
    _linger_say "at;$folder;$_linger_out;$_linger_jobs"
    printf '\033]7;file://%s%s\007' "${HOSTNAME-}" "${folder// /%20}"
  }

  # How many things go on behind the prompt, running or stopped, and the number of the last line in the history.
  _linger_look() {
    local IFS=$' \t\n' all; all=$(jobs -rp; jobs -sp; echo /; HISTTIMEFORMAT= history 1)
    set -- ${all%%/*}; _linger_jobs=$#
    all=${all#*/}; all=${all#"${all%%[0-9]*}"}; _linger_number=${all%%[!0-9]*}
  }

  # Runs before anything else looks at $?, and leaves it as it was. Your own files can put something before it, so only the first time counts.
  _linger_first() { local code=$?; [ -n "$_linger_known" ] || _linger_code=$code; _linger_known=1; return $code; }

  _linger_prompt() {
    _linger_known=
    # Reading your files again can have taken it away.
    if [ $_linger_version -ge 501 ]; then case ${PROMPT_COMMAND[0]} in _linger_first*) ;; *) PROMPT_COMMAND=(_linger_first "${PROMPT_COMMAND[@]}") ;; esac; fi
    if [ "$_linger_ran" = 1 ]; then printf '\033]133;D;%s\007' "$_linger_code"; _linger_say "end;$_linger_code"; _linger_ran=0; fi
    _linger_look; _linger_where
    case $PS1 in *'133;B'*) ;; *) PS1='\[\033]133;A\007\]'$PS1'\[\033]133;B\007\]' ;; esac
    _linger_waits=1
  }

  # Tells what is about to run. When the history didn't grow, its last line may be another one: some settings leave lines out.
  _linger_run() {
    local line number maybe=; line=$(HISTTIMEFORMAT= history 1)
    line=${line#"${line%%[0-9]*}"}; number=${line%%[!0-9]*}; line=${line:${#number}+2}
    [ "$number" != "$_linger_number" ] || maybe=';?'
    [ ${#line} -le 2000 ] || line=${line:0:2000}…
    _linger_encode "$line"
    printf '\033]133;C\007'; _linger_say "run;$_linger_out$maybe"
  }
  if [ $_linger_version -ge 404 ]; then
    # Shown right before a command starts. The sum in it is how this can be remembered here.
    PS0='${_linger_none:$((_linger_ran=1,0)):0}$(_linger_run)'${PS0-}
  elif [ -z "$(trap -p DEBUG)" ]; then
    # Older ones can only tell before every part of a command. The first part is the one that counts.
    _linger_part() {
      [ -n "$_linger_waits" ] || return 0
      _linger_waits=
      # Only Return was pressed, and this is already the next prompt.
      [ "$BASH_COMMAND" = _linger_first ] && return 0
      _linger_ran=1; _linger_run
    }
    trap '_linger_part "$_"' DEBUG
  fi

  if [ $_linger_version -ge 501 ]; then
    PROMPT_COMMAND=(_linger_first "${PROMPT_COMMAND[@]}" _linger_prompt)
  else
    PROMPT_COMMAND=$'_linger_first\n'"${PROMPT_COMMAND-}"$'\n_linger_prompt'
  fi

  # `sudo -s` opens the same shell as always, with these hooks. Every other use is the real sudo.
  # Written with `function`, because `sudo` is often another name for something like `sudo -E`.
  function sudo {
    if [ $# -ne 1 ] || [ "$1" != -s ] || [ "${SHELL##*/}" = zsh ] || [ "${SHELL##*/}" = fish ]; then command sudo "$@"; return; fi
    # Everybody on a machine can read the arguments of a program, so the secret goes along in a file that only you can open.
    local note; note=$(umask 077; mktemp "${TMPDIR:-/tmp}/linger.XXXXXX" 2>/dev/null) && printf '%s\n' "$LINGER_TOKEN" >| "$note" || { command sudo -s; return; }
    command sudo env LINGER_INNER="$note" LINGER_HOOKS="$LINGER_HOOKS" LINGER_MACHINE="${LINGER_MACHINE-}" "$BASH" --rcfile "$LINGER_HOOKS/hooks.bash" -i
    set -- $?; rm -f "$note"; return $1
  }
fi
