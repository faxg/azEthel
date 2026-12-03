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
  local selection location tool method tenant status
  local -a args=() login_tools=()
  logo
  while true; do
    if ! selection=$(gum choose --header 'What would you like to do?' --cursor.foreground 81 \
      'Check readiness' 'Sign in to Azure' 'Select Azure targets' 'Select locations' 'Estimate monthly costs' 'Verify source refs' 'Show help' 'Exit'); then exit 130; fi
    args=()
    case "$selection" in
      'Check readiness') args=(diagnose) ;;
      'Estimate monthly costs')
        if ! location=$(gum input --header 'Application region (blank uses saved/default region)' --placeholder 'Use saved/default region'); then exit 130; fi
        args=(estimate)
        [[ -z "$location" ]] || args+=(--location "$location")
        ;;
      'Verify source refs') args=(refs) ;;
      'Sign in to Azure')
        if ! selection=$(gum choose --header 'Which tool would you like to sign in to?' \
          'Both tools (recommended)' 'Azure CLI (az)' 'Azure Developer CLI (azd)' 'Back'); then exit 130; fi
        case "$selection" in
          'Both tools (recommended)') login_tools=(az azd) ;;
          'Azure CLI (az)') login_tools=(az) ;;
          'Azure Developer CLI (azd)') login_tools=(azd) ;;
          Back) continue ;;
          *) die 1 "Gum returned an unexpected sign-in selection." ;;
        esac
        if ! method=$(gum choose --header 'Choose an organization-approved sign-in method' \
          'Device code' 'Browser' 'Back'); then exit 130; fi
        case "$method" in
          'Device code'|Browser) ;;
          Back) continue ;;
          *) die 1 "Gum returned an unexpected sign-in method." ;;
        esac
        if ! tenant=$(gum input --header 'Tenant ID or domain (optional; blank uses the native default)'); then exit 130; fi
        if [[ -n "$tenant" ]]; then
          if [[ ! "$tenant" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]]; then
            printf 'Error: enter a tenant ID or domain, not a URL or command.\n' >&2
            continue
          fi
        fi
        status=0
        for tool in "${login_tools[@]}"; do
          if ui_azure_login "$tool" "$method" "$tenant"; then :; else status=$?; break; fi
        done
        if [[ "$status" == 0 ]]; then
          if gum confirm 'Select a subscription and save azd deployment targets now?'; then
            ui_azure_targets || printf 'Azure target setup did not complete; review the error and retry.\n' >&2
          fi
        fi
        continue
        ;;
      'Select Azure targets')
        ui_azure_targets || printf 'Azure target setup did not complete; review the error and retry.\n' >&2
        continue
        ;;
      'Select locations')
        ui_azure_locations || printf 'Location selection did not complete; review the error and retry.\n' >&2
        continue
        ;;
      'Show help') usage | markdown; continue ;;
      Exit) exit 0 ;;
      *) die 1 "Gum returned an unexpected menu selection." ;;
    esac
    [[ "$no_progress" != true ]] || args+=(--no-progress)
    [[ -z "${NO_COLOR:-}" ]] || args+=(--no-color)
    if AZETHEL_MENU_CHILD=true "$root/azethel" "${args[@]}"; then
      :
    else
      status=$?
      printf 'The selected command exited with code %s.\n' "$status" >&2
    fi
  done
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
    elif [[ "$section" == steps && "$command_name" == diagnose && "$rich" == true ]]; then
      printf '## Next steps\n' | markdown
      printf '%s\n' "$content" | step_colors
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
