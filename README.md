# Expensify job watcher

A GitHub Actions workflow checks [Expensify/App](https://github.com/Expensify/App) every 5 minutes and opens an issue here for each job worth knowing about. Alerts are assigned to the repo owner, so the GitHub mobile app sends a push notification.

| Alert | When | What to do |
|---|---|---|
| **Candidate #N** (`candidate`) | A new External bug that lists desktop web (or no platforms) and has no Help Wanted yet | Reproduce it and prepare the proposal. Proposals posted before Help Wanted are hidden, so don't post yet. |
| **POST NOW #N** (`post-now`) | A job just got Help Wanted | Post the prepared proposal. Links back to the candidate alert if there was one. |

Every alert shows the job's platforms (`web`, `no-web` or `unknown` label), how many proposals it already has, and whether MelvinBot has posted one. Melvin's proposal is reviewed first, so yours needs a meaningfully different fix.

- `seen.txt` lists Help Wanted jobs already alerted on, and `candidates.txt` the candidates already seen. On the first run, current jobs are recorded without alerts, and recent candidates go into one backlog summary issue.
- Run it by hand from the Actions tab with **Run workflow**.
- GitHub disables scheduled workflows after 60 days with no repo activity. The workflow commits its state files whenever it sees a new job, which normally keeps it active. If alerts stop, re-enable it from the Actions tab.
