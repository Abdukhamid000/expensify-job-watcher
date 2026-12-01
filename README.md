# Expensify job watcher

A GitHub Actions workflow checks [Expensify/App](https://github.com/Expensify/App) every 5 minutes and opens an issue here when a job is worth your time. Alerts arrive on Telegram (see below). The issues are a silent log: they aren't assigned to anyone, and the repo is set to Ignore so GitHub doesn't notify.

## How jobs reach contributors

MelvinBot posts the first proposal on every External issue. If the C+ accepts it, Melvin implements it and there is no job. `Help Wanted` is added only when the C+ turns Melvin's proposal down ("🆘 C+ Help Wanted"), and prepared proposals from other contributors land within the same minute. So the time to prepare is while Melvin is unsure, before the label.

## Alerts

| Alert                          | When                                                                                                                                                                                                                                                | What to do                                                                                                             |
| ------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| **Candidate #N** (`candidate`) | MelvinBot posted only an analysis, ran out of time, or has low confidence. The team hasn't accepted anything, called it backend or expected behavior, or started fixing it. It lists desktop web (or no platforms), and it has at most 2 proposals. | Check the warnings, reproduce it and prepare the proposal. Don't post until Help Wanted: earlier proposals are hidden. |
| **Likely Help Wanted soon #N** (`hw-soon`) | The C+ is engaging without accepting MelvinBot's proposal: they can't reproduce it, they asked MelvinBot something other than "implement", or they say they'll review soon ("reviewing", "EOD"). MelvinBot's confidence doesn't matter: #107503 had a Medium-confidence proposal and still got Help Wanted. In a 2026-11 study of 347 External issues, "C+ can't reproduce" was followed by Help Wanted 31% of the time, against 3% overall. | Finish the proposal and approve it for the poster now. The label often follows within hours. |
| **POST NOW #N** (`post-now`)   | A job just got `Help Wanted`                                                                                                                                                                                                                        | Post your prepared proposal. Links back to the candidate alert if there was one.                                       |

Each alert shows MelvinBot's status, the proposal count, the C+, the platforms (`web`, `no-web` or `unknown` label), and warnings: contributors mentioning backend, "not a bug" or "can't reproduce", and reports that need reproduction. "Dead" only counts what the assigned team says, since contributors often guess.

Alerts link to jobs through `redirect.github.com`. A plain `github.com` link would leave a public "mentioned this issue" backlink on the Expensify issue, showing everyone which jobs you track.

A candidate is re-checked on every run for its first 6 hours, then hourly, for 10 days. If it goes nowhere (a proposal is accepted, the team calls it backend, someone starts fixing it, it's closed), its alert is closed with the reason.

## Files

- `scripts/check.sh` runs each check. `scripts/classify.jq` reads one issue and decides its status.
- `seen.txt` lists Help Wanted jobs already alerted on. `candidates.tsv` tracks candidates (job, alert, state, first seen). `last-recheck.txt` is the time of the last hourly re-check.
- Run it by hand from the Actions tab with **Run workflow**.
- GitHub disables scheduled workflows after 60 days with no repo activity. The workflow commits its state files regularly, which normally keeps it active. If alerts stop, re-enable it from the Actions tab.

## Telegram

Every alert is also sent to Telegram when the repo has the secrets `TELEGRAM_BOT_TOKEN` (from Telegram's BotFather) and `TELEGRAM_CHAT_ID`:
🟡 Candidate, 🟠 Likely Help Wanted soon, 🔴 POST NOW, ⚪ stop preparing.

The `Telegram` workflow forwards issues the owner opens here (🟢). That is how the proposal poster's "Posted your proposal" notices arrive, so the EC2 never needs the bot token. To replace the bot token, update the `TELEGRAM_BOT_TOKEN` secret under Settings → Secrets and variables → Actions.
