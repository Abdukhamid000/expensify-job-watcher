# Expensify job watcher

Every 5 minutes, a GitHub Actions workflow checks [Expensify/App](https://github.com/Expensify/App/issues?q=is%3Aopen+label%3A%22Help+Wanted%22) for issues that newly have the `Help Wanted` label. For each one it opens an issue here, assigned to the repo owner, so the GitHub mobile app sends a push notification. Each alert includes how many proposals the job already has.

- `seen.txt` lists jobs already alerted on. The first run fills it without sending alerts.
- Run it by hand from the Actions tab with **Run workflow**.
- GitHub disables scheduled workflows after 60 days with no repo activity. The workflow commits to `seen.txt` whenever a new job appears, which normally keeps it active. If alerts stop, re-enable it from the Actions tab.
