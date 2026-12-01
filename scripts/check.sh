#!/usr/bin/env bash
# Alerts the repo owner about Expensify/App jobs worth their time by opening issues in this repo. Alerts are
# assigned to the owner, so the GitHub mobile app sends a push notification.
#
# How jobs reach contributors: MelvinBot posts the first proposal. If the C+ accepts it, Melvin implements it
# and there is no job. Help Wanted is only added when the C+ turns Melvin's proposal down, and prepared
# proposals from other contributors land within the same minute. So this watcher looks for the moment a job
# becomes worth preparing (Melvin is unsure), and closes those alerts again when the job goes nowhere.
#
#   "Candidate #N": an External issue where MelvinBot has no proposal, ran out of time, or has low confidence,
#                   the team hasn't closed it off, it can reproduce on desktop web, and it has few proposals.
#   "POST NOW #N":  the job just got Help Wanted.
#
# State files, committed by the bot:
#   seen.txt         Help Wanted jobs already alerted on, one number per line.
#   candidates.tsv   "<job> <alert issue or -> <state> <first seen>" per line, tab separated. States:
#                    tracking (re-checked, no alert), alerted (alert open, re-checked), dead, done (got
#                    Help Wanted), expired (tracked too long), baseline (already open when v3 started).
#   last-recheck.txt Unix time of the last hourly re-check of older candidates.
set -euo pipefail

UPSTREAM="Expensify/App"
OWNER="${GITHUB_REPOSITORY_OWNER:?}"
REPO="${GITHUB_REPOSITORY:?}"
SEEN="seen.txt"
CANDIDATES="candidates.tsv"
LEGACY_CANDIDATES="candidates.txt"
LAST_RECHECK="last-recheck.txt"
CLASSIFIER="$(dirname "$0")/classify.jq"

# New External issues are discovered within this many days of being filed.
DISCOVERY_DAYS=3
# Candidates are re-checked for this long. Jobs that sit longer have usually gone internal or been decided.
TRACK_DAYS=10
# Candidates younger than this are re-checked on every run, since Melvin usually posts within the first hours.
YOUNG_SECONDS=$((6 * 3600))
# Older candidates are re-checked about once an hour, to stay well under the API rate limit.
RECHECK_SECONDS=3300
# A job with more proposals than this is already crowded.
MAX_PROPOSALS=2

NOW="$(date -u +%s)"
labelsEnsured=false
# Jobs already evaluated in this run, so a new candidate isn't read twice.
evaluatedThisRun=" "

# Retries a command up to 3 times, because a single dropped connection to the API shouldn't fail the run.
retry() {
    local attempt
    for attempt in 1 2 3; do
        "$@" && return 0
        sleep 5
    done
    return 1
}

daysAgo() {
    date -u -d "$1 days ago" +%F 2>/dev/null || date -u -v-"$1"d +%F
}

# Converts an ISO timestamp to Unix time, with GNU date on the runner and BSD date on macOS.
epochOf() {
    date -u -d "$1" +%s 2>/dev/null || date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s
}

ensureLabels() {
    if [[ "$labelsEnsured" == true ]]; then
        return
    fi
    gh label create "candidate" --repo "$REPO" --color "FBCA04" --description "MelvinBot is unsure: prepare a proposal" --force >/dev/null
    gh label create "post-now" --repo "$REPO" --color "D73A4A" --description "Help Wanted was just added" --force >/dev/null
    gh label create "web" --repo "$REPO" --color "0E8A16" --description "Reproduces on desktop web" --force >/dev/null
    gh label create "no-web" --repo "$REPO" --color "BFBFBF" --description "Not reported on desktop web" --force >/dev/null
    gh label create "unknown" --repo "$REPO" --color "C5DEF5" --description "Issue doesn't list its platforms" --force >/dev/null
    gh label create "hw-soon" --repo "$REPO" --color "FF7B00" --description "Help Wanted is likely soon: finish and approve your proposal" --force >/dev/null
    labelsEnsured=true
}

