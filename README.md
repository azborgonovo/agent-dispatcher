# agent-dispatcher

agent-dispatcher starts a Claude Code session for each new event in GitLab or Jira. Each session runs one of your skills on one merge request (MR) or one Jira work item. A skill is a saved prompt that Claude runs as a slash command. You find the sessions in Orca, and you read or answer them there.

## What it does

The dispatcher is a zsh script. launchd runs it every 5 minutes on macOS. On each run, it looks for these events:

| Event | Default skill |
|---|---|
| Somebody requests your review on an MR. | `/pr-review` |
| An MR assigned to you needs a rebase or has conflicts. | `/update-branch` |
| The latest pipeline of an MR assigned to you failed. | `/fix-failing-pipeline` |
| A person or a review bot leaves review comments on an MR assigned to you. | `/address-pr-comments` |
| A Jira work item that your query finds has no triage comment. | `/triage-work-item` |

For each new event, the dispatcher starts a session with the skill. When the session finishes, the dispatcher sends a macOS notification. Some time later, it closes the session. When the session asks you a question, the dispatcher sends a "needs you" notification and keeps the session open.

An MR or a work item has at most one session at a time. The dispatcher does not start a session for an MR that has your own uncommitted work.

## Choices and requirements

The project makes these choices. Some of them are fixed, and you can replace the others:

| Part | Choice | Can you replace it? |
|---|---|---|
| Operating system | macOS, with launchd for the schedule and `osascript` for notifications | No. |
| Shell | zsh | No. |
| Code host | GitLab, through `glab`. The watchers read MRs, pipelines, and To-Do items from the GitLab API. | No. |
| Work tracker | Jira, through `twg`. Only the triage watcher uses it. | You can turn the triage watcher off. |
| Session runner | Orca. `runner.sh` holds every call to Orca. | Yes. Write your own `runner.sh`. |
| Agent | Claude Code. The Orca runner starts `claude`, and a `claude -p` call decides whether a session finished. | Partly. Your own runner can start another agent. With `OUTCOME_PATTERN`, the dispatcher does not call `claude -p`. |
| Skills | The defaults name skills that this repository does not contain. | Yes. Set the command keys to your own skills. |
| Clones | Each GitLab project has a clone at `GITLAB_ROOT/<project path>`. | Yes. Set `GITLAB_ROOT` and `GITLAB_GROUP`. |

[CONFIGURATION.md](docs/CONFIGURATION.md#use-your-own-tools) explains how to replace each part.

You need these tools:

- `orca`, `claude`, `glab`, `jq`, and `git`.
- `twg`, for the triage watcher only.
- `glab` and `twg` must be logged in.

## Get started

1. Clone this repository to `~/code/agent-dispatcher`.

   If you use another folder, change the `dir=` path in `local.automations.plist`.

2. Make a local configuration file:

   ```sh
   cp automations.local.conf.example automations.local.conf
   ```

3. In `automations.local.conf`, set your GitLab group, your review bot, and your Jira query.
4. In `automations.conf`, set the skill commands to the skills that you use.
5. Set `ENABLE_*` to `0` for each watcher that you do not want.
6. Create the Orca worktree at `~/code/gitlab.automations`, or set `AUTOMATIONS_WORKTREE` to another worktree.
7. Install the launchd job:

   ```sh
   ln -s "$PWD/local.automations.plist" ~/Library/LaunchAgents/
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.automations.plist
   ```

8. Read `logs/automations.log`.

The first run of each watcher records the current events as handled, and it starts no session. From the second run, each new event starts a session.

## Documentation

- [Configuration](docs/CONFIGURATION.md): every configuration key, and how to use your own runner, skills, and review bot.
- [Operations](docs/OPERATIONS.md): how to turn watchers on and off, run an event again, stop the job, and fix problems.
- [Architecture](docs/ARCHITECTURE.md): how the watchers, sessions, locks, and state files work.
- [Contributing](docs/CONTRIBUTING.md): how to run the tests and change the code.

## License

MIT. See [LICENSE](LICENSE).
