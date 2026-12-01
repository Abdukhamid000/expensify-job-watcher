# Reads one Expensify/App issue (gh issue view --json number,title,url,body,labels,state,assignees,comments)
# and prints one tab-separated line describing how open the job is to contributors:
#   title, url, platforms, web, state, helpWanted, melvin, deadReason, proposals, cPlus, warnings, comments, engagement
#
# "dead" only counts what the assigned team says (the C+ and engineers are the assignees), because
# contributors often write "backend" or "couldn't reproduce" without it being the reviewers' call.
# Those contributor remarks become warnings instead.

def isBot: test("\\[bot\\]$|^MelvinBot$|-bot$");
def oneLine: gsub("[\\t\\r\\n]+"; " ");

([.assignees[].login]) as $team
| ([.labels[].name]) as $labels
| ([.comments[] | select(.author.login == "MelvinBot")]) as $melvinComments
| ([.comments[] | select(.author.login as $author | $team | index($author))]) as $teamComments
| ([.comments[] | select((.author.login | isBot | not) and (.author.login as $author | $team | index($author) | not))]) as $otherComments
| ([.body | split("\n")[] | select(test("^\\s*- \\[[xX]\\]")) | sub("^\\s*- \\[[xX]\\]\\s*"; "")]) as $platforms
# MelvinBot writes either "Confidence: High" or "**Medium confidence:**". Both are collected: capture() yields
# nothing on a miss instead of failing, so a try/catch fallback never runs.
| ([$melvinComments[].body
    | ([capture("Confidence:\\W*(?<c>low|medium|high)"; "gi"), capture("(?<c>low|medium|high) confidence"; "gi")] | map(.c) | last // empty)
    | ascii_downcase] | last // "unknown") as $confidence
| (if ([$melvinComments[] | select(.body | test("Implemented in \\[?draft PR|opened \\[?draft PR|Implemented and opened|Created \\[?draft"; "i"))] | length) > 0 then "implementing"
   elif ([$melvinComments[] | select(.body | test("## Proposal"))] | length) > 0 then "prop-\($confidence)"
   elif ([$melvinComments[] | select(.body | test("Ran out of time"))] | length) > 0 then "timeout"
   elif ($melvinComments | length) > 0 then "analysis"
   else "none" end) as $melvin
| (def teamSays(re): ([$teamComments[] | select(.body | test(re; "i"))] | length) > 0;
   if .state != "OPEN" then "the issue is closed"
   elif (.title | test("\\[(Due for payment|HOLD|Awaiting|Payment)"; "i")) then "on hold or being paid"
   elif ($labels | index("Awaiting Payment")) then "being paid"
   elif $melvin == "implementing" then "MelvinBot is implementing it"
   # Checked before acceptance, because a C+ often pairs "this is a BE issue" with the 🎀👀🎀 sign-off.
   elif teamSays("BE issue|backend issue|is a backend|backend bug|needs? a backend|Auth PR|PHP side|handled internally|internal fix") then "the team says it's backend"
   elif teamSays("not a bug|not a real issue|working as expected|as designed|by design|intended behavio|this is expected") then "the team says it's expected behavior"
   elif teamSays("Reviewing (the )?PR|Contributor\\+ Checklist|Reviewer Checklist") then "a PR is already in review"
   elif teamSays("PR (is )?(in review|up|ready)|working on (this|it)|will (take|work on|handle) this|already (been )?fixed") then "someone is already fixing it"
   elif teamSays("🎀|move forward with|LGTM|@MelvinBot,? (please )?implement|implement (this|your|the)") then "a proposal was accepted"
   else "-" end) as $dead
| ([$otherComments[] | select(.body | test("backend|back-end|server-side|server side"; "i"))] | length) as $backendMentions
| ([$otherComments[] | select(.body | test("not a bug|working as expected|as designed|by design|intended behavio"; "i"))] | length) as $notBugMentions
| ([$otherComments[] | select(.body | test("can'?t reproduce|cannot reproduce|couldn'?t reproduce|unable to reproduce|not reproducible|no longer reproducible"; "i"))] | length) as $noReproMentions
| ([
    (if $backendMentions > 0 then "backend mentioned \($backendMentions)x" else empty end),
    (if $notBugMentions > 0 then "\"not a bug\" mentioned \($notBugMentions)x" else empty end),
    (if $noReproMentions > 0 then "\"can't reproduce\" mentioned \($noReproMentions)x" else empty end),
    (if ($labels | index("Needs Reproduction")) then "labeled Needs Reproduction"
     elif (.body | test("Needs Reproduction|Unable to reproduce"; "i")) then "report says it needs reproduction"
     else empty end),
    (if ([$melvinComments[] | select(.body | test("Classification\\*\\*: [^\\n]*Backend|points toward the server|server-generated|backend change"; "i"))] | length) > 0
     then "MelvinBot points at the server" else empty end)
  ] | if length == 0 then "-" else join(", ") end) as $warnings
| ([.comments[].body | (try (capture("Contributor-plus team member for initial proposal review - @(?<u>[A-Za-z0-9-]+)") | .u) catch empty)] | last // "-") as $cPlus
# What the C+ is doing that has historically come before Help Wanted (2026-11 study: "can't reproduce" 31%,
# reviewing soon 10%, asking MelvinBot anything but "implement" 8.5%, against 3% for External issues overall).
| ([.comments[] | select(.author.login == $cPlus)]) as $cPlusComments
| ([
    (if ([$cPlusComments[] | select(.body | test("can'?t repro|cannot repro|not able to repro|couldn'?t repro|unable to repro|wasn'?t able to repro"; "i"))] | length) > 0
     then "C+ can't reproduce it" else empty end),
    (if ([$cPlusComments[] | select(.body | test("@MelvinBot") and (test("implement"; "i") | not))] | length) > 0
     then "C+ asked MelvinBot something" else empty end),
    (if ([$cPlusComments[] | select(.body | test("\\breviewing\\b|\\bEOD\\b|review (it )?(today|tomorrow)|will review"; "i"))] | length) > 0
     then "C+ is about to review" else empty end)
  ] | if length == 0 then "-" else join(", ") end) as $engagement
| [
    (.title | oneLine),
    .url,
    (if ($platforms | length) == 0 then "not listed" else ($platforms | join(", ")) end),
    (if ($platforms | length) == 0 then "unknown"
     elif ($platforms | map(select(test("^(Windows|MacOS):"))) | length) > 0 then "web"
     else "no-web" end),
    .state,
    (if ($labels | index("Help Wanted")) then "yes" else "no" end),
    $melvin,
    $dead,
    ([.comments[] | select((.author.login != "MelvinBot") and (.body | test("What is the root cause"; "i")))] | length),
    $cPlus,
    $warnings,
    (.comments | length),
    $engagement
  ]
| map(tostring)
| @tsv
