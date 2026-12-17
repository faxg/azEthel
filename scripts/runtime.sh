#!/usr/bin/env bash

# shellcheck source=scripts/changes.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/changes.sh"

die() {
  local code=$1
  shift
  printf 'Error: %s\n' "$*" >&2
  exit "$code"
}

require() {
  command -v "$1" >/dev/null 2>&1 || die 127 "Install $1 and ensure it is on PATH."
}

runtime_init() {
  runtime_started_at=$SECONDS
  umask 077
  work=$(mktemp -d "${TMPDIR:-/tmp}/azethel.XXXXXXXX") || die 1 "Could not create a private temporary directory."
  trap runtime_cleanup EXIT
  trap 'printf "Interrupted.\n" >&2; exit 130' INT
  trap 'exit 129' HUP
  trap 'exit 143' TERM
}

runtime_cleanup() {
  local status=$? pid=${ACTIVE_PID:-}
  trap - EXIT
  if declare -F provision_timeline_exit >/dev/null; then
    provision_timeline_exit "$status"
  fi
  if [[ -n "${work:-}" && "$work" == "${TMPDIR:-/tmp}"/azethel.* && -d "$work" && ! -L "$work" ]]; then
    [[ ! -s "$work/command.pid" ]] || read -r pid <"$work/command.pid"
    if [[ "$pid" =~ ^[0-9]+$ && "$pid" -gt 1 && "$pid" != "$$" ]] && kill -0 "$pid" 2>/dev/null; then
      # Gum interrupts its immediate child; terminate our timeout group as well.
      if ! kill -TERM -- "-$pid" 2>/dev/null; then kill -TERM "$pid" 2>/dev/null || true; fi
      if [[ "$pid" == "${ACTIVE_PID:-}" ]]; then
        wait "$pid" 2>/dev/null || true
      elif ! timeout 1 tail --pid="$pid" --sleep-interval=0.01 -f /dev/null 2>/dev/null; then
        kill -KILL -- "-$pid" 2>/dev/null || true
      fi
    fi
    if [[ -n "${SPINNER_PID:-}" ]] && kill -0 "$SPINNER_PID" 2>/dev/null; then
      kill -TERM "$SPINNER_PID" 2>/dev/null || true
      wait "$SPINNER_PID" 2>/dev/null || true
    fi
    changes_finish "$status"
    if ! find "$work" -depth -delete; then
      printf 'Error: could not clean temporary files.\n' >&2
      (( status != 0 )) || status=1
    fi
  fi
  if [[ "${output:-text}" != json ]]; then
    local elapsed=$((SECONDS - runtime_started_at))
    printf 'Total time: %d:%02d\n' "$((elapsed / 60))" "$((elapsed % 60))" >&2
  fi
  exit "$status"
}

run_capture() {
  local destination=$1 seconds=$2 status tool
  shift 2
  tool=${1##*/}
  if [[ -n "${AZETHEL_TUI_SOCKET:-}" && "${command_name:-}" != provision ]]; then
    printf 'AZETHEL_PROGRESS\t%s\n' "${RUN_TITLE:-Checking $tool}" >&2
  fi
  local -a bounded=(timeout --signal=TERM --kill-after=1 "$seconds" env GIT_TERMINAL_PROMPT=0 AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no "$@")
  changes_begin "$@"
  : >"$work/command.pid"
  if [[ "${rich:-false}" == true && "${no_progress:-false}" == false && -t 2 ]]; then
    # shellcheck disable=SC2016
    gum spin --spinner dot --title "${RUN_TITLE:-Checking tools and prerequisites}" --show-stdout -- \
      bash -c 'pid_file=$1; error_file=$2; shift 2; printf "%s\n" "$$" >"$pid_file"; exec "$@" 2>"$error_file"' \
      bash "$work/command.pid" "$work/command.err" "${bounded[@]}" <&0 >"$destination" &
    SPINNER_PID=$!
    if wait "$SPINNER_PID"; then status=0; else status=$?; fi
    SPINNER_PID=''
  else
    "${bounded[@]}" >"$destination" 2>"$work/command.err" &
    ACTIVE_PID=$!
    if wait "$ACTIVE_PID"; then status=0; else status=$?; fi
    ACTIVE_PID=''
  fi
  changes_end "$status"
  if [[ "$status" == 0 ]]; then changes_predictions "$destination" "$@"; fi
  case "$status" in 130|143) exit "$status" ;; esac
  : >"$work/command.pid"
  case "$status" in
    0) RUN_ERROR=''; return 0 ;;
    124|137) RUN_ERROR="$tool exceeded its ${seconds}s time limit." ;;
    126|127) RUN_ERROR="Could not start $tool; check its installation and permissions." ;;
    *) RUN_ERROR="$tool exited with code $status; run it directly for details." ;;
  esac
  return "$status"
}
