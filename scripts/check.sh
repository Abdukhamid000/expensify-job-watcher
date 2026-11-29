#!/usr/bin/env bash
# Alerts the repo owner about Expensify/App jobs by opening issues in this repo (assigned to the owner, so
# the GitHub mobile app sends a push notification). There are two kinds of alert:
#   - "Candidate: prepare now": a new External bug that reproduces on desktop web but has no Help Wanted
#     label yet. Proposals can't be posted until Help Wanted is added, so this is the window to reproduce
#     the bug and write the proposal ahead of time.
#   - "POST NOW": a job that just got Help Wanted. If it was a candidate, the alert links back to that alert.
# State files record what has already been alerted, so each job alerts once per kind:
#   seen.txt        Help Wanted jobs already alerted on, one number per line.
#   candidates.txt  Candidates already seen, "<job number> <alert issue number or ->" per line.
set -euo pipefail

UPSTREAM="Expensify/App"
OWNER="${GITHUB_REPOSITORY_OWNER:?}"
REPO="${GITHUB_REPOSITORY:?}"
SEEN="seen.txt"
CANDIDATES="candidates.txt"
# Only recent candidates are checked each run. Older External issues are usually already being handled.
CANDIDATE_WINDOW_DAYS=3
BACKLOG_WINDOW_DAYS=14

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

ensureLabels() {
    gh label create "candidate" --repo "$REPO" --color "FBCA04" --description "External bug without Help Wanted yet" --force >/dev/null
    gh label create "post-now" --repo "$REPO" --color "D73A4A" --description "Help Wanted was just added" --force >/dev/null
    gh label create "web" --repo "$REPO" --color "0E8A16" --description "Reproduces on desktop web" --force >/dev/null
    gh label create "no-web" --repo "$REPO" --color "BFBFBF" --description "Not reported on desktop web" --force >/dev/null
    gh label create "unknown" --repo "$REPO" --color "C5DEF5" --description "Issue doesn't list its platforms" --force >/dev/null
}

# Prints one tab-separated line: title, url, checked platforms, web flag, comment count, proposal count,
# and whether MelvinBot has posted a proposal. A proposal is any comment with the template's root cause heading.
describeJob() {
    retry gh issue view "$1" --repo "$UPSTREAM" --json title,url,body,comments --jq '
        ([.body | split("\n")[] | select(test("^\\s*- \\[[xX]\\]")) | sub("^\\s*- \\[[xX]\\]\\s*"; "")]) as $platforms
        | ([.comments[] | select(.body | test("### What is the root cause"))]) as $proposals
        | [
            .title,
            .url,
            (if ($platforms | length) == 0 then "not listed" else ($platforms | join(", ")) end),
            (if ($platforms | length) == 0 then "unknown"
             elif ($platforms | map(select(test("^(Windows|MacOS):"))) | length) > 0 then "web"
             else "no-web" end),
            (.comments | length),
            ($proposals | length),
            (if ($proposals | map(select(.author.login == "MelvinBot")) | length) > 0 then "yes" else "no" end)
          ] | @tsv'
}

# Opens an alert issue and prints its number.
openAlert() {
    local title="$1" body="$2" labels="$3"
    gh issue create --repo "$REPO" --title "$title" --assignee "$OWNER" --label "$labels" --body "$body" | grep -oE '[0-9]+$'
}

# Records the current Help Wanted jobs without alerting when there is no state yet, so the first run
# doesn't open an alert for every open job.
alertOnHelpWanted() {
    local current new number details title url platforms web comments proposals melvin candidateAlert body
    current="$(retry gh issue list --repo "$UPSTREAM" --label "Help Wanted" --state open --limit 300 --json number --jq '.[].number' | sort)"

    if [[ ! -f "$SEEN" ]]; then
        printf '%s\n' "$current" >"$SEEN"
        echo "First run: recorded $(wc -l <"$SEEN" | tr -d ' ') Help Wanted jobs without alerting."
        return
    fi

    new="$(comm -13 <(sort "$SEEN") <(printf '%s\n' "$current"))"
    local alerted=""
    for number in $new; do
        details="$(describeJob "$number")" || { echo "Couldn't read #${number}, retrying next run"; continue; }
        IFS=$'\t' read -r title url platforms web comments proposals melvin <<<"$details"
        candidateAlert="$(awk -v n="$number" '$1 == n && $2 != "-" {print $2}' "$CANDIDATES" 2>/dev/null || true)"
        body="$(printf '%s\n\n- Proposals so far: **%s** (MelvinBot: %s)\n- Comments: %s\n- Platforms: %s\n' "$url" "$proposals" "$melvin" "$comments" "$platforms")"
        if [[ -n "$candidateAlert" ]]; then
            body+="$(printf '\nYou were alerted about this as a candidate in #%s.\n' "$candidateAlert")"
        fi
        body+="$(printf '\nRead the existing proposals before posting: ProposalPolice withdraws near-duplicates.')"
        openAlert "POST NOW #${number}: ${title}" "$body" "post-now,${web}" >/dev/null
        echo "Help Wanted alert for #${number} (${proposals} proposals, ${web})"
        alerted+="${number}"$'\n'
    done

    # Record the jobs already known plus the ones alerted on now. A job that couldn't be read stays out,
    # so the next run alerts on it. Jobs whose label was removed stay in, so they don't alert twice.
    sort -u "$SEEN" <(printf '%s' "$alerted") | grep -v '^$' >"${SEEN}.tmp" || true
    mv "${SEEN}.tmp" "$SEEN"
}

