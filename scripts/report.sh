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
  jq -n -L "$root/scripts/filters" --arg command "$command_name" --slurpfile settings "$work/settings.json" \
    --rawfile checks "$work/checks.records" --rawfile steps "$work/steps.records" \
    --slurpfile cost "${COST_FILE:-$work/no-cost.json}" '
    include "remediation";
    ($checks | split("\u0000")[:-1] | . as $v |
      [range(0; length; 3) | {name:$v[.], status:$v[.+1], detail:$v[.+2]} |
        if $command == "diagnose" and .status != "PASS" then . + {remediation:remediation} else . end]) as $results |
    {command:$command, ready:(($command == "diagnose" or $command == "refs") and
      ($results | length > 0) and all($results[]; .status == "PASS")),
     settings:$settings[0], checks:$results,
     next_steps:(if $command == "diagnose" then
       [$results[] | select(.remediation != null) |
         "\(.remediation.owner) - \(.name): \(.remediation.action)"]
       else ($steps | split("\u0000")[:-1]) end)}
    + (if $cost[0] == null then {} else {cost:$cost[0]} end)' >"$work/report.json"
}