# Prints the classifier's tab-separated line for a job:
# title, url, platforms, web, state, helpWanted, melvin, deadReason, proposals, cPlus, warnings, comments
describeJob() {
    local json
    json="$(retry gh issue view "$1" --repo "$UPSTREAM" --json number,title,url,body,labels,state,assignees,comments)" || return 1
    jq -r -f "$CLASSIFIER" <<<"$json"
}

# Links through redirect.github.com, which GitHub doesn't treat as a reference. A plain github.com link would
# put a public "mentioned this issue" backlink on the Expensify issue, showing everyone which jobs you track.
toRedirectURL() {
    echo "${1/#https:\/\/github.com\//https://redirect.github.com/}"
}

describeMelvin() {
    case "$1" in
        none) echo "hasn't posted yet" ;;
        analysis) echo "posted an analysis but no proposal" ;;
        timeout) echo "ran out of time" ;;
        implementing) echo "is implementing its proposal" ;;
        prop-*) echo "proposed with ${1#prop-} confidence" ;;
        *) echo "$1" ;;
    esac
}

# Melvin's proposal is likely to be turned down, which is when the C+ opens the job to contributors.
isMelvinUnsure() {
    [[ "$1" == "analysis" || "$1" == "timeout" || "$1" == "prop-low" ]]
}

# Whether Help Wanted can still follow. In the 2026-11 study, no issue where Melvin proposed with Medium or
# High confidence got Help Wanted (0 of 79), while unstated confidence occasionally did.
isMelvinBeatable() {
    isMelvinUnsure "$1" || [[ "$1" == "prop-unknown" || "$1" == "none" ]]
}

# Sends a short copy of an alert to Telegram when TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID are set. It writes
# only to stderr, because callers capture openAlert's stdout as the alert number, and a failed send never
# stops the watcher.
notifyTelegram() {
    [[ -n "${TELEGRAM_BOT_TOKEN:-}" && -n "${TELEGRAM_CHAT_ID:-}" ]] || return 0
    local status
    status="$(curl -s --max-time 15 -o /dev/null -w '%{http_code}' "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
        --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" --data-urlencode "text=$1" \
        --data-urlencode 'link_preview_options={"is_disabled":true}')" || true
    if [[ "$status" != "200" ]]; then
        echo "Telegram message failed (HTTP ${status:-none})" >&2
    fi
}

# Opens an alert issue, sends a short copy to Telegram and prints the issue's number. It fails when the issue
# can't be created, so the run stops before recording an alert that doesn't exist.
openAlert() {
    local number icon
    ensureLabels
    number="$(gh issue create --repo "$REPO" --title "$1" --assignee "$OWNER" --label "$3" --body "$2" | grep -oE '[0-9]+$')" || return 1
    case "$1" in
        POST\ NOW*) icon="🔴" ;;
        Likely*) icon="🟠" ;;
        *) icon="🟡" ;;
    esac
    # Telegram gets direct links, which open in the GitHub app. Redirect links only matter in this public repo,
    # where they keep alerts from leaving backlinks on Expensify issues.
    notifyTelegram "$(printf '%s %s\n%s\n%s\nAlert: https://github.com/%s/issues/%s' "$icon" "$1" \
        "$(head -n 1 <<<"$2" | sed 's#^https://redirect\.github\.com/#https://github.com/#')" \
        "$(grep -E '^- ' <<<"$2" | sed 's/\*\*//g')" "$REPO" "$number")"
    echo "$number"
}

closeAlert() {
    gh issue comment "$1" --repo "$REPO" --body "No longer worth preparing: $2." >/dev/null
    gh issue close "$1" --repo "$REPO" --reason "not planned" >/dev/null
}

candidateRow() {
    awk -F'\t' -v job="$1" '$1 == job' "$CANDIDATES" 2>/dev/null | head -n 1
}

