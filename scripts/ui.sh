#!/usr/bin/env bash

ui_init() {
  rich=false columns=80 logo_shown=false
  if [[ -t 1 && "${TERM:-}" != dumb && "$output" == text && "$command_name" != completion && "$command_name" != version ]]; then
    require gum
    read -r _ columns < <(stty size </dev/tty) || die 1 "Could not read the terminal size."
    (( columns > 0 )) || columns=80
    rich=true
  fi
}

markdown() {
  gum format | gum style --no-strip-ansi --width "$columns"
}

status_colors() {
  local line
  while IFS= read -r line; do
    case "$line" in
      *'│ FAIL '*|FAIL\ *|*'PASS: '*|*'│ UNKNOWN '*|UNKNOWN\ *)
        line=${line/FAIL /"$fail_label "}
        line=${line/UNKNOWN /"$unknown_label "}
        line=${line/PASS:/"$pass_label:"}
        ;;
    esac
    printf '%s\n' "$line"
  done
}

logo() {
  [[ "$logo_shown" == false ]] || return 0
  local art
  art=$(cat <<'LOGO'
              _____ _   _          _
   __ _ ____ | ____| |_| |__   ___| |
  / _` |_  / |  _| | __| '_ \ / _ \ |
 | (_| |/ /  | |___| |_| | | |  __/ |
  \__,_/___| |_____|\__|_| |_|\___|_|
LOGO
)
  (( columns >= 40 )) || art=azEthel
  gum style --foreground 81 --bold --width "$columns" "$art"
  gum style --foreground 245 --width "$columns" 'Ethel on Azure / command line tools'
  logo_shown=true
}

ui_menu() {
  [[ "$rich" == true && -t 0 && -t 2 ]] || die 2 "The menu needs an interactive terminal. Use ./azethel --help."
  local selection location
  logo
  if ! selection=$(gum choose --header 'What would you like to do?' --cursor.foreground 81 \
    'Check readiness' 'Estimate monthly costs' 'Verify source refs' 'Show help' 'Exit'); then exit 130; fi
  case "$selection" in
    'Check readiness') command_name=diagnose ;;
    'Estimate monthly costs')
      command_name=estimate
      if ! location=$(gum input --header 'Application region (approximate estimate)' --value "${AZURE_LOCATION:-westeurope}"); then exit 130; fi
      overrides[AZURE_LOCATION]=$location
      ;;
    'Verify source refs') command_name=refs ;;
    'Show help') usage | markdown; exit 0 ;;
    Exit) exit 0 ;;
    *) die 1 "Gum returned an unexpected menu selection." ;;
  esac
}

render() {
  local section content
  local fail_label=FAIL unknown_label=UNKNOWN pass_label=PASS
  if [[ "$rich" == true && -z "${NO_COLOR:-}" ]]; then
    fail_label=$(CLICOLOR_FORCE=1 gum style --bold --foreground 196 FAIL)
    unknown_label=$(CLICOLOR_FORCE=1 gum style --bold --foreground 214 UNKNOWN)
    pass_label=$(CLICOLOR_FORCE=1 gum style --bold --foreground 82 PASS)
  fi
  for section in settings checks cost steps links; do
    content=$(jq -r --arg section "$section" --argjson rich "$rich" --argjson columns "$columns" \
      -f "$root/scripts/report.jq" "$work/report.json")
    [[ -n "$content" ]] || continue
    if [[ "$section" == links && "$rich" == true ]]; then
      printf '## Help links\n' | markdown
      local label url
      while IFS=$'\t' read -r label url; do
        printf '  \033]8;;%s\033\\%s\033]8;;\033\\\n' "$url" "$label"
      done <<<"$content"
    elif [[ "$rich" == true ]]; then printf '%s\n' "$content" | markdown | status_colors
    else printf '%s\n' "$content"; fi
    if [[ "$section" == checks && "$command_name" == diagnose && "$rich" == true && "$columns" -ge 65 ]] &&
      jq -e 'any(.checks[]; .status != "PASS")' "$work/report.json" >/dev/null; then
      jq -r --arg section diagnose-table --argjson rich true --argjson columns "$columns" \
        -f "$root/scripts/report.jq" "$work/report.json" |
        gum table --print --border rounded --header.foreground 81 | status_colors
    fi
  done
}