# Lists open External issues created since the given date that don't have Help Wanted.
listCandidates() {
    # Finished or paused jobs ("[Due for payment ...]", "[HOLD ...]", "[Awaiting ...]") aren't available.
    retry gh issue list --repo "$UPSTREAM" --label External --state open --search "-label:\"Help Wanted\" created:>=$1" --limit 300 \
        --json number,title,labels \
        --jq '.[] | select([.labels[].name] | index("Bug")) | select(.title | test("^\\[(Due for payment|HOLD|Awaiting)"; "i") | not) | .number' | sort
}

alertOnCandidates() {
    local number details title url platforms web comments proposals melvin alert body rows=""
    if [[ ! -f "$CANDIDATES" ]]; then
        # First run: one summary issue for the recent backlog instead of an alert per issue.
        for number in $(listCandidates "$(daysAgo "$BACKLOG_WINDOW_DAYS")"); do
            details="$(describeJob "$number")" || continue
            IFS=$'\t' read -r title url platforms web comments proposals melvin <<<"$details"
            echo "$number -" >>"$CANDIDATES"
            # Jobs with two or more proposals are already crowded, so they aren't worth listing.
            if [[ "$web" != "no-web" && "$proposals" -le 1 ]]; then
                rows+="$(printf '| #%s | %s | %s | %s | %s |' "$number" "${title//|/-}" "$web" "$proposals" "$melvin")"$'\n'
            fi
        done
        touch "$CANDIDATES"
        if [[ -n "$rows" ]]; then
            body="$(printf 'External bugs from the last %s days with no Help Wanted yet, at most one proposal, and desktop web listed (or no platforms listed). Pick one to prepare.\n\n| Job | Title | Platforms | Proposals | MelvinBot |\n|---|---|---|---|---|\n%s' "$BACKLOG_WINDOW_DAYS" "$rows")"
            openAlert "Candidate backlog: $(grep -c '' <<<"$rows") web bugs to prepare" "$body" "candidate,web" >/dev/null
        fi
        echo "First run: recorded $(wc -l <"$CANDIDATES" | tr -d ' ') candidates and opened a backlog summary."
        return
    fi

    for number in $(comm -13 <(awk '{print $1}' "$CANDIDATES" | sort) <(listCandidates "$(daysAgo "$CANDIDATE_WINDOW_DAYS")")); do
        details="$(describeJob "$number")" || { echo "Couldn't read #${number}, retrying next run"; continue; }
        IFS=$'\t' read -r title url platforms web comments proposals melvin <<<"$details"
        alert="-"
        # Only bugs that can reproduce on desktop web are worth preparing in this setup. The others
        # still get a POST NOW alert if they get Help Wanted.
        if [[ "$web" != "no-web" ]]; then
            body="$(printf '%s\n\n- Platforms: %s\n- Proposals so far: **%s** (MelvinBot: %s)\n- Comments: %s\n\nNo Help Wanted yet, so your proposal would be hidden. Reproduce it and prepare the proposal now, then post when the POST NOW alert arrives.' "$url" "$platforms" "$proposals" "$melvin" "$comments")"
            alert="$(openAlert "Candidate #${number}: ${title}" "$body" "candidate,${web}")"
            echo "Candidate alert for #${number}"
        fi
        echo "$number $alert" >>"$CANDIDATES"
    done
}

ensureLabels
alertOnHelpWanted
alertOnCandidates

if [[ -n "$(git status --porcelain -- "$SEEN" "$CANDIDATES")" ]]; then
    git config user.name "github-actions[bot]"
    git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
    git add "$SEEN" "$CANDIDATES"
    git commit -m "Record seen jobs"
    git push
fi
