def clean:
  gsub("\u001b\\[[0-?]*[ -/]*[@-~]"; "")
  | gsub("\u001b\\][^\u0007\u001b]*(\u0007|\u001b\\\\)"; "")
  | gsub("[\u0000-\u0008\u000b-\u001f\u007f-\u009f]"; "");
def literal:
  clean | if $rich then gsub("(?<c>[\\\\`*_\\[\\]<>|])"; "\\\(.c)") else . end;
def heading: if $rich then "## " + . else . end;
def wrap($width):
  ([$width, 1] | max) as $width |
  if length <= $width then .
  else
    .[0:$width] as $prefix
    | ($prefix | rindex(" ")) as $boundary
    | if $boundary != null and $boundary > 0 then
        .[0:$boundary] + "\n" + (.[($boundary + 1):] | wrap($width))
      else .[0:$width] + "\n" + (.[$width:] | wrap($width)) end
  end;
def diagnosis_row($width): [.status, (.name | wrap(24)), (.detail | wrap($width))];
def pad($width): . + (" " * ($width - length));
def plain_row:
  map(split("\n")) as $cells
  | range(0; ($cells | map(length) | max)) as $line
  | "\(($cells[0][$line] // "") | pad(7))  \(($cells[1][$line] // "") | pad(24))  \($cells[2][$line] // "")";
walk(if type == "string" then clean else . end)
| if $section == "diagnose-table" then
    ["Status", "Check", "Detail"],
    (.checks[] | select(.status != "PASS") | diagnosis_row($columns - 41))
    | @csv
  elif $section == "settings" then
    if (.settings | length) > 0 then
      ("Effective settings (read-only; not saved to azd)" | heading),
      (.settings[] | if $rich then
        "- **\(.name):** \(.value | literal) *(\(.source))*"
      else "  \(.name)=\(.value) (\(.source))" end), ""
    else empty end
  elif $section == "checks" then
    if (.checks | length) > 0 then
      (if .command == "refs" then "Source verification" else "Readiness checks" end | heading),
      (if .command == "diagnose" then
        "PASS: \([.checks[] | select(.status == "PASS")] | length) checks passed.",
        (if all(.checks[]; .status == "PASS") or ($rich and $columns >= 65) then empty
        elif $columns >= 65 then
          (["STATUS", "CHECK", "DETAIL"] | plain_row),
          (.checks[] | select(.status != "PASS") | diagnosis_row($columns - 41) | plain_row)
        else
          "STATUS   CHECK - DETAIL",
          (.checks[] | select(.status != "PASS") |
            "\(.status + "        " | .[0:8]) \(.name): \(.detail)") end)
      else
        (.checks[] | if .status == "PASS" and ($verbose | not) then
          "PASS    \(.name | literal)"
        elif $rich then
          "### \(.status)  \(.name | literal)\n\n\(.detail | literal)\n"
        else "\(.status + "       " | .[0:7]) \(.name): \(.detail)" end)
      end),
      (if .command == "diagnose" or .command == "refs" then
        if .ready then
          if .command == "diagnose" then "\nPreflight passed; deployment and live capacity are not guaranteed."
          else "\nAll requested checks passed." end
        elif $verbose then "\nChecks failed or could not be verified."
        elif .command == "diagnose" then "\nPreflight blocked. Use --verbose for remediation steps."
        else "\nSource verification blocked. Use --verbose for next steps." end
      else empty end), ""
    else empty end
  elif $section == "cost" then
    if .cost then
      ([.settings[] | select(.name == "AZURE_LOCATION") | .value][0] // "") as $region |
      .cost |
      ((if $verbose then "Monthly Azure retail estimate (approximate USD, pay-as-you-go; excludes taxes and discounts)"
        else "Monthly Azure retail estimate (approx. USD" +
          (if $region == "" then "" else ", \($region | literal)" end) + ")"
        end) | heading),
      (if $verbose then "Price lookup time: \(.retrieved_at)", "",
        (.assumptions[] | "- " + literal), "" else empty end),
      (.items[] | if .status == "PASS" then
        "\(.name | literal): $\(.monthly_usd)/month" + (if $verbose then " (\(.detail | literal))" else "" end)
      else "UNKNOWN \(.name | literal): \(.detail | literal)" end), "",
      (if .partial_subtotal_usd then
        "PARTIAL SUBTOTAL of priced items: $\(.partial_subtotal_usd)/month.\n"
      else empty end),
      (if $verbose then (.exclusions[] | "- UNKNOWN " + literal), "" else empty end),
      "TOTAL UNKNOWN: estimate excludes some deployment costs.", ""
    elif .command == "diagnose" and $verbose then
      "Pricing is separate: run ./azethel estimate for an approximate partial estimate.", ""
    else empty end
  elif $section == "steps" then
    if (.next_steps | length) > 0 then
      (if $rich and .command == "diagnose" then empty else "Next steps" | heading end),
      (if .command == "diagnose" then
        [.checks[] | select(.remediation != null)] | to_entries[] |
        ((.key + 1 | tostring) + ". ") as $prefix |
        "\($prefix)\(.value.remediation.action | clean | wrap($columns - ($prefix | length)) | gsub("\n"; "\n" + (" " * ($prefix | length))))",
        (.value.remediation.commands[]? | "   $ " + (clean | wrap($columns - 5) | gsub("\n"; "\n     ")))
      else
        .next_steps | to_entries[] | "\(.key + 1). \(.value | literal | wrap($columns - 4))"
      end), ""
    else empty end
  elif $section == "links" then
    if .command == "diagnose" then
      [.checks[] | select(.remediation != null) | {name, url:.remediation.url}]
      | unique_by(.url)
      | if length == 0 then empty
        elif $rich then .[] | [(.name | .[0:($columns - 2)]), .url] | @tsv
        else ("Help links" | heading), (.[] | "\(.name):\n  \(.url)") end
    else empty end
  else error("unknown report section") end
