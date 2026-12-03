#!/usr/bin/env bash

report_init() {
  : >"$work/checks.records"
  : >"$work/steps.records"
  printf 'null\n' >"$work/no-cost.json"
  COST_FILE=''
}

report_add() {
  # NUL-delimited fields preserve multiline details without spawning jq per check.
  printf '%s\0%s\0%s\0' "$1" "$2" "$3" >>"$work/checks.records"
}

report_step() {
  printf '%s\0' "$1" >>"$work/steps.records"
}

report_write() {
  jq -n --arg command "$command_name" --slurpfile settings "$work/settings.json" \
    --rawfile checks "$work/checks.records" --rawfile steps "$work/steps.records" \
    --slurpfile cost "${COST_FILE:-$work/no-cost.json}" '
    ($checks | split("\u0000")[:-1] | . as $v |
      [range(0; length; 3) | {name:$v[.], status:$v[.+1], detail:$v[.+2]}]) as $results |
    {command:$command, ready:(($command == "diagnose" or $command == "refs") and
      ($results | length > 0) and all($results[]; .status == "PASS")),
     settings:$settings[0], checks:$results, next_steps:($steps | split("\u0000")[:-1])}
    + (if $cost[0] == null then {} else {cost:$cost[0]} end)' >"$work/report.json"
}
