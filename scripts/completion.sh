#!/usr/bin/env bash

completion() {
  local commands='diagnose refs estimate create-or-use validate provision deploy deprovision menu ui az azd version completion'
  local -A seen=()
  local -a unique_options=() line=()
  local opt
  for opt in --help --output --no-color --no-progress --verbose; do
    seen[$opt]=1
    unique_options+=("$opt")
  done
  while IFS=' ' read -r -a line; do
    for opt in "${line[@]}"; do
      [[ -n "$opt" && -z ${seen[$opt]+present} ]] || continue
      seen[$opt]=1
      unique_options+=("$opt")
    done
  done < <(cli_all_command_options)
  local options="${unique_options[*]}"
  case "$1" in
    bash)
      # shellcheck disable=SC2016
      printf '_azethel_complete() { mapfile -t COMPREPLY < <(compgen -W %q -- "${COMP_WORDS[COMP_CWORD]}"); }\ncomplete -F _azethel_complete azethel ./azethel\n' "$commands $options"
      ;;
    zsh)
      printf '#compdef azethel\n_arguments "*:azEthel command or option:(%s)"\n' "$commands $options"
      ;;
    fish)
      printf 'complete -c azethel -f -a "%s"\n' "$commands $options"
      ;;
    powershell)
      printf '%s\n' "Register-ArgumentCompleter -Native -CommandName azethel,./azethel -ScriptBlock { param(\$wordToComplete) '$commands $options'.Split(' ') | Where-Object { \$_ -like \"\$wordToComplete*\" } }"
      ;;
    *) die 2 "Unsupported completion shell. Choose bash, zsh, fish or powershell." ;;
  esac
}
