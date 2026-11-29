#!/usr/bin/env bash
# Opens an alert issue in this repo for every Expensify/App issue that newly carries the "Help Wanted" label.
# Alert issues are assigned to the repo owner, so the GitHub mobile app sends a push notification.
# seen.txt records every job already alerted on, so each one alerts once. The first run only records
# the jobs that are already open, otherwise it would open an alert for each of them.
set -euo pipefail

UPSTREAM="Expensify/App"
STATE="seen.txt"
OWNER="${GITHUB_REPOSITORY_OWNER:?}"
REPO="${GITHUB_REPOSITORY:?}"

current="$(gh issue list --repo "$UPSTREAM" --label "Help Wanted" --state open --limit 300 --json number --jq '.[].number' | sort)"

if [[ ! -f "$STATE" ]]; then
    printf '%s\n' "$current" >"$STATE"
    echo "First run: recorded $(wc -l <"$STATE" | tr -d ' ') open jobs without alerting."
else
    new="$(comm -13 <(sort "$STATE") <(printf '%s\n' "$current"))"
    for number in $new; do
        # A proposal is any comment using the template's mandatory root cause heading.
        details="$(gh issue view "$number" --repo "$UPSTREAM" --json title,url,comments \
            --jq '[.title, .url, (.comments | length), ([.comments[] | select(.body | test("### What is the root cause"))] | length)] | @tsv')"
        IFS=$'\t' read -r title url comment_count proposal_count <<<"$details"

        gh issue create --repo "$REPO" \
            --title "Job #${number}: ${title}" \
            --assignee "$OWNER" \
            --body "$(printf '%s\n\n- Proposals so far: **%s**\n- Comments: %s\n\nRead the existing proposals before writing one: ProposalPolice withdraws near-duplicates.' "$url" "$proposal_count" "$comment_count")"
        echo "Alerted on #${number} (${proposal_count} proposals)"
    done
    # Keep jobs whose label was removed, so a job that loses and regains the label doesn't alert twice.
    sort -u "$STATE" <(printf '%s\n' "$current") | grep -v '^$' >"${STATE}.tmp" || true
    mv "${STATE}.tmp" "$STATE"
fi

if [[ -n "$(git status --porcelain -- "$STATE")" ]]; then
    git config user.name "github-actions[bot]"
    git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
    git add "$STATE"
    git commit -m "Record seen Help Wanted jobs"
    git push
fi