# Replaces the job's row in candidates.tsv: job, alert, state, first seen, "likely soon" alert.
setCandidate() {
    { awk -F'\t' -v job="$1" '$1 != job' "$CANDIDATES" 2>/dev/null || true; printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "${5:--}"; } >"${CANDIDATES}.tmp"
    mv "${CANDIDATES}.tmp" "$CANDIDATES"
}

# Prints "<number> <createdAt>" for open External issues without Help Wanted filed since the given date.
# Tasks (payments, product decisions) and paused or paid jobs aren't proposal work.
listCandidates() {
    retry gh issue list --repo "$UPSTREAM" --label External --state open --search "-label:\"Help Wanted\" -label:Task created:>=$1" --limit 300 \
        --json number,title,createdAt \
        --jq '.[] | select(.title | test("\\[(Due for payment|HOLD|Awaiting|Payment)"; "i") | not) | "\(.number) \(.createdAt)"'
}

alertOnHelpWanted() {
    local current new number details title url platforms web issueState helpWanted melvin dead proposals cPlus warnings comments engagement row candidateAlert soonAlert body alerted=""
    current="$(retry gh issue list --repo "$UPSTREAM" --label "Help Wanted" --state open --limit 300 --json number --jq '.[].number' | sort)"

    if [[ ! -f "$SEEN" ]]; then
        printf '%s\n' "$current" >"$SEEN"
        echo "First run: recorded $(wc -l <"$SEEN" | tr -d ' ') Help Wanted jobs without alerting."
        return
    fi

    new="$(comm -13 <(sort "$SEEN") <(printf '%s\n' "$current"))"
    for number in $new; do
        details="$(describeJob "$number")" || { echo "Couldn't read #${number}, retrying next run"; continue; }
        IFS=$'\t' read -r title url platforms web issueState helpWanted melvin dead proposals cPlus warnings comments engagement <<<"$details"
        url="$(toRedirectURL "$url")"
        row="$(candidateRow "$number")"
        candidateAlert="$(cut -f2 <<<"$row")"
        soonAlert="$(cut -f5 <<<"$row")"

        body="$(printf '%s\n\n- Proposals so far: **%s**\n- MelvinBot: %s\n- C+: %s\n- Platforms: %s\n- Warnings: %s\n' \
            "$url" "$proposals" "$(describeMelvin "$melvin")" "${cPlus/#-/unknown}" "$platforms" "$warnings")"
        if [[ -n "$candidateAlert" && "$candidateAlert" != "-" ]]; then
            body+="$(printf '\nYou were alerted about this as a candidate in #%s.\n' "$candidateAlert")"
        fi
        if [[ -n "$soonAlert" && "$soonAlert" != "-" ]]; then
            body+="$(printf '\nIt was flagged as likely soon in #%s.\n' "$soonAlert")"
        fi

        openAlert "POST NOW #${number}: ${title}" "$body" "post-now,${web}" >/dev/null
        echo "Help Wanted alert for #${number} (${proposals} proposals, Melvin ${melvin})"
        alerted+="${number}"$'\n'
        if [[ -n "$row" ]]; then
            setCandidate "$number" "${candidateAlert:--}" done "$(cut -f4 <<<"$row")" "${soonAlert:--}"
        fi
    done

    # Record the jobs already known plus the ones alerted on now. A job that couldn't be read stays out, so the
    # next run alerts on it. Jobs whose label was removed stay in, so they don't alert twice.
    sort -u "$SEEN" <(printf '%s' "$alerted") | grep -v '^$' >"${SEEN}.tmp" || true
    mv "${SEEN}.tmp" "$SEEN"
}

# Re-reads a candidate and moves it to its next state, opening or closing its alert as needed.
evaluateCandidate() {
    local number="$1" firstSeen="$2" row alert state soonAlert details title url platforms web issueState helpWanted melvin dead proposals cPlus warnings comments engagement body
    row="$(candidateRow "$number")"
    alert="$(cut -f2 <<<"$row")"
    alert="${alert:--}"
    state="$(cut -f3 <<<"$row")"
    state="${state:-tracking}"
    soonAlert="$(cut -f5 <<<"$row")"
    soonAlert="${soonAlert:--}"
    evaluatedThisRun+="${number} "

    details="$(describeJob "$number")" || { echo "Couldn't read #${number}, retrying next run"; return 0; }
    IFS=$'\t' read -r title url platforms web issueState helpWanted melvin dead proposals cPlus warnings comments engagement <<<"$details"
    url="$(toRedirectURL "$url")"

    # Help Wanted jobs go through the POST NOW alert instead.
    if [[ "$helpWanted" == "yes" ]]; then
        return 0
    fi

    if [[ "$dead" != "-" ]]; then
        if [[ "$state" == "alerted" ]]; then
            closeAlert "$alert" "$dead"
            echo "Closed candidate alert #${alert} for #${number}: ${dead}"
        fi
        if [[ "$soonAlert" != "-" ]]; then
            closeAlert "$soonAlert" "$dead"
            echo "Closed likely-soon alert #${soonAlert} for #${number}: ${dead}"
        fi
        # One Telegram message per job, even when both of its alerts were open.
        if [[ "$state" == "alerted" || "$soonAlert" != "-" ]]; then
            notifyTelegram "$(printf '⚪ Stop preparing #%s: %s\nReason: %s\nhttps://github.com/%s/issues/%s' "$number" "$title" "$dead" "$UPSTREAM" "$number")"
        fi
        setCandidate "$number" "$alert" dead "$firstSeen" "$soonAlert"
        return 0
    fi

    # Stage 2: the C+ is engaging without accepting Melvin's proposal, which has come hours to days before
    # Help Wanted. This also runs for baseline issues, so jobs that were already open aren't missed.
    if [[ "$soonAlert" == "-" && "$engagement" != "-" && "$web" != "no-web" ]] && isMelvinBeatable "$melvin"; then
        body="$(printf '%s\n\n- Signals: **%s**\n- MelvinBot: %s\n- Proposals so far: **%s**\n- C+: %s\n- Platforms: %s\n- Warnings: %s\n\nThe C+ is engaging without accepting MelvinBot'"'"'s proposal. In the 2026-11 study this came before Help Wanted far more often than usual (a C+ who can'"'"'t reproduce it: 31%% of cases). Finish your proposal and approve it for the poster now.' \
            "$url" "$engagement" "$(describeMelvin "$melvin")" "$proposals" "${cPlus/#-/unknown}" "$platforms" "$warnings")"
        if [[ "$alert" != "-" ]]; then
            body+="$(printf '\n\nCandidate alert: #%s' "$alert")"
        fi
        soonAlert="$(openAlert "Likely Help Wanted soon #${number}: ${title}" "$body" "hw-soon,${web}")"
        echo "Likely-soon alert for #${number} (${engagement})"
    fi

    if [[ "$state" == "tracking" ]] && isMelvinUnsure "$melvin" && [[ "$web" != "no-web" && "$proposals" -le "$MAX_PROPOSALS" ]]; then
        body="$(printf '%s\n\n- MelvinBot: **%s**\n- Proposals so far: **%s**\n- C+: %s\n- Platforms: %s\n- Warnings: %s\n\nMelvinBot is unsure, so the C+ is likely to open this to contributors. Check the warnings, reproduce it and prepare the proposal now, then post it when the POST NOW alert arrives. Proposals posted before Help Wanted are hidden.\n\nThis alert closes itself if the job goes nowhere (a proposal is accepted, the team calls it backend, and so on).' \
            "$url" "$(describeMelvin "$melvin")" "$proposals" "${cPlus/#-/unknown}" "$platforms" "$warnings")"
        alert="$(openAlert "Candidate #${number}: ${title}" "$body" "candidate,${web}")"
        echo "Candidate alert for #${number} (Melvin ${melvin}, ${proposals} proposals)"
        state="alerted"
    fi
    setCandidate "$number" "$alert" "$state" "$firstSeen" "$soonAlert"
}

# When v3 first runs, issues that are already open are recorded as a baseline without alerts. They were
# reviewed by hand when this version was written, and alerting on all of them would bury the new ones.
recordBaseline() {
    local number createdAt
    touch "$CANDIDATES"
    if [[ -f "$LEGACY_CANDIDATES" ]]; then
        while read -r number _; do
            [[ -n "$number" ]] && setCandidate "$number" - baseline -
        done <"$LEGACY_CANDIDATES"
        git rm -q "$LEGACY_CANDIDATES"
    fi
    while read -r number createdAt; do
        [[ -n "$number" && -z "$(candidateRow "$number")" ]] && setCandidate "$number" - baseline "$createdAt"
    done < <(listCandidates "$(daysAgo "$TRACK_DAYS")")
    echo "First v3 run: recorded $(wc -l <"$CANDIDATES" | tr -d ' ') open issues as a baseline without alerting."
}

discoverCandidates() {
    local number createdAt
    while read -r number createdAt; do
        if [[ -n "$number" && -z "$(candidateRow "$number")" ]]; then
            setCandidate "$number" - tracking "$createdAt"
            evaluateCandidate "$number" "$createdAt"
        fi
    done < <(listCandidates "$(daysAgo "$DISCOVERY_DAYS")")
}

recheckCandidates() {
    local isHourlyDue=false lastRecheck number alert state firstSeen age
    lastRecheck="$(cat "$LAST_RECHECK" 2>/dev/null || echo 0)"
    if ((NOW - lastRecheck >= RECHECK_SECONDS)); then
        isHourlyDue=true
        echo "$NOW" >"$LAST_RECHECK"
    fi

    # Read the rows up front, because evaluateCandidate rewrites the file. Baseline issues are re-checked too,
    # but only stage 2 can alert on them (stage 1 only fires for "tracking").
    while IFS=$'\t' read -r number alert state firstSeen soonAlert; do
        [[ "$state" == "tracking" || "$state" == "alerted" || "$state" == "baseline" ]] || continue
        [[ "$firstSeen" == "-" || -z "$firstSeen" ]] && continue
        [[ "$evaluatedThisRun" == *" ${number} "* ]] && continue
        age=$((NOW - $(epochOf "$firstSeen")))
        if ((age > TRACK_DAYS * 86400)); then
            setCandidate "$number" "$alert" expired "$firstSeen" "${soonAlert:--}"
        elif ((age < YOUNG_SECONDS)) || [[ "$isHourlyDue" == true ]]; then
            evaluateCandidate "$number" "$firstSeen"
        fi
    done < <(cat "$CANDIDATES")
}

alertOnHelpWanted
if [[ ! -f "$CANDIDATES" ]]; then
    recordBaseline
else
    discoverCandidates
    recheckCandidates
fi

if [[ -n "$(git status --porcelain -- "$SEEN" "$CANDIDATES" "$LEGACY_CANDIDATES" "$LAST_RECHECK")" ]]; then
    git config user.name "github-actions[bot]"
    git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
    # Stage only files that exist: git add fails on a missing path, and last-recheck.txt isn't written on the
    # first run. The legacy file is staged separately so its deletion is committed.
    for stateFile in "$SEEN" "$CANDIDATES" "$LAST_RECHECK"; do
        if [[ -e "$stateFile" ]]; then
            git add -- "$stateFile"
        fi
    done
    git add -A -- "$LEGACY_CANDIDATES" 2>/dev/null || true
    git commit -q -m "Record seen jobs"
    # Another run can save state first (for example when a run is triggered by hand while the scheduled one
    # is going). Their state wins: this run's changes are recalculated on the next run, and failing here would
    # only send a failure email.
    if ! git pull -q --rebase; then
        git rebase --abort
        echo "Another run saved newer state first. Dropping this run's state changes."
        exit 0
    fi
    git push -q
fi
