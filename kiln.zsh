setopt PROMPT_SUBST

KILN=${KILN:-${${(%):-%x}:A:h}/kiln}
typeset -gi _kiln_fd=0
typeset -g  _kiln_line1= _kiln_pwd=

_kiln_cancel() {
  (( _kiln_fd )) || return
  zle -F $_kiln_fd
  exec {_kiln_fd}<&-
  _kiln_fd=0
}

_kiln_done() {
  local out
  IFS= read -r -d '' -u $1 out
  _kiln_cancel
  [[ -n $out ]] || return
  PROMPT=$out
  _kiln_line1=${out%%$'\n'*}
  _kiln_pwd=$PWD
  zle reset-prompt
}

_kiln_precmd() {
  local ec=$?
  _kiln_cancel

  local fast=$($KILN --no-git $ec)
  if [[ $PWD == $_kiln_pwd ]]; then
    PROMPT=$_kiln_line1$'\n'${fast#*$'\n'}
  else
    PROMPT=$fast
  fi

  exec {_kiln_fd}< <($KILN $ec)
  zle -F $_kiln_fd _kiln_done
}

autoload -Uz add-zsh-hook
add-zsh-hook precmd _kiln_precmd
