def clean:
  gsub("\u001b\\[[0-?]*[ -/]*[@-~]"; "")
  | gsub("\u001b\\][^\u0007\u001b]*(\u0007|\u001b\\\\)"; "")
  | gsub("[\u0000-\u0008\u000b-\u001f\u007f-\u009f]"; "");
def literal:
  clean | if $rich then gsub("(?<c>[\\\\`*_\\[\\]<>|])"; "\\\(.c)") else . end;
def heading: if $rich then "## " + . else . end;
walk(if type == "string" then clean else . end)
| if $section == "settings" then
    if (.settings | length) > 0 then
      ("Effective settings (read-only; not saved to azd)" | heading),
      (.settings[] | if $rich then
        "- **\(.name):** \(.value | literal) *(\(.source))*"
      else "  \(.name)=\(.value) (\(.source))" end), ""
    else empty end
  elif $section == "checks" then
    if (.checks | length) > 0 then
      (if .command == "refs" then "Source verification" else "Readiness checks" end | heading),
      (.checks[] | if $rich then
        "### \(.status)  \(.name | literal)\n\n\(.detail | literal)\n"
      else "\(.status + "       " | .[0:7]) \(.name): \(.detail)" end),
      (if .command == "diagnose" or .command == "refs" then
        if .ready then "\nAll requested checks passed."
        else "\nNot ready to deploy. FAIL and UNKNOWN checks need attention." end
      else empty end), ""
    else empty end
  elif $section == "cost" then
    if .cost then
      .cost |
      ("Monthly Azure retail estimate (approximate USD, pay-as-you-go; excludes taxes and discounts)" | heading),
      "Price lookup time: \(.retrieved_at)", "",
      (.assumptions[] | "- " + literal), "",
      (.items[] | if .status == "PASS" then
        "\(.name | literal): $\(.monthly_usd)/month (\(.detail | literal))"
      else "UNKNOWN \(.name | literal): \(.detail | literal)" end), "",
      (if .partial_subtotal_usd then
        "PARTIAL SUBTOTAL of priced items: $\(.partial_subtotal_usd)/month.\n"
      else empty end),
      (.exclusions[] | "- UNKNOWN " + literal), "",
      "TOTAL UNKNOWN: this is a partial baseline, not a total for the final deployed footprint.", ""
    elif .command == "diagnose" then
      "Pricing is separate: run ./azethel estimate for an approximate partial estimate.", ""
    else empty end
  elif $section == "steps" then
    if (.next_steps | length) > 0 then
      ("Next steps" | heading),
      (.next_steps | to_entries[] | "\(.key + 1). \(.value | literal)"), ""
    else empty end
  else error("unknown report section") end
