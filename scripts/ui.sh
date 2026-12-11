#!/usr/bin/env bash

ui_init() {
  rich=false columns=80 logo_shown=false
  if [[ -t 1 && "${TERM:-}" != dumb && "$output" == text && "$command_name" != completion && "$command_name" != version ]]; then
    [[ "$command_name" == menu && "$help" != true ]] || require gum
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

step_colors() {
  local line
  while IFS= read -r line; do
    if [[ -z "${NO_COLOR:-}" && "$line" =~ ^[0-9]+\.\  ]]; then
      CLICOLOR_FORCE=1 gum style --bold --foreground 214 "$line"
    elif [[ -z "${NO_COLOR:-}" && "$line" == '   $ '* ]]; then
      CLICOLOR_FORCE=1 gum style --foreground 81 "$line"
    else
      printf '%s\n' "$line"
    fi
  done
}

logo() {
  [[ "$logo_shown" == false ]] || return 0
  local tagline="$cli_version | AZURE WORKSPACE" label='Azure Dashboard'
  if (( columns >= 50 )); then
    gum style --foreground 81 --bold \
      '+-------------------------------------+' \
      '|            _____ _   _          _   |\' \
      '|   __ _ ____| ____| |_| |__   ___| | | \' \
      '|  / _` |_  /|  _| | __| '\''_ \ / _ \ | |  |' \
      '| | (_| |/ / | |___| |_| | | |  __/ | |  |' \
      '|  \__,_/___||_____|\__|_| |_|\___|_| |  |' \
      '+-------------------------------------+  |' \
      ' \                                     \ |' \
      '  +-------------------------------------+'
  else
    gum style --foreground 81 --bold 'azEthel'
  fi
  if (( columns < ${#tagline} + 3 + ${#label} )); then tagline=$cli_version; fi
  if (( columns < ${#tagline} + 3 + ${#label} )); then label=Azure; fi
  printf '%s | \033]8;;https://portal.azure.com/#dashboard\033\\%s\033]8;;\033\\\n' "$tagline" "$label"
  logo_shown=true
}

ui_portal_link() {
  local url='https://portal.azure.com/#browse/resourcegroups'
  if [[ -n "${AZETHEL_TUI_SOCKET:-}" || "$rich" == true ]]; then
    return
  elif [[ "$output" == text ]]; then
    printf 'Azure portal: %s\n' "$url"
  elif [[ -t 2 ]]; then
    printf '\033]8;;%s\033\\Azure portal\033]8;;\033\\\n' "$url" >&2
  fi
}

ui_prompt() {
  if [[ -n "${AZETHEL_TUI_SOCKET:-}" ]]; then
    "${AZETHEL_TUI_BINARY:?}" --prompt "$@"
  else
    gum "$@"
  fi
}

ui_menu() {
  [[ "$rich" == true && -t 0 && -t 2 ]] || die 2 "The menu needs an interactive terminal. Use ./azethel --help."
  local binary="$root/.build/azethel-ui"
  [[ -x "$binary" ]] || die 127 "Build the terminal UI first: bash scripts/build-tui.sh"
  local -a args=(--root "$root")
  [[ "$no_progress" != true ]] || args+=(--no-progress)
  exec "$binary" "${args[@]}"
}

render() {
  local section content
  local -a sections=(checks cost)
  if [[ "$verbose" == true ]]; then sections=(settings checks cost steps links); fi
  local fail_label=FAIL unknown_label=UNKNOWN pass_label=PASS
  if [[ "$rich" == true && -z "${NO_COLOR:-}" ]]; then
    fail_label=$(CLICOLOR_FORCE=1 gum style --bold --foreground 196 FAIL)
    unknown_label=$(CLICOLOR_FORCE=1 gum style --bold --foreground 214 UNKNOWN)
    pass_label=$(CLICOLOR_FORCE=1 gum style --bold --foreground 82 PASS)
  fi
  for section in "${sections[@]}"; do
    content=$(jq -r --arg section "$section" --argjson rich "$rich" --argjson columns "$columns" --argjson verbose "$verbose" \
      -f "$root/scripts/report.jq" "$work/report.json")
    [[ -n "$content" ]] || continue
    if [[ "$section" == links && "$rich" == true ]]; then
      printf '## Help links\n' | markdown
      local label url
      while IFS=$'\t' read -r label url; do
        printf '  \033]8;;%s\033\\%s\033]8;;\033\\\n' "$url" "$label"
      done <<<"$content"
    elif [[ "$section" == steps && "$command_name" == diagnose && "$rich" == true ]]; then
      printf '## Next steps\n' | markdown
      printf '%s\n' "$content" | step_colors
    elif [[ "$rich" == true ]]; then printf '%s\n' "$content" | markdown | status_colors
    else printf '%s\n' "$content"; fi
    if [[ "$section" == checks && "$command_name" == diagnose && "$rich" == true && "$columns" -ge 65 ]] &&
      jq -e 'any(.checks[]; .status != "PASS")' "$work/report.json" >/dev/null; then
      jq -r --arg section diagnose-table --argjson rich true --argjson columns "$columns" --argjson verbose "$verbose" \
        -f "$root/scripts/report.jq" "$work/report.json" |
        gum table --print --border rounded --header.foreground 81 | status_colors
    fi
  done
}
